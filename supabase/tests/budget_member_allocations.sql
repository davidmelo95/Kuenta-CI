BEGIN;
INSERT INTO auth.users(id,email) VALUES
 ('aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa','a@kuenta.test'),
 ('bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb','b@kuenta.test'),
 ('cccccccc-3333-4333-8333-cccccccccccc','viewer@kuenta.test'),
 ('dddddddd-4444-4444-8444-dddddddddddd','outside@kuenta.test');
CREATE TEMP TABLE budget_ctx(ws uuid,budget uuid,other_budget uuid);
GRANT SELECT,INSERT,UPDATE ON budget_ctx TO authenticated;
DO $$ BEGIN
 IF has_function_privilege('authenticated','public.save_budget_allocations(uuid,uuid,bigint,text,jsonb,text)','EXECUTE') OR has_table_privilege('authenticated','public.budget_member_allocations','SELECT') THEN RAISE EXCEPTION 'Staged allocations exposed'; END IF;
END $$;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa',true);
INSERT INTO budget_ctx(ws) SELECT public.create_workspace_with_owner('Familia','familiar');
RESET ROLE;
INSERT INTO public.workspace_members(workspace_id,user_id,role)
SELECT ws,'bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb'::uuid,'owner' FROM budget_ctx
UNION ALL SELECT ws,'cccccccc-3333-4333-8333-cccccccccccc'::uuid,'viewer' FROM budget_ctx;
WITH ins AS (INSERT INTO public.budgets(workspace_id,category_key,name,month_key,limit_cents)
 SELECT ws,'global','Hogar','2027-01',2000000 FROM budget_ctx RETURNING id) UPDATE budget_ctx SET budget=(SELECT id FROM ins);
INSERT INTO public.budgets(workspace_id,category_key,name,month_key,period,limit_cents)
SELECT ws,'global','Primera quincena','2027-01','first_half',1000000 FROM budget_ctx;
SELECT set_config('request.jwt.claim.sub','dddddddd-4444-4444-8444-dddddddddddd',true);
WITH w AS(SELECT public.create_workspace_with_owner('Privado','personal') AS id),
ins AS(INSERT INTO public.budgets(workspace_id,category_key,name,month_key,limit_cents)
 SELECT id,'global','Privado','2027-01',100000 FROM w RETURNING id) UPDATE budget_ctx SET other_budget=(SELECT id FROM ins);
GRANT SELECT ON public.budget_member_allocations,public.budget_allocation_revisions TO authenticated;
GRANT EXECUTE ON FUNCTION public.save_budget_allocations(uuid,uuid,bigint,text,jsonb,text) TO authenticated;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa',true);
DO $$
DECLARE c budget_ctx%ROWTYPE; reply jsonb;
BEGIN
 SELECT * INTO c FROM budget_ctx;
 reply:=public.save_budget_allocations(c.ws,c.budget,0,'MXN',
 '[{"userId":"aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa","amountCents":"800000"},{"userId":"bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb","amountCents":"700000"}]','Reparto inicial');
 IF reply->>'assignedCents' IS DISTINCT FROM '1500000' OR reply->>'unassignedCents' IS DISTINCT FROM '500000' OR reply->>'revision' IS DISTINCT FROM '1' THEN RAISE EXCEPTION 'Incorrect allocation total'; END IF;
 BEGIN
  PERFORM public.save_budget_allocations(c.ws,c.budget,1,'MXN','[{"userId":"aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa","amountCents":"2000001"}]','Exceso');
  RAISE EXCEPTION 'Overspending allocation accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Asignaciones exceden presupuesto.' THEN RAISE; END IF; END;
 BEGIN
  PERFORM public.save_budget_allocations(c.ws,c.budget,1,'USD','[]','Otra moneda');
  RAISE EXCEPTION 'Wrong currency accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Moneda incompatible con presupuesto.' THEN RAISE; END IF; END;
 BEGIN
  PERFORM public.save_budget_allocations(c.ws,c.budget,1,'MXN','[{"userId":"aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa","amountCents":"1"},{"userId":"aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa","amountCents":"2"}]','Duplicado');
  RAISE EXCEPTION 'Duplicate member accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Integrante duplicado.' THEN RAISE; END IF; END;
 BEGIN
  PERFORM public.save_budget_allocations(c.ws,c.budget,1,'MXN','[{"userId":"aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa","amountCents":1.5}]','Fracción');
  RAISE EXCEPTION 'Non-string fractional cents accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Asignación inválida.' THEN RAISE; END IF; END;
 BEGIN
  PERFORM public.save_budget_allocations(c.ws,c.budget,1,'MXN','[{"userId":"dddddddd-4444-4444-8444-dddddddddddd","amountCents":"1"}]','Ajeno');
  RAISE EXCEPTION 'Outsider allocation accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN
  PERFORM public.save_budget_allocations(c.ws,c.other_budget,0,'MXN','[]','Ajeno');
  RAISE EXCEPTION 'Cross-space budget accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN
  UPDATE public.budgets SET limit_cents=1 WHERE workspace_id=c.ws AND id=c.budget;
  RAISE EXCEPTION 'Direct budget mutation allowed';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
SELECT set_config('request.jwt.claim.sub','bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb',true);
DO $$
DECLARE c budget_ctx%ROWTYPE; reply jsonb;
BEGIN
 SELECT * INTO c FROM budget_ctx;
 IF (SELECT count(*) FROM public.budget_member_allocations WHERE budget_id=c.budget)<>2 THEN RAISE EXCEPTION 'Second owner cannot read allocation'; END IF;
 BEGIN
  PERFORM public.save_budget_allocations(c.ws,c.budget,0,'MXN','[]','Obsoleto');
  RAISE EXCEPTION 'Stale revision accepted';
 EXCEPTION WHEN serialization_failure THEN NULL; END;
 reply:=public.save_budget_allocations(c.ws,c.budget,1,'MXN',
 '[{"userId":"aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa","amountCents":"800001"},{"userId":"bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb","amountCents":"1199999"}]','Reasignación exacta');
 IF reply->>'revision' IS DISTINCT FROM '2' OR reply->>'unassignedCents' IS DISTINCT FROM '0' THEN RAISE EXCEPTION 'Exact revision failed'; END IF;
 IF (SELECT count(*) FROM public.budget_member_allocations WHERE budget_id=c.budget)<>4 THEN RAISE EXCEPTION 'History missing'; END IF;
END $$;
SELECT set_config('request.jwt.claim.sub','cccccccc-3333-4333-8333-cccccccccccc',true);
DO $$ DECLARE c budget_ctx%ROWTYPE; BEGIN
 SELECT * INTO c FROM budget_ctx;
 BEGIN
  PERFORM public.save_budget_allocations(c.ws,c.budget,2,'MXN','[]','Lector');
  RAISE EXCEPTION 'Viewer mutated allocations';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
SELECT set_config('request.jwt.claim.sub','dddddddd-4444-4444-8444-dddddddddddd',true);
DO $$ BEGIN IF EXISTS(SELECT 1 FROM public.budget_member_allocations) OR EXISTS(SELECT 1 FROM public.budget_allocation_revisions) THEN RAISE EXCEPTION 'Cross-space allocations leaked'; END IF; END $$;
RESET ROLE;
SET CONSTRAINTS ALL IMMEDIATE;
DO $$ DECLARE c budget_ctx%ROWTYPE; BEGIN
 SELECT * INTO c FROM budget_ctx;
 BEGIN
  UPDATE public.budgets SET limit_cents=1999999 WHERE workspace_id=c.ws AND id=c.budget;
  RAISE EXCEPTION 'Parent reduction invalidated allocations';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Límite inferior a asignaciones vigentes.' THEN RAISE; END IF; END;
 BEGIN
  UPDATE public.budget_member_allocations SET amount_cents=1 WHERE workspace_id=c.ws;
  RAISE EXCEPTION 'History mutable';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Historial de asignaciones inmutable.' THEN RAISE; END IF; END;
 IF (SELECT count(*) FROM public.budget_allocation_revisions WHERE budget_id=c.budget)<>2
 OR NOT EXISTS(SELECT 1 FROM public.budget_allocation_revisions WHERE budget_id=c.budget AND revision=2 AND actor_user_id='bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb') THEN RAISE EXCEPTION 'Rejected calls mutated history or actor absent'; END IF;
 IF EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=c.ws) OR EXISTS(SELECT 1 FROM public.sync_operations WHERE workspace_id=c.ws) THEN RAISE EXCEPTION 'Allocation created financial posting'; END IF;
END $$;
UPDATE public.workspace_members SET status='revoked' WHERE user_id='bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb';
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb',true);
DO $$ BEGIN IF EXISTS(SELECT 1 FROM public.budget_member_allocations) THEN RAISE EXCEPTION 'Revoked member retained allocation access'; END IF; END $$;
RESET ROLE;
ROLLBACK;
DO $$ BEGIN IF has_function_privilege('authenticated','public.save_budget_allocations(uuid,uuid,bigint,text,jsonb,text)','EXECUTE') THEN RAISE EXCEPTION 'Fixture grants persisted'; END IF; END $$;
\echo PASS NUBE-01-G: allocation exactness, independent periods, CAS, actor history, privacy and zero postings
