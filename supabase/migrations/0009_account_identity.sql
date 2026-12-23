-- NUBE-01-L: stable account identity; no unreviewed client mutation.
DROP POLICY "editors_mutate_accounts" ON public.accounts;
REVOKE INSERT,UPDATE,DELETE,TRUNCATE ON public.accounts FROM PUBLIC,anon,authenticated;
ALTER TABLE public.accounts ADD CONSTRAINT account_last4_only CHECK(last4 IS NULL OR last4 ~ '^[0-9]{4}$');
CREATE FUNCTION public.guard_account_identity() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog,pg_temp AS $$
BEGIN
 IF (NEW.workspace_id,NEW.id,NEW.kind,NEW.currency,NEW.created_at) IS DISTINCT FROM
    (OLD.workspace_id,OLD.id,OLD.kind,OLD.currency,OLD.created_at) THEN
  RAISE EXCEPTION 'Identidad contable de cuenta inmutable.';
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER trg_account_identity BEFORE UPDATE ON public.accounts
FOR EACH ROW EXECUTE FUNCTION public.guard_account_identity();
REVOKE ALL ON FUNCTION public.guard_account_identity() FROM PUBLIC,anon,authenticated;
