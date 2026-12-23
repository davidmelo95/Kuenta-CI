BEGIN;
INSERT INTO auth.users(id,email) VALUES
 ('aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa','a@kuenta.test'),
 ('bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb','b@kuenta.test'),
 ('cccccccc-3333-4333-8333-cccccccccccc','viewer@kuenta.test'),
 ('dddddddd-4444-4444-8444-dddddddddddd','outside@kuenta.test');
CREATE TEMP TABLE consumption_ctx(ws uuid,bank uuid,expense_acc uuid,entry_id uuid);
GRANT SELECT,INSERT,UPDATE ON consumption_ctx TO authenticated;
DO $$ BEGIN
 IF has_function_privilege('authenticated','public.save_purchase_attribution(uuid,uuid,bigint,text,jsonb,text)','EXECUTE')
 OR has_table_privilege('authenticated','public.purchase_attribution_revisions','SELECT') THEN RAISE EXCEPTION 'Staged purchase attribution exposed'; END IF;
END $$;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa',true);
INSERT INTO consumption_ctx(ws) SELECT public.create_workspace_with_owner('Familia','familiar');
RESET ROLE;
INSERT INTO public.workspace_members(workspace_id,user_id,role)
SELECT ws,'bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb'::uuid,'owner' FROM consumption_ctx
UNION ALL SELECT ws,'cccccccc-3333-4333-8333-cccccccccccc'::uuid,'viewer' FROM consumption_ctx;
WITH ins AS (INSERT INTO public.accounts(workspace_id,name,kind) SELECT ws,'Banco','debito' FROM consumption_ctx RETURNING id)
UPDATE consumption_ctx SET bank=(SELECT id FROM ins);
UPDATE consumption_ctx c SET expense_acc=(SELECT id FROM public.accounts WHERE workspace_id=c.ws AND kind='gasto');
GRANT SELECT ON public.purchase_attribution_revisions,public.purchase_attribution_members TO authenticated;
GRANT EXECUTE ON FUNCTION public.save_purchase_attribution(uuid,uuid,bigint,text,jsonb,text) TO authenticated;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa',true);
DO $$
DECLARE c consumption_ctx%ROWTYPE; result jsonb; eid uuid;
BEGIN
 SELECT * INTO c FROM consumption_ctx;
 result:=public.apply_ledger_command(c.ws,gen_random_uuid(),'expense','2027-01-10','Compra',
 jsonb_build_array(jsonb_build_object('account_id',c.expense_acc,'signed_cents','120000','currency','MXN'),
 jsonb_build_object('account_id',c.bank,'signed_cents','-120000','currency','MXN')));
 eid:=(result->>'entry_id')::uuid; UPDATE consumption_ctx SET entry_id=eid;
 result:=public.save_purchase_attribution(c.ws,eid,0,'MXN',
 '[{"userId":"aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa","amountCents":"70000"},{"userId":"bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb","amountCents":"40000"}]','Distribución inicial');
 IF result->>'purchaseCents' IS DISTINCT FROM '120000' OR result->>'commonCents' IS DISTINCT FROM '10000' THEN RAISE EXCEPTION 'Initial attribution incorrect'; END IF;
 BEGIN
  PERFORM public.save_purchase_attribution(c.ws,eid,1,'MXN','[{"userId":"aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa","amountCents":"120001"}]','Exceso');
  RAISE EXCEPTION 'Accepted excessive consumption';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Atribución excede consumo contabilizado.' THEN RAISE; END IF; END;
 BEGIN
  PERFORM public.save_purchase_attribution(c.ws,eid,1,'USD','[]','Moneda');
  RAISE EXCEPTION 'Accepted wrong currency';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Moneda incompatible con compra.' THEN RAISE; END IF; END;
 BEGIN
  PERFORM public.save_purchase_attribution(c.ws,eid,1,'MXN','[{"userId":"dddddddd-4444-4444-8444-dddddddddddd","amountCents":"1"}]','Ajeno');
  RAISE EXCEPTION 'Accepted outsider';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
SELECT set_config('request.jwt.claim.sub','bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb',true);
DO $$
DECLARE c consumption_ctx%ROWTYPE; result jsonb;
BEGIN
 SELECT * INTO c FROM consumption_ctx;
 BEGIN
  PERFORM public.save_purchase_attribution(c.ws,c.entry_id,0,'MXN','[]','Versión anterior');
  RAISE EXCEPTION 'Accepted stale revision';
 EXCEPTION WHEN serialization_failure THEN NULL; END;
 result:=public.save_purchase_attribution(c.ws,c.entry_id,1,'MXN',
 '[{"userId":"aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa","amountCents":"70000"},{"userId":"bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb","amountCents":"50000"}]','Corrección');
 IF result->>'revision' IS DISTINCT FROM '2' OR result->>'commonCents' IS DISTINCT FROM '0' THEN RAISE EXCEPTION 'Correction incorrect'; END IF;
 IF (SELECT count(*) FROM public.purchase_attribution_revisions WHERE workspace_id=c.ws)<>2
 OR (SELECT count(*) FROM public.purchase_attribution_members WHERE workspace_id=c.ws)<>4
 OR (SELECT count(*) FROM public.journal_entries WHERE workspace_id=c.ws)<>1
 OR (SELECT count(*) FROM public.sync_operations WHERE workspace_id=c.ws)<>1 THEN RAISE EXCEPTION 'Attribution mutated financial ledger/history'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.purchase_attribution_revisions WHERE workspace_id=c.ws AND revision=2 AND actor_user_id=auth.uid()) THEN RAISE EXCEPTION 'Correction actor missing'; END IF;
END $$;
SELECT set_config('request.jwt.claim.sub','cccccccc-3333-4333-8333-cccccccccccc',true);
DO $$ DECLARE c consumption_ctx%ROWTYPE; BEGIN
 SELECT * INTO c FROM consumption_ctx;
 BEGIN
  PERFORM public.save_purchase_attribution(c.ws,c.entry_id,2,'MXN','[]','Lector');
  RAISE EXCEPTION 'Viewer wrote attribution';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
SELECT set_config('request.jwt.claim.sub','dddddddd-4444-4444-8444-dddddddddddd',true);
DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM public.purchase_attribution_revisions) OR EXISTS(SELECT 1 FROM public.purchase_attribution_members) THEN RAISE EXCEPTION 'Outsider read attribution'; END IF;
END $$;
SELECT set_config('request.jwt.claim.sub','bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb',true);
DO $$ DECLARE c consumption_ctx%ROWTYPE; BEGIN
 SELECT * INTO c FROM consumption_ctx;
 PERFORM public.apply_ledger_command(c.ws,gen_random_uuid(),'refund','2027-01-11','Reversión',
 jsonb_build_array(jsonb_build_object('account_id',c.expense_acc,'signed_cents','-120000','currency','MXN'),
 jsonb_build_object('account_id',c.bank,'signed_cents','120000','currency','MXN')),NULL,NULL,c.entry_id);
 BEGIN
  PERFORM public.save_purchase_attribution(c.ws,c.entry_id,2,'MXN','[]','Compra revertida');
  RAISE EXCEPTION 'Reversed purchase accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Compra ordinaria vigente requerida.' THEN RAISE; END IF; END;
 IF (SELECT count(*) FROM public.purchase_attribution_revisions WHERE workspace_id=c.ws)<>2 THEN RAISE EXCEPTION 'Reversal erased history'; END IF;
 IF EXISTS(SELECT account_id,currency FROM public.journal_lines WHERE workspace_id=c.ws GROUP BY account_id,currency HAVING sum(signed_cents)<>0) THEN RAISE EXCEPTION 'Reversal not balanced'; END IF;
END $$;
RESET ROLE;
SET CONSTRAINTS ALL IMMEDIATE;
DO $$ DECLARE c consumption_ctx%ROWTYPE; BEGIN
 SELECT * INTO c FROM consumption_ctx;
 BEGIN
  UPDATE public.purchase_attribution_members SET amount_cents=1 WHERE workspace_id=c.ws;
  RAISE EXCEPTION 'History rewritten';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Historial de asignaciones inmutable.' THEN RAISE; END IF; END;
 BEGIN
  INSERT INTO public.purchase_attribution_revisions(workspace_id,entry_id,revision,currency,economic_date,purchase_cents,common_cents,actor_user_id,reason)
  VALUES(c.ws,c.entry_id,3,'MXN','2027-01-10',120000,0,'aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa','Detalle ausente');
  RAISE EXCEPTION 'Accepted incomplete revision';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Consumo atribuido no cuadra con compra.' THEN RAISE; END IF; END;
END $$;
UPDATE public.workspace_members SET status='revoked' WHERE user_id='bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb';
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb',true);
DO $$ BEGIN IF EXISTS(SELECT 1 FROM public.purchase_attribution_revisions) THEN RAISE EXCEPTION 'Revoked member read attribution'; END IF; END $$;
RESET ROLE;
ROLLBACK;
DO $$ BEGIN
 IF has_function_privilege('authenticated','public.save_purchase_attribution(uuid,uuid,bigint,text,jsonb,text)','EXECUTE') THEN RAISE EXCEPTION 'Temporary grant persisted'; END IF;
END $$;
\echo PASS NUBE-01-I: purchase attribution exactness, immutable revisions, actor, reversal, isolation and no duplicate postings
