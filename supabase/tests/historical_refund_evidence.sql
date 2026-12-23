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
GRANT EXECUTE ON FUNCTION public.apply_cloud_refund(jsonb),public.read_itemized_refund_evidence(uuid,uuid) TO authenticated;
SET LOCAL ROLE authenticated;
DO $$
DECLARE w uuid:='10000000-0000-4000-8000-000000000001'; p uuid:='10000000-0000-4000-8000-000000000201'; c jsonb; ev jsonb; c2 jsonb; res jsonb;
BEGIN
 c:=jsonb_build_object('protocolVersion',1,'sourceSchemaVersion',32,'workspaceId',w,'deviceId','10000000-0000-4000-8000-000000000002','opId',gen_random_uuid(),'baseVersion','2','createdAt','2026-12-02T12:00:00.000Z','type','refund',
 'payload',jsonb_build_object('purchaseEntryId',p,'destinationAccountId','10000000-0000-4000-8000-000000000016','refundEntryId',gen_random_uuid(),'debitLineId',gen_random_uuid(),'creditLineId',gen_random_uuid(),'currency','MXN','amountCents','30000','economicDate','2026-12-02','items','[{"itemId":"material-a","amountCents":"30000"}]'::jsonb));
 res:=public.apply_cloud_refund(c);
 IF res->>'purchaseRevision' IS DISTINCT FROM '3' THEN RAISE EXCEPTION 'Wrong first revision'; END IF;
 c2:=jsonb_set(jsonb_set(jsonb_set(jsonb_set(jsonb_set(c,'{opId}',to_jsonb(gen_random_uuid())),'{baseVersion}','"3"'),'{payload,refundEntryId}',to_jsonb(gen_random_uuid())),'{payload,debitLineId}',to_jsonb(gen_random_uuid())),'{payload,creditLineId}',to_jsonb(gen_random_uuid()));
 BEGIN
  PERFORM public.apply_cloud_refund(jsonb_set(c2,'{payload,items}','[{"itemId":"unknown","amountCents":"30000"}]'));
  RAISE EXCEPTION 'Unknown item accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Artículo ajeno a compra.' THEN RAISE; END IF; END;
 BEGIN
  PERFORM public.apply_cloud_refund(jsonb_set(jsonb_set(c2,'{payload,amountCents}','"40001"'),'{payload,items}','[{"itemId":"material-a","amountCents":"40001"}]'));
  RAISE EXCEPTION 'Overrefund accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Devolución excede artículo.' THEN RAISE; END IF; END;
 c2:=jsonb_set(jsonb_set(c2,'{payload,amountCents}','"40000"'),'{payload,items}','[{"itemId":"material-a","amountCents":"40000"}]');
 PERFORM public.apply_cloud_refund(c2);
 IF public.apply_cloud_refund(c)->>'idempotent' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'Historical retry failed'; END IF;
 ev:=public.read_itemized_refund_evidence(w,p);
 IF ev->>'purchaseCents' IS DISTINCT FROM '120000' OR ev->>'refundedCents' IS DISTINCT FROM '70000' OR ev->>'remainingCents' IS DISTINCT FROM '50000'
 OR ev->>'categoryId' IS DISTINCT FROM '10000000-0000-4000-8000-000000000401' OR ev->>'purchaseRevision' IS DISTINCT FROM '4'
 OR ev#>>'{items,0,categoryId}' IS DISTINCT FROM '10000000-0000-4000-8000-000000000402' OR ev#>>'{items,0,remainingCents}' IS DISTINCT FROM '0'
 OR ev#>>'{items,1,remainingCents}' IS DISTINCT FROM '50000' OR jsonb_array_length(ev->'refunds')<>2
 OR EXISTS(SELECT 1 FROM jsonb_array_elements(ev->'refunds') r WHERE r->>'categoryId' IS DISTINCT FROM '10000000-0000-4000-8000-000000000401' OR r#>>'{items,0,categoryId}' IS DISTINCT FROM '10000000-0000-4000-8000-000000000402' OR r#>'{items,0,catalogSnapshot}' IS DISTINCT FROM $f${"productId":"10000000-0000-4000-8000-000000000301","name":"Cemento gris","brand":"Marca de prueba","kind":"product","presentation":{"quantity":"50","unit":"kg"}}$f$::jsonb)
 THEN RAISE EXCEPTION 'Historical commercial evidence incorrect: %',ev; END IF;
 PERFORM set_config('request.jwt.claim.sub','ffffffff-2222-4222-8222-ffffffffffff',true);
 IF public.read_itemized_refund_evidence(w,p) IS DISTINCT FROM ev THEN RAISE EXCEPTION 'Viewer evidence mismatch'; END IF;
 BEGIN
  PERFORM public.read_itemized_refund_evidence(gen_random_uuid(),p);
  RAISE EXCEPTION 'Foreign workspace read';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
SELECT set_config('request.jwt.claim.sub','eeeeeeee-1111-4111-8111-eeeeeeeeeeee',true);
DO $$ DECLARE w uuid:='10000000-0000-4000-8000-000000000001'; p uuid:='10000000-0000-4000-8000-000000000201'; BEGIN
 IF (SELECT count(*) FROM public.journal_entries WHERE workspace_id=w)<>3
 OR (SELECT count(*) FROM public.commercial_refund_links WHERE workspace_id=w)<>2
 OR (SELECT count(*) FROM public.commercial_refund_items WHERE workspace_id=w)<>2
 OR (SELECT count(*) FROM public.sync_operations WHERE workspace_id=w)<>6
 OR (SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id=w AND account_id='10000000-0000-4000-8000-000000000012')<>50000
 THEN RAISE EXCEPTION 'Refund history duplicated or incorrect ledger'; END IF;
 BEGIN
  UPDATE public.journal_entries SET category_id=NULL WHERE workspace_id=w AND id=p;
  RAISE EXCEPTION 'Historical category rewritten';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Clasificación comercial contabilizada inmutable.' THEN RAISE; END IF; END;
END $$;
UPDATE public.workspace_members SET status='revoked' WHERE workspace_id='10000000-0000-4000-8000-000000000001' AND user_id='ffffffff-2222-4222-8222-ffffffffffff';
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','ffffffff-2222-4222-8222-ffffffffffff',true);
DO $$ BEGIN
 BEGIN
  PERFORM public.read_itemized_refund_evidence('10000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000201');
  RAISE EXCEPTION 'Revoked member read history';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
ROLLBACK;
\echo PASS NUBE-02-C1c: archived product/category, exact historical refund evidence, cumulative item cap, replay, isolation and unchanged ledger
