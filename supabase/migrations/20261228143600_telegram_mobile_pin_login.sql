-- Mobile + 4-digit PIN is the only guest login identifier.
-- Existing Telegram IDs are retained for legacy records, but are optional for new guests.
alter table public.tg_guest_accounts
  alter column telegram_user_id drop not null;

-- Canonicalize existing Indian numbers to the same 10-digit format used by login.
-- Preflight confirmed no duplicate mobile groups in the existing guest set.
update public.tg_guest_accounts
set mobile = regexp_replace(mobile, '^[+]?[9]1', '')
where mobile ~ '^[+]?[9]1[0-9]{10}$';

comment on column public.tg_guest_accounts.telegram_user_id is
  'Optional legacy Telegram association; mobile number + PIN is the only login credential.';
