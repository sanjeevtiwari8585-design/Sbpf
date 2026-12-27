-- Contract tests for the Telegram guest-account migration.
-- Run only against the disposable PostgreSQL service created by GitHub Actions.
DO $$
DECLARE
  v_rls boolean;
  v_anon_privileges integer;
  v_auth_privileges integer;
  v_unique_constraints integer;
  v_fk_constraints integer;
  v_not_null_columns integer;
BEGIN
  SELECT c.relrowsecurity INTO v_rls
  FROM pg_class c
  JOIN pg_namespace n ON n.oid = c.relnamespace
  WHERE n.nspname = 'public' AND c.relname = 'sbpf_telegram_guest_accounts';
  IF v_rls IS DISTINCT FROM true THEN
    RAISE EXCEPTION 'RLS must be enabled on sbpf_telegram_guest_accounts';
  END IF;

  SELECT count(*) INTO v_anon_privileges
  FROM information_schema.role_table_grants
  WHERE table_schema = 'public' AND table_name = 'sbpf_telegram_guest_accounts'
    AND grantee = 'anon';
  SELECT count(*) INTO v_auth_privileges
  FROM information_schema.role_table_grants
  WHERE table_schema = 'public' AND table_name = 'sbpf_telegram_guest_accounts'
    AND grantee = 'authenticated';
  IF v_anon_privileges <> 0 OR v_auth_privileges <> 0 THEN
    RAISE EXCEPTION 'Guest table must have no direct anon/authenticated grants (anon %, authenticated %)',
      v_anon_privileges, v_auth_privileges;
  END IF;

  SELECT count(*) INTO v_unique_constraints
  FROM pg_constraint
  WHERE conrelid = 'public.sbpf_telegram_guest_accounts'::regclass
    AND contype = 'u';
  IF v_unique_constraints < 3 THEN
    RAISE EXCEPTION 'Expected unique constraints for Telegram ID, auth user ID and mobile; found %',
      v_unique_constraints;
  END IF;

  SELECT count(*) INTO v_fk_constraints
  FROM pg_constraint
  WHERE conrelid = 'public.sbpf_telegram_guest_accounts'::regclass
    AND contype = 'f'
    AND confrelid = 'auth.users'::regclass;
  IF v_fk_constraints <> 1 THEN
    RAISE EXCEPTION 'Expected exactly one auth.users foreign key; found %', v_fk_constraints;
  END IF;

  SELECT count(*) INTO v_not_null_columns
  FROM information_schema.columns
  WHERE table_schema = 'public' AND table_name = 'sbpf_telegram_guest_accounts'
    AND column_name IN ('telegram_user_id','auth_user_id','mobile','pin_salt','pin_hash')
    AND is_nullable = 'NO';
  IF v_not_null_columns <> 5 THEN
    RAISE EXCEPTION 'Required identity and PIN hash columns must be NOT NULL; found % of 5',
      v_not_null_columns;
  END IF;

  RAISE NOTICE 'PASS: Telegram guest account schema, RLS, grants, uniqueness and FK contract.';
END $$;
