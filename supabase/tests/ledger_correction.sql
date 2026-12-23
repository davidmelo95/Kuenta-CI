BEGIN;
INSERT INTO auth.users(id,email) VALUES('eeeeeeee-1111-4111-8111-eeeeeeeeeeee','correct-a@kuenta.test'),('ffffffff-2222-4222-8222-ffffffffffff','correct-b@kuenta.test');
INSERT INTO public.user_devices(id,user_id,device_label,platform) VALUES('10000000-0000-4000-8000-000000000002','eeeeeeee-1111-4111-8111-eeeeeeeeeeee','A','web');
SELECT set_config('request.jwt.claim.sub','eeeeeeee-1111-4111-8111-eeeeeeeeeeee',true);
SELECT public.apply_workspace_bootstrap($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","opId":"10000000-0000-4000-8000-000000000003","baseVersion":"0","createdAt":"2026-12-22T12:00:00.000Z","type":"create_workspace","payload":{"name":"Familia","ownerName":"David","kind":"familiar","currency":"MXN","timezone":"America/Mexico_City","accounts":{"patrimonio":{"id":"10000000-0000-4000-8000-000000000010","createdAt":"2026-12-22T12:00:00.000Z"},"ingreso":{"id":"10000000-0000-4000-8000-000000000011","createdAt":"2026-12-22T12:00:00.000Z"},"gasto":{"id":"10000000-0000-4000-8000-000000000012","createdAt":"2026-12-22T12:00:00.000Z"},"financiamiento_externo":{"id":"10000000-0000-4000-8000-000000000013","createdAt":"2026-12-22T12:00:00.000Z"},"cuenta_por_cobrar":{"id":"10000000-0000-4000-8000-000000000014","createdAt":"2026-12-22T12:00:00.000Z"},"efectivo":{"id":"10000000-0000-4000-8000-000000000015","createdAt":"2026-12-22T12:00:00.000Z"},"debito":{"id":"10000000-0000-4000-8000-000000000016","createdAt":"2026-12-22T12:00:00.000Z"}}}}$f$::jsonb);
SELECT public.apply_ordinary_ledger($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","createdAt":"2026-12-01T12:00:00.000Z","opId":"10000000-0000-4000-8000-000000000100","baseVersion":"0","type":"expense","payload":{"entryId":"10000000-0000-4000-8000-000000000101","debitLineId":"10000000-0000-4000-8000-000000000102","creditLineId":"10000000-0000-4000-8000-000000000103","feeLineId":null,"currency":"MXN","amountCents":"120000","feeCents":"0","economicDate":"2026-12-01","description":"Compra","merchant":null,"notes":null,"tags":[],"categoryId":null,"fromAccountId":"10000000-0000-4000-8000-000000000016","toAccountId":null}}$f$::jsonb);
CREATE TEMP TABLE correction_ctx(c jsonb);
INSERT INTO correction_ctx VALUES($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","createdAt":"2026-12-01T12:00:00.000Z","opId":"10000000-0000-4000-8000-000000000104","baseVersion":"1","type":"correct_entry","payload":{"reversal":{"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","createdAt":"2026-12-01T12:00:00.000Z","opId":"10000000-0000-4000-8000-000000000105","baseVersion":"1","type":"reverse_entry","payload":{"entryId":"10000000-0000-4000-8000-000000000106","originalEntryId":"10000000-0000-4000-8000-000000000101","reason":"Importe incorrecto","lines":[{"originalLineId":"10000000-0000-4000-8000-000000000102","reversalLineId":"10000000-0000-4000-8000-000000000107"},{"originalLineId":"10000000-0000-4000-8000-000000000103","reversalLineId":"10000000-0000-4000-8000-000000000108"}]}},"replacement":{"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","createdAt":"2026-12-01T12:00:00.000Z","opId":"10000000-0000-4000-8000-000000000109","baseVersion":"0","type":"expense","payload":{"entryId":"10000000-0000-4000-8000-000000000110","debitLineId":"10000000-0000-4000-8000-000000000111","creditLineId":"10000000-0000-4000-8000-000000000112","feeLineId":null,"currency":"MXN","amountCents":"100000","feeCents":"0","economicDate":"2026-12-01","description":"Compra","merchant":null,"notes":null,"tags":[],"categoryId":null,"fromAccountId":"10000000-0000-4000-8000-000000000016","toAccountId":null}}}}$f$::jsonb);
GRANT SELECT ON correction_ctx TO authenticated;
GRANT EXECUTE ON FUNCTION public.apply_ledger_correction(jsonb) TO authenticated;
SET LOCAL ROLE authenticated;
DO $$ DECLARE c jsonb:=(SELECT correction_ctx.c FROM correction_ctx); result jsonb; BEGIN
 -- Failure after reversal is staged: replacement source is invalid.
 BEGIN
  PERFORM public.apply_ledger_correction(jsonb_set(c,'{payload,replacement,payload,fromAccountId}',to_jsonb(gen_random_uuid())));
  RAISE EXCEPTION 'Invalid replacement accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Origen incompatible.' THEN RAISE; END IF; END;
 result:=public.apply_ledger_correction(c);
 IF result->>'idempotent' IS DISTINCT FROM 'false' OR result->>'replacementEntryId' IS DISTINCT FROM c->'payload'->'replacement'->'payload'->>'entryId' THEN RAISE EXCEPTION 'Correction receipt mismatch'; END IF;
 IF public.apply_ledger_correction(c)->>'idempotent' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'Correction replay failed'; END IF;
 BEGIN
  PERFORM public.apply_ledger_correction(jsonb_set(c,'{payload,replacement,payload,amountCents}','"99999"'));
  RAISE EXCEPTION 'Changed correction accepted';
 EXCEPTION WHEN unique_violation THEN NULL; END;
 BEGIN
  PERFORM public.apply_ledger_correction(jsonb_set(c,'{opId}',to_jsonb(gen_random_uuid())));
  RAISE EXCEPTION 'Reused child operations accepted';
 EXCEPTION WHEN unique_violation THEN NULL; END;
 PERFORM set_config('request.jwt.claim.sub','ffffffff-2222-4222-8222-ffffffffffff',true);
 BEGIN
  PERFORM public.apply_ledger_correction(c);
  RAISE EXCEPTION 'Foreign actor accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
DO $$ DECLARE w uuid:='10000000-0000-4000-8000-000000000001'; BEGIN
 IF (SELECT count(*) FROM public.journal_entries WHERE workspace_id=w)<>3
 OR (SELECT count(*) FROM public.sync_operations WHERE workspace_id=w)<>5
 OR (SELECT count(*) FROM public.ledger_correction_receipts WHERE workspace_id=w)<>1
 OR (SELECT count(*) FROM public.ledger_adjustment_receipts WHERE workspace_id=w)<>1
 OR (SELECT count(*) FROM public.ordinary_ledger_receipts WHERE workspace_id=w)<>2
 OR NOT EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=w AND id='10000000-0000-4000-8000-000000000101' AND status='reversed')
 OR NOT EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=w AND id='10000000-0000-4000-8000-000000000106' AND reversed_entry_id='10000000-0000-4000-8000-000000000101')
 OR NOT EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=w AND id='10000000-0000-4000-8000-000000000110' AND replaces_entry_id='10000000-0000-4000-8000-000000000101')
 OR (SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id=w AND account_id='10000000-0000-4000-8000-000000000012')<>100000
 OR EXISTS(SELECT 1 FROM public.journal_lines WHERE workspace_id=w GROUP BY entry_id,currency HAVING sum(signed_cents)<>0)
 THEN RAISE EXCEPTION 'Correction ledger or rollback mismatch'; END IF;
END $$;
ROLLBACK;
\echo PASS NUBE-02-B4b: atomic reversal and replacement, rollback, original evidence, replay, conflict and exact net
