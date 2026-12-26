import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.1";

const URL = Deno.env.get("SUPABASE_URL")!;
const ANON = Deno.env.get("SUPABASE_ANON_KEY")!;
const SERVICE = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;
const BOT_TOKEN = Deno.env.get("TELEGRAM_BOT_TOKEN")!;
const cors = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers": "authorization, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
  "Content-Type": "application/json; charset=utf-8",
  "Cache-Control": "no-store",
};
const enc = new TextEncoder();
function response(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), { status, headers: cors });
}
async function hmac(key: Uint8Array, data: string) {
  const cryptoKey = await crypto.subtle.importKey("raw", key, { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return new Uint8Array(await crypto.subtle.sign("HMAC", cryptoKey, enc.encode(data)));
}
function toHex(bytes: Uint8Array) {
  return [...bytes].map((b) => b.toString(16).padStart(2, "0")).join("");
}
async function sha256Hex(value: string) {
  const digest = await crypto.subtle.digest("SHA-256", enc.encode(value));
  return toHex(new Uint8Array(digest));
}
async function verifyTelegram(initData: string) {
  if (!BOT_TOKEN || !initData || initData.length > 8192) return null;
  const params = new URLSearchParams(initData);
  const hash = params.get("hash");
  const authDate = Number(params.get("auth_date"));
  const rawUser = params.get("user");
  if (!hash || !/^[a-f0-9]{64}$/i.test(hash) || !rawUser || !Number.isFinite(authDate)) return null;
  const age = Math.floor(Date.now() / 1000) - authDate;
  if (age < -30 || age > 300) return null;
  params.delete("hash");
  const check = [...params.entries()].sort(([a], [b]) => a.localeCompare(b)).map(([k, v]) => `${k}=${v}`).join("\n");
  const secret = await hmac(enc.encode("WebAppData"), BOT_TOKEN);
  const expected = toHex(await hmac(secret, check));
  if (expected.toLowerCase() !== hash.toLowerCase()) return null;
  try {
    const user = JSON.parse(rawUser);
    if (!Number.isSafeInteger(user.id) || user.id <= 0) return null;
    return user as { id: number; username?: string; first_name?: string };
  } catch { return null; }
}

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: cors });
  if (req.method !== "POST") return response({ error: "Method not allowed" }, 405);
  if (!URL || !ANON || !SERVICE || !BOT_TOKEN) return response({ error: "Server configuration incomplete" }, 503);
  try {
    const body = await req.json();
    const memberId = String(body.member_id ?? "").trim().toUpperCase();
    const pin = String(body.pin ?? "");
    const telegram = await verifyTelegram(String(body.initData ?? ""));
    if (!telegram) return response({ error: "Telegram verification failed. Reopen the Mini App and try again." }, 401);
    if (!/^[A-Z0-9-]{3,80}$/.test(memberId) || !/^[0-9]{4}$/.test(pin)) {
      return response({ error: "Enter a valid SBPF Member ID and 4-digit Wallet PIN." }, 400);
    }

    const admin = createClient(URL, SERVICE, { auth: { persistSession: false, autoRefreshToken: false } });
    const [ipHash, idHash] = await Promise.all([
      sha256Hex("sbpf-member-login-ip:" + (req.headers.get("cf-connecting-ip") ?? "unknown")),
      sha256Hex("sbpf-member-login-id:" + memberId),
    ]);
    const { data: rate, error: rateError } = await admin.rpc("sbpf_check_member_verify_rate_limit", {
      p_ip_hash: ipHash, p_identifier_hash: idHash,
    });
    if (rateError) throw rateError;
    if (!rate?.allowed) return response({ error: "Too many attempts. Please wait 15 minutes and try again." }, 429);

    const { data: verified, error: verifyError } = await admin.rpc("sbpf_verify_member_pin", {
      p_member_id: memberId, p_pin: pin,
    });
    if (verifyError) throw verifyError;
    const userId = verified?.[0]?.user_id;
    if (!userId) return response({ error: "Member ID or PIN is incorrect, or login is temporarily locked." }, 401);

    const { data: linkedByTelegram } = await admin.from("sbpf_telegram_member_links")
      .select("user_id").eq("telegram_user_id", telegram.id).maybeSingle();
    if (linkedByTelegram && linkedByTelegram.user_id !== userId) {
      return response({ error: "This Telegram account is linked to another SBPF member. Contact support." }, 409);
    }
    const { data: linkedByMember } = await admin.from("sbpf_telegram_member_links")
      .select("telegram_user_id").eq("user_id", userId).maybeSingle();
    if (linkedByMember && Number(linkedByMember.telegram_user_id) !== telegram.id) {
      return response({ error: "This SBPF member is linked to another Telegram account. Contact support." }, 409);
    }

    const { data: userData, error: userError } = await admin.auth.admin.getUserById(userId);
    if (userError || !userData.user || userData.user.is_anonymous) {
      return response({ error: "Member account is not activated. Contact an SBPF Admin." }, 403);
    }
    const email = userData.user.email;
    if (!email || !email.endsWith("@members.sbpf.invalid")) {
      return response({ error: "Member account is not ready for secure PIN login. Contact an SBPF Admin." }, 403);
    }

    const { error: linkError } = await admin.from("sbpf_telegram_member_links").upsert({
      user_id: userId,
      telegram_user_id: telegram.id,
      telegram_username: telegram.username ?? null,
      telegram_first_name: telegram.first_name ?? null,
      last_verified_at: new Date().toISOString(),
    }, { onConflict: "user_id" });
    if (linkError) throw linkError;

    const { error: revokeError } = await admin.rpc("sbpf_revoke_member_sessions", { p_user_id: userId });
    if (revokeError) throw revokeError;
    const { data: magic, error: magicError } = await admin.auth.admin.generateLink({ type: "magiclink", email });
    const tokenHash = magic?.properties?.hashed_token;
    if (magicError || !tokenHash) throw magicError ?? new Error("Login token unavailable");
    return response({ token_hash: tokenHash, type: "magiclink", linked: true });
  } catch (error) {
    console.error("telegram member login failed", error instanceof Error ? error.message : "unknown");
    return response({ error: "Secure login could not be completed. Please try again later." }, 500);
  }
});
