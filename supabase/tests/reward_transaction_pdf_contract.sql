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
     or v_unlock not ilike '%is_active=true%'
     or v_unlock not ilike '%sbpf_audit_log%' then
    raise exception 'PDF_UNLOCK_MAIN_ADMIN_AUDIT_CONTRACT_FAILED';
  end if;
  if v_queue not ilike '%role_key=''super_admin''%'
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
