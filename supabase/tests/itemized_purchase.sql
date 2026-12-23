BEGIN;
INSERT INTO auth.users(id,email) VALUES('eeeeeeee-1111-4111-8111-eeeeeeeeeeee','itemized-a@kuenta.test'),('ffffffff-2222-4222-8222-ffffffffffff','itemized-b@kuenta.test');
INSERT INTO public.user_devices(id,user_id,device_label,platform) VALUES('10000000-0000-4000-8000-000000000002','eeeeeeee-1111-4111-8111-eeeeeeeeeeee','A','web');
SELECT set_config('request.jwt.claim.sub','eeeeeeee-1111-4111-8111-eeeeeeeeeeee',true);
SELECT public.apply_workspace_bootstrap($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","opId":"10000000-0000-4000-8000-000000000003","baseVersion":"0","createdAt":"2026-12-22T12:00:00.000Z","type":"create_workspace","payload":{"name":"Familia","ownerName":"David","kind":"familiar","currency":"MXN","timezone":"America/Mexico_City","accounts":{"patrimonio":{"id":"10000000-0000-4000-8000-000000000010","createdAt":"2026-12-22T12:00:00.000Z"},"ingreso":{"id":"10000000-0000-4000-8000-000000000011","createdAt":"2026-12-22T12:00:00.000Z"},"gasto":{"id":"10000000-0000-4000-8000-000000000012","createdAt":"2026-12-22T12:00:00.000Z"},"financiamiento_externo":{"id":"10000000-0000-4000-8000-000000000013","createdAt":"2026-12-22T12:00:00.000Z"},"cuenta_por_cobrar":{"id":"10000000-0000-4000-8000-000000000014","createdAt":"2026-12-22T12:00:00.000Z"},"efectivo":{"id":"10000000-0000-4000-8000-000000000015","createdAt":"2026-12-22T12:00:00.000Z"},"debito":{"id":"10000000-0000-4000-8000-000000000016","createdAt":"2026-12-22T12:00:00.000Z"}}}}$f$::jsonb);
CREATE TEMP TABLE itemized_ctx(c jsonb);
INSERT INTO itemized_ctx VALUES($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","baseVersion":"0","createdAt":"2026-12-01T12:00:00.000Z","opId":"10000000-0000-4000-8000-000000000204","type":"itemized_expense","payload":{"purchase":{"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","baseVersion":"0","createdAt":"2026-12-01T12:00:00.000Z","opId":"10000000-0000-4000-8000-000000000200","type":"expense","payload":{"entryId":"10000000-0000-4000-8000-000000000201","debitLineId":"10000000-0000-4000-8000-000000000202","creditLineId":"10000000-0000-4000-8000-000000000203","feeLineId":null,"currency":"MXN","amountCents":"120000","feeCents":"0","economicDate":"2026-12-01","description":"Compra","merchant":"Ferretería","notes":null,"tags":[],"categoryId":null,"fromAccountId":"10000000-0000-4000-8000-000000000016","toAccountId":null}},"items":[{"id":"material-a","description":"Material A","quantity":"2.5","unit":"kg","grossCents":"75000","discountCents":"10000","taxCents":"5000","netCents":"70000"},{"id":"material-b","description":"Material B","quantity":"1","unit":"pza","grossCents":"50000","discountCents":"0","taxCents":"0","netCents":"50000"}]}}$f$::jsonb);
GRANT SELECT ON itemized_ctx TO authenticated;
GRANT EXECUTE ON FUNCTION public.apply_itemized_purchase(jsonb),public.apply_cloud_refund(jsonb) TO authenticated;
SET LOCAL ROLE authenticated;
DO $$ DECLARE c jsonb:=(SELECT itemized_ctx.c FROM itemized_ctx); reply jsonb; bad jsonb; refund jsonb; BEGIN
 bad:=jsonb_set(jsonb_set(c,'{payload,items,1,grossCents}','"49999"'),'{payload,items,1,netCents}','"49999"');
 BEGIN
  PERFORM public.apply_itemized_purchase(bad);
  RAISE EXCEPTION 'Mismatched total accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Desglose no cuadra con gasto.' THEN RAISE; END IF; END;
 BEGIN
  PERFORM public.apply_itemized_purchase(jsonb_set(c,'{payload,items,0,categoryId}',to_jsonb(gen_random_uuid())));
  RAISE EXCEPTION 'Unknown category accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Artículo inválido.' THEN RAISE; END IF; END;
 reply:=public.apply_itemized_purchase(c);
 IF reply->>'idempotent' IS DISTINCT FROM 'false' OR reply->>'entryId' IS DISTINCT FROM c->'payload'->'purchase'->'payload'->>'entryId' OR reply->>'purchaseRevision' IS DISTINCT FROM '2' THEN RAISE EXCEPTION 'Purchase receipt mismatch'; END IF;
 IF public.apply_itemized_purchase(c)->>'idempotent' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'Purchase retry failed'; END IF;
 BEGIN
  PERFORM public.apply_itemized_purchase(jsonb_set(c,'{payload,items,0,description}','"Otro"'));
  RAISE EXCEPTION 'Modified retry accepted';
 EXCEPTION WHEN unique_violation THEN NULL; END;
 BEGIN
  PERFORM public.apply_itemized_purchase(jsonb_set(c,'{opId}',to_jsonb(gen_random_uuid())));
  RAISE EXCEPTION 'Child op reused';
 EXCEPTION WHEN unique_violation THEN NULL; END;
 refund:=c||jsonb_build_object('type','refund','baseVersion','2','opId',gen_random_uuid(),'payload',jsonb_build_object('purchaseEntryId',c->'payload'->'purchase'->'payload'->>'entryId','destinationAccountId','10000000-0000-4000-8000-000000000016','refundEntryId',gen_random_uuid(),'debitLineId',gen_random_uuid(),'creditLineId',gen_random_uuid(),'currency','MXN','amountCents','30000','economicDate','2026-12-02','items','[{"itemId":"material-a","amountCents":"30000"}]'::jsonb));
 PERFORM public.apply_cloud_refund(refund);
 IF public.apply_itemized_purchase(c)->>'purchaseRevision' IS DISTINCT FROM '2' THEN RAISE EXCEPTION 'Historical receipt changed'; END IF;
 PERFORM set_config('request.jwt.claim.sub','ffffffff-2222-4222-8222-ffffffffffff',true);
 BEGIN
  PERFORM public.apply_itemized_purchase(c);
  RAISE EXCEPTION 'Foreign actor accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
DO $$ DECLARE w uuid:='10000000-0000-4000-8000-000000000001'; BEGIN
 IF (SELECT count(*) FROM public.journal_entries WHERE workspace_id=w)<>2 OR (SELECT count(*) FROM public.sync_operations WHERE workspace_id=w)<>4
 OR (SELECT count(*) FROM public.ordinary_ledger_receipts WHERE workspace_id=w)<>1 OR (SELECT count(*) FROM public.itemized_purchase_receipts WHERE workspace_id=w)<>1
 OR (SELECT count(*) FROM public.expense_detail_items WHERE workspace_id=w)<>2 OR (SELECT sum(net_cents) FROM public.expense_detail_items WHERE workspace_id=w)<>120000
 OR (SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id=w AND account_id='10000000-0000-4000-8000-000000000012')<>90000
 OR (SELECT refund_revision FROM public.journal_entries WHERE workspace_id=w AND id='10000000-0000-4000-8000-000000000201')<>3
 OR EXISTS(SELECT 1 FROM public.journal_lines WHERE workspace_id=w GROUP BY entry_id,currency HAVING sum(signed_cents)<>0) THEN RAISE EXCEPTION 'Purchase rollback or ledger mismatch'; END IF;
END $$;
ROLLBACK;
\echo PASS NUBE-02-C1a: atomic itemized purchase, rollback, origin IDs, retry and linked refund
