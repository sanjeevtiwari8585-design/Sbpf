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
const reply = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: cors });
const hex = (b: Uint8Array) => [...b].map(x => x.toString(16).padStart(2, "0")).join("");
const fromHex = (s: string) => new Uint8Array((s.match(/.{2}/g) ?? []).map(x => parseInt(x, 16)));

async function hmac(key: Uint8Array, value: string) {
  const k = await crypto.subtle.importKey("raw", new Uint8Array(key).buffer as ArrayBuffer, { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  return new Uint8Array(await crypto.subtle.sign("HMAC", k, enc.encode(value)));
}
async function verifyTelegram(initData: string): Promise<{ user: { id: number; first_name: string } | null; reason: string }> {
  if (!BOT_TOKEN) return { user: null, reason: "missing_bot_token" };
  if (!initData) return { user: null, reason: "missing_init_data" };
  if (initData.length > 8192) return { user: null, reason: "init_data_too_large" };
  const p = new URLSearchParams(initData);
  const hash = p.get("hash"), authDate = Number(p.get("auth_date")), rawUser = p.get("user");
  if (!hash || !/^[a-f0-9]{64}$/i.test(hash)) return { user: null, reason: "missing_or_invalid_hash" };
  if (!rawUser) return { user: null, reason: "missing_user" };
  if (!Number.isFinite(authDate)) return { user: null, reason: "invalid_auth_date" };
  const age = Math.floor(Date.now() / 1000) - authDate;
  if (age < -30) return { user: null, reason: "auth_date_in_future" };
  if (age > 300) return { user: null, reason: "expired_auth_date" };
  p.delete("hash");
  const check = [...p.entries()].sort(([a], [b]) => a < b ? -1 : a > b ? 1 : 0).map(([k,v]) => `${k}=${v}`).join("\n");
  const secret = await hmac(enc.encode("WebAppData"), BOT_TOKEN);
  const expected = hex(await hmac(secret, check));
  if (expected.toLowerCase() !== hash.toLowerCase()) {
    // Temporary safe diagnostic: verify which bot the configured token belongs to.
    // Never log or return the token or the initData/hash.
    try {
      const identityResponse = await fetch(`https://api.telegram.org/bot${BOT_TOKEN}/getMe`);
      const identity = await identityResponse.json();
      console.warn("telegram_bot_identity_check", {
        api_ok: identityResponse.ok && identity?.ok === true,
        bot_id: identity?.result?.id ?? null,
        bot_username: identity?.result?.username ?? null,
        expected_username: "MyRewardHub2026Bot"
      });
    } catch {
      console.warn("telegram_bot_identity_check", { api_ok: false });
    }
    return { user: null, reason: "hash_mismatch" };
  }
  try {
    const u = JSON.parse(rawUser);
    return Number.isSafeInteger(u.id) && u.id > 0
      ? { user: { id: u.id, first_name: String(u.first_name ?? "") }, reason: "ok" }
      : { user: null, reason: "invalid_user_id" };
  } catch { return { user: null, reason: "invalid_user_json" }; }
}
async function derivePin(pin: string, saltHex: string) {
  const key = await crypto.subtle.importKey("raw", enc.encode(pin), "PBKDF2", false, ["deriveBits"]);
  const bits = await crypto.subtle.deriveBits(
    { name: "PBKDF2", salt: fromHex(saltHex), iterations: 310000, hash: "SHA-256" }, key, 256,
  );
  return hex(new Uint8Array(bits));
}
function safeEqual(a: string, b: string) {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}
const randomHex = (n: number) => {
  const b = crypto.getRandomValues(new Uint8Array(n));
  return hex(b);
};

Deno.serve(async (req: Request) => {
  if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: cors });
  if (req.method !== "POST") return reply({ error: "Method not allowed" }, 405);
  if (!URL || !ANON || !SERVICE || !BOT_TOKEN) return reply({ error: "Server configuration incomplete" }, 503);
  let createdUserId: string | null = null;
  try {
    const body = await req.json();
    const verification = await verifyTelegram(String(body.initData ?? ""));
    if (!verification.user) {
      console.warn("telegram_init_data_rejected", { reason: verification.reason });
      return reply({ error: "Telegram verification failed. Reopen the Mini App.", code: verification.reason }, 401);
    }
    const telegram = verification.user;
    // Normalize Indian E.164 input to the existing 10-digit stored format.
    // This keeps older guest accounts compatible with inputs such as +91XXXXXXXXXX.
    const submittedMobile = String(body.mobile ?? "").trim().replace(/[\\s()-]/g, "");
    const mobile = /^\\+?91[0-9]{10}$/.test(submittedMobile)
      ? submittedMobile.replace(/^\\+?91/, "")
      : submittedMobile;
    const pin = String(body.pin ?? "");
    if (!/^\+?[0-9]{10,15}$/.test(mobile) || !/^[0-9]{4}$/.test(pin)) {
      return reply({ error: "Enter a valid mobile number and 4-digit PIN." }, 400);
    }

    const admin = createClient(URL, SERVICE, { auth: { persistSession: false, autoRefreshToken: false } });
    const { data: existing, error: lookupError } = await admin.from("sbpf_telegram_guest_accounts")
      .select("id,auth_user_id,mobile,pin_salt,pin_hash,failed_attempts,locked_until")
      .eq("telegram_user_id", telegram.id).maybeSingle();
    if (lookupError) throw lookupError;

    let userId: string;
    let guestReferralCode: string | null = null;
    let guestId: string | null = null;
    if (existing) {
      const { data: guestIdentity, error: guestIdentityError } = await admin.from("sbpf_telegram_guest_accounts")
        .select("referral_code").eq("id", existing.id).single();
      if (guestIdentityError) throw guestIdentityError;
      guestReferralCode = guestIdentity.referral_code;
      guestId = existing.id;
      if (existing.locked_until && new Date(existing.locked_until).getTime() > Date.now()) {
        return reply({ error: "Too many incorrect attempts. Try again after 15 minutes." }, 429);
      }
      const candidate = await derivePin(pin, existing.pin_salt);
      if (existing.mobile !== mobile || !safeEqual(candidate, existing.pin_hash)) {
        const attempts = Number(existing.failed_attempts ?? 0) + 1;
        await admin.from("sbpf_telegram_guest_accounts").update({
          failed_attempts: attempts,
          locked_until: attempts >= 5 ? new Date(Date.now() + 15 * 60_000).toISOString() : null,
          updated_at: new Date().toISOString(),
        }).eq("id", existing.id);
        return reply({ error: "Mobile number or PIN is incorrect." }, 401);
      }
      userId = existing.auth_user_id;
      const { error } = await admin.from("sbpf_telegram_guest_accounts").update({
        failed_attempts: 0, locked_until: null, last_login_at: new Date().toISOString(), updated_at: new Date().toISOString(),
      }).eq("id", existing.id);
      if (error) throw error;
    } else {
      const requestedReferralCode = String(body.startParam ?? "").trim().toUpperCase();
      let referredByGuestId: string | null = null;
      if (requestedReferralCode) {
        if (!/^[A-F0-9]{6,16}$/.test(requestedReferralCode)) {
          return reply({ error: "Referral link is invalid. Ask your inviter for a fresh link." }, 400);
        }
        const { data: inviter, error: inviterError } = await admin.from("sbpf_telegram_guest_accounts")
          .select("id,first_day_qualified_at").eq("referral_code", requestedReferralCode).maybeSingle();
        if (inviterError) throw inviterError;
        if (!inviter) return reply({ error: "Referral link is not valid." }, 400);
        if (!inviter.first_day_qualified_at) {
          return reply({ error: "This referral link is not active yet. The inviter must complete all required tasks first." }, 403);
        }
        referredByGuestId = inviter.id;
      }
      const salt = randomHex(16);
      const pinHash = await derivePin(pin, salt);
      const referralCode = randomHex(6).toUpperCase();
      guestReferralCode = referralCode;
      const email = `telegram-${telegram.id}@telegram.sbpf.invalid`;
      const randomPassword = randomHex(32) + "aA1!";
      const { data: created, error: createError } = await admin.auth.admin.createUser({
        email, password: randomPassword, email_confirm: true,
        user_metadata: { account_type: "sbpf_telegram_guest", telegram_user_id: String(telegram.id), display_name: telegram.first_name },
      });
      if (createError || !created.user) throw createError ?? new Error("Guest account creation failed");
      userId = created.user.id;
      createdUserId = userId;
      const { data: insertedGuest, error: insertError } = await admin.from("sbpf_telegram_guest_accounts").insert({
        telegram_user_id: telegram.id, auth_user_id: userId, mobile,
        mobile_verified: false, pin_salt: salt, pin_hash: pinHash,
        referral_code: referralCode, referred_by_guest_id: referredByGuestId,
        last_login_at: new Date().toISOString(),
      }).select("id").single();
      guestId = insertedGuest?.id ?? null;
      if (insertError) {
        await admin.auth.admin.deleteUser(userId);
        createdUserId = null;
        if (insertError.code === "23505") return reply({ error: "This mobile number is already registered. Sign in with the Telegram account originally used." }, 409);
        throw insertError;
      }
      const { error: walletError } = await admin.from("sbpf_reward_wallets").insert({ member_profile_id: userId, wallet_status: "active" });
      if (walletError && walletError.code !== "23505") throw walletError;
    }

    const { error: walletError } = await admin.from("sbpf_reward_wallets").upsert(
      { member_profile_id: userId, wallet_status: "active" }, { onConflict: "member_profile_id", ignoreDuplicates: true },
    );
    if (walletError) throw walletError;

    const { data: userData, error: userError } = await admin.auth.admin.getUserById(userId);
    if (userError || !userData.user?.email) throw userError ?? new Error("Guest auth account unavailable");
    const { data: magic, error: magicError } = await admin.auth.admin.generateLink({ type: "magiclink", email: userData.user.email });
    const tokenHash = magic?.properties?.hashed_token;
    if (magicError || !tokenHash) throw magicError ?? new Error("Guest login token unavailable");
    createdUserId = null;
    return reply({ token_hash: tokenHash, type: "magiclink", guest: true, guest_id: guestId, mobile_verified: false, referral_code: guestReferralCode });
  } catch (error) {
    console.error("telegram guest auth failed", error instanceof Error ? error.message : "unknown");
    if (createdUserId) {
      try { const admin = createClient(URL, SERVICE); await admin.auth.admin.deleteUser(createdUserId); } catch { /* best effort cleanup */ }
    }
    return reply({ error: "Guest account could not be created or signed in. Please try again." }, 500);
  }
});
