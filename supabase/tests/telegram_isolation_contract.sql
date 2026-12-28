-- Static contract checks for the Telegram-only wallet foundation.
do $$
declare
  v_name text;
  v_missing text[] := array[]::text[];
  v_has_rls boolean;
  v_leaks integer;
  i integer;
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

  -- Mobile/PIN-only guest identities do not require a Telegram user ID.
  if (select is_nullable from information_schema.columns
      where table_schema='public' and table_name='tg_guest_accounts' and column_name='telegram_user_id') <> 'YES' then
    raise exception 'Telegram user ID must be optional for mobile/PIN-only login';
  end if;
  if (select is_nullable from information_schema.columns
      where table_schema='public' and table_name='tg_guest_accounts' and column_name='mobile') <> 'NO' then
    raise exception 'Mobile number must remain required';
  end if;

  -- Verify legacy guest/admin/task rows were copied and SBPF-only wallet points were not.
  if (select count(*) from public.tg_guest_accounts) <> 2 then
    raise exception 'Telegram guest backfill count mismatch';
  end if;
  if (select count(*) from public.tg_admins) <> 1 then
    raise exception 'Telegram admin backfill count mismatch';
  end if;
  if not exists (select 1 from public.tg_tasks where task_code='TG-TEST-001' and task_name='First Task') then
    raise exception 'Telegram task backfill missing task name';
  end if;
  if (select count(*) from public.tg_wallet_ledger) <> 0 then
    raise exception 'SBPF-only wallet ledger rows leaked into Telegram ledger';
  end if;

  perform set_config('request.jwt.claim.sub','11111111-1111-4111-8111-111111111111',true);
  if (public.tg_guest_wallet_snapshot()->>'balance')::numeric <> 0 then
    raise exception 'Telegram wallet must start at zero, not inherit SBPF points';
  end if;
  if coalesce((public.tg_guest_profile()->>'guest_id')::uuid,'00000000-0000-0000-0000-000000000000'::uuid)
     <> 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'::uuid then
    raise exception 'Telegram guest profile lookup failed';
  end if;

  insert into public.tg_task_submissions(task_id,guest_id,proof_note)
  select t.id,'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','test proof'
  from public.tg_tasks t where t.task_code in ('TG-TEST-001','TG-TEST-002');

  perform set_config('request.jwt.claim.sub','22222222-2222-4222-8222-222222222222',true);
  perform public.tg_admin_review_submission(
    (select s.id from public.tg_task_submissions s join public.tg_tasks t on t.id=s.task_id where t.task_code='TG-TEST-001'),
    'approved','first task approved'
  );
  if (select first_day_qualified_at from public.tg_guest_accounts where id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa') is not null then
    raise exception 'Referral must remain locked until every first-day task is approved';
  end if;
  perform public.tg_admin_review_submission(
    (select s.id from public.tg_task_submissions s join public.tg_tasks t on t.id=s.task_id where t.task_code='TG-TEST-002'),
    'approved','second task approved'
  );
  if (select first_day_qualified_at from public.tg_guest_accounts where id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa') is null then
    raise exception 'Referral did not unlock after all first-day tasks were approved';
  end if;

  perform set_config('request.jwt.claim.sub','11111111-1111-4111-8111-111111111111',true);
  if (public.tg_referral_status()->>'eligible')::boolean is not true then
    raise exception 'Qualified Telegram guest should be eligible to share referral link';
  end if;
  if (public.tg_referral_status()->>'required_tasks')::integer <> 2
     or (public.tg_referral_status()->>'approved_tasks')::integer <> 2 then
    raise exception 'First-day referral task counts are inconsistent';
  end if;
  if (public.tg_guest_wallet_snapshot()->>'balance')::numeric <> 20 then
    raise exception 'Approved task rewards were not credited to Telegram wallet';
  end if;
  if (select count(*) from public.tg_wallet_ledger) <> 2 then
    raise exception 'Telegram task reward ledger entries missing';
  end if;
  perform set_config('request.jwt.claim.sub','33333333-3333-4333-8333-333333333333',true);
  if (public.tg_guest_wallet_snapshot()->>'balance')::numeric <> 50 then
    raise exception 'Qualified inviter did not receive the level-one Telegram referral reward';
  end if;
  perform set_config('request.jwt.claim.sub','22222222-2222-4222-8222-222222222222',true);
  if (public.tg_admin_dashboard()->'stats'->>'referral_coins')::numeric <> 50 then
    raise exception 'Telegram admin dashboard referral total is incorrect';
  end if;

  if not exists (
    select 1 from pg_policies
    where schemaname='storage' and tablename='objects'
      and policyname='tg_avatar_self_insert' and cmd='INSERT'
  ) or not exists (
    select 1 from pg_policies
    where schemaname='storage' and tablename='objects'
      and policyname='tg_avatar_self_update' and cmd='UPDATE'
  ) then
    raise exception 'Telegram guest avatar upload/update owner policies are missing';
  end if;

  -- Concurrent callers must not increment beyond the lockout boundary.
  update public.tg_guest_accounts
  set failed_attempts=0, locked_until=null
  where id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
  for i in 1..4 loop
    if (public.tg_record_failed_pin_attempt('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa')->>'locked')::boolean then
      raise exception 'Telegram PIN lockout triggered before five failed attempts';
    end if;
  end loop;
  if (public.tg_record_failed_pin_attempt('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa')->>'locked')::boolean is not true then
    raise exception 'Telegram PIN lockout did not trigger on the fifth failed attempt';
  end if;
  if (public.tg_record_failed_pin_attempt('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa')->>'locked')::boolean is not true then
    raise exception 'Telegram PIN lockout allowed a sixth failed attempt';
  end if;
  update public.tg_guest_accounts
  set failed_attempts=0, locked_until=null
  where id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';

  raise notice 'Telegram isolation static contract checks passed.';
end;
$$;


-- Verify the Telegram admin role matrix: admin manages, reviewer reviews, support has no admin RPC access.
insert into auth.users(id,raw_user_meta_data) values
  ('44444444-4444-4444-8444-444444444444','{"display_name":"Telegram Reviewer"}'::jsonb),
  ('55555555-5555-4555-8555-555555555555','{"display_name":"Telegram Support"}'::jsonb)
on conflict (id) do nothing;
insert into public.tg_admins(auth_user_id,role) values
  ('44444444-4444-4444-8444-444444444444','reviewer'),
  ('55555555-5555-4555-8555-555555555555','support')
on conflict (auth_user_id) do update set role=excluded.role;

do $roles$
begin
  perform set_config('request.jwt.claim.sub','44444444-4444-4444-8444-444444444444',true);
  perform public.tg_admin_dashboard();
  begin
    perform public.tg_admin_create_task('Reviewer blocked','Reviewer blocked','test','daily_task',5);
    raise exception 'Reviewer unexpectedly created a Telegram task';
  exception when insufficient_privilege then null;
  end;
end;
$roles$;

do $roles$
begin
  perform set_config('request.jwt.claim.sub','55555555-5555-4555-8555-555555555555',true);
  begin
    perform public.tg_admin_dashboard();
    raise exception 'Support unexpectedly accessed the Telegram admin dashboard';
  exception when insufficient_privilege then null;
  end;
  begin
    perform public.tg_admin_set_task_status(
      (select id from public.tg_tasks where task_code='TG-TEST-001'),'paused'
    );
    raise exception 'Support unexpectedly changed a Telegram task status';
  exception when insufficient_privilege then null;
  end;
end;
$roles$;

-- Verify support cannot read admin-only submissions through direct PostgREST table access.
begin;
set local role authenticated;
select set_config('request.jwt.claim.sub','55555555-5555-4555-8555-555555555555',true);
do $support_rls$
declare v_count integer;
begin
  select count(*) into v_count from public.tg_task_submissions;
  if v_count <> 0 then
    raise exception 'Support RLS exposed admin-only Telegram submissions';
  end if;
  select count(*) into v_count from public.tg_categories;
  if v_count <> 1 then
    raise exception 'Support should only see enabled Telegram categories';
  end if;
  select count(*) into v_count from public.tg_tasks;
  if v_count <> 2 then
    raise exception 'Support should only see published Telegram tasks';
  end if;
end;
$support_rls$;
rollback;

-- Reviewer can read operational submissions but cannot create or publish tasks.
begin;
set local role authenticated;
select set_config('request.jwt.claim.sub','44444444-4444-4444-8444-444444444444',true);
do $reviewer_rls$
declare v_count integer;
begin
  select count(*) into v_count from public.tg_task_submissions;
  if v_count <> 2 then
    raise exception 'Reviewer cannot read Telegram submissions';
  end if;
end;
$reviewer_rls$;
rollback;

-- Exercise guest-facing RLS as the authenticated database role.
begin;
set local role authenticated;
select set_config('request.jwt.claim.sub','11111111-1111-4111-8111-111111111111',true);
do $rls$
declare
  v_count integer;
begin
  select count(*) into v_count from public.tg_guest_accounts;
  if v_count <> 1 then raise exception 'Guest RLS exposed another Telegram account'; end if;
  select count(*) into v_count from public.tg_wallets;
  if v_count <> 1 then raise exception 'Guest RLS exposed another Telegram wallet'; end if;
  select count(*) into v_count from public.tg_wallet_ledger;
  if v_count <> 2 then raise exception 'Guest RLS did not scope wallet ledger to own account'; end if;
  select count(*) into v_count from public.tg_admins;
  if v_count <> 0 then raise exception 'Guest RLS exposed Telegram admin records'; end if;
  begin
    perform public.tg_admin_dashboard();
    raise exception 'Non-admin unexpectedly accessed Telegram admin dashboard';
  exception when insufficient_privilege then
    null;
  end;
  begin
    insert into public.tg_wallet_ledger(guest_id,entry_type,points_delta,description)
    values ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','forbidden_test',999,'must be rejected');
    raise exception 'Guest unexpectedly wrote directly to Telegram wallet ledger';
  exception when insufficient_privilege then
    null;
  end;
end;
$rls$;
reset role;
commit;

