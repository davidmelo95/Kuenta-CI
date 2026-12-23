-- Staging only: the grant below is transaction-local and rolls back.
BEGIN;
INSERT INTO auth.users(id,email) VALUES
 ('aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa','owner_a@kuenta.test'),
 ('bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb','owner_b@kuenta.test'),
 ('cccccccc-3333-4333-8333-cccccccccccc','editor@kuenta.test'),
 ('dddddddd-4444-4444-8444-dddddddddddd','outsider@kuenta.test');
DO $$
BEGIN
 IF has_function_privilege('authenticated','public.change_workspace_member_access(uuid,uuid,bigint,text,text)','EXECUTE')
 OR has_function_privilege('anon','public.change_workspace_member_access(uuid,uuid,bigint,text,text)','EXECUTE') THEN
   RAISE EXCEPTION 'Staged sensitive command exposed prematurely';
 END IF;
END $$;
CREATE TEMP TABLE member_test_context(ws uuid NOT NULL);
GRANT SELECT,INSERT ON member_test_context TO authenticated;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa',true);
INSERT INTO member_test_context SELECT public.create_workspace_with_owner('Familia','familiar','MXN','America/Mexico_City');
RESET ROLE;
SELECT set_config('request.jwt.claim.sub','',true);
INSERT INTO public.workspace_members(workspace_id,user_id,role,status)
SELECT ws,'bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb'::uuid,'owner','active' FROM member_test_context
UNION ALL SELECT ws,'cccccccc-3333-4333-8333-cccccccccccc'::uuid,'editor','active' FROM member_test_context;
-- Even a privileged maintenance update cannot rewrite a membership's identity.
DO $$
BEGIN
 BEGIN
  UPDATE public.workspace_members SET user_id='dddddddd-4444-4444-8444-dddddddddddd'
  WHERE user_id='bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb';
  RAISE EXCEPTION 'Identity mutation accepted';
 EXCEPTION WHEN raise_exception THEN
  IF SQLERRM<>'Identidad de membresía inmutable.' THEN RAISE; END IF;
 END;
END $$;
GRANT EXECUTE ON FUNCTION public.change_workspace_member_access(uuid,uuid,bigint,text,text) TO authenticated;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa',true);
DO $$
DECLARE w uuid:=(SELECT ws FROM member_test_context); reply jsonb;
BEGIN
 BEGIN
  UPDATE public.workspace_members SET role='owner' WHERE workspace_id=w AND user_id='cccccccc-3333-4333-8333-cccccccccccc';
  RAISE EXCEPTION 'Direct membership update allowed';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN
  INSERT INTO public.workspace_members(workspace_id,user_id,role) VALUES(w,'dddddddd-4444-4444-8444-dddddddddddd','owner');
  RAISE EXCEPTION 'Direct enrollment allowed';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN
  DELETE FROM public.workspace_members WHERE workspace_id=w;
  RAISE EXCEPTION 'Direct membership deletion allowed';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN
  UPDATE public.workspaces SET owner_user_id='dddddddd-4444-4444-8444-dddddddddddd' WHERE id=w;
  RAISE EXCEPTION 'Direct workspace owner rewrite allowed';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN
  INSERT INTO public.invitations(workspace_id,invited_by,target_email,role,token_hash,expires_at)
  VALUES(w,auth.uid(),'outsider@kuenta.test','editor','fake',now()+interval '1 day');
  RAISE EXCEPTION 'Direct invitation allowed';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 reply:=public.change_workspace_member_access(w,'cccccccc-3333-4333-8333-cccccccccccc',1,'viewer','active');
 IF reply->>'version' IS DISTINCT FROM '2' OR reply->>'role' IS DISTINCT FROM 'viewer' THEN RAISE EXCEPTION 'Role change failed'; END IF;
END $$;
SELECT set_config('request.jwt.claim.sub','bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb',true);
DO $$
DECLARE w uuid:=(SELECT ws FROM member_test_context); reply jsonb;
BEGIN
 BEGIN
  PERFORM public.change_workspace_member_access(w,'cccccccc-3333-4333-8333-cccccccccccc',1,'editor','active');
  RAISE EXCEPTION 'Stale version allowed';
 EXCEPTION WHEN serialization_failure THEN
  IF SQLERRM<>'Conflicto de versión de membresía.' THEN RAISE; END IF;
 END;
 reply:=public.change_workspace_member_access(w,'cccccccc-3333-4333-8333-cccccccccccc',2,'editor','active');
 IF reply->>'version' IS DISTINCT FROM '3' THEN RAISE EXCEPTION 'Second owner lacks equal authority'; END IF;
 reply:=public.change_workspace_member_access(w,'cccccccc-3333-4333-8333-cccccccccccc',3,'editor','active');
 IF reply->>'version' IS DISTINCT FROM '3' THEN RAISE EXCEPTION 'No-op changed version'; END IF;
END $$;
SELECT set_config('request.jwt.claim.sub','cccccccc-3333-4333-8333-cccccccccccc',true);
DO $$
DECLARE w uuid:=(SELECT ws FROM member_test_context);
BEGIN
 BEGIN
  PERFORM public.change_workspace_member_access(w,auth.uid(),3,'owner','active');
  RAISE EXCEPTION 'Editor escalated privileges';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
SELECT set_config('request.jwt.claim.sub','bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb',true);
DO $$
DECLARE w uuid:=(SELECT ws FROM member_test_context);
BEGIN
 PERFORM public.change_workspace_member_access(w,'aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa',1,'owner','revoked');
 BEGIN
  PERFORM public.change_workspace_member_access(w,auth.uid(),1,'viewer','active');
  RAISE EXCEPTION 'Last owner demoted';
 EXCEPTION WHEN raise_exception THEN
  IF SQLERRM NOT LIKE 'No se puede degradar, revocar ni eliminar al último propietario%' THEN RAISE; END IF;
 END;
 BEGIN
  PERFORM public.change_workspace_member_access(w,'aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa',2,'owner','active');
  RAISE EXCEPTION 'Reactivation bypassed invitation';
 EXCEPTION WHEN raise_exception THEN
  IF SQLERRM<>'Alta o reactivación requiere invitación aceptada.' THEN RAISE; END IF;
 END;
 IF (SELECT count(*) FROM public.audit_events WHERE workspace_id=w AND event_type='membership_access_changed' AND metadata->>'action'='update')<>3 THEN RAISE EXCEPTION 'Audit lost or duplicated'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.audit_events WHERE workspace_id=w AND event_type='membership_access_changed' AND actor_user_id='aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa' AND metadata->'after'->>'version'='2' AND metadata->>'subject_user_id'='cccccccc-3333-4333-8333-cccccccccccc') THEN RAISE EXCEPTION 'First actor missing'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.audit_events WHERE workspace_id=w AND event_type='membership_access_changed' AND actor_user_id='bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb' AND metadata->'after'->>'status'='revoked') THEN RAISE EXCEPTION 'Revocation actor missing'; END IF;
END $$;
SELECT set_config('request.jwt.claim.sub','aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa',true);
DO $$
DECLARE w uuid:=(SELECT ws FROM member_test_context);
BEGIN
 IF EXISTS(SELECT 1 FROM public.workspaces WHERE id=w) OR EXISTS(SELECT 1 FROM public.accounts WHERE workspace_id=w) OR EXISTS(SELECT 1 FROM public.audit_events WHERE workspace_id=w) THEN RAISE EXCEPTION 'Revoked member retained access'; END IF;
 BEGIN
  PERFORM public.change_workspace_member_access(w,'bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb',1,'owner','revoked');
  RAISE EXCEPTION 'Revoked owner retained administration';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN
  PERFORM public.apply_ledger_command(w,gen_random_uuid(),'expense',CURRENT_DATE,'Revoked','[]'::jsonb);
  RAISE EXCEPTION 'Revoked owner retained ledger RPC';
 EXCEPTION WHEN raise_exception THEN
  IF SQLERRM NOT LIKE 'Permisos insuficientes para mutar el libro contable%' THEN RAISE; END IF;
 END;
END $$;
RESET ROLE;
REVOKE EXECUTE ON FUNCTION public.change_workspace_member_access(uuid,uuid,bigint,text,text) FROM authenticated;
ROLLBACK;
DO $$
BEGIN
 IF has_function_privilege('authenticated','public.change_workspace_member_access(uuid,uuid,bigint,text,text)','EXECUTE') THEN RAISE EXCEPTION 'Fixture left sensitive grant enabled'; END IF;
END $$;
\echo PASS NUBE-01-E: direct mutation denied, staged CAS, equal owners, immutable identity, actor audit, last owner and revoked access
