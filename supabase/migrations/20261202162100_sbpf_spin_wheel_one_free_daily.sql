-- SBPF Spin & Win: one free spin per rolling 24 hours, with four equal prizes.
-- Historical spin rows and their ledger entries are retained unchanged.

alter table public.sbpf_reward_spins
  drop constraint if exists sbpf_reward_spins_prize_coins_check;

alter table public.sbpf_reward_spins
  add constraint sbpf_reward_spins_prize_coins_check
  check (prize_coins = any (array[
    11, 21, 51, 101, 251, 551, 1100, 2100, 5100, 11000, 21000, 51000,
    10, 40, 50, 100
  ]));

create or replace function public.sbpf_spin_wheel(p_wheel_no smallint default 1)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_uid uuid := auth.uid();
  v_member public.members%rowtype;
  v_wallet public.sbpf_reward_wallets%rowtype;
  v_last timestamptz;
  v_count integer;
  v_prize integer;
  v_roll integer;
  v_spin_id uuid;
  v_now timestamptz := now();
  v_next timestamptz;
begin
  if v_uid is null then raise exception 'LOGIN_REQUIRED'; end if;
  if p_wheel_no not between 1 and 3 then raise exception 'INVALID_WHEEL'; end if;

  perform pg_advisory_xact_lock(hashtextextended(v_uid::text, 20261119));

  select * into v_member
  from public.members m
  where m.user_id = v_uid
    and m.status = 'active'
    and m.membership_status = 'active'
    and m.payment_status = 'paid'
    and m.kyc_status = 'verified'
    and m.membership_end_date >= current_date
  limit 1;

  if not found then raise exception 'VERIFIED_ACTIVE_MEMBER_REQUIRED'; end if;

  if not exists (
    select 1
    from public.member_annual_verifications av
    where av.member_row_id = v_member.id
      and av.verification_year = extract(year from current_date)::integer
      and av.status = 'verified'
      and av.valid_until >= current_date
  ) then
    raise exception 'ANNUAL_VERIFICATION_REQUIRED';
  end if;

  if not exists (
    select 1
    from public.member_service_access sa
    where sa.member_row_id = v_member.id
      and sa.service_code = 'rewards_zone'
      and sa.access_status = 'active'
      and (sa.expires_at is null or sa.expires_at > v_now)
  ) then
    raise exception 'REWARDS_ZONE_ACCESS_REQUIRED';
  end if;

  if not exists (
    select 1 from public.sbpf_rewards_config c
    where c.id = 1 and c.rewards_enabled = true
  ) then
    raise exception 'REWARDS_NOT_LAUNCHED';
  end if;

  select * into v_wallet
  from public.sbpf_reward_wallets w
  where w.member_profile_id = v_uid
  for update;

  if not found or v_wallet.wallet_status <> 'active' or v_wallet.pin_hash is null then
    raise exception 'ACTIVE_WALLET_WITH_PIN_REQUIRED';
  end if;

  select count(*), max(s.created_at)
    into v_count, v_last
  from public.sbpf_reward_spins s
  where s.member_profile_id = v_uid
    and s.created_at > v_now - interval '24 hours';

  if v_count >= 1 then
    raise exception 'DAILY_SPIN_LIMIT_REACHED';
  end if;

  -- Four equally likely outcomes: 10, 40, 50, or 100 Coins (25% each).
  v_roll := floor(random() * 10000)::integer;
  v_prize := case
    when v_roll < 2500 then 10
    when v_roll < 5000 then 40
    when v_roll < 7500 then 50
    else 100
  end;

  insert into public.sbpf_reward_spins (
    member_profile_id, member_row_id, prize_coins, wheel_number
  )
  values (v_uid, v_member.id, v_prize, p_wheel_no)
  returning id into v_spin_id;

  -- A free spin awards Coins; it never debits the member wallet.
  insert into public.sbpf_reward_wallet_ledger (
    member_profile_id, entry_type, reference_id, points_delta, description, created_by
  )
  values (
    v_uid, 'spin_reward', v_spin_id, v_prize,
    'SBPF Spin Wheel reward: ' || v_prize || ' Coin', v_uid
  );

  v_next := v_now + interval '24 hours';

  return jsonb_build_object(
    'success', true,
    'spin_id', v_spin_id,
    'wheel_number', p_wheel_no,
    'prize_coins', v_prize,
    'spins_used_24h', 1,
    'spins_remaining', 0,
    'next_spin_at', v_next
  );
end;
$function$;

create or replace function public.sbpf_spin_wheel()
returns jsonb
language sql
security definer
set search_path to ''
as $function$
  select public.sbpf_spin_wheel(1::smallint);
$function$;

-- Preserve the existing authenticated-only RPC access.
revoke all on function public.sbpf_spin_wheel(smallint) from public, anon;
grant execute on function public.sbpf_spin_wheel(smallint) to authenticated, service_role;
revoke all on function public.sbpf_spin_wheel() from public, anon;
grant execute on function public.sbpf_spin_wheel() to authenticated, service_role;
