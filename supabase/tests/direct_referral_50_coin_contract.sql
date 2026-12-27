-- Static contract checks for the 50-Coin direct-referral reward.
do $$
begin
  if not exists (
    select 1 from pg_constraint
    where conrelid = 'public.sbpf_reward_wallet_ledger'::regclass
      and conname = 'sbpf_reward_wallet_ledger_entry_type_check'
      and pg_get_constraintdef(oid) like '%referral_reward%'
  ) then
    raise exception 'Direct referral ledger entry type is not enabled';
  end if;

  if to_regclass('public.sbpf_direct_referral_rewards') is null then
    raise exception 'Direct referral reward table is missing';
  end if;

  if not exists (
    select 1 from pg_trigger
    where tgrelid = 'public.members'::regclass
      and tgname = 'trg_sbpf_credit_direct_referral_reward'
      and not tgisinternal
  ) then
    raise exception 'Direct referral reward trigger is missing';
  end if;

  if to_regprocedure('public.sbpf_direct_referral_dashboard()') is null then
    raise exception 'Direct referral dashboard RPC is missing';
  end if;

  raise notice 'SBPF 50-Coin direct referral static contract passed';
end;
$$;
