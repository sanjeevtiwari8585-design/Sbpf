-- Align the member Spin & Win RPC and its stored draft configuration

-- The table-level allowlist must match the RPC outcomes or valid wins would fail.
alter table public.sbpf_reward_spins
  drop constraint if exists sbpf_reward_spins_prize_coins_check;
alter table public.sbpf_reward_spins
  add constraint sbpf_reward_spins_prize_coins_check
  check (prize_coins = any (array[25, 50, 100, 150, 300, 500, 700, 1000, 1500, 2000]));
-- with the approved 10 rewards and exact per-prize probabilities.
-- Preserve the existing eligibility checks, wallet ledger flow, and spin cooldown/limits.

update public.sbpf_spin_wheel_config
set config = '{
  "currency": "SBPF Coins",
  "prizes": [
    {"coins":25,"probability_percent":12.5},
    {"coins":50,"probability_percent":12.5},
    {"coins":100,"probability_percent":12.5},
    {"coins":150,"probability_percent":12.5},
    {"coins":300,"probability_percent":12.25},
    {"coins":500,"probability_percent":12.25},
    {"coins":700,"probability_percent":12.25},
    {"coins":1000,"probability_percent":12.25},
    {"coins":1500,"probability_percent":0.5},
    {"coins":2000,"probability_percent":0.5}
  ],
  "total_prize_count": 10,
  "probability_total_percent": 100
}'::jsonb,
notes = 'Approved 10-prize distribution: 25/50/100/150 = 12.5% each; 300/500/700/1000 = 12.25% each; 1500/2000 = 0.5% each. Total 100%. Keep status unchanged pending final validation.',
updated_at = now()
where id = 1;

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

  select * into v_member from public.members m
  where m.user_id = v_uid
    and m.status = 'active'
    and m.membership_status = 'active'
    and m.payment_status = 'paid'
    and m.kyc_status = 'verified'
    and m.membership_end_date >= current_date
  limit 1;
  if not found then raise exception 'VERIFIED_ACTIVE_MEMBER_REQUIRED'; end if;

  if not exists (
    select 1 from public.member_annual_verifications av
    where av.member_row_id = v_member.id
      and av.verification_year = extract(year from current_date)::integer
      and av.status = 'verified'
      and av.valid_until >= current_date
  ) then raise exception 'ANNUAL_VERIFICATION_REQUIRED'; end if;

  if not exists (
    select 1 from public.member_service_access sa
    where sa.member_row_id = v_member.id
      and sa.service_code = 'rewards_zone'
      and sa.access_status = 'active'
      and (sa.expires_at is null or sa.expires_at > v_now)
  ) then raise exception 'REWARDS_ZONE_ACCESS_REQUIRED'; end if;

  if not exists (
    select 1 from public.sbpf_rewards_config c
    where c.id = 1 and c.rewards_enabled = true
  ) then raise exception 'REWARDS_NOT_LAUNCHED'; end if;

  select * into v_wallet from public.sbpf_reward_wallets w
  where w.member_profile_id = v_uid for update;
  if not found or v_wallet.wallet_status <> 'active' or v_wallet.pin_hash is null then
    raise exception 'ACTIVE_WALLET_WITH_PIN_REQUIRED';
  end if;

  select count(*), max(s.created_at) into v_count, v_last
  from public.sbpf_reward_spins s
  where s.member_profile_id = v_uid
    and s.created_at > v_now - interval '24 hours';

  if v_count >= 8 then raise exception 'DAILY_SPIN_LIMIT_REACHED'; end if;
  if v_last is not null and v_last > v_now - interval '3 hours' then
    raise exception 'SPIN_COOLDOWN_ACTIVE';
  end if;

  -- Exact approved probabilities, using a 10,000-point random range.
  v_roll := floor(random() * 10000)::integer;
  v_prize := case
    when v_roll < 1250 then 25
    when v_roll < 2500 then 50
    when v_roll < 3750 then 100
    when v_roll < 5000 then 150
    when v_roll < 6225 then 300
    when v_roll < 7450 then 500
    when v_roll < 8675 then 700
    when v_roll < 9900 then 1000
    when v_roll < 9950 then 1500
    else 2000
  end;

  insert into public.sbpf_reward_spins(member_profile_id, member_row_id, prize_coins, wheel_number)
  values (v_uid, v_member.id, v_prize, p_wheel_no)
  returning id into v_spin_id;

  insert into public.sbpf_reward_wallet_ledger(
    member_profile_id, entry_type, reference_id, points_delta, description, created_by
  )
  values (
    v_uid, 'spin_reward', v_spin_id, v_prize,
    'SBPF Spin Wheel ' || p_wheel_no || ' reward: ' || v_prize || ' Coin', v_uid
  );

  v_next := v_now + interval '3 hours';
  return jsonb_build_object(
    'success', true,
    'spin_id', v_spin_id,
    'wheel_number', p_wheel_no,
    'prize_coins', v_prize,
    'spins_used_24h', v_count + 1,
    'spins_remaining', greatest(0, 7 - v_count),
    'next_spin_at', v_next
  );
end;
$function$;
