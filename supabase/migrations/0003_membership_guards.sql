-- NUBE-01-E: membership guard and staged administrative command.
-- Do not expose membership changes until verified invitation/re-authentication exists.
-- The legacy owner_user_id is creator provenance; active membership is authority.
DROP POLICY "owner_manage_membership" ON public.workspace_members;
DROP POLICY "owner_manage_invitations" ON public.invitations;
DROP POLICY "owner_update_workspace" ON public.workspaces;
REVOKE INSERT, UPDATE, DELETE, TRUNCATE ON public.workspace_members, public.workspaces FROM PUBLIC, anon, authenticated;
REVOKE ALL ON public.invitations FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.is_workspace_member(ws_id UUID, min_roles TEXT[])
RETURNS BOOLEAN LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.workspace_members m
    WHERE m.workspace_id=ws_id AND m.user_id=auth.uid()
      AND m.status='active' AND m.role=ANY(min_roles)
  );
$$;
REVOKE ALL ON FUNCTION public.is_workspace_member(uuid,text[]) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.is_workspace_member(uuid,text[]) TO anon, authenticated;

CREATE FUNCTION public.guard_member_identity_and_version()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $$
BEGIN
  IF TG_OP='INSERT' THEN
    PERFORM 1 FROM public.workspaces WHERE id=NEW.workspace_id FOR UPDATE;
    NEW.version:=1;
    NEW.created_at:=clock_timestamp();
    NEW.updated_at:=NEW.created_at;
    RETURN NEW;
  END IF;
  IF TG_OP='UPDATE' THEN
    IF NEW.workspace_id IS DISTINCT FROM OLD.workspace_id OR NEW.user_id IS DISTINCT FROM OLD.user_id THEN
      RAISE EXCEPTION 'Identidad de membresía inmutable.';
    END IF;
    PERFORM 1 FROM public.workspaces WHERE id=OLD.workspace_id FOR UPDATE;
    NEW.created_at:=OLD.created_at;
    IF (NEW.role,NEW.status) IS DISTINCT FROM (OLD.role,OLD.status) THEN
      NEW.version:=OLD.version+1;
      NEW.updated_at:=clock_timestamp();
    ELSE
      NEW.version:=OLD.version;
      NEW.updated_at:=OLD.updated_at;
    END IF;
    RETURN NEW;
  END IF;
  PERFORM 1 FROM public.workspaces WHERE id=OLD.workspace_id FOR UPDATE;
  RETURN OLD;
END;
$$;
CREATE TRIGGER trg_member_identity_version BEFORE INSERT OR UPDATE OR DELETE
ON public.workspace_members FOR EACH ROW EXECUTE FUNCTION public.guard_member_identity_and_version();

CREATE FUNCTION public.audit_member_access_change()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $$
DECLARE
  v_ws uuid;
  v_subject uuid;
  v_before jsonb;
  v_after jsonb;
BEGIN
  IF TG_OP<>'INSERT' THEN
    v_ws:=OLD.workspace_id; v_subject:=OLD.user_id;
    v_before:=jsonb_build_object('role',OLD.role,'status',OLD.status,'version',OLD.version::text);
  END IF;
  IF TG_OP<>'DELETE' THEN
    v_ws:=NEW.workspace_id; v_subject:=NEW.user_id;
    v_after:=jsonb_build_object('role',NEW.role,'status',NEW.status,'version',NEW.version::text);
  END IF;
  IF v_before IS NOT DISTINCT FROM v_after THEN RETURN NULL; END IF;
  -- Deletion of a parent workspace is not implemented for clients. Skip cascade
  -- evidence when parent no longer exists; workspace deletion needs its own protocol.
  IF EXISTS(SELECT 1 FROM public.workspaces WHERE id=v_ws) THEN
    INSERT INTO public.audit_events(workspace_id,actor_user_id,event_type,metadata)
    VALUES(v_ws,auth.uid(),'membership_access_changed',
      jsonb_build_object('subject_user_id',v_subject,'before',v_before,'after',v_after,'action',lower(TG_OP)));
  END IF;
  RETURN NULL;
END;
$$;
CREATE TRIGGER trg_audit_member_access AFTER INSERT OR UPDATE OR DELETE
ON public.workspace_members FOR EACH ROW EXECUTE FUNCTION public.audit_member_access_change();
REVOKE ALL ON FUNCTION public.guard_member_identity_and_version() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.audit_member_access_change() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.prevent_last_owner_removal() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.record_change_feed() FROM PUBLIC, anon, authenticated;

-- Staged command: server session is actor; strict CAS; no enrollment or
-- reactivation via this function. Grant only after a real step-up auth boundary.
CREATE FUNCTION public.change_workspace_member_access(
 p_workspace_id uuid, p_subject_user_id uuid, p_expected_version bigint,
 p_role text, p_status text
)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog, public, pg_temp
AS $$
DECLARE
 v_current public.workspace_members%ROWTYPE;
BEGIN
 IF auth.uid() IS NULL OR NOT public.is_workspace_member(p_workspace_id,ARRAY['owner']) THEN
   RAISE EXCEPTION 'Permisos insuficientes para administrar integrantes.' USING ERRCODE='42501';
 END IF;
 PERFORM 1 FROM public.workspaces WHERE id=p_workspace_id FOR UPDATE;
 IF NOT FOUND OR NOT public.is_workspace_member(p_workspace_id,ARRAY['owner']) THEN
   RAISE EXCEPTION 'Permisos insuficientes para administrar integrantes.' USING ERRCODE='42501';
 END IF;
 IF p_expected_version IS NULL OR p_expected_version<1 OR p_role IS NULL OR p_role NOT IN('owner','editor','viewer')
    OR p_status IS NULL OR p_status NOT IN('active','revoked') THEN
   RAISE EXCEPTION 'Cambio de membresía inválido.';
 END IF;
 SELECT * INTO v_current FROM public.workspace_members
 WHERE workspace_id=p_workspace_id AND user_id=p_subject_user_id FOR UPDATE;
 IF NOT FOUND OR v_current.status<>'active' THEN
   RAISE EXCEPTION 'Alta o reactivación requiere invitación aceptada.';
 END IF;
 IF v_current.version<>p_expected_version THEN
   RAISE EXCEPTION 'Conflicto de versión de membresía.' USING ERRCODE='40001';
 END IF;
 IF p_status='revoked' AND p_role<>v_current.role THEN
   RAISE EXCEPTION 'Revocación y cambio de rol deben ser operaciones separadas.';
 END IF;
 IF (v_current.role,v_current.status) IS DISTINCT FROM (p_role,p_status) THEN
   UPDATE public.workspace_members SET role=p_role,status=p_status
   WHERE workspace_id=p_workspace_id AND user_id=p_subject_user_id RETURNING * INTO v_current;
 END IF;
 RETURN jsonb_build_object('user_id',v_current.user_id,'role',v_current.role,'status',v_current.status,'version',v_current.version::text);
END;
$$;
REVOKE ALL ON FUNCTION public.change_workspace_member_access(uuid,uuid,bigint,text,text) FROM PUBLIC, anon, authenticated;
