BEGIN;
INSERT INTO auth.users(id,email) VALUES('eeeeeeee-1111-4111-8111-eeeeeeeeeeee','catalog-a@kuenta.test'),('ffffffff-2222-4222-8222-ffffffffffff','catalog-b@kuenta.test');
INSERT INTO public.user_devices(id,user_id,device_label,platform) VALUES('10000000-0000-4000-8000-000000000002','eeeeeeee-1111-4111-8111-eeeeeeeeeeee','A','web');
SELECT set_config('request.jwt.claim.sub','eeeeeeee-1111-4111-8111-eeeeeeeeeeee',true);
SELECT public.apply_workspace_bootstrap($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","opId":"10000000-0000-4000-8000-000000000003","baseVersion":"0","createdAt":"2026-12-22T12:00:00.000Z","type":"create_workspace","payload":{"name":"Familia","ownerName":"David","kind":"familiar","currency":"MXN","timezone":"America/Mexico_City","accounts":{"patrimonio":{"id":"10000000-0000-4000-8000-000000000010","createdAt":"2026-12-22T12:00:00.000Z"},"ingreso":{"id":"10000000-0000-4000-8000-000000000011","createdAt":"2026-12-22T12:00:00.000Z"},"gasto":{"id":"10000000-0000-4000-8000-000000000012","createdAt":"2026-12-22T12:00:00.000Z"},"financiamiento_externo":{"id":"10000000-0000-4000-8000-000000000013","createdAt":"2026-12-22T12:00:00.000Z"},"cuenta_por_cobrar":{"id":"10000000-0000-4000-8000-000000000014","createdAt":"2026-12-22T12:00:00.000Z"},"efectivo":{"id":"10000000-0000-4000-8000-000000000015","createdAt":"2026-12-22T12:00:00.000Z"},"debito":{"id":"10000000-0000-4000-8000-000000000016","createdAt":"2026-12-22T12:00:00.000Z"}}}}$f$::jsonb);
CREATE TEMP TABLE catalog_ctx(p jsonb,c jsonb);
INSERT INTO catalog_ctx VALUES($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","opId":"10000000-0000-4000-8000-000000000300","baseVersion":"0","createdAt":"2026-12-01T12:00:00.000Z","type":"create_catalog_product","payload":{"productId":"10000000-0000-4000-8000-000000000301","name":"Cemento gris","brand":"Marca de prueba","kind":"product","presentation":{"quantity":"50","unit":"kg"}}}$f$::jsonb,$f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","baseVersion":"0","createdAt":"2026-12-01T12:00:00.000Z","opId":"10000000-0000-4000-8000-000000000204","type":"itemized_expense","payload":{"purchase":{"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","baseVersion":"0","createdAt":"2026-12-01T12:00:00.000Z","opId":"10000000-0000-4000-8000-000000000200","type":"expense","payload":{"entryId":"10000000-0000-4000-8000-000000000201","debitLineId":"10000000-0000-4000-8000-000000000202","creditLineId":"10000000-0000-4000-8000-000000000203","feeLineId":null,"currency":"MXN","amountCents":"120000","feeCents":"0","economicDate":"2026-12-01","description":"Compra","merchant":"Ferretería","notes":null,"tags":[],"categoryId":null,"fromAccountId":"10000000-0000-4000-8000-000000000016","toAccountId":null}},"items":[{"id":"material-a","description":"Material A","quantity":"2.5","unit":"kg","grossCents":"75000","discountCents":"10000","taxCents":"5000","netCents":"70000","catalogSnapshot":{"productId":"10000000-0000-4000-8000-000000000301","name":"Cemento gris","brand":"Marca de prueba","kind":"product","presentation":{"quantity":"50","unit":"kg"}}},{"id":"material-b","description":"Material B","quantity":"1","unit":"pza","grossCents":"50000","discountCents":"0","taxCents":"0","netCents":"50000"}]}}$f$::jsonb);
GRANT SELECT ON catalog_ctx TO authenticated;
GRANT EXECUTE ON FUNCTION public.apply_catalog_product_creation(jsonb),public.apply_itemized_purchase(jsonb) TO authenticated;
SET LOCAL ROLE authenticated;
DO $$ DECLARE p jsonb;c jsonb; BEGIN
 SELECT x.p,x.c INTO p,c FROM catalog_ctx x;
 IF public.apply_catalog_product_creation(p)->>'idempotent' IS DISTINCT FROM 'false' OR public.apply_catalog_product_creation(p)->>'idempotent' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'Product receipt failed'; END IF;
 BEGIN
  PERFORM public.apply_catalog_product_creation(jsonb_set(p,'{payload,name}','"Otro"'));
  RAISE EXCEPTION 'Changed retry accepted';
 EXCEPTION WHEN unique_violation THEN NULL; END;
 BEGIN
  PERFORM public.apply_itemized_purchase(jsonb_set(c,'{payload,items,0,catalogSnapshot,name}','"Falsificado"'));
  RAISE EXCEPTION 'Forged snapshot accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Ficha comercial cambió; selecciona nuevamente.' THEN RAISE; END IF; END;
 BEGIN
  PERFORM public.apply_itemized_purchase(jsonb_set(c,'{payload,items,0,catalogSnapshot,productId}',to_jsonb(gen_random_uuid())));
  RAISE EXCEPTION 'Unknown product accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Producto activo no disponible.' THEN RAISE; END IF; END;
 PERFORM public.apply_itemized_purchase(c);
END $$;
RESET ROLE;
DO $$ BEGIN
 UPDATE public.catalog_products SET name='Cemento renombrado',is_archived=true WHERE workspace_id='10000000-0000-4000-8000-000000000001' AND id='10000000-0000-4000-8000-000000000301';
 BEGIN
  UPDATE public.catalog_products SET presentation_quantity='25' WHERE workspace_id='10000000-0000-4000-8000-000000000001' AND id='10000000-0000-4000-8000-000000000301';
  RAISE EXCEPTION 'Presentation rewritten';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Identidad comercial inmutable.' THEN RAISE; END IF; END;
END $$;
SET LOCAL ROLE authenticated;
DO $$ DECLARE p jsonb;c jsonb; n jsonb; BEGIN
 SELECT x.p,x.c INTO p,c FROM catalog_ctx x;
 IF public.apply_catalog_product_creation(p)->>'idempotent' IS DISTINCT FROM 'true' OR public.apply_itemized_purchase(c)->>'idempotent' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'Historical replay failed'; END IF;
 n:=jsonb_set(jsonb_set(jsonb_set(jsonb_set(jsonb_set(c,'{opId}',to_jsonb(gen_random_uuid())),'{payload,purchase,opId}',to_jsonb(gen_random_uuid())),'{payload,purchase,payload,entryId}',to_jsonb(gen_random_uuid())),'{payload,purchase,payload,debitLineId}',to_jsonb(gen_random_uuid())),'{payload,purchase,payload,creditLineId}',to_jsonb(gen_random_uuid()));
 BEGIN
  PERFORM public.apply_itemized_purchase(n);
  RAISE EXCEPTION 'Archived product selected';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Producto activo no disponible.' THEN RAISE; END IF; END;
 PERFORM set_config('request.jwt.claim.sub','ffffffff-2222-4222-8222-ffffffffffff',true);
 BEGIN
  PERFORM public.apply_catalog_product_creation(p);
  RAISE EXCEPTION 'Foreign actor accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
DO $$ DECLARE w uuid:='10000000-0000-4000-8000-000000000001'; BEGIN
 IF (SELECT count(*) FROM public.catalog_products WHERE workspace_id=w)<>1 OR (SELECT count(*) FROM public.journal_entries WHERE workspace_id=w)<>1 OR (SELECT count(*) FROM public.sync_operations WHERE workspace_id=w)<>4
 OR (SELECT count(*) FROM public.expense_detail_items WHERE workspace_id=w)<>2 OR (SELECT sum(net_cents) FROM public.expense_detail_items WHERE workspace_id=w)<>120000
 OR NOT EXISTS(SELECT 1 FROM public.expense_detail_items WHERE workspace_id=w AND catalog_product_id='10000000-0000-4000-8000-000000000301' AND catalog_snapshot=$f${"productId":"10000000-0000-4000-8000-000000000301","name":"Cemento gris","brand":"Marca de prueba","kind":"product","presentation":{"quantity":"50","unit":"kg"}}$f$::jsonb)
 OR NOT EXISTS(SELECT 1 FROM public.catalog_products WHERE workspace_id=w AND id='10000000-0000-4000-8000-000000000301' AND name='Cemento renombrado' AND is_archived AND presentation_quantity='50')
 THEN RAISE EXCEPTION 'Catalog snapshot/ledger mismatch'; END IF;
END $$;
ROLLBACK;
\echo PASS NUBE-02-C1b: catalog creation, immutable historical snapshot, active selection, rollback, replay and exact spend
