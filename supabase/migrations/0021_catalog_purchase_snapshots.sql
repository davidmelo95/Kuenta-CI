-- NUBE-02-C1b: standalone product identity and immutable purchase snapshots.
-- Families, merchant identifiers, source and classification need separate codecs.
CREATE TABLE public.catalog_products (
 workspace_id uuid NOT NULL REFERENCES public.workspaces(id),
 id uuid NOT NULL, name text NOT NULL, brand text, kind text NOT NULL CHECK(kind IN('product','service')),
 presentation_quantity text,presentation_unit text,
 is_archived boolean NOT NULL DEFAULT false,
 creation_op_id uuid NOT NULL,actor_user_id uuid NOT NULL REFERENCES auth.users(id),device_id uuid NOT NULL REFERENCES public.user_devices(id),
 creation_fingerprint text NOT NULL CHECK(creation_fingerprint ~ '^[0-9a-f]{64}$'),
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(workspace_id,id),UNIQUE(workspace_id,creation_op_id),
 FOREIGN KEY(workspace_id,creation_op_id) REFERENCES public.sync_operations(workspace_id,op_id),
 CHECK((presentation_quantity IS NULL)=(presentation_unit IS NULL)),
 CHECK(presentation_quantity IS NULL OR (kind='product' AND presentation_quantity ~ '^[0-9]{1,12}(\.[0-9]{1,6})?$' AND presentation_quantity ~ '[1-9]' AND presentation_unit IN('pza','kg','g','L','ml')))
);
ALTER TABLE public.catalog_products ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.catalog_products FROM PUBLIC,anon,authenticated;
CREATE FUNCTION public.guard_catalog_product_identity() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog,pg_temp AS $$
BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'No se elimina identidad comercial.'; END IF;
 IF (NEW.workspace_id,NEW.id,NEW.brand,NEW.kind,NEW.presentation_quantity,NEW.presentation_unit,NEW.creation_op_id,NEW.actor_user_id,NEW.device_id,NEW.creation_fingerprint,NEW.created_at) IS DISTINCT FROM
 (OLD.workspace_id,OLD.id,OLD.brand,OLD.kind,OLD.presentation_quantity,OLD.presentation_unit,OLD.creation_op_id,OLD.actor_user_id,OLD.device_id,OLD.creation_fingerprint,OLD.created_at) THEN RAISE EXCEPTION 'Identidad comercial inmutable.'; END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER trg_catalog_product_identity BEFORE UPDATE OR DELETE ON public.catalog_products FOR EACH ROW EXECUTE FUNCTION public.guard_catalog_product_identity();
REVOKE ALL ON FUNCTION public.guard_catalog_product_identity() FROM PUBLIC,anon,authenticated;

CREATE FUNCTION public.validate_catalog_snapshot(s jsonb) RETURNS void
LANGUAGE plpgsql IMMUTABLE SET search_path=pg_catalog,pg_temp AS $$
DECLARE k text; v text; p jsonb;
BEGIN
 IF jsonb_typeof(s) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Ficha comercial inválida.'; END IF;
 IF NOT(s ?& ARRAY['productId','name','kind']) OR EXISTS(SELECT 1 FROM jsonb_object_keys(s) k2 WHERE k2 NOT IN('productId','name','brand','kind','presentation'))
 OR jsonb_typeof(s->'productId') IS DISTINCT FROM 'string' OR (s->>'productId') COLLATE "C" !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$'
 OR jsonb_typeof(s->'kind') IS DISTINCT FROM 'string' OR s->>'kind' NOT IN('product','service') THEN RAISE EXCEPTION 'Ficha comercial inválida.'; END IF;
 FOREACH k IN ARRAY ARRAY['name','brand'] LOOP
  IF k='brand' AND NOT(s?k) THEN CONTINUE; END IF;
  v:=s->>k;
  IF jsonb_typeof(s->k) IS DISTINCT FROM 'string' OR char_length(v) NOT BETWEEN 1 AND (CASE WHEN k='name' THEN 160 ELSE 100 END) OR v<>btrim(v) OR v COLLATE "C" ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Ficha comercial inválida.'; END IF;
 END LOOP;
 IF s?'presentation' THEN
  p:=s->'presentation';
  IF jsonb_typeof(p) IS DISTINCT FROM 'object' OR s->>'kind'<>'product' THEN RAISE EXCEPTION 'Presentación inválida.'; END IF;
  IF (SELECT count(*) FROM jsonb_object_keys(p))<>2 OR jsonb_typeof(p->'quantity') IS DISTINCT FROM 'string' OR p->>'quantity' !~ '^[0-9]{1,12}(\.[0-9]{1,6})?$' OR p->>'quantity' !~ '[1-9]' OR jsonb_typeof(p->'unit') IS DISTINCT FROM 'string' OR p->>'unit' NOT IN('pza','kg','g','L','ml') THEN RAISE EXCEPTION 'Presentación inválida.'; END IF;
 END IF;
END $$;
REVOKE ALL ON FUNCTION public.validate_catalog_snapshot(jsonb) FROM PUBLIC,anon,authenticated;

CREATE FUNCTION public.apply_catalog_product_creation(c jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid:=auth.uid(); w uuid; d uuid; op uuid; pid uuid; p jsonb; k text; v text; fp text; prior public.catalog_products%ROWTYPE;
BEGIN
 IF jsonb_typeof(c) IS DISTINCT FROM 'object' OR octet_length(c::text)>20000 THEN RAISE EXCEPTION 'Alta comercial inválida.'; END IF;
 IF (SELECT count(*) FROM jsonb_object_keys(c))<>9 OR NOT(c ?& ARRAY['protocolVersion','sourceSchemaVersion','workspaceId','deviceId','opId','baseVersion','createdAt','type','payload'])
 OR c->'protocolVersion' IS DISTINCT FROM '1'::jsonb OR c->'sourceSchemaVersion' IS DISTINCT FROM '32'::jsonb OR c->'baseVersion' IS DISTINCT FROM '"0"'::jsonb OR c->'type' IS DISTINCT FROM '"create_catalog_product"'::jsonb THEN RAISE EXCEPTION 'Alta comercial inválida.'; END IF;
 FOREACH k IN ARRAY ARRAY['workspaceId','deviceId','opId'] LOOP
  IF jsonb_typeof(c->k) IS DISTINCT FROM 'string' OR (c->>k) COLLATE "C" !~ '^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$' THEN RAISE EXCEPTION 'UUID inválido.'; END IF;
 END LOOP;
 v:=c->>'createdAt';
 IF jsonb_typeof(c->'createdAt') IS DISTINCT FROM 'string' OR v !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}Z$' OR left(v,4)='0000' OR to_char(v::timestamptz AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')<>v THEN RAISE EXCEPTION 'Fecha inválida.'; END IF;
 w:=(c->>'workspaceId')::uuid;d:=(c->>'deviceId')::uuid;op:=(c->>'opId')::uuid;p:=c->'payload';
 PERFORM public.validate_catalog_snapshot(p);pid:=(p->>'productId')::uuid;
 IF actor IS NULL OR NOT public.is_workspace_member(w,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Producto no autorizado.' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.workspaces WHERE id=w FOR UPDATE;
 IF NOT FOUND OR NOT public.is_workspace_member(w,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Producto no autorizado.' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.user_devices WHERE id=d AND user_id=actor AND revoked_at IS NULL FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Producto no autorizado.' USING ERRCODE='42501'; END IF;
 fp:=encode(sha256(convert_to(jsonb_build_object('actor',actor,'command',jsonb_set(jsonb_set(c,'{protocolVersion}','1'::jsonb),'{sourceSchemaVersion}','32'::jsonb))::text,'UTF8')),'hex');
 SELECT * INTO prior FROM public.catalog_products WHERE workspace_id=w AND creation_op_id=op;
 IF FOUND THEN
  IF prior.actor_user_id<>actor OR prior.device_id<>d OR prior.creation_fingerprint<>fp THEN RAISE EXCEPTION 'Conflicto de operación.' USING ERRCODE='23505'; END IF;
  RETURN jsonb_build_object('ok',true,'idempotent',true,'opId',op,'productId',prior.id);
 END IF;
 IF EXISTS(SELECT 1 FROM public.sync_operations WHERE workspace_id=w AND op_id=op) OR EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=w AND op_id=op) OR EXISTS(SELECT 1 FROM public.catalog_products WHERE workspace_id=w AND id=pid) THEN RAISE EXCEPTION 'Conflicto de operación.' USING ERRCODE='23505'; END IF;
 INSERT INTO public.sync_operations(workspace_id,op_id,actor_user_id,command_type,base_version,status,command_fingerprint) VALUES(w,op,actor,'create_catalog_product',0,'applied',fp);
 INSERT INTO public.catalog_products(workspace_id,id,name,brand,kind,presentation_quantity,presentation_unit,creation_op_id,actor_user_id,device_id,creation_fingerprint)
 VALUES(w,pid,p->>'name',p->>'brand',p->>'kind',p->'presentation'->>'quantity',p->'presentation'->>'unit',op,actor,d,fp);
 INSERT INTO public.change_feed(workspace_id,entity_table,entity_id,action,actor_user_id) VALUES(w,'catalog_products',pid,'insert',actor);
 INSERT INTO public.audit_events(workspace_id,actor_user_id,event_type,metadata) VALUES(w,actor,'catalog_product_created',jsonb_build_object('product_id',pid,'op_id',op,'device_id',d));
 RETURN jsonb_build_object('ok',true,'idempotent',false,'opId',op,'productId',pid);
END $$;
REVOKE ALL ON FUNCTION public.apply_catalog_product_creation(jsonb) FROM PUBLIC,anon,authenticated;
ALTER TABLE public.expense_detail_items ADD COLUMN catalog_product_id uuid, ADD COLUMN catalog_snapshot jsonb;
ALTER TABLE public.expense_detail_items ADD CONSTRAINT item_catalog_product_same_space FOREIGN KEY(workspace_id,catalog_product_id) REFERENCES public.catalog_products(workspace_id,id);
ALTER TABLE public.expense_detail_items ADD CONSTRAINT item_catalog_snapshot_pair CHECK((catalog_product_id IS NULL)=(catalog_snapshot IS NULL));
CREATE FUNCTION public.guard_item_catalog_snapshot() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE p public.catalog_products%ROWTYPE; expected jsonb;
BEGIN
 IF NEW.catalog_snapshot IS NULL AND NEW.catalog_product_id IS NULL THEN RETURN NEW; END IF;
 PERFORM public.validate_catalog_snapshot(NEW.catalog_snapshot);
 IF NEW.catalog_product_id IS DISTINCT FROM (NEW.catalog_snapshot->>'productId')::uuid THEN RAISE EXCEPTION 'Identidad comercial incompatible.'; END IF;
 SELECT * INTO p FROM public.catalog_products WHERE workspace_id=NEW.workspace_id AND id=NEW.catalog_product_id AND NOT is_archived FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Producto activo no disponible.'; END IF;
 expected:=jsonb_strip_nulls(jsonb_build_object('productId',p.id,'name',p.name,'brand',p.brand,'kind',p.kind,'presentation',CASE WHEN p.presentation_quantity IS NULL THEN NULL ELSE jsonb_build_object('quantity',p.presentation_quantity,'unit',p.presentation_unit) END));
 IF NEW.catalog_snapshot IS DISTINCT FROM expected THEN RAISE EXCEPTION 'Ficha comercial cambió; selecciona nuevamente.'; END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER trg_item_catalog_snapshot BEFORE INSERT ON public.expense_detail_items FOR EACH ROW EXECUTE FUNCTION public.guard_item_catalog_snapshot();
REVOKE ALL ON FUNCTION public.guard_item_catalog_snapshot() FROM PUBLIC,anon,authenticated;
CREATE OR REPLACE FUNCTION public.attach_expense_detail(p_workspace uuid,p_entry uuid,p_items jsonb)
RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE currency_code text; total bigint; actual numeric; row jsonb; n integer:=0;
BEGIN
 IF NOT public.is_workspace_member(p_workspace,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Detalle no autorizado.' USING ERRCODE='42501'; END IF;
 SELECT currency INTO currency_code FROM public.workspaces WHERE id=p_workspace FOR UPDATE;
 IF NOT FOUND OR NOT public.is_workspace_member(p_workspace,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Detalle no autorizado.' USING ERRCODE='42501'; END IF;
 total:=public.ordinary_expense_evidence(p_workspace,p_entry,'expense',currency_code);
 IF EXISTS(SELECT 1 FROM public.commercial_refund_links WHERE workspace_id=p_workspace AND purchase_entry_id=p_entry) THEN RAISE EXCEPTION 'Desglose posterior a devolución requiere migración histórica.'; END IF;
 IF p_items IS NULL OR jsonb_typeof(p_items)<>'array' THEN RAISE EXCEPTION 'Desglose inválido.'; END IF;
 IF jsonb_array_length(p_items) NOT BETWEEN 1 AND 1000 OR octet_length(p_items::text)>2000000 THEN RAISE EXCEPTION 'Desglose inválido.'; END IF;
 INSERT INTO public.expense_detail_headers VALUES(p_workspace,p_entry,total,currency_code,auth.uid(),clock_timestamp());
 FOR row IN SELECT value FROM jsonb_array_elements(p_items) LOOP
  n:=n+1;
  IF jsonb_typeof(row)<>'object' THEN RAISE EXCEPTION 'Artículo inválido.'; END IF;
  IF EXISTS(SELECT 1 FROM jsonb_object_keys(row) k WHERE k NOT IN('id','description','quantity','unit','categoryId','grossCents','discountCents','taxCents','netCents','catalogSnapshot'))
  OR EXISTS(SELECT 1 FROM unnest(ARRAY['id','description','quantity','unit','grossCents','discountCents','taxCents','netCents']) k WHERE jsonb_typeof(row->k) IS DISTINCT FROM 'string')
  OR EXISTS(SELECT 1 FROM unnest(ARRAY['grossCents','discountCents','taxCents','netCents']) k WHERE row->>k !~ '^[0-9]{1,19}$')
  OR (row?'categoryId' AND (jsonb_typeof(row->'categoryId') IS DISTINCT FROM 'string' OR NOT EXISTS(SELECT 1 FROM public.categories WHERE workspace_id=p_workspace AND id=(row->>'categoryId')::uuid AND flow='expense' AND NOT is_archived)))
  THEN RAISE EXCEPTION 'Artículo inválido.'; END IF;
  INSERT INTO public.expense_detail_items(workspace_id,entry_id,item_id,position,description,quantity,unit,category_id,gross_cents,discount_cents,tax_cents,net_cents,catalog_product_id,catalog_snapshot)
  VALUES(p_workspace,p_entry,row->>'id',n,row->>'description',row->>'quantity',row->>'unit',(row->>'categoryId')::uuid,
   (row->>'grossCents')::bigint,(row->>'discountCents')::bigint,(row->>'taxCents')::bigint,(row->>'netCents')::bigint,(row->'catalogSnapshot'->>'productId')::uuid,row->'catalogSnapshot');
 END LOOP;
 SELECT sum(net_cents) INTO actual FROM public.expense_detail_items WHERE workspace_id=p_workspace AND entry_id=p_entry;
 IF actual IS DISTINCT FROM total::numeric THEN RAISE EXCEPTION 'Desglose no cuadra con gasto.'; END IF;
 RETURN total;
END $$;
REVOKE ALL ON FUNCTION public.attach_expense_detail(uuid,uuid,jsonb) FROM PUBLIC,anon,authenticated;


CREATE OR REPLACE FUNCTION public.apply_itemized_purchase(c jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid:=auth.uid();w uuid;d uuid;op uuid;pop uuid;eid uuid;p jsonb;purchase jsonb;items jsonb;item jsonb;k text;v text;
 fp text;answer jsonb;prior public.itemized_purchase_receipts%ROWTYPE;item_ids text[]:=ARRAY[]::text[];
 uuid_pattern text:='^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$';
BEGIN
 IF jsonb_typeof(c) IS DISTINCT FROM 'object' OR octet_length(c::text)>2000000 THEN RAISE EXCEPTION 'Compra desglosada inválida.'; END IF;
 IF (SELECT count(*) FROM jsonb_object_keys(c))<>9 OR NOT(c ?& ARRAY['protocolVersion','sourceSchemaVersion','workspaceId','deviceId','opId','baseVersion','createdAt','type','payload'])
 OR c->'protocolVersion' IS DISTINCT FROM '1'::jsonb OR c->'sourceSchemaVersion' IS DISTINCT FROM '32'::jsonb OR c->'baseVersion' IS DISTINCT FROM '"0"'::jsonb OR c->'type' IS DISTINCT FROM '"itemized_expense"'::jsonb THEN RAISE EXCEPTION 'Compra desglosada inválida.'; END IF;
 FOREACH k IN ARRAY ARRAY['workspaceId','deviceId','opId'] LOOP
  IF jsonb_typeof(c->k) IS DISTINCT FROM 'string' OR (c->>k) COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'UUID inválido.'; END IF;
 END LOOP;
 v:=c->>'createdAt';
 IF jsonb_typeof(c->'createdAt') IS DISTINCT FROM 'string' OR v !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}Z$' OR left(v,4)='0000' OR to_char(v::timestamptz AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')<>v THEN RAISE EXCEPTION 'Fecha inválida.'; END IF;
 w:=(c->>'workspaceId')::uuid;d:=(c->>'deviceId')::uuid;op:=(c->>'opId')::uuid;p:=c->'payload';
 IF jsonb_typeof(p) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Compra desglosada inválida.'; END IF;
 IF (SELECT count(*) FROM jsonb_object_keys(p))<>2 OR NOT(p ?& ARRAY['purchase','items']) THEN RAISE EXCEPTION 'Compra desglosada inválida.'; END IF;
 purchase:=p->'purchase';items:=p->'items';
 IF jsonb_typeof(purchase) IS DISTINCT FROM 'object' OR purchase->'type' IS DISTINCT FROM '"expense"'::jsonb OR purchase->'workspaceId' IS DISTINCT FROM c->'workspaceId' OR purchase->'deviceId' IS DISTINCT FROM c->'deviceId' OR purchase->'protocolVersion' IS DISTINCT FROM c->'protocolVersion' OR purchase->'sourceSchemaVersion' IS DISTINCT FROM c->'sourceSchemaVersion' OR purchase->'baseVersion' IS DISTINCT FROM '"0"'::jsonb OR jsonb_typeof(purchase->'opId') IS DISTINCT FROM 'string' OR (purchase->>'opId') COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'Compra incompatible.'; END IF;
 pop:=(purchase->>'opId')::uuid;
 IF pop=op OR jsonb_typeof(items) IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Compra incompatible.'; END IF;
 IF jsonb_array_length(items) NOT BETWEEN 1 AND 1000 THEN RAISE EXCEPTION 'Desglose inválido.'; END IF;
 FOR item IN SELECT value FROM jsonb_array_elements(items) LOOP
  IF jsonb_typeof(item) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Artículo inválido.'; END IF;
  IF NOT(item ?& ARRAY['id','description','quantity','unit','grossCents','discountCents','taxCents','netCents']) OR EXISTS(SELECT 1 FROM jsonb_object_keys(item) s WHERE s NOT IN('id','description','quantity','unit','categoryId','grossCents','discountCents','taxCents','netCents','catalogSnapshot')) THEN RAISE EXCEPTION 'Artículo inválido.'; END IF;
  IF jsonb_typeof(item->'id') IS DISTINCT FROM 'string' OR char_length(item->>'id') NOT BETWEEN 1 AND 160 OR (item->>'id') COLLATE "C" !~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,159}$' OR item->>'id'=ANY(item_ids) THEN RAISE EXCEPTION 'Identificador de artículo inválido.'; END IF;
  item_ids:=array_append(item_ids,item->>'id');
  FOREACH k IN ARRAY ARRAY['description','unit'] LOOP
   v:=item->>k;
   IF jsonb_typeof(item->k) IS DISTINCT FROM 'string' OR char_length(v) NOT BETWEEN 1 AND (CASE WHEN k='unit' THEN 32 ELSE 300 END) OR v<>btrim(v) OR v COLLATE "C" ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Artículo inválido.'; END IF;
  END LOOP;
  IF jsonb_typeof(item->'quantity') IS DISTINCT FROM 'string' OR item->>'quantity' !~ '^[0-9]{1,12}(\.[0-9]{1,6})?$' OR item->>'quantity' !~ '[1-9]' THEN RAISE EXCEPTION 'Cantidad inválida.'; END IF;
  FOREACH k IN ARRAY ARRAY['grossCents','discountCents','taxCents','netCents'] LOOP
   IF jsonb_typeof(item->k) IS DISTINCT FROM 'string' OR item->>k !~ '^(0|[1-9][0-9]{0,18})$' OR (item->>k)::numeric>9223372036854775807 THEN RAISE EXCEPTION 'Centavos inválidos.'; END IF;
  END LOOP;
  IF (item->>'discountCents')::numeric>(item->>'grossCents')::numeric OR (item->>'grossCents')::numeric-(item->>'discountCents')::numeric+(item->>'taxCents')::numeric<>(item->>'netCents')::numeric THEN RAISE EXCEPTION 'Importe de artículo incompatible.'; END IF;
  IF item?'categoryId' AND (jsonb_typeof(item->'categoryId') IS DISTINCT FROM 'string' OR (item->>'categoryId') COLLATE "C" !~ uuid_pattern) THEN RAISE EXCEPTION 'Categoría inválida.'; END IF;
 END LOOP;
 IF actor IS NULL OR NOT public.is_workspace_member(w,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Compra no autorizada.' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.workspaces WHERE id=w AND currency='MXN' FOR UPDATE;
 IF NOT FOUND OR NOT public.is_workspace_member(w,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Compra no autorizada.' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.user_devices WHERE id=d AND user_id=actor AND revoked_at IS NULL FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Compra no autorizada.' USING ERRCODE='42501'; END IF;
 fp:=encode(sha256(convert_to(jsonb_build_object('actor',actor,'command',jsonb_set(jsonb_set(jsonb_set(jsonb_set(c,'{protocolVersion}','1'::jsonb),'{sourceSchemaVersion}','32'::jsonb),'{payload,purchase,protocolVersion}','1'::jsonb),'{payload,purchase,sourceSchemaVersion}','32'::jsonb))::text,'UTF8')),'hex');
 SELECT * INTO prior FROM public.itemized_purchase_receipts WHERE workspace_id=w AND op_id=op;
 IF FOUND THEN
  IF prior.actor_user_id<>actor OR prior.device_id<>d OR prior.fingerprint<>fp THEN RAISE EXCEPTION 'Conflicto de operación.' USING ERRCODE='23505'; END IF;
  RETURN jsonb_build_object('ok',true,'idempotent',true,'opId',op,'entryId',prior.entry_id,'purchaseRevision','2');
 END IF;
 IF EXISTS(SELECT 1 FROM public.sync_operations WHERE workspace_id=w AND op_id IN(op,pop)) OR EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=w AND op_id IN(op,pop)) THEN RAISE EXCEPTION 'Conflicto de operación.' USING ERRCODE='23505'; END IF;
 answer:=public.apply_ordinary_ledger(purchase);
 IF answer->>'idempotent' IS DISTINCT FROM 'false' THEN RAISE EXCEPTION 'Compra previamente aplicada.'; END IF;
 eid:=(answer->>'entryId')::uuid;
 PERFORM public.attach_expense_detail(w,eid,items);
 -- Successful attach increments refund_revision from 1 to 2.
 IF NOT EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=w AND id=eid AND refund_revision=2) THEN RAISE EXCEPTION 'Revisión de compra inesperada.'; END IF;
 INSERT INTO public.sync_operations(workspace_id,op_id,actor_user_id,command_type,base_version,status,result_entry_id,command_fingerprint) VALUES(w,op,actor,'itemized_expense',0,'applied',eid,fp);
 INSERT INTO public.audit_events(workspace_id,actor_user_id,event_type,metadata) VALUES(w,actor,'itemized_expense_posted',jsonb_build_object('entry_id',eid,'op_id',op,'purchase_op_id',pop,'device_id',d));
 INSERT INTO public.itemized_purchase_receipts(workspace_id,op_id,purchase_op_id,entry_id,actor_user_id,device_id,fingerprint) VALUES(w,op,pop,eid,actor,d,fp);
 RETURN jsonb_build_object('ok',true,'idempotent',false,'opId',op,'entryId',eid,'purchaseRevision','2');
END $$;
REVOKE ALL ON FUNCTION public.apply_itemized_purchase(jsonb) FROM PUBLIC,anon,authenticated;

