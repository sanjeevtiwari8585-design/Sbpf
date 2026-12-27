-- SBPF Telegram guest identity foundation.
-- Guests authenticate with Telegram-signed initData + mobile + 4-digit PIN.
-- Mobile is explicitly unverified; no OTP or wallet/reward rules are changed.
create table if not exists public.sbpf_telegram_guest_accounts (
  id uuid primary key default gen_random_uuid(),
  telegram_user_id bigint not null unique,
  auth_user_id uuid not null unique references auth.users(id) on delete cascade,
  mobile text not null unique,
  mobile_verified boolean not null default false,
  pin_salt text not null,
  pin_hash text not null,
  failed_attempts integer not null default 0 check (failed_attempts >= 0),
  locked_until timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  last_login_at timestamptz
);
alter table public.sbpf_telegram_guest_accounts enable row level security;
revoke all on public.sbpf_telegram_guest_accounts from anon, authenticated;
comment on table public.sbpf_telegram_guest_accounts is
  'Private server-managed Telegram guest identities. Mobile numbers are unverified until a separate verification process exists; PIN hashes only.';
