-- Telegram account linking for existing SBPF members.
-- No wallet, coin, or reward tables are created or modified.
create table if not exists public.sbpf_telegram_member_links (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  telegram_user_id bigint not null unique,
  telegram_username text,
  telegram_first_name text,
  linked_at timestamptz not null default now(),
  last_verified_at timestamptz not null default now(),
  constraint sbpf_telegram_member_links_user_id_unique unique (user_id)
);
alter table public.sbpf_telegram_member_links enable row level security;
revoke all on public.sbpf_telegram_member_links from anon, authenticated;
grant select on public.sbpf_telegram_member_links to authenticated;
drop policy if exists "Members can read their own Telegram link" on public.sbpf_telegram_member_links;
create policy "Members can read their own Telegram link"
  on public.sbpf_telegram_member_links for select
  to authenticated using (auth.uid() = user_id);
comment on table public.sbpf_telegram_member_links is
  'Links one verified Telegram account to an existing authenticated SBPF member. Wallet and rewards remain in existing SBPF tables.';
