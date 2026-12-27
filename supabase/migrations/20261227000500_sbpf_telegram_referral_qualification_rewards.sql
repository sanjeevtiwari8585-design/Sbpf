-- Telegram guest referral qualification, five-level payout, and wallet snapshot integration.
-- Referral awards stay isolated from the main SBPF member referral tables.
begin;

create or replace function public.sbpf_telegram_guest_try_qualify(p_guest_id uuid)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_guest public.sbpf_telegram_guest_accounts%rowtype;
  v_required integer;
  v_approved integer;
begin
  select * into v_guest
  from public.sbpf_telegram_guest_accounts
  where id = p_guest_id
  for update;

  if not found or v_guest.first_day_qualified_at is not null then
    return coalesce(v_guest.first_day_qualified_at is not null, false);
  end if;

  select count(*) into v_required
  from public.sbpf_reward_tasks t
  where t.status = 'published'
    and coalesce(t.starts_at, t.created_at) <= v_guest.created_at
    and (t.ends_at is null or t.ends_at >= v_guest.created_at);

  -- Fail closed: no configured tasks must never qualify an account.
  if v_required = 0 then return false; end if;

  select count(distinct s.task_id) into v_approved
  from public.sbpf_reward_submissions s
  join public.sbpf_reward_tasks t on t.id = s.task_id
  where s.member_profile_id = v_guest.auth_user_id
    and s.submission_date = (v_guest.created_at at time zone 'Asia/Kolkata')::date
    and s.status = 'approved'
    and t.status = 'published'
    and coalesce(t.starts_at, t.created_at) <= v_guest.created_at
    and (t.ends_at is null or t.ends_at >= v_guest.created_at);

  if v_approved < v_required then return false; end if;

  update public.sbpf_telegram_guest_accounts
  set first_day_qualified_at = now(), updated_at = now()
  where id = p_guest_id
    and first_day_qualified_at is null;

  return true;
end;
$$;

create or replace function public.sbpf_telegram_guest_award_referral_chain(p_qualified_guest_id uuid)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_parent uuid;
  v_level integer := 1;
  v_inserted integer := 0;
  v_coins numeric(12,2);
  v_rates numeric(12,2)[] := array[50.00,25.00,12.50,6.25,3.00]::numeric(12,2)[];
begin
  select referred_by_guest_id into v_parent
  from public.sbpf_telegram_guest_accounts
  where id = p_qualified_guest_id;

  while v_parent is not null and v_level <= 5 loop
    -- Only qualified users can refer and earn at any level.
    if exists (
      select 1 from public.sbpf_telegram_guest_accounts
      where id = v_parent and first_day_qualified_at is not null
    ) then
      v_coins := v_rates[v_level];
      insert into public.sbpf_telegram_referral_rewards
        (qualified_guest_id, beneficiary_guest_id, level_number, coins)
      values (p_qualified_guest_id, v_parent, v_level, v_coins)
      on conflict (qualified_guest_id, level_number) do nothing;
      if found then v_inserted := v_inserted + 1; end if;
    end if;

    select referred_by_guest_id into v_parent
    from public.sbpf_telegram_guest_accounts
    where id = v_parent;
    v_level := v_level + 1;
  end loop;

  return v_inserted;
end;
$$;

create or replace function public.sbpf_telegram_guest_submission_approved()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_guest_id uuid;
begin
  if new.status = 'approved' and old.status is distinct from 'approved' then
    select id into v_guest_id
    from public.sbpf_telegram_guest_accounts
    where auth_user_id = new.member_profile_id;

    if v_guest_id is not null
       and public.sbpf_telegram_guest_try_qualify(v_guest_id) then
      perform public.sbpf_telegram_guest_award_referral_chain(v_guest_id);
    end if;
  end if;
  return new;
end;
$$;

drop trigger if exists sbpf_telegram_guest_submission_approved on public.sbpf_reward_submissions;
create trigger sbpf_telegram_guest_submission_approved
after update of status on public.sbpf_reward_submissions
for each row execute function public.sbpf_telegram_guest_submission_approved();

create or replace function public.sbpf_telegram_referral_status()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_guest public.sbpf_telegram_guest_accounts%rowtype;
  v_required integer;
  v_approved integer;
  v_rewards numeric(12,2);
  v_team jsonb;
begin
  if v_uid is null then raise exception 'LOGIN_REQUIRED' using errcode = '42501'; end if;
  select * into v_guest from public.sbpf_telegram_guest_accounts where auth_user_id = v_uid;
  if not found then raise exception 'TELEGRAM_GUEST_ACCOUNT_REQUIRED' using errcode = '42501'; end if;

  select count(*) into v_required
  from public.sbpf_reward_tasks t
  where t.status = 'published' and coalesce(t.starts_at, t.created_at) <= now()
    and (t.ends_at is null or t.ends_at >= now());

  select count(distinct s.task_id) into v_approved
  from public.sbpf_reward_submissions s
  join public.sbpf_reward_tasks t on t.id = s.task_id
  where s.member_profile_id = v_uid and s.submission_date = current_date
    and s.status = 'approved' and t.status = 'published'
    and coalesce(t.starts_at, t.created_at) <= now() and (t.ends_at is null or t.ends_at >= now());

  select coalesce(sum(coins),0) into v_rewards
  from public.sbpf_telegram_referral_rewards where beneficiary_guest_id = v_guest.id;

  select coalesce(jsonb_agg(jsonb_build_object(
    'level', x.level_number, 'members', x.member_count
  ) order by x.level_number), '[]'::jsonb) into v_team
  from (
    with recursive tree(id, level_number) as (
      select g.id, 1 from public.sbpf_telegram_guest_accounts g where g.referred_by_guest_id = v_guest.id
      union all
      select child.id, tree.level_number + 1
      from tree join public.sbpf_telegram_guest_accounts child on child.referred_by_guest_id = tree.id
      where tree.level_number < 5
    )
    select level_number, count(*)::integer as member_count from tree group by level_number
  ) x;

  return jsonb_build_object(
    'referral_code', v_guest.referral_code,
    'eligible', v_guest.first_day_qualified_at is not null,
    'qualified_at', v_guest.first_day_qualified_at,
    'required_tasks', v_required,
    'approved_tasks', v_approved,
    'referral_coins', v_rewards,
    'team', v_team
  );
end;
$$;

revoke all on function public.sbpf_telegram_guest_try_qualify(uuid) from public, anon, authenticated;
revoke all on function public.sbpf_telegram_guest_award_referral_chain(uuid) from public, anon, authenticated;
revoke all on function public.sbpf_telegram_guest_submission_approved() from public, anon, authenticated;
revoke all on function public.sbpf_telegram_referral_status() from public, anon;
grant execute on function public.sbpf_telegram_referral_status() to authenticated;

-- Extend the Telegram guest wallet snapshot only; the main member wallet is untouched.
create or replace function public.sbpf_telegram_guest_wallet_snapshot()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
  v_session_id uuid := nullif(auth.jwt()->>'session_id','')::uuid;
  v_wallet public.sbpf_reward_wallets%rowtype;
  v_base numeric(14,2);
  v_referral numeric(14,2);
  v_reserved numeric(14,2);
  v_ledger jsonb;
begin
  if v_uid is null or v_session_id is null then
    raise exception 'LOGIN_REQUIRED' using errcode = '42501';
  end if;
  if not exists (select 1 from auth.sessions s where s.id = v_session_id and s.user_id = v_uid) then
    raise exception 'ACTIVE_AUTH_SESSION_REQUIRED' using errcode = '42501';
  end if;
  if not exists (select 1 from public.sbpf_telegram_guest_accounts g where g.auth_user_id = v_uid) then
    raise exception 'TELEGRAM_GUEST_ACCOUNT_REQUIRED' using errcode = '42501';
  end if;

  select * into v_wallet from public.sbpf_reward_wallets where member_profile_id = v_uid;
  if not found then
    return jsonb_build_object('wallet_created', false, 'balance', 0, 'total_balance', 0,
      'reserved_balance', 0, 'wallet_status', 'not_created', 'ledger', '[]'::jsonb);
  end if;

  select coalesce(sum(l.points_delta),0)::numeric(14,2) into v_base
  from public.sbpf_reward_wallet_ledger l where l.member_profile_id = v_uid;

  select coalesce(sum(r.coins),0)::numeric(14,2) into v_referral
  from public.sbpf_telegram_referral_rewards r
  join public.sbpf_telegram_guest_accounts g on g.id = r.beneficiary_guest_id
  where g.auth_user_id = v_uid;

  select
    coalesce((select sum(t.amount) from public.sbpf_reward_wallet_transfers t
      where t.sender_profile_id = v_uid and t.status = 'pending'), 0)
    + coalesce((select sum(r.points_requested) from public.sbpf_reward_redemptions r
      where r.member_profile_id = v_uid and r.status = 'pending'), 0)
    + coalesce((select sum(o.coins_cost) from public.sbpf_reward_product_orders o
      where o.member_profile_id = v_uid and o.status = 'pending'), 0)
  into v_reserved;

  select coalesce(jsonb_agg(jsonb_build_object(
    'entry_type', q.entry_type, 'points_delta', q.points_delta,
    'description', q.description, 'created_at', q.created_at
  ) order by q.created_at desc), '[]'::jsonb)
  into v_ledger
  from (
    select l.entry_type, l.points_delta::numeric(14,2) as points_delta, l.description, l.created_at
    from public.sbpf_reward_wallet_ledger l
    where l.member_profile_id = v_uid
    union all
    select 'telegram_referral'::text, r.coins, 'Telegram referral level ' || r.level_number, r.created_at
    from public.sbpf_telegram_referral_rewards r
    join public.sbpf_telegram_guest_accounts g on g.id = r.beneficiary_guest_id
    where g.auth_user_id = v_uid
  ) q;

  return jsonb_build_object(
    'wallet_created', true, 'wallet_status', v_wallet.wallet_status,
    'balance', greatest(0, v_base + v_referral - v_reserved),
    'total_balance', v_base + v_referral,
    'reserved_balance', v_reserved, 'pin_set', v_wallet.pin_hash is not null,
    'ledger', v_ledger
  );
end;
$$;

commit;
