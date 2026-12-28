import "jsr:@supabase/functions-js/edge-runtime.d.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.1";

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

export function normalizeMobile(value: string) {
  const submitted = String(value ?? "").trim().replace(/[^0-9+]/g, "");
  const normalized = /^[+]?[9]1[0-9]{10}$/.test(submitted) ? submitted.slice(-10) : submitted.replace(/[+]/g, "");
  if (!/^[0-9]{10,15}$/.test(normalized)) throw new Error("Enter a valid mobile number.");
  return normalized;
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

export async function deriveGuestAuthPassword(userId: string, pinHash: string, secret: string) {
  if (!secret || secret.length < 32) throw new Error("Guest auth secret is not configured securely");
  const key = await crypto.subtle.importKey("raw", new Uint8Array(enc.encode(secret)).buffer as ArrayBuffer,
    { name: "HMAC", hash: "SHA-256" }, false, ["sign"]);
  const signature = new Uint8Array(await crypto.subtle.sign("HMAC", key, enc.encode(`tg-guest-auth:v1:${userId}:${pinHash}`)));
  return hex(signature);
}

if (import.meta.main) Deno.serve(async (req: Request) => {
  const URL = Deno.env.get("SUPABASE_URL") ?? "";
  const ANON = Deno.env.get("SUPABASE_ANON_KEY") ?? "";
  const SERVICE = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
  const GUEST_AUTH_SECRET = Deno.env.get("TG_GUEST_AUTH_SECRET") ?? "";
  if (req.method === "OPTIONS") return new Response(null, { status: 204, headers: cors });
  if (req.method !== "POST") return reply({ error: "Method not allowed" }, 405);
  if (!URL || !ANON || !SERVICE || GUEST_AUTH_SECRET.length < 32) return reply({ error: "Server configuration incomplete" }, 503);
  let createdUserId: string | null = null;
  let createdGuestId: string | null = null;
  try {
    const body = await req.json();
    let mobile: string;
    try { mobile = normalizeMobile(String(body.mobile ?? "")); }
    catch { return reply({ error: "Enter a valid mobile number and 4-digit PIN." }, 400); }
    const pin = String(body.pin ?? "");
    if (!/^[0-9]{4}$/.test(pin)) return reply({ error: "Enter a valid mobile number and 4-digit PIN." }, 400);

    const admin = createClient(URL, SERVICE, { auth: { persistSession: false, autoRefreshToken: false } });
    const { data: existing, error: lookupError } = await admin.from("tg_guest_accounts")
      .select("id,auth_user_id,mobile,pin_salt,pin_hash,failed_attempts,locked_until,referral_code")
      .eq("mobile", mobile).maybeSingle();
    if (lookupError) throw lookupError;

    let userId: string;
    let guestReferralCode: string | null = null;
    let guestId: string | null = null;
    let verifiedPinHash = "";
    if (existing) {
      guestReferralCode = existing.referral_code;
      guestId = existing.id;
      if (existing.locked_until && new Date(existing.locked_until).getTime() > Date.now()) {
        return reply({ error: "Too many incorrect attempts. Try again after 15 minutes." }, 429);
      }
      const candidate = await derivePin(pin, existing.pin_salt);
      if (!safeEqual(candidate, existing.pin_hash)) {
        const { data: attemptState, error: attemptError } = await admin.rpc(
          "tg_record_failed_pin_attempt", { p_guest_id: existing.id },
        );
        if (attemptError) throw attemptError;
        if (attemptState?.locked) {
          return reply({ error: "Too many incorrect attempts. Try again after 15 minutes." }, 429);
        }
        return reply({ error: "Mobile number or PIN is incorrect." }, 401);
      }
      userId = existing.auth_user_id;
      verifiedPinHash = existing.pin_hash;
      // Failed-attempt counters are reset only after a valid Supabase session is issued.
    } else {
      const requestedReferralCode = String(body.startParam ?? "").trim().toUpperCase();
      let referredByGuestId: string | null = null;
      if (requestedReferralCode) {
        if (!/^[A-F0-9]{6,16}$/.test(requestedReferralCode)) {
          return reply({ error: "Referral link is invalid. Ask your inviter for a fresh link." }, 400);
        }
        const { data: inviter, error: inviterError } = await admin.from("tg_guest_accounts")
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
      verifiedPinHash = pinHash;
      const referralCode = randomHex(6).toUpperCase();
      guestReferralCode = referralCode;
      const email = `tg-guest-${crypto.randomUUID()}@telegram.sbpf.invalid`;
      const randomPassword = randomHex(32) + "aA1!";
      const { data: created, error: createError } = await admin.auth.admin.createUser({
        email, password: randomPassword, email_confirm: true,
        user_metadata: { account_type: "tg_guest", display_name: "Guest" },
      });
      if (createError || !created.user) throw createError ?? new Error("Guest account creation failed");
      userId = created.user.id;
      createdUserId = userId;
      const { data: insertedGuest, error: insertError } = await admin.from("tg_guest_accounts").insert({
        telegram_user_id: null, auth_user_id: userId, display_name: "Guest", mobile,
        mobile_verified: false, pin_salt: salt, pin_hash: pinHash,
        referral_code: referralCode, referred_by_guest_id: referredByGuestId,
        last_login_at: new Date().toISOString(),
      }).select("id").single();
      guestId = insertedGuest?.id ?? null;
      createdGuestId = guestId;
      if (insertError) {
        await admin.auth.admin.deleteUser(userId);
        createdUserId = null;
        if (insertError.code === "23505") return reply({ error: "This mobile number is already registered. Enter the correct 4-digit PIN to sign in." }, 409);
        throw insertError;
      }
    }

    // A server-only HMAC derives a stable internal Supabase password after PIN verification.
    // It never leaves this function; the client receives only the normal Supabase session.
    const internalPassword = await deriveGuestAuthPassword(userId, verifiedPinHash, GUEST_AUTH_SECRET);
    const { error: passwordError } = await admin.auth.admin.updateUserById(userId, { password: internalPassword });
    if (passwordError) throw passwordError;
    const { data: authUser, error: authUserError } = await admin.auth.admin.getUserById(userId);
    if (authUserError || !authUser.user?.email) throw authUserError ?? new Error("Guest auth account unavailable");
    const guestClient = createClient(URL, ANON, { auth: { persistSession: false, autoRefreshToken: false } });
    const { data: signedIn, error: signInError } = await guestClient.auth.signInWithPassword({
      email: authUser.user.email, password: internalPassword,
    });
    if (signInError || !signedIn.session) throw signInError ?? new Error("Guest session could not be created");
    const { error: resetError } = await admin.from("tg_guest_accounts").update({
      failed_attempts: 0, locked_until: null, last_login_at: new Date().toISOString(), updated_at: new Date().toISOString(),
    }).eq("id", guestId);
    if (resetError) throw resetError;
    createdUserId = null;
    return reply({
      session: { access_token: signedIn.session.access_token, refresh_token: signedIn.session.refresh_token,
        expires_in: signedIn.session.expires_in, expires_at: signedIn.session.expires_at, token_type: signedIn.session.token_type },
      guest: true, guest_id: guestId, mobile_verified: false, referral_code: guestReferralCode,
    });
  } catch (error) {
    console.error("telegram guest auth failed", error instanceof Error ? error.message : "unknown");
    if (createdGuestId) {
      try { const admin = createClient(URL, SERVICE); await admin.from("tg_guest_accounts").delete().eq("id", createdGuestId); } catch { /* best effort cleanup */ }
    }
    if (createdUserId) {
      try { const admin = createClient(URL, SERVICE); await admin.auth.admin.deleteUser(createdUserId); } catch { /* best effort cleanup */ }
    }
    return reply({ error: "Guest account could not be created or signed in. Please try again." }, 500);
  }
});
