-- NUBE-02-A2: strictly staged refund envelope with original identifiers.
-- Device ownership + not-revoked is not proof of physical device possession.
-- No client grants. Only NUBE-03 may establish the authenticated device binding.
ALTER TABLE public.journal_entries ADD COLUMN refund_revision bigint NOT NULL DEFAULT 1 CHECK(refund_revision>0);
CREATE TABLE public.cloud_command_receipts (
 workspace_id uuid NOT NULL,
 op_id uuid NOT NULL,
 actor_user_id uuid NOT NULL REFERENCES auth.users(id),
 device_id uuid NOT NULL REFERENCES public.user_devices(id),
 protocol_version integer NOT NULL CHECK(protocol_version=1),
 fingerprint text NOT NULL CHECK(fingerprint ~ '^[0-9a-f]{64}$'),
 entry_id uuid NOT NULL,
 purchase_entry_id uuid NOT NULL,
 amount_cents bigint NOT NULL CHECK(amount_cents>0),
 purchase_revision bigint NOT NULL CHECK(purchase_revision>1),
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(workspace_id,op_id),
 UNIQUE(workspace_id,entry_id),
 FOREIGN KEY(workspace_id,op_id) REFERENCES public.sync_operations(workspace_id,op_id),
 FOREIGN KEY(workspace_id,entry_id,purchase_entry_id) REFERENCES public.commercial_refund_links(workspace_id,refund_entry_id,purchase_entry_id)
);
ALTER TABLE public.cloud_command_receipts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.cloud_command_receipts FROM PUBLIC,anon,authenticated;
CREATE TRIGGER immutable_cloud_receipt BEFORE UPDATE OR DELETE ON public.cloud_command_receipts
FOR EACH ROW EXECUTE FUNCTION public.prevent_allocation_history_change();

-- Revision is scoped to refund eligibility, not a workspace cursor. Existing
-- data starts at a migration checkpoint, not a fabricated historical counter.
CREATE FUNCTION public.bump_purchase_refund_revision() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
BEGIN
 IF TG_TABLE_NAME='expense_detail_headers' THEN
  UPDATE public.journal_entries SET refund_revision=refund_revision+1 WHERE workspace_id=NEW.workspace_id AND id=NEW.entry_id;
 ELSIF TG_TABLE_NAME='commercial_refund_links' THEN
  UPDATE public.journal_entries SET refund_revision=refund_revision+1 WHERE workspace_id=NEW.workspace_id AND id=NEW.purchase_entry_id;
 ELSIF OLD.status IS DISTINCT FROM NEW.status AND NEW.status='reversed' THEN
  UPDATE public.journal_entries p SET refund_revision=p.refund_revision+1
  FROM public.commercial_refund_links l WHERE l.workspace_id=NEW.workspace_id AND l.refund_entry_id=NEW.id
  AND p.workspace_id=l.workspace_id AND p.id=l.purchase_entry_id;
 END IF;
 RETURN NULL;
END $$;
CREATE TRIGGER bump_on_detail AFTER INSERT ON public.expense_detail_headers FOR EACH ROW EXECUTE FUNCTION public.bump_purchase_refund_revision();
CREATE TRIGGER bump_on_refund AFTER INSERT ON public.commercial_refund_links FOR EACH ROW EXECUTE FUNCTION public.bump_purchase_refund_revision();
CREATE TRIGGER bump_on_refund_reversal AFTER UPDATE OF status ON public.journal_entries FOR EACH ROW EXECUTE FUNCTION public.bump_purchase_refund_revision();
REVOKE ALL ON FUNCTION public.bump_purchase_refund_revision() FROM PUBLIC,anon,authenticated;

CREATE FUNCTION public.validate_refund_envelope(c jsonb) RETURNS void
LANGUAGE plpgsql IMMUTABLE SET search_path=pg_catalog,pg_temp AS $$
DECLARE p jsonb; i jsonb; k text; v text; total numeric:=0; ids text[]:=ARRAY[]::text[];
 uuid_pattern text:='^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$';
BEGIN
 IF jsonb_typeof(c) IS DISTINCT FROM 'object' OR octet_length(c::text)>2000000 THEN RAISE EXCEPTION 'Envelope inválido.'; END IF;
 IF (SELECT count(*) FROM jsonb_object_keys(c))<>9 OR NOT(c ?& ARRAY['protocolVersion','sourceSchemaVersion','workspaceId','deviceId','opId','baseVersion','createdAt','type','payload'])
 OR c->'protocolVersion' IS DISTINCT FROM '1'::jsonb OR c->'sourceSchemaVersion' IS DISTINCT FROM '32'::jsonb
 OR c->'type' IS DISTINCT FROM '"refund"'::jsonb THEN RAISE EXCEPTION 'Envelope o versión no compatible.'; END IF;
 FOREACH k IN ARRAY ARRAY['workspaceId','deviceId','opId'] LOOP
  IF jsonb_typeof(c->k) IS DISTINCT FROM 'string' OR c->>k !~ uuid_pattern THEN RAISE EXCEPTION 'UUID canónico requerido.'; END IF;
 END LOOP;
 IF jsonb_typeof(c->'baseVersion') IS DISTINCT FROM 'string' OR c->>'baseVersion' !~ '^[1-9][0-9]{0,18}$' OR (c->>'baseVersion')::numeric>9223372036854775807 THEN RAISE EXCEPTION 'Revisión inválida.'; END IF;
 v:=c->>'createdAt';
 IF jsonb_typeof(c->'createdAt') IS DISTINCT FROM 'string' OR v !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}Z$' OR left(v,4)='0000'
 OR to_char(v::timestamptz AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')<>v THEN RAISE EXCEPTION 'Marca UTC inválida.'; END IF;
 p:=c->'payload';
 IF jsonb_typeof(p) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Payload inválido.'; END IF;
 IF (SELECT count(*) FROM jsonb_object_keys(p))<>9 OR NOT(p ?& ARRAY['purchaseEntryId','destinationAccountId','refundEntryId','debitLineId','creditLineId','currency','amountCents','economicDate','items']) THEN RAISE EXCEPTION 'Payload inválido.'; END IF;
 FOREACH k IN ARRAY ARRAY['purchaseEntryId','destinationAccountId','refundEntryId','debitLineId','creditLineId'] LOOP
  IF jsonb_typeof(p->k) IS DISTINCT FROM 'string' OR p->>k !~ uuid_pattern THEN RAISE EXCEPTION 'UUID canónico requerido.'; END IF;
 END LOOP;
 IF p->>'purchaseEntryId'=p->>'refundEntryId' OR p->>'debitLineId'=p->>'creditLineId' THEN RAISE EXCEPTION 'Identidades de devolución incompatibles.'; END IF;
 IF jsonb_typeof(p->'currency') IS DISTINCT FROM 'string' OR p->>'currency' NOT IN('MXN','USD','EUR') THEN RAISE EXCEPTION 'Moneda inválida.'; END IF;
 IF jsonb_typeof(p->'amountCents') IS DISTINCT FROM 'string' OR p->>'amountCents' !~ '^[1-9][0-9]{0,18}$' OR (p->>'amountCents')::numeric>9223372036854775807 THEN RAISE EXCEPTION 'Centavos inválidos.'; END IF;
 v:=p->>'economicDate';
 IF jsonb_typeof(p->'economicDate') IS DISTINCT FROM 'string' OR v !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' OR left(v,4)='0000'
 OR to_char(v::date,'YYYY-MM-DD')<>v THEN RAISE EXCEPTION 'Fecha civil inválida.'; END IF;
 IF jsonb_typeof(p->'items') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Artículos inválidos.'; END IF;
 IF jsonb_array_length(p->'items')>1000 THEN RAISE EXCEPTION 'Artículos inválidos.'; END IF;
 FOR i IN SELECT value FROM jsonb_array_elements(p->'items') LOOP
  IF jsonb_typeof(i) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Artículo inválido.'; END IF;
  IF (SELECT count(*) FROM jsonb_object_keys(i))<>2 OR jsonb_typeof(i->'itemId') IS DISTINCT FROM 'string' OR jsonb_typeof(i->'amountCents') IS DISTINCT FROM 'string'
  OR char_length(i->>'itemId') NOT BETWEEN 1 AND 160 OR i->>'itemId' ~ '^[[:space:]]|[[:space:]]$'
  OR i->>'amountCents' !~ '^[1-9][0-9]{0,18}$' OR (i->>'amountCents')::numeric>9223372036854775807 THEN RAISE EXCEPTION 'Artículo inválido.'; END IF;
  IF i->>'itemId'=ANY(ids) THEN RAISE EXCEPTION 'Artículo duplicado.'; END IF;
  ids:=array_append(ids,i->>'itemId'); total:=total+(i->>'amountCents')::numeric;
 END LOOP;
 IF cardinality(ids)>0 AND total<>(p->>'amountCents')::numeric THEN RAISE EXCEPTION 'Artículos no cuadran con devolución.'; END IF;
END $$;
REVOKE ALL ON FUNCTION public.validate_refund_envelope(jsonb) FROM PUBLIC,anon,authenticated;

CREATE FUNCTION public.apply_cloud_refund(c jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE
 actor uuid:=auth.uid(); ws_currency text; fingerprint_value text;
 prior public.cloud_command_receipts%ROWTYPE; p jsonb;
 p_workspace uuid; p_op uuid; p_purchase uuid; p_destination uuid; p_date date; p_items jsonb;
 device uuid; refund_id uuid; debit_id uuid; credit_id uuid; expected bigint; new_revision bigint;
 original public.journal_entries%ROWTYPE; purchase_total bigint; amount bigint;
 source_id uuid; expense_id uuid; source_kind text; dest public.accounts%ROWTYPE;
BEGIN
 PERFORM public.validate_refund_envelope(c);
 p:=c->'payload';
 p_workspace:=(c->>'workspaceId')::uuid; p_op:=(c->>'opId')::uuid; device:=(c->>'deviceId')::uuid;
 p_purchase:=(p->>'purchaseEntryId')::uuid; p_destination:=(p->>'destinationAccountId')::uuid;
 refund_id:=(p->>'refundEntryId')::uuid; debit_id:=(p->>'debitLineId')::uuid; credit_id:=(p->>'creditLineId')::uuid;
 p_date:=(p->>'economicDate')::date; p_items:=p->'items'; amount:=(p->>'amountCents')::bigint; expected:=(c->>'baseVersion')::bigint;
 IF actor IS NULL OR NOT public.is_workspace_member(p_workspace,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Devolución no autorizada.' USING ERRCODE='42501'; END IF;
 SELECT currency INTO ws_currency FROM public.workspaces WHERE id=p_workspace FOR UPDATE;
 IF NOT FOUND OR NOT public.is_workspace_member(p_workspace,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Devolución no autorizada.' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.user_devices WHERE id=device AND user_id=actor AND revoked_at IS NULL FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Dispositivo no autorizado.' USING ERRCODE='42501'; END IF;
 fingerprint_value:=encode(sha256(convert_to(jsonb_build_object('actor',actor,'command',c)::text,'UTF8')),'hex');
 SELECT * INTO prior FROM public.cloud_command_receipts WHERE workspace_id=p_workspace AND op_id=p_op;
 IF FOUND THEN
  IF prior.actor_user_id<>actor OR prior.device_id<>device OR prior.fingerprint<>fingerprint_value THEN RAISE EXCEPTION 'Conflicto de op_id de protocolo.' USING ERRCODE='23505'; END IF;
  RETURN jsonb_build_object('ok',true,'idempotent',true,'opId',p_op,'entryId',prior.entry_id,'purchaseRevision',prior.purchase_revision::text,'amountCents',prior.amount_cents::text);
 END IF;
 IF EXISTS(SELECT 1 FROM public.sync_operations WHERE workspace_id=p_workspace AND op_id=p_op)
 OR EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=p_workspace AND (id=refund_id OR op_id=p_op))
 OR EXISTS(SELECT 1 FROM public.journal_lines WHERE id IN(debit_id,credit_id)) THEN RAISE EXCEPTION 'Identificador de origen en conflicto.' USING ERRCODE='23505'; END IF;
 IF p->>'currency'<>ws_currency THEN RAISE EXCEPTION 'Moneda incompatible con evidencia.'; END IF;
 purchase_total:=public.ordinary_expense_evidence(p_workspace,p_purchase,'expense',ws_currency);
 SELECT * INTO original FROM public.journal_entries WHERE workspace_id=p_workspace AND id=p_purchase;
 IF p_date<original.economic_date OR p_date>(clock_timestamp() AT TIME ZONE (SELECT timezone FROM public.workspaces WHERE id=p_workspace))::date THEN RAISE EXCEPTION 'Fecha de devolución inválida.'; END IF;
 IF amount>purchase_total THEN RAISE EXCEPTION 'Devolución excede compra.'; END IF;
 -- Same two-leg ordinary purchase semantics as the local refund engine.
 IF (SELECT count(*) FROM public.journal_lines WHERE workspace_id=p_workspace AND entry_id=p_purchase)<>2 THEN RAISE EXCEPTION 'Compra no compatible con devolución ordinaria.'; END IF;
 PERFORM 1 FROM public.accounts WHERE workspace_id=p_workspace AND id IN(
 SELECT account_id FROM public.journal_lines WHERE workspace_id=p_workspace AND entry_id=p_purchase
 UNION SELECT p_destination) ORDER BY id FOR UPDATE;
 SELECT a.id INTO expense_id FROM public.journal_lines l JOIN public.accounts a ON a.workspace_id=l.workspace_id AND a.id=l.account_id
 WHERE l.workspace_id=p_workspace AND l.entry_id=p_purchase AND a.kind='gasto' AND l.signed_cents=purchase_total AND a.currency=ws_currency AND NOT a.is_archived;
 SELECT a.id,a.kind INTO source_id,source_kind FROM public.journal_lines l JOIN public.accounts a ON a.workspace_id=l.workspace_id AND a.id=l.account_id
 WHERE l.workspace_id=p_workspace AND l.entry_id=p_purchase AND a.kind IN('efectivo','debito','banco','ahorro','inversion','tarjeta_credito') AND l.signed_cents=-purchase_total AND a.currency=ws_currency;
 IF expense_id IS NULL OR source_id IS NULL THEN RAISE EXCEPTION 'Compra no compatible con devolución ordinaria.'; END IF;
 SELECT * INTO dest FROM public.accounts WHERE workspace_id=p_workspace AND id=p_destination AND currency=ws_currency AND NOT is_archived;
 IF NOT FOUND OR (source_kind='tarjeta_credito' AND p_destination<>source_id)
 OR (source_kind<>'tarjeta_credito' AND dest.kind NOT IN('efectivo','debito','banco','ahorro','inversion')) THEN RAISE EXCEPTION 'Cuenta de devolución incompatible.'; END IF;

 IF original.refund_revision<>expected THEN RAISE EXCEPTION 'Conflicto de revisión de compra.' USING ERRCODE='40001'; END IF;
 -- Exactly two derived inverse expense/funding legs; preserve client UUIDs.
 INSERT INTO public.journal_entries(id,workspace_id,op_id,actor_user_id,operation_type,economic_date,status,description,merchant,category_id)
 VALUES(refund_id,p_workspace,p_op,actor,'refund',p_date,'posted','Devolución: '||original.description,original.merchant,original.category_id);
 INSERT INTO public.journal_lines(id,workspace_id,entry_id,account_id,signed_cents,currency)
 VALUES(debit_id,p_workspace,refund_id,p_destination,amount,ws_currency),
 (credit_id,p_workspace,refund_id,expense_id,-amount,ws_currency);
 PERFORM public.link_commercial_refund(p_workspace,p_purchase,refund_id,p_items);
 SELECT refund_revision INTO new_revision FROM public.journal_entries WHERE workspace_id=p_workspace AND id=p_purchase;
 INSERT INTO public.sync_operations(workspace_id,op_id,actor_user_id,command_type,base_version,status,result_entry_id,command_fingerprint)
 VALUES(p_workspace,p_op,actor,'refund',expected,'applied',refund_id,fingerprint_value);
 INSERT INTO public.change_feed(workspace_id,entity_table,entity_id,action,actor_user_id)
 VALUES(p_workspace,'journal_entries',refund_id,'insert',actor),(p_workspace,'journal_entries',p_purchase,'update',actor);
 INSERT INTO public.audit_events(workspace_id,actor_user_id,event_type,metadata)
 VALUES(p_workspace,actor,'commercial_refund_posted',jsonb_build_object('entry_id',refund_id,'op_id',p_op,'purchase_entry_id',p_purchase,'device_id',device));
 INSERT INTO public.cloud_command_receipts(workspace_id,op_id,actor_user_id,device_id,protocol_version,fingerprint,entry_id,purchase_entry_id,amount_cents,purchase_revision)
 VALUES(p_workspace,p_op,actor,device,1,fingerprint_value,refund_id,p_purchase,amount,new_revision);
 RETURN jsonb_build_object('ok',true,'idempotent',false,'opId',p_op,'entryId',refund_id,'purchaseRevision',new_revision::text,'amountCents',amount::text);
END $$;
REVOKE ALL ON FUNCTION public.apply_cloud_refund(jsonb) FROM PUBLIC,anon,authenticated;
