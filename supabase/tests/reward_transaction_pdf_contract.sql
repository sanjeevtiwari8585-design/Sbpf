-- Static contract for the Reward Zone transaction PDF PIN gate.
-- Run only against a local/test database after applying the migration.
do $$
declare
  v_verify text;
  v_unlock text;
  v_queue text;
begin
  if to_regclass('public.sbpf_reward_pdf_download_locks') is null then
    raise exception 'PDF_LOCK_TABLE_MISSING';
  end if;
  if not (select relrowsecurity from pg_class where oid='public.sbpf_reward_pdf_download_locks'::regclass) then
    raise exception 'PDF_LOCK_TABLE_RLS_REQUIRED';
  end if;
  if has_table_privilege('anon','public.sbpf_reward_pdf_download_locks','SELECT')
     or has_table_privilege('authenticated','public.sbpf_reward_pdf_download_locks','SELECT')
     or has_table_privilege('authenticated','public.sbpf_reward_pdf_download_locks','UPDATE') then
    raise exception 'PDF_LOCK_TABLE_MUST_NOT_BE_CLIENT_ACCESSIBLE';
  end if;

  select pg_get_functiondef('public.sbpf_reward_verify_pdf_pin(text)'::regprocedure) into v_verify;
  select pg_get_functiondef('public.sbpf_admin_unlock_reward_pdf_download(uuid,text)'::regprocedure) into v_unlock;
  select pg_get_functiondef('public.sbpf_admin_reward_pdf_download_lock_queue()'::regprocedure) into v_queue;

  if v_verify not ilike '%sbpf_member_session_is_active%'
     or v_verify not ilike '%crypt(p_pin%'
     or v_verify not ilike '%failed_attempts+1%'
     or v_verify not ilike '%v_failed>=3%'
     or v_verify not ilike '%sbpf_reward_wallet_ledger%' then
    raise exception 'PDF_VERIFY_SECURITY_CONTRACT_FAILED';
  end if;
  if v_unlock not ilike '%role_key=''super_admin''%'
     or v_unlock not ilike '%scope_key=''global''%'
     or v_unlock not ilike '%is_active=true%'
     or v_unlock not ilike '%sbpf_audit_log%' then
    raise exception 'PDF_UNLOCK_MAIN_ADMIN_AUDIT_CONTRACT_FAILED';
  end if;
  if v_queue not ilike '%role_key=''super_admin''%'
     or v_queue not ilike '%scope_key=''global''%'
     or v_queue not ilike '%is_locked=true%' then
    raise exception 'PDF_QUEUE_MAIN_ADMIN_CONTRACT_FAILED';
  end if;

  if has_function_privilege('anon','public.sbpf_reward_verify_pdf_pin(text)','EXECUTE')
     or has_function_privilege('anon','public.sbpf_admin_unlock_reward_pdf_download(uuid,text)','EXECUTE')
     or has_function_privilege('anon','public.sbpf_admin_reward_pdf_download_lock_queue()','EXECUTE') then
    raise exception 'PDF_RPC_MUST_NOT_BE_ANON_EXECUTABLE';
  end if;
  if not has_function_privilege('authenticated','public.sbpf_reward_verify_pdf_pin(text)','EXECUTE')
     or not has_function_privilege('authenticated','public.sbpf_admin_unlock_reward_pdf_download(uuid,text)','EXECUTE')
     or not has_function_privilege('authenticated','public.sbpf_admin_reward_pdf_download_lock_queue()','EXECUTE') then
    raise exception 'PDF_RPC_AUTHENTICATED_GRANTS_MISSING';
  end if;

  raise notice 'SBPF Reward Transaction PDF security contract passed.';
end;
$$;


-- Behavioral checks using disposable fixture data only.
do $$
declare
  v_member uuid := '10000000-0000-4000-8000-000000000001';
  v_admin uuid := '20000000-0000-4000-8000-000000000002';
  v_scoped_admin uuid := '20000000-0000-4000-8000-000000000003';
  v_result jsonb;
begin
  insert into auth.users(id) values(v_member),(v_admin),(v_scoped_admin);
  insert into public.members(id,user_id,member_id,full_name,status,membership_status,payment_status,kyc_status,membership_start_date,membership_end_date)
  values(1,v_member,'SBPF-TEST-001','Test Member','active','active','paid','verified',current_date-30,current_date+30);
  insert into public.member_annual_verifications(member_row_id,verification_year,status,valid_until)
  values(1,extract(year from current_date)::integer,'verified',current_date+30);
  insert into public.member_service_access(member_row_id,service_code,access_status,expires_at)
  values(1,'rewards_zone','active',now()+interval '30 days');
  insert into public.sbpf_reward_wallets(member_profile_id,wallet_status,pin_hash)
  values(v_member,'active',extensions.crypt('1234',extensions.gen_salt('bf')));
  insert into public.sbpf_reward_wallet_ledger(id,member_profile_id,created_at,reference_id,entry_type,description,points_delta)
  values('30000000-0000-4000-8000-000000000003',v_member,now(),'TEST-REF-1','task_reward','Test reward',10);
  insert into public.sbpf_reward_wallet_transfers(id,sender_profile_id,amount,status)
  values('40000000-0000-4000-8000-000000000004',v_member,2,'pending');
  insert into public.sbpf_reward_redemptions(id,member_profile_id,points_requested,status)
  values('50000000-0000-4000-8000-000000000005',v_member,1,'pending');
  insert into public.sbpf_reward_product_orders(id,member_profile_id,coins_cost,status)
  values('60000000-0000-4000-8000-000000000006',v_member,2,'pending');

  perform set_config('request.jwt.claim.sub',v_member::text,true);
  perform set_config('request.jwt.claim.active','true',true);

  v_result := public.sbpf_reward_verify_pdf_pin('0000');
  if v_result->>'remaining_attempts'<>'2' then raise exception 'FIRST_BAD_PIN_ATTEMPT_NOT_COUNTED'; end if;
  v_result := public.sbpf_reward_verify_pdf_pin('0000');
  if v_result->>'remaining_attempts'<>'1' then raise exception 'SECOND_BAD_PIN_ATTEMPT_NOT_COUNTED'; end if;
  v_result := public.sbpf_reward_verify_pdf_pin('0000');
  if coalesce((v_result->>'locked')::boolean,false) is not true then raise exception 'THIRD_BAD_PIN_DID_NOT_LOCK_PDF'; end if;
  v_result := public.sbpf_reward_verify_pdf_pin('1234');
  if coalesce((v_result->>'locked')::boolean,false) is not true then raise exception 'PDF_LOCK_BYPASSED_WITH_CORRECT_PIN'; end if;

  begin
    perform public.sbpf_admin_unlock_reward_pdf_download(v_member,'should fail for member');
    raise exception 'NON_ADMIN_UNLOCK_WAS_ALLOWED';
  exception when insufficient_privilege then
    null;
  end;

  perform set_config('request.jwt.claim.sub',v_scoped_admin::text,true);
  insert into public.sbpf_admin_user_roles(user_id,role_key,scope_key,is_active)
  values(v_scoped_admin,'super_admin','reward_zone',true);
  begin
    perform public.sbpf_admin_unlock_reward_pdf_download(v_member,'scoped admin must fail');
    raise exception 'SCOPED_SUPER_ADMIN_UNLOCK_WAS_ALLOWED';
  exception when insufficient_privilege then
    null;
  end;

  perform set_config('request.jwt.claim.sub',v_admin::text,true);
  insert into public.sbpf_admin_user_roles(user_id,role_key,scope_key,is_active)
  values(v_admin,'super_admin','global',true);
  v_result := public.sbpf_admin_unlock_reward_pdf_download(v_member,'automated test unlock');
  if coalesce((v_result->>'unlocked')::boolean,false) is not true then raise exception 'SUPER_ADMIN_UNLOCK_FAILED'; end if;
  if not exists(select 1 from public.sbpf_audit_log where action='reward_pdf_download_unlocked' and actor_user_id=v_admin and entity_id=v_member::text) then
    raise exception 'UNLOCK_AUDIT_LOG_MISSING';
  end if;

  perform set_config('request.jwt.claim.sub',v_member::text,true);
  v_result := public.sbpf_reward_verify_pdf_pin('1234');
  if coalesce((v_result->>'success')::boolean,false) is not true then raise exception 'CORRECT_PIN_DID_NOT_EXPORT_HISTORY'; end if;
  if (v_result->>'transaction_count')::integer<>1 then raise exception 'TRANSACTION_HISTORY_INCOMPLETE'; end if;
  if (v_result->>'available_balance')::integer<>5 then raise exception 'AVAILABLE_BALANCE_DOES_NOT_MATCH_WALLET_BALANCE_RULE'; end if;
  if jsonb_array_length(v_result->'transactions')<>1 then raise exception 'TRANSACTION_ROWS_MISSING'; end if;

  raise notice 'SBPF Reward Transaction PDF behavioral tests passed.';
end;
$$;
