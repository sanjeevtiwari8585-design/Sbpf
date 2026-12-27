-- Telegram-only five-level referral foundation.
-- Keeps main SBPF member wallet/ledger unchanged; fractional referral coins
-- are recorded in a dedicated guest referral ledger.
begin;

alter table public.sbpf_telegram_guest_accounts
  add column if not exists referral_code text,
  add column if not exists referred_by_guest_id uuid
    references public.sbpf_telegram_guest_accounts(id) on delete set null,
  add column if not exists first_day_qualified_at timestamptz;

update public.sbpf_telegram_guest_accounts
set referral_code = upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 12))
where referral_code is null;

alter table public.sbpf_telegram_guest_accounts
  alter column referral_code set not null;

create unique index if not exists sbpf_telegram_guest_accounts_referral_code_key
  on public.sbpf_telegram_guest_accounts(referral_code);

create index if not exists sbpf_telegram_guest_accounts_referred_by_idx
  on public.sbpf_telegram_guest_accounts(referred_by_guest_id);

do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conname = 'sbpf_telegram_guest_no_self_referral'
      and conrelid = 'public.sbpf_telegram_guest_accounts'::regclass
  ) then
    alter table public.sbpf_telegram_guest_accounts
      add constraint sbpf_telegram_guest_no_self_referral
      check (referred_by_guest_id is null or referred_by_guest_id <> id);
  end if;
end;
$$;

create table if not exists public.sbpf_telegram_referral_rewards (
  id uuid primary key default gen_random_uuid(),
  qualified_guest_id uuid not null references public.sbpf_telegram_guest_accounts(id) on delete restrict,
  beneficiary_guest_id uuid not null references public.sbpf_telegram_guest_accounts(id) on delete restrict,
  level_number smallint not null check (level_number between 1 and 5),
  coins numeric(12,2) not null check (coins > 0),
  created_at timestamptz not null default now(),
  constraint sbpf_telegram_referral_rewards_once_per_level
    unique (qualified_guest_id, level_number),
  constraint sbpf_telegram_referral_rewards_no_self
    check (qualified_guest_id <> beneficiary_guest_id)
);

create index if not exists sbpf_telegram_referral_rewards_beneficiary_idx
  on public.sbpf_telegram_referral_rewards(beneficiary_guest_id, created_at desc);

alter table public.sbpf_telegram_referral_rewards enable row level security;
revoke all on public.sbpf_telegram_referral_rewards from anon, authenticated;

comment on column public.sbpf_telegram_guest_accounts.referral_code is
  'Unique Telegram guest referral code; shared through Telegram bot deep links.';
comment on column public.sbpf_telegram_guest_accounts.referred_by_guest_id is
  'Immutable-at-registration upline parent in the Telegram guest referral tree.';
comment on table public.sbpf_telegram_referral_rewards is
  'Idempotent Telegram-only referral reward records with exact fractional coin values; separate from main member wallet ledger.';

commit;
