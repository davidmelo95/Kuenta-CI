BEGIN;
INSERT INTO auth.users(id,email) VALUES('eeeeeeee-1111-4111-8111-eeeeeeeeeeee','refund-a@kuenta.test'),('ffffffff-2222-4222-8222-ffffffffffff','refund-b@kuenta.test');
INSERT INTO public.user_devices(id,user_id,device_label,platform) VALUES('10000000-0000-4000-8000-000000000002','eeeeeeee-1111-4111-8111-eeeeeeeeeeee','A','web');
SELECT set_config('request.jwt.claim.sub','eeeeeeee-1111-4111-8111-eeeeeeeeeeee',true);
SELECT public.apply_workspace_bootstrap($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","opId":"10000000-0000-4000-8000-000000000003","baseVersion":"0","createdAt":"2026-12-22T12:00:00.000Z","type":"create_workspace","payload":{"name":"Familia","ownerName":"David","kind":"familiar","currency":"MXN","timezone":"America/Mexico_City","accounts":{"patrimonio":{"id":"10000000-0000-4000-8000-000000000010","createdAt":"2026-12-22T12:00:00.000Z"},"ingreso":{"id":"10000000-0000-4000-8000-000000000011","createdAt":"2026-12-22T12:00:00.000Z"},"gasto":{"id":"10000000-0000-4000-8000-000000000012","createdAt":"2026-12-22T12:00:00.000Z"},"financiamiento_externo":{"id":"10000000-0000-4000-8000-000000000013","createdAt":"2026-12-22T12:00:00.000Z"},"cuenta_por_cobrar":{"id":"10000000-0000-4000-8000-000000000014","createdAt":"2026-12-22T12:00:00.000Z"},"efectivo":{"id":"10000000-0000-4000-8000-000000000015","createdAt":"2026-12-22T12:00:00.000Z"},"debito":{"id":"10000000-0000-4000-8000-000000000016","createdAt":"2026-12-22T12:00:00.000Z"}}}}$f$::jsonb);
INSERT INTO public.categories(workspace_id,id,name,flow) VALUES('10000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000401','Ferretería','expense'),('10000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000402','Materiales','expense');
SELECT public.apply_catalog_product_creation($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","opId":"10000000-0000-4000-8000-000000000300","baseVersion":"0","createdAt":"2026-12-01T12:00:00.000Z","type":"create_catalog_product","payload":{"productId":"10000000-0000-4000-8000-000000000301","name":"Cemento gris","brand":"Marca de prueba","kind":"product","presentation":{"quantity":"50","unit":"kg"}}}$f$::jsonb);
SELECT public.apply_itemized_purchase($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","baseVersion":"0","createdAt":"2026-12-01T12:00:00.000Z","opId":"10000000-0000-4000-8000-000000000204","type":"itemized_expense","payload":{"purchase":{"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","baseVersion":"0","createdAt":"2026-12-01T12:00:00.000Z","opId":"10000000-0000-4000-8000-000000000200","type":"expense","payload":{"entryId":"10000000-0000-4000-8000-000000000201","debitLineId":"10000000-0000-4000-8000-000000000202","creditLineId":"10000000-0000-4000-8000-000000000203","feeLineId":null,"currency":"MXN","amountCents":"120000","feeCents":"0","economicDate":"2026-12-01","description":"Compra","merchant":"Ferretería","notes":null,"tags":[],"categoryId":"10000000-0000-4000-8000-000000000401","fromAccountId":"10000000-0000-4000-8000-000000000016","toAccountId":null}},"items":[{"id":"material-a","description":"Material A","quantity":"2.5","unit":"kg","grossCents":"75000","discountCents":"10000","taxCents":"5000","netCents":"70000","catalogSnapshot":{"productId":"10000000-0000-4000-8000-000000000301","name":"Cemento gris","brand":"Marca de prueba","kind":"product","presentation":{"quantity":"50","unit":"kg"}},"categoryId":"10000000-0000-4000-8000-000000000402"},{"id":"material-b","description":"Material B","quantity":"1","unit":"pza","grossCents":"50000","discountCents":"0","taxCents":"0","netCents":"50000"}]}}$f$::jsonb);
INSERT INTO public.workspace_members(workspace_id,user_id,role) VALUES('10000000-0000-4000-8000-000000000001','ffffffff-2222-4222-8222-ffffffffffff','viewer');
UPDATE public.catalog_products SET name='Nombre posterior',is_archived=true WHERE workspace_id='10000000-0000-4000-8000-000000000001' AND id='10000000-0000-4000-8000-000000000301';
UPDATE public.categories SET is_archived=true WHERE workspace_id='10000000-0000-4000-8000-000000000001';
GRANT EXECUTE ON FUNCTION public.apply_cloud_refund(jsonb),public.apply_refund_reversal(jsonb),public.read_itemized_refund_evidence(uuid,uuid) TO authenticated;
SET LOCAL ROLE authenticated;
DO $$
DECLARE w uuid:='10000000-0000-4000-8000-000000000001'; p uuid:='10000000-0000-4000-8000-000000000201'; c jsonb; rev jsonb; next_refund jsonb; ev jsonb; result jsonb;
BEGIN
 c:=jsonb_build_object('protocolVersion',1,'sourceSchemaVersion',32,'workspaceId',w,'deviceId','10000000-0000-4000-8000-000000000002','opId',gen_random_uuid(),'baseVersion','2','createdAt','2026-12-02T12:00:00.000Z','type','refund',
 'payload',jsonb_build_object('purchaseEntryId',p,'destinationAccountId','10000000-0000-4000-8000-000000000016','refundEntryId',gen_random_uuid(),'debitLineId',gen_random_uuid(),'creditLineId',gen_random_uuid(),'currency','MXN','amountCents','30000','economicDate','2026-12-02','items','[{"itemId":"material-a","amountCents":"30000"}]'::jsonb));
 PERFORM public.apply_cloud_refund(c);
 rev:=c||jsonb_build_object('type','reverse_refund','baseVersion','3','opId',gen_random_uuid(),'payload',jsonb_build_object('entryId',gen_random_uuid(),'originalEntryId',c->'payload'->>'refundEntryId','reason','Abono cancelado','lines',jsonb_build_array(jsonb_build_object('originalLineId',c->'payload'->>'debitLineId','reversalLineId',gen_random_uuid()),jsonb_build_object('originalLineId',c->'payload'->>'creditLineId','reversalLineId',gen_random_uuid()))));
 BEGIN
  PERFORM public.apply_refund_reversal(jsonb_set(rev,'{baseVersion}','"2"'));
  RAISE EXCEPTION 'Stale revision accepted';
 EXCEPTION WHEN serialization_failure THEN IF SQLERRM<>'Revisión de compra desactualizada.' THEN RAISE; END IF; END;
 BEGIN
  PERFORM public.apply_refund_reversal(jsonb_set(rev,'{payload,lines,0,originalLineId}',to_jsonb(gen_random_uuid())));
  RAISE EXCEPTION 'Foreign original line accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Partidas originales incompatibles.' THEN RAISE; END IF; END;
 result:=public.apply_refund_reversal(rev);
 IF result->>'restoredCents' IS DISTINCT FROM '30000' OR result->>'purchaseRevision' IS DISTINCT FROM '4' OR result->>'idempotent' IS DISTINCT FROM 'false' THEN RAISE EXCEPTION 'Reversal receipt mismatch'; END IF;
 ev:=public.read_itemized_refund_evidence(w,p);
 IF ev->>'remainingCents' IS DISTINCT FROM '120000' OR ev#>>'{items,0,remainingCents}' IS DISTINCT FROM '70000' OR ev#>>'{refunds,0,status}' IS DISTINCT FROM 'reversed' OR ev#>>'{refunds,0,items,0,catalogSnapshot,name}' IS DISTINCT FROM 'Cemento gris' THEN RAISE EXCEPTION 'Restored cap or history mismatch'; END IF;
 BEGIN
  PERFORM public.apply_refund_reversal(jsonb_set(rev,'{payload,reason}','"Otro"'));
  RAISE EXCEPTION 'Modified retry accepted';
 EXCEPTION WHEN unique_violation THEN NULL; END;
 next_refund:=jsonb_set(jsonb_set(jsonb_set(jsonb_set(jsonb_set(c,'{opId}',to_jsonb(gen_random_uuid())),'{baseVersion}','"4"'),'{payload,refundEntryId}',to_jsonb(gen_random_uuid())),'{payload,debitLineId}',to_jsonb(gen_random_uuid())),'{payload,creditLineId}',to_jsonb(gen_random_uuid()));
 next_refund:=jsonb_set(jsonb_set(next_refund,'{payload,amountCents}','"70000"'),'{payload,items}','[{"itemId":"material-a","amountCents":"70000"}]');
 PERFORM public.apply_cloud_refund(next_refund);
 result:=public.apply_refund_reversal(rev);
 IF result->>'idempotent' IS DISTINCT FROM 'true' OR result->>'purchaseRevision' IS DISTINCT FROM '4' THEN RAISE EXCEPTION 'Historical reversal receipt changed'; END IF;
 BEGIN
  PERFORM public.apply_refund_reversal(jsonb_set(jsonb_set(jsonb_set(jsonb_set(jsonb_set(rev,'{opId}',to_jsonb(gen_random_uuid())),'{baseVersion}','"5"'),'{payload,entryId}',to_jsonb(gen_random_uuid())),'{payload,lines,0,reversalLineId}',to_jsonb(gen_random_uuid())),'{payload,lines,1,reversalLineId}',to_jsonb(gen_random_uuid())));
  RAISE EXCEPTION 'Second reversal accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Devolución requiere revisión auxiliar o no está vigente.' THEN RAISE; END IF; END;
 ev:=public.read_itemized_refund_evidence(w,p);
 IF ev->>'remainingCents' IS DISTINCT FROM '50000' OR ev->>'purchaseRevision' IS DISTINCT FROM '5' OR ev#>>'{items,0,remainingCents}' IS DISTINCT FROM '0' THEN RAISE EXCEPTION 'Reused cap mismatch'; END IF;
 PERFORM set_config('request.jwt.claim.sub','ffffffff-2222-4222-8222-ffffffffffff',true);
 BEGIN
  PERFORM public.apply_refund_reversal(rev);
  RAISE EXCEPTION 'Viewer reversed refund';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
DO $$ DECLARE w uuid:='10000000-0000-4000-8000-000000000001'; BEGIN
 IF (SELECT count(*) FROM public.journal_entries WHERE workspace_id=w)<>4
 OR (SELECT count(*) FROM public.sync_operations WHERE workspace_id=w)<>7
 OR (SELECT count(*) FROM public.refund_reversal_receipts WHERE workspace_id=w)<>1
 OR (SELECT count(*) FROM public.commercial_refund_items WHERE workspace_id=w)<>2
 OR (SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id=w AND account_id='10000000-0000-4000-8000-000000000012')<>50000
 OR EXISTS(SELECT 1 FROM public.journal_lines WHERE workspace_id=w GROUP BY entry_id,currency HAVING sum(signed_cents)<>0)
 THEN RAISE EXCEPTION 'Refund reversal ledger mismatch'; END IF;
END $$;
ROLLBACK;
\echo PASS NUBE-02-C1d: exact reversal, restored item cap, historical receipt, replay, revision, role and balanced ledger
