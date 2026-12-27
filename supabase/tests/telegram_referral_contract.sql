-- Static contract checks for Telegram-only referral qualification.
do $$
declare
  v_def text;
begin
  if to_regclass('public.sbpf_telegram_referral_rewards') is null then
    raise exception 'Telegram referral rewards table is missing';
  end if;
  if not exists (
    select 1 from information_schema.columns
    where table_schema='public' and table_name='sbpf_telegram_guest_accounts'
      and column_name='first_day_qualified_at'
  ) then raise exception 'Guest qualification timestamp is missing'; end if;

  select pg_get_functiondef('public.sbpf_telegram_referral_status()'::regprocedure) into v_def;
  if position('first_day_qualified_at' in v_def)=0 or position('eligible' in v_def)=0 then
    raise exception 'Referral status must be qualification-gated';
  end if;

  select pg_get_functiondef('public.sbpf_telegram_guest_award_referral_chain(uuid)'::regprocedure) into v_def;
  if position('50.00' in v_def)=0 or position('25.00' in v_def)=0
     or position('12.50' in v_def)=0 or position('6.25' in v_def)=0
     or position('3.00' in v_def)=0 then
    raise exception 'Five-level Telegram reward rates are incomplete';
  end if;
  if position('first_day_qualified_at' in v_def)=0 then
    raise exception 'Upline reward eligibility is not qualification-gated';
  end if;

  select pg_get_functiondef('public.sbpf_telegram_guest_wallet_snapshot()'::regprocedure) into v_def;
  if position('sbpf_telegram_referral_rewards' in v_def)=0 then
    raise exception 'Guest wallet snapshot omits Telegram referral rewards';
  end if;
  raise notice 'SBPF Telegram referral contract checks passed';
end;
$$;
