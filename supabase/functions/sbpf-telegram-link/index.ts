import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const ANON_KEY = Deno.env.get("SUPABASE_ANON_KEY")!;
const SERVICE_ROLE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const BOT_TOKEN = Deno.env.get("TELEGRAM_BOT_TOKEN")!;
const encoder = new TextEncoder();

function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json", "Cache-Control": "no-store" },
  });
}
function hex(bytes: ArrayBuffer) {
  return [...new Uint8Array(bytes)].map((b) => b.toString(16).padStart(2, "0")).join("");
}
async function hmac(keyBytes: Uint8Array, data: string) {
  const key = await crypto.subtle.importKey("raw", keyBytes, { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return new Uint8Array(await crypto.subtle.sign("HMAC", key, encoder.encode(data)));
}
async function validateInitData(initData: string) {
  if (!BOT_TOKEN || initData.length > 8192) return null;
  const params = new URLSearchParams(initData);
  const suppliedHash = params.get("hash");
  const authDate = Number(params.get("auth_date"));
  const userRaw = params.get("user");
  if (!suppliedHash || !/^[a-f0-9]{64}$/i.test(suppliedHash) || !userRaw || !Number.isFinite(authDate)) return null;
  const age = Math.floor(Date.now() / 1000) - authDate;
  if (age < -30 || age > 300) return null;
  params.delete("hash");
  const dataCheckString = [...params.entries()].sort(([a], [b]) => a.localeCompare(b)).map(([k, v]) => `${k}=${v}`).join("\n");
  const secretKey = await hmac(encoder.encode(BOT_TOKEN), "WebAppData");
  const expected = hex(await crypto.subtle.sign("HMAC", await crypto.subtle.importKey("raw", secretKey, { name: "HMAC", hash: "SHA-256" }, false, ["sign"]), encoder.encode(dataCheckString)));
  if (expected.toLowerCase() !== suppliedHash.toLowerCase()) return null;
  try {
    const user = JSON.parse(userRaw);
    if (!Number.isSafeInteger(user.id) || user.id <= 0) return null;
    return user as { id: number; username?: string; first_name?: string };
  } catch { return null; }
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "Method not allowed" }, 405);
  if (!BOT_TOKEN || !SUPABASE_URL || !ANON_KEY || !SERVICE_ROLE_KEY) return json({ error: "Server configuration incomplete" }, 503);
  const authHeader = req.headers.get("Authorization");
  if (!authHeader?.startsWith("Bearer ")) return json({ error: "SBPF member login required" }, 401);
  const userClient = createClient(SUPABASE_URL, ANON_KEY, { global: { headers: { Authorization: authHeader } }, auth: { persistSession: false } });
  const { data: authData, error: authError } = await userClient.auth.getUser();
  if (authError || !authData.user) return json({ error: "Invalid SBPF session" }, 401);
  let body: { initData?: string };
  try { body = await req.json(); } catch { return json({ error: "Invalid request" }, 400); }
  const tgUser = await validateInitData(String(body.initData ?? ""));
  if (!tgUser) return json({ error: "Telegram verification failed or session expired" }, 401);
  const admin = createClient(SUPABASE_URL, SERVICE_ROLE_KEY, { auth: { persistSession: false, autoRefreshToken: false } });
  const { data: existingTelegram } = await admin.from("sbpf_telegram_member_links").select("user_id").eq("telegram_user_id", tgUser.id).maybeSingle();
  if (existingTelegram && existingTelegram.user_id !== authData.user.id) return json({ error: "This Telegram account is already linked to another SBPF member" }, 409);
  const { data: existingMember } = await admin.from("sbpf_telegram_member_links").select("telegram_user_id").eq("user_id", authData.user.id).maybeSingle();
  if (existingMember && Number(existingMember.telegram_user_id) !== tgUser.id) return json({ error: "An SBPF member can link only one Telegram account. Contact support to change it." }, 409);
  const { error } = await admin.from("sbpf_telegram_member_links").upsert({
    user_id: authData.user.id,
    telegram_user_id: tgUser.id,
    telegram_username: tgUser.username ?? null,
    telegram_first_name: tgUser.first_name ?? null,
    last_verified_at: new Date().toISOString(),
  }, { onConflict: "user_id" });
  if (error) {
    console.error("telegram link failed", error.message);
    return json({ error: "Could not link Telegram account" }, 500);
  }
  return json({ ok: true, linked: true, message: "Telegram account linked to your existing SBPF member." });
});
