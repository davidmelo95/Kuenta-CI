BEGIN;
INSERT INTO auth.users(id,email) VALUES
 ('aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa','owner_a@kuenta.test'),
 ('bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb','owner_b@kuenta.test'),
 ('cccccccc-3333-4333-8333-cccccccccccc','viewer@kuenta.test'),
 ('dddddddd-4444-4444-8444-dddddddddddd','outside@kuenta.test');
CREATE TEMP TABLE presentation_ctx(ws uuid,card uuid,other_card uuid);
GRANT SELECT,INSERT,UPDATE ON presentation_ctx TO authenticated;
DO $$
BEGIN
 IF has_function_privilege('authenticated','public.save_presentation(uuid,text,uuid,boolean,bigint,jsonb)','EXECUTE') OR has_table_privilege('authenticated','public.workspace_presentation','SELECT') THEN RAISE EXCEPTION 'Staged presentation exposed'; END IF;
END $$;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa',true);
INSERT INTO presentation_ctx(ws) SELECT public.create_workspace_with_owner('Familia','familiar');
RESET ROLE;
INSERT INTO public.workspace_members(workspace_id,user_id,role) SELECT ws,'bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb'::uuid,'owner' FROM presentation_ctx UNION ALL SELECT ws,'cccccccc-3333-4333-8333-cccccccccccc'::uuid,'viewer' FROM presentation_ctx;
WITH ins AS (INSERT INTO public.accounts(workspace_id,name,kind) SELECT ws,'Tarjeta','tarjeta_credito' FROM presentation_ctx RETURNING id) UPDATE presentation_ctx SET card=(SELECT id FROM ins);
INSERT INTO public.user_preferences(user_id,theme) VALUES('aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa','dark'),('bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb','light');
INSERT INTO public.user_devices(user_id,device_label,platform) VALUES('aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa','A','web'),('bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb','B','web');
SELECT set_config('request.jwt.claim.sub','dddddddd-4444-4444-8444-dddddddddddd',true);
WITH w AS (SELECT public.create_workspace_with_owner('Privado','personal') AS id), ins AS (INSERT INTO public.accounts(workspace_id,name,kind) SELECT id,'Privada','tarjeta_credito' FROM w RETURNING id) UPDATE presentation_ctx SET other_card=(SELECT id FROM ins);
-- Transaction-only privileges to exercise the staged policies/command.
GRANT SELECT ON public.workspace_presentation,public.user_presentation_overrides,public.presentation_events TO authenticated;
GRANT EXECUTE ON FUNCTION public.save_presentation(uuid,text,uuid,boolean,bigint,jsonb) TO authenticated;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa',true);
DO $$
DECLARE c presentation_ctx%ROWTYPE; reply jsonb;
BEGIN
 SELECT * INTO c FROM presentation_ctx;
 IF (SELECT count(*) FROM public.user_preferences)<>1 OR (SELECT theme FROM public.user_preferences)<>'dark' OR (SELECT count(*) FROM public.user_devices)<>1 THEN RAISE EXCEPTION 'Private preferences/devices leaked'; END IF;
 BEGIN
  UPDATE public.user_devices SET revoked_at=NULL;
  RAISE EXCEPTION 'Direct device mutation permitted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 reply:=public.save_presentation(c.ws,'home',c.ws,false,0,'{"widgets":["hero_balance","budget_summary"],"hiddenWidgets":[]}');
 IF reply->>'version' IS DISTINCT FROM '1' THEN RAISE EXCEPTION 'Shared home not created'; END IF;
 PERFORM public.save_presentation(c.ws,'card',c.card,false,0,'{"finish":"matte","pattern":"none"}');
 BEGIN
  PERFORM public.save_presentation(c.ws,'card',c.other_card,false,0,'{"finish":"matte"}');
  RAISE EXCEPTION 'Cross-workspace card accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN
  PERFORM public.save_presentation(c.ws,'card',c.card,false,1,'{"finish":"matte","cvv":"123"}');
  RAISE EXCEPTION 'Sensitive field accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Contenido de presentación inválido.' THEN RAISE; END IF; END;
 BEGIN
  PERFORM public.save_presentation(c.ws,'home',c.ws,false,1,'{"widgets":["hero_balance","hero_balance"],"hiddenWidgets":[]}');
  RAISE EXCEPTION 'Duplicate widgets accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Contenido de presentación inválido.' THEN RAISE; END IF; END;
END $$;
SELECT set_config('request.jwt.claim.sub','bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb',true);
DO $$
DECLARE c presentation_ctx%ROWTYPE; reply jsonb;
BEGIN
 SELECT * INTO c FROM presentation_ctx;
 IF (SELECT count(*) FROM public.workspace_presentation)<>2 OR (SELECT theme FROM public.user_preferences)<>'light' THEN RAISE EXCEPTION 'Shared defaults or own theme unavailable'; END IF;
 PERFORM public.save_presentation(c.ws,'card',c.card,true,0,'{"finish":"glass"}');
 PERFORM public.save_presentation(c.ws,'home',c.ws,true,0,'{"widgets":["hero_balance","recent_entries"],"hiddenWidgets":[]}');
 PERFORM public.save_presentation(c.ws,'card',c.card,false,1,'{"finish":"metallic"}');
 IF (SELECT payload->>'finish' FROM public.user_presentation_overrides WHERE kind='card')<>'glass' THEN RAISE EXCEPTION 'Shared update overwrote private design'; END IF;
END $$;
SELECT set_config('request.jwt.claim.sub','aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa',true);
DO $$
DECLARE c presentation_ctx%ROWTYPE;
BEGIN
 SELECT * INTO c FROM presentation_ctx;
 IF EXISTS(SELECT 1 FROM public.user_presentation_overrides) OR (SELECT payload->>'finish' FROM public.workspace_presentation WHERE kind='card')<>'metallic' THEN RAISE EXCEPTION 'Private override leaked or common update absent'; END IF;
 BEGIN
  PERFORM public.save_presentation(c.ws,'card',c.card,false,1,'{"finish":"satin"}');
  RAISE EXCEPTION 'Stale shared update accepted';
 EXCEPTION WHEN serialization_failure THEN IF SQLERRM<>'Conflicto de versión de presentación.' THEN RAISE; END IF; END;
END $$;
SELECT set_config('request.jwt.claim.sub','bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb',true);
DO $$
DECLARE c presentation_ctx%ROWTYPE; reply jsonb;
BEGIN
 SELECT * INTO c FROM presentation_ctx;
 reply:=public.save_presentation(c.ws,'card',c.card,true,1,NULL);
 IF reply->>'inherits' IS DISTINCT FROM 'true' OR reply->>'version' IS DISTINCT FROM '2' OR NOT EXISTS(SELECT 1 FROM public.user_presentation_overrides WHERE kind='card' AND payload IS NULL AND version=2) THEN RAISE EXCEPTION 'Reset did not inherit'; END IF;
 IF (SELECT payload->>'finish' FROM public.workspace_presentation WHERE kind='card')<>'metallic' THEN RAISE EXCEPTION 'Reset published private content'; END IF;
 BEGIN
  PERFORM public.save_presentation(c.ws,'card',c.card,true,0,'{"finish":"glass"}');
  RAISE EXCEPTION 'Reset allowed old version to replay';
 EXCEPTION WHEN serialization_failure THEN NULL; END;
END $$;
SELECT set_config('request.jwt.claim.sub','cccccccc-3333-4333-8333-cccccccccccc',true);
DO $$
DECLARE c presentation_ctx%ROWTYPE;
BEGIN
 SELECT * INTO c FROM presentation_ctx;
 PERFORM public.save_presentation(c.ws,'home',c.ws,true,0,'{"widgets":["hero_balance"],"hiddenWidgets":[]}');
 BEGIN
  PERFORM public.save_presentation(c.ws,'home',c.ws,false,1,'{"widgets":["hero_balance"],"hiddenWidgets":[]}');
  RAISE EXCEPTION 'Viewer edited common home';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 IF EXISTS(SELECT 1 FROM public.user_presentation_overrides WHERE user_id<>auth.uid()) THEN RAISE EXCEPTION 'Viewer read private override'; END IF;
END $$;
SELECT set_config('request.jwt.claim.sub','dddddddd-4444-4444-8444-dddddddddddd',true);
DO $$
DECLARE c presentation_ctx%ROWTYPE;
BEGIN
 SELECT * INTO c FROM presentation_ctx;
 IF EXISTS(SELECT 1 FROM public.workspace_presentation) OR EXISTS(SELECT 1 FROM public.user_presentation_overrides) OR EXISTS(SELECT 1 FROM public.presentation_events) THEN RAISE EXCEPTION 'Outsider read presentation'; END IF;
 BEGIN
  PERFORM public.save_presentation(c.ws,'home',c.ws,true,0,'{"widgets":["hero_balance"],"hiddenWidgets":[]}');
  RAISE EXCEPTION 'Outsider wrote presentation';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
UPDATE public.workspace_members SET status='revoked' WHERE user_id='bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb';
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb',true);
DO $$
BEGIN
 IF EXISTS(SELECT 1 FROM public.workspace_presentation) OR EXISTS(SELECT 1 FROM public.user_presentation_overrides) OR EXISTS(SELECT 1 FROM public.presentation_events) THEN RAISE EXCEPTION 'Revoked user read presentation'; END IF;
END $$;
RESET ROLE;
DO $$
DECLARE c presentation_ctx%ROWTYPE;
BEGIN
 SELECT * INTO c FROM presentation_ctx;
 IF (SELECT count(*) FROM public.presentation_events WHERE workspace_id=c.ws)<>3 OR NOT EXISTS(SELECT 1 FROM public.presentation_events WHERE workspace_id=c.ws AND kind='card' AND version=2 AND actor_user_id='bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb') THEN RAISE EXCEPTION 'Shared presentation audit mismatch'; END IF;
 IF EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=c.ws) OR EXISTS(SELECT 1 FROM public.sync_operations WHERE workspace_id=c.ws) OR EXISTS(SELECT 1 FROM public.change_feed WHERE workspace_id=c.ws AND entity_table IN ('workspace_presentation','user_presentation_overrides','presentation_events')) THEN RAISE EXCEPTION 'Presentation mutated financial feed or ledger'; END IF;
END $$;
ROLLBACK;
DO $$
BEGIN
 IF has_function_privilege('authenticated','public.save_presentation(uuid,text,uuid,boolean,bigint,jsonb)','EXECUTE') OR has_table_privilege('authenticated','public.workspace_presentation','SELECT') THEN RAISE EXCEPTION 'Temporary grants persisted'; END IF;
END $$;
\echo PASS NUBE-01-F: shared defaults, private overrides, actor history, reset CAS, viewer isolation and unchanged ledger
