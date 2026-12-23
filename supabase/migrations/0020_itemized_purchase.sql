-- NUBE-02-C1a: staged atomic expense and item detail.
-- No catalogue snapshot accepted until lossless catalogue contract exists.
CREATE TABLE public.itemized_purchase_receipts (
 workspace_id uuid NOT NULL,op_id uuid NOT NULL,purchase_op_id uuid NOT NULL,entry_id uuid NOT NULL,
 actor_user_id uuid NOT NULL REFERENCES auth.users(id),device_id uuid NOT NULL REFERENCES public.user_devices(id),
 fingerprint text NOT NULL CHECK(fingerprint ~ '^[0-9a-f]{64}$'),
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(workspace_id,op_id),UNIQUE(workspace_id,purchase_op_id),UNIQUE(workspace_id,entry_id),
 CHECK(op_id<>purchase_op_id),
 FOREIGN KEY(workspace_id,op_id) REFERENCES public.sync_operations(workspace_id,op_id),
 FOREIGN KEY(workspace_id,purchase_op_id) REFERENCES public.sync_operations(workspace_id,op_id),
 FOREIGN KEY(workspace_id,entry_id) REFERENCES public.expense_detail_headers(workspace_id,entry_id)
);
ALTER TABLE public.itemized_purchase_receipts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.itemized_purchase_receipts FROM PUBLIC,anon,authenticated;
CREATE TRIGGER immutable_itemized_receipt BEFORE UPDATE OR DELETE ON public.itemized_purchase_receipts
FOR EACH ROW EXECUTE FUNCTION public.prevent_allocation_history_change();
CREATE FUNCTION public.apply_itemized_purchase(c jsonb) RETURNS jsonb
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
  IF NOT(item ?& ARRAY['id','description','quantity','unit','grossCents','discountCents','taxCents','netCents']) OR EXISTS(SELECT 1 FROM jsonb_object_keys(item) s WHERE s NOT IN('id','description','quantity','unit','categoryId','grossCents','discountCents','taxCents','netCents')) THEN RAISE EXCEPTION 'Artículo inválido.'; END IF;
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
