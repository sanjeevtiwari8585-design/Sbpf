import { deriveGuestAuthPassword, verifyTelegram } from "./index.ts";

const BOT_TOKEN = "123456:TEST_TOKEN_FOR_LOCAL_FIXTURES_ONLY";
const NOW = 1_798_463_000_000;

const encoder = new TextEncoder();
async function hmac(key: Uint8Array, value: string): Promise<Uint8Array> {
  const cryptoKey = await crypto.subtle.importKey(
    "raw", new Uint8Array(key).buffer as ArrayBuffer, { name: "HMAC", hash: "SHA-256" }, false, ["sign"],
  );
  return new Uint8Array(await crypto.subtle.sign("HMAC", cryptoKey, encoder.encode(value)));
}
const toHex = (bytes: Uint8Array) =>
  [...bytes].map((byte) => byte.toString(16).padStart(2, "0")).join("");

async function makeInitData(authDate: number, mutate = false) {
  const params = new URLSearchParams();
  params.set("auth_date", String(authDate));
  params.set("query_id", "AAEAAExampleQuery");
  params.set("user", JSON.stringify({ id: 123456789, first_name: "Test Guest" }));
  const checkString = [...params.entries()]
    .sort(([a], [b]) => a < b ? -1 : a > b ? 1 : 0)
    .map(([key, value]) => `${key}=${value}`)
    .join("\n");
  const secret = await hmac(encoder.encode("WebAppData"), BOT_TOKEN);
  const signature = toHex(await hmac(secret, checkString));
  params.set("hash", mutate ? "0".repeat(64) : signature);
  return params.toString();
}

Deno.test("accepts a correctly signed fresh Telegram initData payload", async () => {
  const initData = await makeInitData(Math.floor(NOW / 1000));
  const result = await verifyTelegram(initData, BOT_TOKEN, NOW);
  if (result.reason !== "ok" || result.user?.id !== 123456789) {
    throw new Error(`Expected valid Telegram identity, received ${result.reason}`);
  }
});

Deno.test("rejects a tampered Telegram HMAC signature", async () => {
  const initData = await makeInitData(Math.floor(NOW / 1000), true);
  const result = await verifyTelegram(initData, BOT_TOKEN, NOW);
  if (result.reason !== "hash_mismatch") throw new Error(`Expected hash_mismatch, received ${result.reason}`);
});

Deno.test("rejects initData older than five minutes", async () => {
  const initData = await makeInitData(Math.floor(NOW / 1000) - 301);
  const result = await verifyTelegram(initData, BOT_TOKEN, NOW);
  if (result.reason !== "expired_auth_date") throw new Error(`Expected expired_auth_date, received ${result.reason}`);
});

Deno.test("rejects initData dated too far in the future", async () => {
  const initData = await makeInitData(Math.floor(NOW / 1000) + 31);
  const result = await verifyTelegram(initData, BOT_TOKEN, NOW);
  if (result.reason !== "auth_date_in_future") throw new Error(`Expected auth_date_in_future, received ${result.reason}`);
});

Deno.test("rejects a payload signed with a different bot token", async () => {
  const initData = await makeInitData(Math.floor(NOW / 1000));
  const result = await verifyTelegram(initData, "999999:WRONG_TOKEN", NOW);
  if (result.reason !== "hash_mismatch") throw new Error(`Expected hash_mismatch, received ${result.reason}`);
});

Deno.test("derives a stable internal Supabase password without exposing the PIN", async () => {
  const secret = "a".repeat(48);
  const first = await deriveGuestAuthPassword("guest-user-1", "stored-pin-hash", secret);
  const second = await deriveGuestAuthPassword("guest-user-1", "stored-pin-hash", secret);
  const changed = await deriveGuestAuthPassword("guest-user-1", "different-pin-hash", secret);
  if (first !== second) throw new Error("Expected deterministic internal credential");
  if (first === changed || first.length !== 64) throw new Error("Internal credential derivation is invalid");
});
Deno.test("rejects a missing or weak guest auth secret", async () => {
  let rejected = false;
  try { await deriveGuestAuthPassword("guest-user-1", "stored-pin-hash", "short"); } catch { rejected = true; }
  if (!rejected) throw new Error("Expected weak guest auth secret to be rejected");
});
