-- NUBE-02-C1d: reverse a staged ordinary commercial refund, never erase it.
CREATE TABLE public.refund_reversal_receipts (
 workspace_id uuid NOT NULL,op_id uuid NOT NULL,refund_entry_id uuid NOT NULL,
 purchase_entry_id uuid NOT NULL,reversal_entry_id uuid NOT NULL,
 actor_user_id uuid NOT NULL REFERENCES auth.users(id),device_id uuid NOT NULL REFERENCES public.user_devices(id),
 fingerprint text NOT NULL CHECK(fingerprint ~ '^[0-9a-f]{64}$'),
 purchase_revision bigint NOT NULL CHECK(purchase_revision>1),
 amount_cents bigint NOT NULL CHECK(amount_cents>0),
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(workspace_id,op_id),UNIQUE(workspace_id,refund_entry_id),UNIQUE(workspace_id,reversal_entry_id),
 FOREIGN KEY(workspace_id,op_id) REFERENCES public.sync_operations(workspace_id,op_id),
 FOREIGN KEY(workspace_id,refund_entry_id,purchase_entry_id) REFERENCES public.commercial_refund_links(workspace_id,refund_entry_id,purchase_entry_id),
 FOREIGN KEY(workspace_id,reversal_entry_id) REFERENCES public.journal_entries(workspace_id,id)
);
ALTER TABLE public.refund_reversal_receipts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.refund_reversal_receipts FROM PUBLIC,anon,authenticated;
CREATE TRIGGER immutable_refund_reversal_receipt BEFORE UPDATE OR DELETE ON public.refund_reversal_receipts FOR EACH ROW EXECUTE FUNCTION public.prevent_allocation_history_change();

CREATE FUNCTION public.apply_refund_reversal(c jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid:=auth.uid(); w uuid; d uuid; op uuid; eid uuid; rid uuid; k text; v text; p jsonb; item jsonb;
 oi uuid; ri uuid; orig_ids uuid[]:=ARRAY[]::uuid[]; rev_ids uuid[]:=ARRAY[]::uuid[];
 expected bigint; revised bigint; fp text; credit public.journal_entries%ROWTYPE; purchase public.journal_entries%ROWTYPE;
 link public.commercial_refund_links%ROWTYPE; prior public.refund_reversal_receipts%ROWTYPE;
 uuid_pattern text:='^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$';
BEGIN
 IF jsonb_typeof(c) IS DISTINCT FROM 'object' OR octet_length(c::text)>20000 THEN RAISE EXCEPTION 'Reversión comercial inválida.'; END IF;
 IF (SELECT count(*) FROM jsonb_object_keys(c))<>9 OR NOT(c ?& ARRAY['protocolVersion','sourceSchemaVersion','workspaceId','deviceId','opId','baseVersion','createdAt','type','payload'])
 OR c->'protocolVersion' IS DISTINCT FROM '1'::jsonb OR c->'sourceSchemaVersion' IS DISTINCT FROM '32'::jsonb OR c->'type' IS DISTINCT FROM '"reverse_refund"'::jsonb
 OR jsonb_typeof(c->'baseVersion') IS DISTINCT FROM 'string' OR c->>'baseVersion' !~ '^[1-9][0-9]{0,18}$' OR (c->>'baseVersion')::numeric>9223372036854775807 THEN RAISE EXCEPTION 'Reversión comercial inválida.'; END IF;
 FOREACH k IN ARRAY ARRAY['workspaceId','deviceId','opId'] LOOP
  IF jsonb_typeof(c->k) IS DISTINCT FROM 'string' OR (c->>k) COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'UUID inválido.'; END IF;
 END LOOP;
 v:=c->>'createdAt';
 IF jsonb_typeof(c->'createdAt') IS DISTINCT FROM 'string' OR v !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}Z$' OR left(v,4)='0000' OR to_char(v::timestamptz AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')<>v THEN RAISE EXCEPTION 'Fecha inválida.'; END IF;
 w:=(c->>'workspaceId')::uuid;d:=(c->>'deviceId')::uuid;op:=(c->>'opId')::uuid;expected:=(c->>'baseVersion')::bigint;p:=c->'payload';
 IF jsonb_typeof(p) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Reversión comercial inválida.'; END IF;
 IF (SELECT count(*) FROM jsonb_object_keys(p))<>4 OR NOT(p ?& ARRAY['entryId','originalEntryId','reason','lines'])
 OR jsonb_typeof(p->'reason') IS DISTINCT FROM 'string' OR char_length(p->>'reason') NOT BETWEEN 1 AND 1000 OR p->>'reason'<>btrim(p->>'reason') OR (p->>'reason') COLLATE "C" ~ '[[:cntrl:]]'
 OR jsonb_typeof(p->'lines') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Reversión comercial inválida.'; END IF;
 FOREACH k IN ARRAY ARRAY['entryId','originalEntryId'] LOOP
  IF jsonb_typeof(p->k) IS DISTINCT FROM 'string' OR (p->>k) COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'UUID inválido.'; END IF;
 END LOOP;
 eid:=(p->>'entryId')::uuid;rid:=(p->>'originalEntryId')::uuid;
 IF eid=rid OR jsonb_array_length(p->'lines')<>2 THEN RAISE EXCEPTION 'Reversión comercial inválida.'; END IF;
 FOR item IN SELECT value FROM jsonb_array_elements(p->'lines') LOOP
  IF jsonb_typeof(item) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Partidas inválidas.'; END IF;
  IF (SELECT count(*) FROM jsonb_object_keys(item))<>2 OR jsonb_typeof(item->'originalLineId') IS DISTINCT FROM 'string' OR jsonb_typeof(item->'reversalLineId') IS DISTINCT FROM 'string' OR (item->>'originalLineId') COLLATE "C" !~ uuid_pattern OR (item->>'reversalLineId') COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'Partidas inválidas.'; END IF;
  oi:=(item->>'originalLineId')::uuid;ri:=(item->>'reversalLineId')::uuid;
  IF oi=ri OR ri=eid OR oi=ANY(orig_ids) OR oi=ANY(rev_ids) OR ri=ANY(orig_ids) OR ri=ANY(rev_ids) THEN RAISE EXCEPTION 'Partidas duplicadas.'; END IF;
  orig_ids:=array_append(orig_ids,oi);rev_ids:=array_append(rev_ids,ri);
 END LOOP;
 IF actor IS NULL OR NOT public.is_workspace_member(w,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Reversión no autorizada.' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.workspaces WHERE id=w AND currency='MXN' FOR UPDATE;
 IF NOT FOUND OR NOT public.is_workspace_member(w,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Reversión no autorizada.' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.user_devices WHERE id=d AND user_id=actor AND revoked_at IS NULL FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Reversión no autorizada.' USING ERRCODE='42501'; END IF;
 fp:=encode(sha256(convert_to(jsonb_build_object('actor',actor,'command',jsonb_set(jsonb_set(c,'{protocolVersion}','1'::jsonb),'{sourceSchemaVersion}','32'::jsonb))::text,'UTF8')),'hex');
 SELECT * INTO prior FROM public.refund_reversal_receipts WHERE workspace_id=w AND op_id=op;
 IF FOUND THEN
  IF prior.actor_user_id<>actor OR prior.device_id<>d OR prior.fingerprint<>fp THEN RAISE EXCEPTION 'Conflicto de operación.' USING ERRCODE='23505'; END IF;
  RETURN jsonb_build_object('ok',true,'idempotent',true,'opId',op,'entryId',prior.reversal_entry_id,'purchaseEntryId',prior.purchase_entry_id,'purchaseRevision',prior.purchase_revision::text,'restoredCents',prior.amount_cents::text);
 END IF;
 IF EXISTS(SELECT 1 FROM public.sync_operations WHERE workspace_id=w AND op_id=op) OR EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=w AND (id=eid OR op_id=op)) OR EXISTS(SELECT 1 FROM public.journal_lines WHERE id=ANY(rev_ids)) THEN RAISE EXCEPTION 'Conflicto de operación.' USING ERRCODE='23505'; END IF;
 SELECT l.* INTO link FROM public.commercial_refund_links l JOIN public.cloud_command_receipts cr ON cr.workspace_id=l.workspace_id AND cr.entry_id=l.refund_entry_id AND cr.purchase_entry_id=l.purchase_entry_id
 WHERE l.workspace_id=w AND l.refund_entry_id=rid;
 IF NOT FOUND THEN RAISE EXCEPTION 'Devolución ordinaria no disponible.'; END IF;
 SELECT * INTO credit FROM public.journal_entries WHERE workspace_id=w AND id=rid FOR UPDATE;
 SELECT * INTO purchase FROM public.journal_entries WHERE workspace_id=w AND id=link.purchase_entry_id FOR UPDATE;
 IF credit.status<>'posted' OR credit.operation_type<>'refund' OR credit.reversed_entry_id IS NOT NULL OR credit.replaces_entry_id IS NOT NULL
 OR purchase.status NOT IN('posted','reconciled') OR purchase.operation_type<>'expense'
 OR EXISTS(SELECT 1 FROM public.purchase_attribution_revisions WHERE workspace_id=w AND entry_id IN(rid,purchase.id)) THEN RAISE EXCEPTION 'Devolución requiere revisión auxiliar o no está vigente.'; END IF;
 IF purchase.refund_revision<>expected THEN RAISE EXCEPTION 'Revisión de compra desactualizada.' USING ERRCODE='40001'; END IF;
 IF (SELECT count(*) FROM public.journal_lines WHERE workspace_id=w AND entry_id=rid)<>2
 OR EXISTS(SELECT 1 FROM public.journal_lines WHERE workspace_id=w AND entry_id=rid AND (NOT(id=ANY(orig_ids)) OR currency<>link.currency OR abs(signed_cents::numeric)<>link.amount_cents OR original_currency IS NOT NULL OR exchange_rate IS NOT NULL OR original_amount_cents IS NOT NULL))
 OR (SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id=w AND entry_id=rid)<>0 THEN RAISE EXCEPTION 'Partidas originales incompatibles.'; END IF;
 INSERT INTO public.journal_entries(id,workspace_id,op_id,actor_user_id,operation_type,economic_date,status,description,merchant,category_id,tags,notes,reversed_entry_id,created_at)
 VALUES(eid,w,op,actor,'refund',credit.economic_date,'posted','Reversa: '||credit.description,credit.merchant,credit.category_id,credit.tags||ARRAY['reversa'],p->>'reason',rid,(c->>'createdAt')::timestamptz);
 INSERT INTO public.journal_lines(id,workspace_id,entry_id,account_id,signed_cents,currency)
 SELECT rev_ids[array_position(orig_ids,l.id)],w,eid,l.account_id,-l.signed_cents,l.currency FROM public.journal_lines l WHERE l.workspace_id=w AND l.entry_id=rid;
 -- Existing status trigger increments the purchase's refund revision once.
 UPDATE public.journal_entries SET status='reversed',refund_revision=refund_revision+1 WHERE workspace_id=w AND id=rid;
 SELECT refund_revision INTO revised FROM public.journal_entries WHERE workspace_id=w AND id=purchase.id;
 IF revised<>expected+1 THEN RAISE EXCEPTION 'Revisión resultante incompatible.'; END IF;
 INSERT INTO public.sync_operations(workspace_id,op_id,actor_user_id,command_type,base_version,status,result_entry_id,command_fingerprint) VALUES(w,op,actor,'reverse_refund',expected,'applied',eid,fp);
 INSERT INTO public.change_feed(workspace_id,entity_table,entity_id,action,actor_user_id) VALUES(w,'journal_entries',eid,'insert',actor),(w,'journal_entries',rid,'update',actor),(w,'journal_entries',purchase.id,'update',actor);
 INSERT INTO public.audit_events(workspace_id,actor_user_id,event_type,metadata) VALUES(w,actor,'refund_reversed',jsonb_build_object('refund_entry_id',rid,'purchase_entry_id',purchase.id,'reversal_entry_id',eid,'op_id',op,'device_id',d,'restored_cents',link.amount_cents::text));
 INSERT INTO public.refund_reversal_receipts(workspace_id,op_id,refund_entry_id,purchase_entry_id,reversal_entry_id,actor_user_id,device_id,fingerprint,purchase_revision,amount_cents) VALUES(w,op,rid,purchase.id,eid,actor,d,fp,revised,link.amount_cents);
 RETURN jsonb_build_object('ok',true,'idempotent',false,'opId',op,'entryId',eid,'purchaseEntryId',purchase.id,'purchaseRevision',revised::text,'restoredCents',link.amount_cents::text);
END $$;
REVOKE ALL ON FUNCTION public.apply_refund_reversal(jsonb) FROM PUBLIC,anon,authenticated;
