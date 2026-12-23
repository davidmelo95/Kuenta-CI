-- NUBE-02-C1e: one-time historical analytical enrichment; never post money.
-- Internal helper stays ungranted. Ordinary detail RPC retains its old guard.
CREATE OR REPLACE FUNCTION public.attach_historical_detail_internal(p_workspace uuid,p_entry uuid,p_items jsonb)
RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE currency_code text; total bigint; actual numeric; row jsonb; n integer:=0;
BEGIN
 IF NOT public.is_workspace_member(p_workspace,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Detalle no autorizado.' USING ERRCODE='42501'; END IF;
 SELECT currency INTO currency_code FROM public.workspaces WHERE id=p_workspace FOR UPDATE;
 IF NOT FOUND OR NOT public.is_workspace_member(p_workspace,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Detalle no autorizado.' USING ERRCODE='42501'; END IF;
 total:=public.ordinary_expense_evidence(p_workspace,p_entry,'expense',currency_code);
 IF NOT EXISTS(SELECT 1 FROM public.commercial_refund_links WHERE workspace_id=p_workspace AND purchase_entry_id=p_entry) THEN RAISE EXCEPTION 'No existe historial de devoluciones.'; END IF;
 IF p_items IS NULL OR jsonb_typeof(p_items)<>'array' THEN RAISE EXCEPTION 'Desglose inválido.'; END IF;
 IF jsonb_array_length(p_items) NOT BETWEEN 1 AND 1000 OR octet_length(p_items::text)>2000000 THEN RAISE EXCEPTION 'Desglose inválido.'; END IF;
 INSERT INTO public.expense_detail_headers VALUES(p_workspace,p_entry,total,currency_code,auth.uid(),clock_timestamp());
 FOR row IN SELECT value FROM jsonb_array_elements(p_items) LOOP
  n:=n+1;
  IF jsonb_typeof(row)<>'object' THEN RAISE EXCEPTION 'Artículo inválido.'; END IF;
  IF EXISTS(SELECT 1 FROM jsonb_object_keys(row) k WHERE k NOT IN('id','description','quantity','unit','categoryId','grossCents','discountCents','taxCents','netCents','catalogSnapshot'))
  OR EXISTS(SELECT 1 FROM unnest(ARRAY['id','description','quantity','unit','grossCents','discountCents','taxCents','netCents']) k WHERE jsonb_typeof(row->k) IS DISTINCT FROM 'string')
  OR (row->>'id') COLLATE "C" !~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,159}$'
  OR EXISTS(SELECT 1 FROM unnest(ARRAY['grossCents','discountCents','taxCents','netCents']) k WHERE row->>k !~ '^(0|[1-9][0-9]{0,18})$' OR (row->>k)::numeric>9223372036854775807)
  OR EXISTS(SELECT 1 FROM unnest(ARRAY['description','unit']) k WHERE char_length(row->>k) NOT BETWEEN 1 AND (CASE WHEN k='unit' THEN 32 ELSE 300 END) OR row->>k<>btrim(row->>k) OR (row->>k) COLLATE "C" ~ '[[:cntrl:]]')
  OR row->>'quantity' !~ '^[0-9]{1,12}(\.[0-9]{1,6})?$' OR row->>'quantity' !~ '[1-9]'
  OR (row->>'discountCents')::numeric>(row->>'grossCents')::numeric OR (row->>'grossCents')::numeric-(row->>'discountCents')::numeric+(row->>'taxCents')::numeric<>(row->>'netCents')::numeric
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
REVOKE ALL ON FUNCTION public.attach_historical_detail_internal(uuid,uuid,jsonb) FROM PUBLIC,anon,authenticated;



CREATE TABLE public.historical_detail_receipts (
 workspace_id uuid NOT NULL,op_id uuid NOT NULL,purchase_entry_id uuid NOT NULL,
 actor_user_id uuid NOT NULL REFERENCES auth.users(id),device_id uuid NOT NULL REFERENCES public.user_devices(id),
 fingerprint text NOT NULL CHECK(fingerprint ~ '^[0-9a-f]{64}$'),
 purchase_revision bigint NOT NULL CHECK(purchase_revision>1),
 historical_refund_ids uuid[] NOT NULL CHECK(cardinality(historical_refund_ids)>0),
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(workspace_id,op_id),UNIQUE(workspace_id,purchase_entry_id),
 FOREIGN KEY(workspace_id,op_id) REFERENCES public.sync_operations(workspace_id,op_id),
 FOREIGN KEY(workspace_id,purchase_entry_id) REFERENCES public.expense_detail_headers(workspace_id,entry_id)
);
ALTER TABLE public.historical_detail_receipts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.historical_detail_receipts FROM PUBLIC,anon,authenticated;
CREATE TRIGGER immutable_historical_detail_receipt BEFORE UPDATE OR DELETE ON public.historical_detail_receipts FOR EACH ROW EXECUTE FUNCTION public.prevent_allocation_history_change();
CREATE FUNCTION public.apply_historical_refund_detail(c jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid:=auth.uid();w uuid;d uuid;op uuid;pid uuid;rid uuid;p jsonb;r jsonb;i jsonb;k text;v text;
 expected bigint;revised bigint;fp text;prior public.historical_detail_receipts%ROWTYPE;purchase public.journal_entries%ROWTYPE;
 history_ids uuid[];provided_ids uuid[]:=ARRAY[]::uuid[];item_ids text[];amount bigint;cap bigint;allocated numeric;
 link public.commercial_refund_links%ROWTYPE;
 uuid_pattern text:='^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$';
BEGIN
 IF jsonb_typeof(c) IS DISTINCT FROM 'object' OR octet_length(c::text)>2000000 THEN RAISE EXCEPTION 'Migración histórica inválida.'; END IF;
 IF (SELECT count(*) FROM jsonb_object_keys(c))<>9 OR NOT(c ?& ARRAY['protocolVersion','sourceSchemaVersion','workspaceId','deviceId','opId','baseVersion','createdAt','type','payload'])
 OR c->'protocolVersion' IS DISTINCT FROM '1'::jsonb OR c->'sourceSchemaVersion' IS DISTINCT FROM '32'::jsonb OR c->'type' IS DISTINCT FROM '"attach_historical_refund_detail"'::jsonb
 OR jsonb_typeof(c->'baseVersion') IS DISTINCT FROM 'string' OR c->>'baseVersion' !~ '^[1-9][0-9]{0,18}$' OR (c->>'baseVersion')::numeric>9223372036854775807 THEN RAISE EXCEPTION 'Migración histórica inválida.'; END IF;
 FOREACH k IN ARRAY ARRAY['workspaceId','deviceId','opId'] LOOP
  IF jsonb_typeof(c->k) IS DISTINCT FROM 'string' OR (c->>k) COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'UUID inválido.'; END IF;
 END LOOP;
 v:=c->>'createdAt';
 IF jsonb_typeof(c->'createdAt') IS DISTINCT FROM 'string' OR v !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}Z$' OR left(v,4)='0000' OR to_char(v::timestamptz AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')<>v THEN RAISE EXCEPTION 'Fecha inválida.'; END IF;
 w:=(c->>'workspaceId')::uuid;d:=(c->>'deviceId')::uuid;op:=(c->>'opId')::uuid;expected:=(c->>'baseVersion')::bigint;p:=c->'payload';
 IF jsonb_typeof(p) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Migración histórica inválida.'; END IF;
 IF (SELECT count(*) FROM jsonb_object_keys(p))<>3 OR NOT(p ?& ARRAY['purchaseEntryId','items','refunds']) OR jsonb_typeof(p->'purchaseEntryId') IS DISTINCT FROM 'string' OR (p->>'purchaseEntryId') COLLATE "C" !~ uuid_pattern OR jsonb_typeof(p->'items') IS DISTINCT FROM 'array' OR jsonb_typeof(p->'refunds') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Migración histórica inválida.'; END IF;
 IF jsonb_array_length(p->'items') NOT BETWEEN 1 AND 1000 OR jsonb_array_length(p->'refunds') NOT BETWEEN 1 AND 1000 THEN RAISE EXCEPTION 'Migración histórica inválida.'; END IF;
 pid:=(p->>'purchaseEntryId')::uuid;
 IF actor IS NULL OR NOT public.is_workspace_member(w,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Detalle no autorizado.' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.workspaces WHERE id=w AND currency='MXN' FOR UPDATE;
 IF NOT FOUND OR NOT public.is_workspace_member(w,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Detalle no autorizado.' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.user_devices WHERE id=d AND user_id=actor AND revoked_at IS NULL FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Detalle no autorizado.' USING ERRCODE='42501'; END IF;
 fp:=encode(sha256(convert_to(jsonb_build_object('actor',actor,'command',jsonb_set(jsonb_set(c,'{protocolVersion}','1'::jsonb),'{sourceSchemaVersion}','32'::jsonb))::text,'UTF8')),'hex');
 SELECT * INTO prior FROM public.historical_detail_receipts WHERE workspace_id=w AND op_id=op;
 IF FOUND THEN
  IF prior.actor_user_id<>actor OR prior.device_id<>d OR prior.fingerprint<>fp THEN RAISE EXCEPTION 'Conflicto de operación.' USING ERRCODE='23505'; END IF;
  RETURN jsonb_build_object('ok',true,'idempotent',true,'opId',op,'purchaseEntryId',prior.purchase_entry_id,'purchaseRevision',prior.purchase_revision::text);
 END IF;
 IF EXISTS(SELECT 1 FROM public.sync_operations WHERE workspace_id=w AND op_id=op) OR EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=w AND op_id=op) THEN RAISE EXCEPTION 'Conflicto de operación.' USING ERRCODE='23505'; END IF;
 SELECT e.* INTO purchase FROM public.journal_entries e JOIN public.ordinary_ledger_receipts o ON o.workspace_id=e.workspace_id AND o.entry_id=e.id WHERE e.workspace_id=w AND e.id=pid FOR UPDATE OF e;
 IF NOT FOUND OR purchase.operation_type<>'expense' OR purchase.status NOT IN('posted','reconciled') OR EXISTS(SELECT 1 FROM public.expense_detail_headers WHERE workspace_id=w AND entry_id=pid)
 OR EXISTS(SELECT 1 FROM public.purchase_attribution_revisions WHERE workspace_id=w AND entry_id=pid) THEN RAISE EXCEPTION 'Compra requiere contrato auxiliar o no está disponible.'; END IF;
 IF purchase.refund_revision<>expected THEN RAISE EXCEPTION 'Revisión de compra desactualizada.' USING ERRCODE='40001'; END IF;
 SELECT array_agg(l.refund_entry_id ORDER BY l.refund_entry_id) INTO history_ids FROM public.commercial_refund_links l WHERE l.workspace_id=w AND l.purchase_entry_id=pid;
 IF history_ids IS NULL OR cardinality(history_ids)<>jsonb_array_length(p->'refunds') THEN RAISE EXCEPTION 'Distribuye todas las devoluciones históricas.'; END IF;
 IF EXISTS(SELECT 1 FROM public.commercial_refund_items WHERE workspace_id=w AND purchase_entry_id=pid)
 OR EXISTS(SELECT 1 FROM public.commercial_refund_links l JOIN public.journal_entries e ON e.workspace_id=l.workspace_id AND e.id=l.refund_entry_id WHERE l.workspace_id=w AND l.purchase_entry_id=pid AND (e.status NOT IN('posted','reconciled','reversed') OR NOT EXISTS(SELECT 1 FROM public.cloud_command_receipts cr WHERE cr.workspace_id=w AND cr.entry_id=l.refund_entry_id))) THEN RAISE EXCEPTION 'Historial requiere contrato auxiliar.'; END IF;
 PERFORM public.attach_historical_detail_internal(w,pid,p->'items');
 FOR r IN SELECT value FROM jsonb_array_elements(p->'refunds') LOOP
  IF jsonb_typeof(r) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Distribución histórica inválida.'; END IF;
  IF (SELECT count(*) FROM jsonb_object_keys(r))<>2 OR jsonb_typeof(r->'refundEntryId') IS DISTINCT FROM 'string' OR (r->>'refundEntryId') COLLATE "C" !~ uuid_pattern OR jsonb_typeof(r->'items') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Distribución histórica inválida.'; END IF;
  rid:=(r->>'refundEntryId')::uuid;
  IF rid=ANY(provided_ids) OR NOT(rid=ANY(history_ids)) OR jsonb_array_length(r->'items') NOT BETWEEN 1 AND 1000 THEN RAISE EXCEPTION 'Distribución histórica inválida.'; END IF;
  provided_ids:=array_append(provided_ids,rid);item_ids:=ARRAY[]::text[];allocated:=0;
  SELECT * INTO link FROM public.commercial_refund_links WHERE workspace_id=w AND purchase_entry_id=pid AND refund_entry_id=rid;
  FOR i IN SELECT value FROM jsonb_array_elements(r->'items') LOOP
   IF jsonb_typeof(i) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Distribución histórica inválida.'; END IF;
   IF (SELECT count(*) FROM jsonb_object_keys(i))<>2 OR jsonb_typeof(i->'itemId') IS DISTINCT FROM 'string' OR (i->>'itemId') COLLATE "C" !~ '^[A-Za-z0-9][A-Za-z0-9._:-]{0,159}$'
   OR jsonb_typeof(i->'amountCents') IS DISTINCT FROM 'string' OR i->>'amountCents' !~ '^[1-9][0-9]{0,18}$' OR (i->>'amountCents')::numeric>9223372036854775807 OR i->>'itemId'=ANY(item_ids) THEN RAISE EXCEPTION 'Distribución histórica inválida.'; END IF;
   item_ids:=array_append(item_ids,i->>'itemId');amount:=(i->>'amountCents')::bigint;
   SELECT net_cents INTO cap FROM public.expense_detail_items WHERE workspace_id=w AND entry_id=pid AND item_id=i->>'itemId';
   IF NOT FOUND OR amount>cap THEN RAISE EXCEPTION 'Importe histórico incompatible.'; END IF;
   INSERT INTO public.commercial_refund_items(workspace_id,refund_entry_id,purchase_entry_id,item_id,amount_cents) VALUES(w,rid,pid,i->>'itemId',amount);
   allocated:=allocated+amount;
  END LOOP;
  IF allocated<>link.amount_cents THEN RAISE EXCEPTION 'Distribución no cuadra con devolución.'; END IF;
 END LOOP;
 IF EXISTS(SELECT 1 FROM public.commercial_refund_items i JOIN public.journal_entries e ON e.workspace_id=i.workspace_id AND e.id=i.refund_entry_id JOIN public.expense_detail_items it ON it.workspace_id=i.workspace_id AND it.entry_id=i.purchase_entry_id AND it.item_id=i.item_id WHERE i.workspace_id=w AND i.purchase_entry_id=pid AND e.status IN('posted','reconciled') GROUP BY i.item_id,it.net_cents HAVING sum(i.amount_cents)>it.net_cents) THEN RAISE EXCEPTION 'Devoluciones vigentes exceden artículo.'; END IF;
 SELECT refund_revision INTO revised FROM public.journal_entries WHERE workspace_id=w AND id=pid;
 IF revised<>expected+1 THEN RAISE EXCEPTION 'Revisión resultante incompatible.'; END IF;
 INSERT INTO public.sync_operations(workspace_id,op_id,actor_user_id,command_type,base_version,status,result_entry_id,command_fingerprint) VALUES(w,op,actor,'attach_historical_refund_detail',expected,'applied',pid,fp);
 INSERT INTO public.change_feed(workspace_id,entity_table,entity_id,action,actor_user_id) SELECT w,'journal_entries',x,'update',actor FROM unnest(array_append(history_ids,pid)) x;
 INSERT INTO public.audit_events(workspace_id,actor_user_id,event_type,metadata) VALUES(w,actor,'historical_refund_detail_attached',jsonb_build_object('purchase_entry_id',pid,'refund_ids',history_ids,'op_id',op,'device_id',d));
 INSERT INTO public.historical_detail_receipts(workspace_id,op_id,purchase_entry_id,actor_user_id,device_id,fingerprint,purchase_revision,historical_refund_ids) VALUES(w,op,pid,actor,d,fp,revised,history_ids);
 RETURN jsonb_build_object('ok',true,'idempotent',false,'opId',op,'purchaseEntryId',pid,'purchaseRevision',revised::text);
END $$;
REVOKE ALL ON FUNCTION public.apply_historical_refund_detail(jsonb) FROM PUBLIC,anon,authenticated;
