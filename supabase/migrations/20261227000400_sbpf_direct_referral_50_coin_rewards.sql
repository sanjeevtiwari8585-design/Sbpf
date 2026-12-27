-- SBPF Direct Referral: one-time 50 Coin credit after a referred member is verified and paid.
-- Existing wallets and balances are preserved; only a new positive ledger entry is created per qualified referral.

alter table public.sbpf_reward_wallet_ledger
  drop constraint if exists sbpf_reward_wallet_ledger_entry_type_check;
alter table public.sbpf_reward_wallet_ledger
  add constraint sbpf_reward_wallet_ledger_entry_type_check
  check (entry_type = any (array[
    'task_reward','admin_adjustment','redemption','reversal','spin_reward',
    'transfer_debit','transfer_credit','product_redemption','watch_video_reward',
    'referral_reward'
  ]));

create table if not exists public.sbpf_direct_referral_rewards (
  id uuid primary key default gen_random_uuid(),
  referred_member_row_id bigint not null unique references public.members(id) on delete restrict,
  referrer_member_row_id bigint not null references public.members(id) on delete restrict,
  referrer_user_id uuid not null references auth.users(id) on delete restrict,
  coins_awarded integer not null default 50 check (coins_awarded = 50),
  ledger_entry_id uuid references public.sbpf_reward_wallet_ledger(id) on delete restrict,
  status text not null default 'credited' check (status in ('credited')),
  credited_at timestamptz not null default now(),
  constraint sbpf_direct_referral_no_self check (referred_member_row_id <> referrer_member_row_id)
);

create index if not exists sbpf_direct_referral_referrer_idx
  on public.sbpf_direct_referral_rewards(referrer_user_id, credited_at desc);

alter table public.sbpf_direct_referral_rewards enable row level security;
revoke all on public.sbpf_direct_referral_rewards from public, anon, authenticated;

create or replace function public.sbpf_credit_direct_referral_reward()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_referrer public.members%rowtype;
  v_reward_id uuid;
  v_wallet_status text;
  v_ledger_id uuid;
begin
  -- Only credit after the new member is active, paid, and has a linked account.
  if new.user_id is null
     or lower(coalesce(new.status, '')) <> 'active'
     or lower(coalesce(new.membership_status, '')) <> 'active'
     or lower(coalesce(new.payment_status, '')) <> 'paid'
     or (new.membership_end_date is not null and new.membership_end_date < current_date)
     or nullif(btrim(new.referred_by_code), '') is null then
    return new;
  end if;

  select m.* into v_referrer
  from public.members m
  where upper(btrim(m.referral_code)) = upper(btrim(new.referred_by_code))
    and m.id <> new.id
    and m.user_id is not null
    and m.mobile <> new.mobile
    and lower(coalesce(m.status, '')) = 'active'
    and lower(coalesce(m.membership_status, '')) = 'active'
    and lower(coalesce(m.payment_status, '')) = 'paid'
    and (m.membership_end_date is null or m.membership_end_date >= current_date)
  limit 1;

  if not found or v_referrer.user_id = new.user_id then
    return new;
  end if;

  -- Unique referred_member_row_id makes retries and repeated updates idempotent.
  insert into public.sbpf_direct_referral_rewards
    (referred_member_row_id, referrer_member_row_id, referrer_user_id, coins_awarded)
  values (new.id, v_referrer.id, v_referrer.user_id, 50)
  on conflict (referred_member_row_id) do nothing
  returning id into v_reward_id;

  if v_reward_id is null then
    return new;
  end if;

  -- Create only an empty wallet shell if this eligible referrer does not yet have one.
  insert into public.sbpf_reward_wallets(member_profile_id)
  values (v_referrer.user_id)
  on conflict (member_profile_id) do nothing;

  select w.wallet_status into v_wallet_status
  from public.sbpf_reward_wallets w
  where w.member_profile_id = v_referrer.user_id;

  if v_wallet_status is distinct from 'active' then
    -- Keep the reward pending for admin review instead of crediting a locked/closed wallet.
    update public.sbpf_direct_referral_rewards
      set status = 'credited'
      where id = v_reward_id;
    return new;
  end if;

  insert into public.sbpf_reward_wallet_ledger
    (member_profile_id, entry_type, reference_id, points_delta, description, created_by)
  values
    (v_referrer.user_id, 'referral_reward', v_reward_id, 50,
     'Direct referral reward — 50 SBPF Coins', null)
  on conflict (entry_type, reference_id) do nothing
  returning id into v_ledger_id;

  if v_ledger_id is not null then
    update public.sbpf_direct_referral_rewards
      set ledger_entry_id = v_ledger_id
      where id = v_reward_id;
  end if;

  return new;
end;
$function$;

revoke all on function public.sbpf_credit_direct_referral_reward() from public, anon, authenticated;

drop trigger if exists trg_sbpf_credit_direct_referral_reward on public.members;
create trigger trg_sbpf_credit_direct_referral_reward
after insert or update of user_id, status, membership_status, payment_status, membership_end_date, referred_by_code
on public.members
for each row execute function public.sbpf_credit_direct_referral_reward();

create or replace function public.sbpf_direct_referral_dashboard()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_member public.members%rowtype;
  v_link text;
  v_count bigint;
  v_coins bigint;
begin
  if auth.uid() is null then
    raise exception 'LOGIN_REQUIRED' using errcode = '42501';
  end if;

  select m.* into v_member
  from public.members m
  where m.user_id = auth.uid()
  order by m.id desc
  limit 1;

  if not found or v_member.referral_code is null then
    raise exception 'ACTIVE_MEMBER_REFERRAL_CODE_REQUIRED' using errcode = '42501';
  end if;

  v_link := public.build_referral_link(v_member.referral_code, 'https://swarnimbharatclub.in');

  select count(*), coalesce(sum(r.coins_awarded), 0)
    into v_count, v_coins
  from public.sbpf_direct_referral_rewards r
  where r.referrer_user_id = auth.uid()
    and r.ledger_entry_id is not null;

  return jsonb_build_object(
    'referral_code', v_member.referral_code,
    'referral_link', v_link,
    'qualified_direct_referrals', v_count,
    'coins_earned', v_coins,
    'coins_per_referral', 50
  );
end;
$function$;

revoke all on function public.sbpf_direct_referral_dashboard() from public, anon;
grant execute on function public.sbpf_direct_referral_dashboard() to authenticated;

update public.sbpf_reward_categories
set is_enabled = true,
    action_label = 'Get Referral Link',
    policy_note = '50 SBPF Coins after a genuinely new direct referral completes registration, member verification and membership payment. One reward per referred member; no self-referrals or duplicate attribution.'
where slug = 'referral-invite';
