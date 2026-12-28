-- Static contract checks for the Telegram-only wallet foundation.
do $$
declare
  v_name text;
  v_missing text[] := array[]::text[];
  v_has_rls boolean;
  v_leaks integer;
begin
  foreach v_name in array array[
    'tg_guest_accounts','tg_admins','tg_categories','tg_tasks',
    'tg_task_submissions','tg_referral_rewards','tg_wallets','tg_wallet_ledger'
  ] loop
    if to_regclass('public.' || v_name) is null then
      v_missing := array_append(v_missing, v_name);
    else
      select c.relrowsecurity into v_has_rls
      from pg_class c where c.oid = to_regclass('public.' || v_name);
      if not coalesce(v_has_rls,false) then
        raise exception 'RLS is not enabled on public.%', v_name;
      end if;
    end if;
  end loop;
  if cardinality(v_missing) > 0 then
    raise exception 'Missing Telegram isolation tables: %', array_to_string(v_missing, ', ');
  end if;

  select count(*) into v_leaks
  from pg_constraint c
  where c.contype = 'f'
    and c.conrelid in (
      'public.tg_guest_accounts'::regclass,
      'public.tg_admins'::regclass,
      'public.tg_categories'::regclass,
      'public.tg_tasks'::regclass,
      'public.tg_task_submissions'::regclass,
      'public.tg_referral_rewards'::regclass,
      'public.tg_wallets'::regclass,
      'public.tg_wallet_ledger'::regclass
    )
    and c.confrelid::regclass::text like 'public.sbpf_%';
  if v_leaks > 0 then
    raise exception 'Telegram tables must not have foreign keys into SBPF tables';
  end if;

  select count(*) into v_leaks
  from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname='public'
    and p.proname in ('tg_guest_wallet_snapshot','tg_guest_list_tasks','tg_referral_status','tg_guest_profile','tg_admin_dashboard','tg_admin_create_task','tg_admin_set_task_status','tg_admin_review_submission')
    and lower(pg_get_functiondef(p.oid)) like '%sbpf_reward_%';
  if v_leaks > 0 then
    raise exception 'Telegram RPCs must not read or write SBPF reward tables';
  end if;

  if to_regprocedure('public.tg_admin_dashboard()') is null
     or to_regprocedure('public.tg_admin_create_task(text,text,text,text,integer,text,boolean,timestamp with time zone,timestamp with time zone)') is null
     or to_regprocedure('public.tg_admin_set_task_status(uuid,text)') is null
     or to_regprocedure('public.tg_admin_review_submission(uuid,text,text)') is null then
    raise exception 'Missing Telegram-only admin RPCs';
  end if;

  raise notice 'Telegram isolation static contract checks passed.';
end;
$$;
