-- Telegram guest tables must never be directly selectable by the anon role.
-- Authenticated access remains governed by the existing Telegram-only RLS policies.
DO $$
DECLARE r record;
BEGIN
  FOR r IN
    SELECT c.relname
    FROM pg_class c
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public'
      AND c.relkind IN ('r','p')
      AND c.relname LIKE 'tg_%'
  LOOP
    EXECUTE format('REVOKE ALL PRIVILEGES ON TABLE public.%I FROM anon, PUBLIC', r.relname);
  END LOOP;
END;
$$;

DO $$
DECLARE r record;
BEGIN
  FOR r IN
    SELECT c.relname,
           has_table_privilege('anon', format('public.%I', c.relname), 'SELECT') AS anon_select
    FROM pg_class c
    JOIN pg_namespace n ON n.oid = c.relnamespace
    WHERE n.nspname = 'public'
      AND c.relkind IN ('r','p')
      AND c.relname LIKE 'tg_%'
  LOOP
    IF r.anon_select THEN
      RAISE EXCEPTION 'Telegram anon SELECT privilege remains on %', r.relname;
    END IF;
  END LOOP;
END;
$$;
