-- Telegram Rewards isolated data foundation.
-- Additive only: existing SBPF Telegram/reward tables and live RPCs remain untouched.
-- No foreign keys or reads/writes to SBPF member, reward, wallet, or ledger tables.

create table if not exists public.tg_guest_accounts (
  id uuid primary key default gen_random_uuid(),
  auth_user_id uuid not null unique references auth.users(id) on delete cascade,
  telegram_user_id bigint not null unique,
  display_name text not null default '',
  mobile text not null unique,
  mobile_verified boolean not null default false,
  pin_salt text not null,
  pin_hash text not null,
  referral_code text not null unique,
  referred_by_guest_id uuid references public.tg_guest_accounts(id) on delete set null deferrable initially deferred,
  first_day_started_at timestamptz not null default now(),
  first_day_qualified_at timestamptz,
  failed_attempts integer not null default 0 check (failed_attempts >= 0),
  locked_until timestamptz,
  last_login_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint tg_no_self_referral check (referred_by_guest_id is null or referred_by_guest_id <> id)
);

create table if not exists public.tg_admins (
  auth_user_id uuid primary key references auth.users(id) on delete cascade,
  role text not null default 'admin' check (role in ('admin','reviewer','support')),
  created_at timestamptz not null default now()
);

create table if not exists public.tg_categories (
  id uuid primary key default gen_random_uuid(),
  slug text not null unique,
  task_name text not null default '',
  title text not null,
  description text not null default '',
  icon text not null default '🎯',
  action_label text not null default 'Open',
  destination_url text,
  is_enabled boolean not null default false,
  display_order integer not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.tg_tasks (
  id uuid primary key default gen_random_uuid(),
  task_code text not null unique,
  category_slug text references public.tg_categories(slug) on delete set null,
  title text not null,
  description text not null default '',
  task_type text not null default 'daily_task',
  points_reward integer not null default 0 check (points_reward >= 0),
  max_claims_per_member integer not null default 1 check (max_claims_per_member > 0),
  daily_limit integer check (daily_limit is null or daily_limit > 0),
  video_url text,
  evidence_required boolean not null default true,
  status text not null default 'draft' check (status in ('draft','published','paused','archived')),
  starts_at timestamptz,
  ends_at timestamptz,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint tg_task_dates_valid check (ends_at is null or starts_at is null or ends_at > starts_at)
);

create table if not exists public.tg_task_submissions (
  id uuid primary key default gen_random_uuid(),
  task_id uuid not null references public.tg_tasks(id) on delete restrict,
  guest_id uuid not null references public.tg_guest_accounts(id) on delete cascade,
  submission_date date not null default ((now() at time zone 'Asia/Kolkata')::date),
  proof_note text not null default '',
  evidence_url text,
  status text not null default 'pending' check (status in ('pending','approved','rejected')),
  points_awarded integer not null default 0 check (points_awarded >= 0),
  reviewed_by uuid references auth.users(id) on delete set null,
  reviewed_at timestamptz,
  review_note text,
  created_at timestamptz not null default now()
);

create table if not exists public.tg_referral_rewards (
  id uuid primary key default gen_random_uuid(),
  qualified_guest_id uuid not null references public.tg_guest_accounts(id) on delete restrict,
  beneficiary_guest_id uuid not null references public.tg_guest_accounts(id) on delete restrict,
  level_number smallint not null check (level_number between 1 and 5),
  coins numeric(14,2) not null check (coins > 0),
  created_at timestamptz not null default now(),
  unique (qualified_guest_id, beneficiary_guest_id, level_number)
);

create table if not exists public.tg_wallets (
  guest_id uuid primary key references public.tg_guest_accounts(id) on delete cascade,
  wallet_status text not null default 'active' check (wallet_status in ('active','suspended','closed')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.tg_wallet_ledger (
  id uuid primary key default gen_random_uuid(),
  guest_id uuid not null references public.tg_guest_accounts(id) on delete restrict,
  entry_type text not null,
  reference_id uuid,
  points_delta numeric(14,2) not null,
  description text not null default '',
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);

create index if not exists tg_tasks_live_idx on public.tg_tasks(status, starts_at, ends_at, created_at desc);
create unique index if not exists tg_task_submission_once_per_day
  on public.tg_task_submissions(task_id, guest_id, submission_date);
create index if not exists tg_submissions_guest_date_idx on public.tg_task_submissions(guest_id, submission_date, status);
create index if not exists tg_submissions_task_idx on public.tg_task_submissions(task_id, guest_id, submission_date);
create index if not exists tg_ledger_guest_created_idx on public.tg_wallet_ledger(guest_id, created_at desc);
create index if not exists tg_referrals_beneficiary_idx on public.tg_referral_rewards(beneficiary_guest_id, created_at desc);

-- Create an independent Telegram wallet when a Telegram-only account is created.
create or replace function public.tg_create_wallet_for_guest()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.tg_wallets(guest_id) values (new.id)
  on conflict (guest_id) do nothing;
  return new;
end;
$$;

drop trigger if exists tg_guest_wallet_after_insert on public.tg_guest_accounts;
create trigger tg_guest_wallet_after_insert
after insert on public.tg_guest_accounts
for each row execute function public.tg_create_wallet_for_guest();

-- A referral link becomes shareable only after every published task required
-- on the user's first day has an approved submission for that first-day date.
create or replace function public.tg_refresh_first_day_qualification()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_guest_id uuid := coalesce(new.guest_id, old.guest_id);
  v_start timestamptz;
  v_day date;
  v_required integer;
  v_approved integer;
begin
  select g.first_day_started_at into v_start
  from public.tg_guest_accounts g where g.id = v_guest_id;
  if v_start is null then return null; end if;
  v_day := (v_start at time zone 'Asia/Kolkata')::date;

  select count(*) into v_required
  from public.tg_tasks t
  where t.status = 'published'
    and coalesce(t.starts_at, t.created_at) <= v_start
    and (t.ends_at is null or t.ends_at > v_start);

  select count(distinct s.task_id) into v_approved
  from public.tg_task_submissions s
  join public.tg_tasks t on t.id = s.task_id
  where s.guest_id = v_guest_id
    and s.submission_date = v_day
    and s.status = 'approved'
    and t.status = 'published'
    and coalesce(t.starts_at, t.created_at) <= v_start
    and (t.ends_at is null or t.ends_at > v_start);

  if v_required > 0 and v_approved >= v_required then
    update public.tg_guest_accounts
    set first_day_qualified_at = coalesce(first_day_qualified_at, now()),
        updated_at = now()
    where id = v_guest_id;
  end if;
  return null;
end;
$$;

drop trigger if exists tg_submission_qualification_refresh on public.tg_task_submissions;
create trigger tg_submission_qualification_refresh
after insert or update of status on public.tg_task_submissions
for each row execute function public.tg_refresh_first_day_qualification();

alter table public.tg_guest_accounts enable row level security;
alter table public.tg_admins enable row level security;
alter table public.tg_categories enable row level security;
alter table public.tg_tasks enable row level security;
alter table public.tg_task_submissions enable row level security;
alter table public.tg_referral_rewards enable row level security;
alter table public.tg_wallets enable row level security;
alter table public.tg_wallet_ledger enable row level security;

-- No browser/client writes to account, admin, referral, wallet or ledger data.
drop policy if exists tg_guest_self_read on public.tg_guest_accounts;
create policy tg_guest_self_read on public.tg_guest_accounts
for select to authenticated using (auth_user_id = (select auth.uid()));

drop policy if exists tg_admin_self_read on public.tg_admins;
create policy tg_admin_self_read on public.tg_admins
for select to authenticated using (auth_user_id = (select auth.uid()));

drop policy if exists tg_category_read_enabled on public.tg_categories;
create policy tg_category_read_enabled on public.tg_categories
for select to authenticated using (
  is_enabled or exists (
    select 1 from public.tg_admins a where a.auth_user_id = (select auth.uid())
  )
);

drop policy if exists tg_task_read_published on public.tg_tasks;
create policy tg_task_read_published on public.tg_tasks
for select to authenticated using (
  (status = 'published' and coalesce(starts_at, created_at) <= now()
   and (ends_at is null or ends_at > now()))
  or exists (select 1 from public.tg_admins a where a.auth_user_id = (select auth.uid()))
);

drop policy if exists tg_submission_self_read on public.tg_task_submissions;
create policy tg_submission_self_read on public.tg_task_submissions
for select to authenticated using (
  exists (select 1 from public.tg_guest_accounts g
          where g.id = guest_id and g.auth_user_id = (select auth.uid()))
  or exists (select 1 from public.tg_admins a where a.auth_user_id = (select auth.uid()))
);

drop policy if exists tg_submission_self_insert on public.tg_task_submissions;
create policy tg_submission_self_insert on public.tg_task_submissions
for insert to authenticated with check (
  status = 'pending' and points_awarded = 0
  and exists (select 1 from public.tg_guest_accounts g
              where g.id = guest_id and g.auth_user_id = (select auth.uid()))
  and exists (select 1 from public.tg_tasks t
              where t.id = task_id and t.status = 'published'
                and coalesce(t.starts_at,t.created_at) <= now()
                and (t.ends_at is null or t.ends_at > now()))
);

drop policy if exists tg_referral_reward_self_read on public.tg_referral_rewards;
create policy tg_referral_reward_self_read on public.tg_referral_rewards
for select to authenticated using (
  exists (select 1 from public.tg_guest_accounts g
          where g.id = beneficiary_guest_id and g.auth_user_id = (select auth.uid()))
);

drop policy if exists tg_wallet_self_read on public.tg_wallets;
create policy tg_wallet_self_read on public.tg_wallets
for select to authenticated using (
  exists (select 1 from public.tg_guest_accounts g
          where g.id = guest_id and g.auth_user_id = (select auth.uid()))
);

drop policy if exists tg_ledger_self_read on public.tg_wallet_ledger;
create policy tg_ledger_self_read on public.tg_wallet_ledger
for select to authenticated using (
  exists (select 1 from public.tg_guest_accounts g
          where g.id = guest_id and g.auth_user_id = (select auth.uid()))
);

grant select on public.tg_guest_accounts, public.tg_admins, public.tg_categories,
  public.tg_tasks, public.tg_task_submissions, public.tg_referral_rewards,
  public.tg_wallets, public.tg_wallet_ledger to authenticated;
grant insert on public.tg_task_submissions to authenticated;
revoke all on public.tg_wallets, public.tg_wallet_ledger, public.tg_referral_rewards from anon, authenticated;
grant select on public.tg_wallets, public.tg_wallet_ledger, public.tg_referral_rewards to authenticated;

create or replace function public.tg_guest_wallet_snapshot()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_guest_id uuid;
  v_wallet_status text;
  v_balance numeric(14,2);
  v_ledger jsonb;
begin
  if v_uid is null then raise exception 'LOGIN_REQUIRED' using errcode = '42501'; end if;
  select g.id into v_guest_id from public.tg_guest_accounts g where g.auth_user_id = v_uid;
  if v_guest_id is null then raise exception 'TELEGRAM_GUEST_ACCOUNT_REQUIRED' using errcode = '42501'; end if;
  select w.wallet_status into v_wallet_status from public.tg_wallets w where w.guest_id = v_guest_id;
  select coalesce(sum(l.points_delta),0) into v_balance
    from public.tg_wallet_ledger l where l.guest_id = v_guest_id;
  select coalesce(jsonb_agg(jsonb_build_object(
    'entry_type',q.entry_type,'points_delta',q.points_delta,
    'description',q.description,'created_at',q.created_at
  ) order by q.created_at desc),'[]'::jsonb) into v_ledger
  from (
    select l.entry_type,l.points_delta,l.description,l.created_at
    from public.tg_wallet_ledger l where l.guest_id = v_guest_id
    union all
    select 'telegram_referral'::text,r.coins,
      'Referral level ' || r.level_number,r.created_at
    from public.tg_referral_rewards r where r.beneficiary_guest_id = v_guest_id
  ) q;
  select v_balance + coalesce(sum(r.coins),0) into v_balance
    from public.tg_referral_rewards r where r.beneficiary_guest_id = v_guest_id;
  return jsonb_build_object(
    'wallet_created',v_wallet_status is not null,
    'wallet_status',coalesce(v_wallet_status,'not_created'),
    'balance',coalesce(v_balance,0),
    'total_balance',coalesce(v_balance,0),
    'reserved_balance',0,
    'ledger',v_ledger
  );
end;
$$;

create or replace function public.tg_guest_list_tasks()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare v_uid uuid := auth.uid(); v_guest_id uuid; v_result jsonb;
begin
  if v_uid is null then raise exception 'LOGIN_REQUIRED' using errcode = '42501'; end if;
  select g.id into v_guest_id from public.tg_guest_accounts g where g.auth_user_id = v_uid;
  if v_guest_id is null then raise exception 'TELEGRAM_GUEST_ACCOUNT_REQUIRED' using errcode = '42501'; end if;
  select coalesce(jsonb_agg(jsonb_build_object(
    'id',t.id,'task_code',t.task_code,'task_name',t.task_name,'title',t.title,'description',t.description,
    'task_type',t.task_type,'points_reward',t.points_reward,'video_url',t.video_url,
    'evidence_required',t.evidence_required,'status',t.status,'starts_at',t.starts_at,
    'ends_at',t.ends_at,
    'my_submissions',(select coalesce(jsonb_agg(jsonb_build_object(
      'id',s.id,'status',s.status,'proof_note',s.proof_note,
      'created_at',s.created_at,'review_note',s.review_note
    ) order by s.created_at desc),'[]'::jsonb)
    from public.tg_task_submissions s where s.task_id=t.id and s.guest_id=v_guest_id)
  ) order by t.created_at desc),'[]'::jsonb) into v_result
  from public.tg_tasks t
  where t.status='published' and coalesce(t.starts_at,t.created_at)<=now()
    and (t.ends_at is null or t.ends_at>now());
  return v_result;
end;
$$;

create or replace function public.tg_referral_status()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_guest public.tg_guest_accounts%rowtype;
  v_required integer;
  v_approved integer;
  v_rewards numeric(14,2);
  v_team jsonb;
begin
  if v_uid is null then raise exception 'LOGIN_REQUIRED' using errcode='42501'; end if;
  select * into v_guest from public.tg_guest_accounts where auth_user_id=v_uid;
  if not found then raise exception 'TELEGRAM_GUEST_ACCOUNT_REQUIRED' using errcode='42501'; end if;
  select count(*) into v_required from public.tg_tasks t
    where t.status='published'
      and coalesce(t.starts_at,t.created_at)<=v_guest.first_day_started_at
      and (t.ends_at is null or t.ends_at>v_guest.first_day_started_at);
  select count(distinct s.task_id) into v_approved
    from public.tg_task_submissions s join public.tg_tasks t on t.id=s.task_id
    where s.guest_id=v_guest.id
      and s.submission_date=(v_guest.first_day_started_at at time zone 'Asia/Kolkata')::date
      and s.status='approved' and t.status='published'
      and coalesce(t.starts_at,t.created_at)<=v_guest.first_day_started_at
      and (t.ends_at is null or t.ends_at>v_guest.first_day_started_at);
  select coalesce(sum(r.coins),0) into v_rewards
    from public.tg_referral_rewards r where r.beneficiary_guest_id=v_guest.id;
  with recursive tree(id,level_number) as (
    select g.id,1 from public.tg_guest_accounts g where g.referred_by_guest_id=v_guest.id
    union all
    select child.id,tree.level_number+1 from tree
      join public.tg_guest_accounts child on child.referred_by_guest_id=tree.id
      where tree.level_number<5
  )
  select coalesce(jsonb_agg(jsonb_build_object('level',x.level_number,'members',x.member_count)
    order by x.level_number),'[]'::jsonb) into v_team
  from (select level_number,count(*)::integer member_count from tree group by level_number) x;
  return jsonb_build_object(
    'referral_code',v_guest.referral_code,
    'eligible',v_guest.first_day_qualified_at is not null,
    'qualified_at',v_guest.first_day_qualified_at,
    'required_tasks',v_required,'approved_tasks',v_approved,
    'referral_coins',v_rewards,'team',v_team
  );
end;
$$;

revoke all on function public.tg_create_wallet_for_guest() from public, anon, authenticated;
revoke all on function public.tg_refresh_first_day_qualification() from public, anon, authenticated;
revoke all on function public.tg_guest_wallet_snapshot() from public, anon;
revoke all on function public.tg_guest_list_tasks() from public, anon;
revoke all on function public.tg_referral_status() from public, anon;
grant execute on function public.tg_guest_wallet_snapshot() to authenticated;
grant execute on function public.tg_guest_list_tasks() to authenticated;
grant execute on function public.tg_referral_status() to authenticated;


create or replace function public.tg_guest_profile()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_guest public.tg_guest_accounts%rowtype;
begin
  if v_uid is null then raise exception 'LOGIN_REQUIRED' using errcode = '42501'; end if;
  select * into v_guest from public.tg_guest_accounts where auth_user_id = v_uid;
  if not found then raise exception 'TELEGRAM_GUEST_ACCOUNT_REQUIRED' using errcode = '42501'; end if;
  return jsonb_build_object(
    'guest_id',v_guest.id,'display_name',v_guest.display_name,
    'mobile',v_guest.mobile,'referral_code',v_guest.referral_code
  );
end;
$$;

revoke all on function public.tg_guest_profile() from public, anon;
grant execute on function public.tg_guest_profile() to authenticated;

-- Private Telegram-only avatar bucket; user files are scoped to their auth UID folder.
insert into storage.buckets (id, name, public)
values ('tg-guest-avatars','tg-guest-avatars',false)
on conflict (id) do nothing;

drop policy if exists tg_avatar_self_read on storage.objects;
create policy tg_avatar_self_read on storage.objects
for select to authenticated
using (bucket_id = 'tg-guest-avatars' and (storage.foldername(name))[1] = (select auth.uid())::text);

comment on table public.tg_guest_accounts is 'Telegram-only guest identity; intentionally independent from SBPF member profiles.';
comment on table public.tg_wallets is 'Telegram-only wallet state; no relationship to SBPF reward wallets.';
comment on table public.tg_wallet_ledger is 'Telegram-only immutable coin ledger; no relationship to SBPF reward ledger.';
