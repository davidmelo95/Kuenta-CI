-- SQL harness assertions, not a hosted-auth test.
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname IN ('anon','authenticated') AND (rolsuper OR rolbypassrls)) THEN
    RAISE EXCEPTION 'Harness roles must not bypass RLS';
  END IF;
  IF EXISTS (
    SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
    WHERE n.nspname='public' AND c.relkind IN ('r','p') AND NOT c.relrowsecurity
  ) THEN
    RAISE EXCEPTION 'A public table has RLS disabled';
  END IF;
  IF EXISTS (
    SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
    JOIN pg_roles r ON r.oid=c.relowner
    WHERE n.nspname='public' AND c.relkind IN ('r','p') AND r.rolname IN ('anon','authenticated')
  ) THEN
    RAISE EXCEPTION 'Application roles must not own public tables';
  END IF;
END $$;
BEGIN;
SET LOCAL ROLE anon;
SELECT set_config('request.jwt.claim.sub','',true);
DO $$
BEGIN
  IF auth.uid() IS NOT NULL THEN RAISE EXCEPTION 'Anonymous fixture leaked identity'; END IF;
  IF NOT row_security_active('public.journal_entries'::regclass) THEN
    RAISE EXCEPTION 'Anonymous RLS is not active';
  END IF;
END $$;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','11111111-1111-1111-1111-111111111111',true);
DO $$
BEGIN
  IF auth.uid() IS DISTINCT FROM '11111111-1111-1111-1111-111111111111'::uuid THEN
    RAISE EXCEPTION 'Authenticated fixture failed';
  END IF;
  IF NOT row_security_active('public.journal_entries'::regclass) THEN
    RAISE EXCEPTION 'Authenticated RLS is not active';
  END IF;
END $$;
ROLLBACK;
