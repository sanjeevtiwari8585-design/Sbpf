-- One-time, additive copy of existing Telegram-only identities/config into the new namespace.
-- Legacy rows are intentionally retained for rollback. No shared SBPF wallet/ledger data is copied.
-- Current audit found 2 guest accounts, 0 Telegram submissions, 0 Telegram referral rewards,
-- and 0 wallet-ledger rows for those guest accounts; balances therefore start at zero.

insert into public.tg_guest_accounts (
  id, auth_user_id, telegram_user_id, display_name, mobile, mobile_verified,
  pin_salt, pin_hash, referral_code, referred_by_guest_id,
  first_day_started_at, first_day_qualified_at, failed_attempts, locked_until,
  last_login_at, created_at, updated_at
)
select
  g.id, g.auth_user_id, g.telegram_user_id,
  coalesce(nullif(u.raw_user_meta_data->>'display_name',''), nullif(u.raw_user_meta_data->>'first_name',''), ''),
  g.mobile, g.mobile_verified, g.pin_salt, g.pin_hash, g.referral_code,
  g.referred_by_guest_id, g.created_at, g.first_day_qualified_at,
  g.failed_attempts, g.locked_until, g.last_login_at, g.created_at, g.updated_at
from public.sbpf_telegram_guest_accounts g
left join auth.users u on u.id = g.auth_user_id
on conflict (id) do nothing;

insert into public.tg_admins (auth_user_id, role, created_at)
select a.user_id, case when a.role = 'telegram_admin' then 'admin' else 'support' end, a.created_at
from public.sbpf_telegram_admins a
on conflict (auth_user_id) do nothing;

insert into public.tg_categories (
  id, slug, title, description, icon, action_label, destination_url,
  is_enabled, display_order, created_at, updated_at
)
select
  c.id, c.slug, c.title, c.description, c.icon, c.action_label,
  c.destination_url, c.is_enabled, c.display_order, c.created_at, c.updated_at
from public.sbpf_reward_categories c
on conflict (slug) do nothing;

insert into public.tg_tasks (
  id, task_code, task_name, title, description, task_type, points_reward,
  max_claims_per_member, daily_limit, video_url, evidence_required,
  status, starts_at, ends_at, created_by, created_at, updated_at
)
select
  t.id, t.task_code, coalesce(nullif(t.task_name,''),t.title), t.title,
  t.description, t.task_type, t.points_reward, t.max_claims_per_member,
  t.daily_limit, t.video_url, t.evidence_required, t.status,
  t.starts_at, t.ends_at, t.created_by, t.created_at, t.updated_at
from public.sbpf_reward_tasks t
where t.task_code like 'TG-%'
on conflict (task_code) do nothing;

-- Intentionally do not copy any rows from sbpf_reward_wallets or
-- sbpf_reward_wallet_ledger. Those were shared SBPF balances, not Telegram-only earnings.
-- The trigger on tg_guest_accounts has already created a fresh zero-balance Telegram wallet.
