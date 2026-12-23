BEGIN;
INSERT INTO auth.users(id,email) VALUES('eeeeeeee-1111-4111-8111-eeeeeeeeeeee','adjust-a@kuenta.test'),('ffffffff-2222-4222-8222-ffffffffffff','adjust-b@kuenta.test');
INSERT INTO public.user_devices(id,user_id,device_label,platform) VALUES('10000000-0000-4000-8000-000000000002','eeeeeeee-1111-4111-8111-eeeeeeeeeeee','A','web');
SELECT set_config('request.jwt.claim.sub','eeeeeeee-1111-4111-8111-eeeeeeeeeeee',true);
SELECT public.apply_workspace_bootstrap($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","opId":"10000000-0000-4000-8000-000000000003","baseVersion":"0","createdAt":"2026-12-22T12:00:00.000Z","type":"create_workspace","payload":{"name":"Familia","ownerName":"David","kind":"familiar","currency":"MXN","timezone":"America/Mexico_City","accounts":{"patrimonio":{"id":"10000000-0000-4000-8000-000000000010","createdAt":"2026-12-22T12:00:00.000Z"},"ingreso":{"id":"10000000-0000-4000-8000-000000000011","createdAt":"2026-12-22T12:00:00.000Z"},"gasto":{"id":"10000000-0000-4000-8000-000000000012","createdAt":"2026-12-22T12:00:00.000Z"},"financiamiento_externo":{"id":"10000000-0000-4000-8000-000000000013","createdAt":"2026-12-22T12:00:00.000Z"},"cuenta_por_cobrar":{"id":"10000000-0000-4000-8000-000000000014","createdAt":"2026-12-22T12:00:00.000Z"},"efectivo":{"id":"10000000-0000-4000-8000-000000000015","createdAt":"2026-12-22T12:00:00.000Z"},"debito":{"id":"10000000-0000-4000-8000-000000000016","createdAt":"2026-12-22T12:00:00.000Z"}}}}$f$::jsonb);
CREATE TEMP TABLE adjust_ctx(w uuid,d uuid,cash uuid,bank uuid);
INSERT INTO adjust_ctx VALUES('10000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000002','10000000-0000-4000-8000-000000000015','10000000-0000-4000-8000-000000000016');
GRANT SELECT ON adjust_ctx TO authenticated;
GRANT EXECUTE ON FUNCTION public.apply_ordinary_ledger(jsonb),public.apply_ledger_adjustment(jsonb) TO authenticated;
SET LOCAL ROLE authenticated;
DO $$ DECLARE x adjust_ctx%ROWTYPE; c jsonb; o jsonb; rev jsonb; result jsonb; BEGIN
 SELECT * INTO x FROM adjust_ctx;
 c:=jsonb_build_object('protocolVersion',1,'sourceSchemaVersion',32,'workspaceId',x.w,'deviceId',x.d,'opId',gen_random_uuid(),'baseVersion','0','createdAt','2026-12-01T12:00:00.000Z','type','income','payload',jsonb_build_object('entryId',gen_random_uuid(),'debitLineId',gen_random_uuid(),'creditLineId',gen_random_uuid(),'feeLineId',NULL,'currency','MXN','amountCents','100000','feeCents','0','economicDate','2026-12-01','description','Ingreso','merchant',NULL,'notes',NULL,'tags','[]'::jsonb,'categoryId',NULL,'fromAccountId',NULL,'toAccountId',x.cash));
 PERFORM public.apply_ordinary_ledger(c);
 o:=jsonb_set(jsonb_set(jsonb_set(jsonb_set(jsonb_set(c,'{opId}',to_jsonb(gen_random_uuid())),'{payload,entryId}',to_jsonb(gen_random_uuid())),'{payload,debitLineId}',to_jsonb(gen_random_uuid())),'{payload,creditLineId}',to_jsonb(gen_random_uuid())),'{payload,toAccountId}',to_jsonb(x.bank));
 PERFORM public.apply_ordinary_ledger(o);
 c:=c||jsonb_build_object('type','cash_adjustment','opId',gen_random_uuid(),'payload',jsonb_build_object('entryId',gen_random_uuid(),'cashAccountId',x.cash,'cashLineId',gen_random_uuid(),'counterLineId',gen_random_uuid(),'economicDate','2026-12-01','currency','MXN','expectedCents','100000','countedCents','95000','notes',NULL));
 result:=public.apply_ledger_adjustment(c);
 IF result->>'idempotent' IS DISTINCT FROM 'false' OR public.apply_ledger_adjustment(c)->>'idempotent' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'Cash replay failed'; END IF;
 BEGIN
  PERFORM public.apply_ledger_adjustment(jsonb_set(jsonb_set(jsonb_set(jsonb_set(c,'{opId}',to_jsonb(gen_random_uuid())),'{payload,entryId}',to_jsonb(gen_random_uuid())),'{payload,cashLineId}',to_jsonb(gen_random_uuid())),'{payload,counterLineId}',to_jsonb(gen_random_uuid())));
  RAISE EXCEPTION 'Stale cash count accepted';
 EXCEPTION WHEN serialization_failure THEN NULL; END;
 rev:=o||jsonb_build_object('type','reverse_entry','baseVersion','1','opId',gen_random_uuid(),'payload',jsonb_build_object('entryId',gen_random_uuid(),'originalEntryId',o->'payload'->>'entryId','reason','Captura incorrecta','lines',jsonb_build_array(jsonb_build_object('originalLineId',o->'payload'->>'debitLineId','reversalLineId',gen_random_uuid()),jsonb_build_object('originalLineId',o->'payload'->>'creditLineId','reversalLineId',gen_random_uuid()))));
 BEGIN
  PERFORM public.apply_ledger_adjustment(jsonb_set(rev,'{baseVersion}','"2"'));
  RAISE EXCEPTION 'Stale revision accepted';
 EXCEPTION WHEN serialization_failure THEN NULL; END;
 PERFORM public.apply_ledger_adjustment(rev);
 IF public.apply_ledger_adjustment(rev)->>'idempotent' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'Reversal replay failed'; END IF;
 BEGIN
  PERFORM public.apply_ledger_adjustment(jsonb_set(rev,'{payload,reason}','"Otro"'));
  RAISE EXCEPTION 'Changed retry accepted';
 EXCEPTION WHEN unique_violation THEN NULL; END;
 PERFORM set_config('request.jwt.claim.sub','ffffffff-2222-4222-8222-ffffffffffff',true);
 BEGIN
  PERFORM public.apply_ledger_adjustment(rev);
  RAISE EXCEPTION 'Foreign actor accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
DO $$ DECLARE x adjust_ctx%ROWTYPE; BEGIN
 SELECT * INTO x FROM adjust_ctx;
 IF (SELECT count(*) FROM public.journal_entries WHERE workspace_id=x.w)<>4 OR (SELECT count(*) FROM public.ledger_adjustment_receipts WHERE workspace_id=x.w)<>2
 OR (SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id=x.w AND account_id=x.cash)<>95000
 OR (SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id=x.w AND account_id=x.bank)<>0
 OR (SELECT count(*) FROM public.journal_entries WHERE workspace_id=x.w AND status='reversed')<>1
 OR EXISTS(SELECT 1 FROM public.journal_entries e JOIN public.journal_entries o ON o.workspace_id=e.workspace_id AND o.id=e.reversed_entry_id WHERE e.economic_date<>o.economic_date)
 OR EXISTS(SELECT 1 FROM public.journal_lines WHERE workspace_id=x.w GROUP BY entry_id,currency HAVING sum(signed_cents)<>0) THEN RAISE EXCEPTION 'Adjustment ledger mismatch'; END IF;
END $$;
ROLLBACK;
\echo PASS NUBE-02-B4a: cash compare-to-book, exact inverse, same date, retry, CAS, isolation and balanced ledger
