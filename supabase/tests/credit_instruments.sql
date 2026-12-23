BEGIN;
INSERT INTO auth.users(id,email) VALUES('eeeeeeee-1111-4111-8111-eeeeeeeeeeee','instrument-a@kuenta.test'),('ffffffff-2222-4222-8222-ffffffffffff','instrument-b@kuenta.test');
INSERT INTO public.user_devices(id,user_id,device_label,platform) VALUES('10000000-0000-4000-8000-000000000002','eeeeeeee-1111-4111-8111-eeeeeeeeeeee','A','web');
SELECT set_config('request.jwt.claim.sub','eeeeeeee-1111-4111-8111-eeeeeeeeeeee',true);
SELECT public.apply_workspace_bootstrap($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","opId":"10000000-0000-4000-8000-000000000003","baseVersion":"0","createdAt":"2026-12-22T12:00:00.000Z","type":"create_workspace","payload":{"name":"Familia","ownerName":"David","kind":"familiar","currency":"MXN","timezone":"America/Mexico_City","accounts":{"patrimonio":{"id":"10000000-0000-4000-8000-000000000010","createdAt":"2026-12-22T12:00:00.000Z"},"ingreso":{"id":"10000000-0000-4000-8000-000000000011","createdAt":"2026-12-22T12:00:00.000Z"},"gasto":{"id":"10000000-0000-4000-8000-000000000012","createdAt":"2026-12-22T12:00:00.000Z"},"financiamiento_externo":{"id":"10000000-0000-4000-8000-000000000013","createdAt":"2026-12-22T12:00:00.000Z"},"cuenta_por_cobrar":{"id":"10000000-0000-4000-8000-000000000014","createdAt":"2026-12-22T12:00:00.000Z"},"efectivo":{"id":"10000000-0000-4000-8000-000000000015","createdAt":"2026-12-22T12:00:00.000Z"},"debito":{"id":"10000000-0000-4000-8000-000000000016","createdAt":"2026-12-22T12:00:00.000Z"}}}}$f$::jsonb);
INSERT INTO public.accounts(workspace_id,id,name,kind,credit_limit_cents,last4) VALUES('10000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000602','Oro','tarjeta_credito',3500000,'6920');
INSERT INTO public.workspace_members(workspace_id,user_id,role) VALUES('10000000-0000-4000-8000-000000000001','ffffffff-2222-4222-8222-ffffffffffff','viewer');
CREATE TEMP TABLE instrument_ctx(c jsonb, today date);
INSERT INTO instrument_ctx VALUES($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","opId":"10000000-0000-4000-8000-000000000601","baseVersion":"0","createdAt":"2026-12-01T12:00:00.000Z","type":"mutate_credit_instrument","payload":{"accountId":"10000000-0000-4000-8000-000000000602","instrumentId":"10000000-0000-4000-8000-000000000603","reason":null,"kind":"add","name":"Adicional familiar","last4":"4582","activeFrom":"2026-12-01"}}$f$::jsonb,(clock_timestamp() AT TIME ZONE 'America/Mexico_City')::date);
GRANT SELECT ON instrument_ctx TO authenticated;
GRANT EXECUTE ON FUNCTION public.apply_credit_instrument_mutation(jsonb) TO authenticated;
SET LOCAL ROLE authenticated;
DO $$ DECLARE c jsonb;today date;r jsonb;n jsonb;ret jsonb;second_card jsonb; BEGIN
 SELECT x.c,x.today INTO c,today FROM instrument_ctx x;
 BEGIN
  PERFORM public.apply_credit_instrument_mutation(jsonb_set(c,'{payload,name}','"1234 5678 9012 3456"'));
  RAISE EXCEPTION 'PAN accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Texto de tarjeta inválido.' THEN RAISE; END IF; END;
 r:=public.apply_credit_instrument_mutation(c);
 IF r->>'version' IS DISTINCT FROM '1' OR r->>'idempotent' IS DISTINCT FROM 'false' THEN RAISE EXCEPTION 'Add receipt mismatch'; END IF;
 second_card:=jsonb_set(jsonb_set(c,'{opId}',to_jsonb(gen_random_uuid())),'{payload,instrumentId}',to_jsonb(gen_random_uuid()));
 PERFORM public.apply_credit_instrument_mutation(second_card);
 n:=c||jsonb_build_object('opId',gen_random_uuid(),'baseVersion','1','payload',jsonb_build_object('accountId',c->'payload'->>'accountId','instrumentId',c->'payload'->>'instrumentId','reason',NULL,'kind','rename','name','Familiar'));
 r:=public.apply_credit_instrument_mutation(n);
 IF r->>'version' IS DISTINCT FROM '2' THEN RAISE EXCEPTION 'Rename receipt mismatch'; END IF;
 ret:=n||jsonb_build_object('opId',gen_random_uuid(),'baseVersion','2','payload',((n->'payload')-'name')||jsonb_build_object('kind','retire','archivedFrom',today));
 BEGIN
  PERFORM public.apply_credit_instrument_mutation(jsonb_set(ret,'{baseVersion}','"1"'));
  RAISE EXCEPTION 'Stale version accepted';
 EXCEPTION WHEN serialization_failure THEN NULL; END;
 PERFORM public.apply_credit_instrument_mutation(ret);
 r:=public.apply_credit_instrument_mutation(c);
 IF r->>'version' IS DISTINCT FROM '1' OR r->>'idempotent' IS DISTINCT FROM 'true' OR r->'archivedFrom' IS DISTINCT FROM 'null'::jsonb THEN RAISE EXCEPTION 'Historical receipt changed'; END IF;
 BEGIN
  PERFORM public.apply_credit_instrument_mutation(jsonb_set(jsonb_set(n,'{opId}',to_jsonb(gen_random_uuid())),'{baseVersion}','"3"'));
  RAISE EXCEPTION 'Retired card changed';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Tarjeta inexistente o retirada.' THEN RAISE; END IF; END;
 PERFORM set_config('request.jwt.claim.sub','ffffffff-2222-4222-8222-ffffffffffff',true);
 BEGIN
  PERFORM public.apply_credit_instrument_mutation(c);
  RAISE EXCEPTION 'Viewer mutation accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
DO $$ DECLARE w uuid:='10000000-0000-4000-8000-000000000001'; BEGIN
 IF (SELECT count(*) FROM public.accounts WHERE workspace_id=w)<>8 OR (SELECT count(*) FROM public.credit_instruments WHERE workspace_id=w)<>2
 OR (SELECT count(*) FROM public.credit_instrument_receipts WHERE workspace_id=w)<>4
 OR NOT EXISTS(SELECT 1 FROM public.credit_instruments WHERE workspace_id=w AND account_id='10000000-0000-4000-8000-000000000602' AND id='10000000-0000-4000-8000-000000000603' AND name='Familiar' AND version=3 AND archived_from IS NOT NULL AND last4='4582')
 OR (SELECT sum(credit_limit_cents) FROM public.accounts WHERE workspace_id=w)<>3500000
 OR EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=w) THEN RAISE EXCEPTION 'Credit line duplicated or mutated'; END IF;
 BEGIN
  INSERT INTO public.accounts(workspace_id,id,name,kind) VALUES(w,'10000000-0000-4000-8000-000000000603','Colisión','debito');
  RAISE EXCEPTION 'Instrument became ledger account';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Identidad reservada a tarjeta adicional.' THEN RAISE; END IF; END;
END $$;
ROLLBACK;
\echo PASS NUBE-02-C2a: add rename retire, historical receipt, role, CAS and one credit line without postings
