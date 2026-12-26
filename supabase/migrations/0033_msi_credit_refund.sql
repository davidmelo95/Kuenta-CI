-- NUBE-02-C2h3: explicit commercial credit only, no installment principal revision.
CREATE TABLE public.msi_credit_refund_receipts (
 workspace_id uuid NOT NULL,op_id uuid NOT NULL,plan_id uuid NOT NULL,entry_id uuid NOT NULL,purchase_entry_id uuid NOT NULL,
 actor_user_id uuid NOT NULL REFERENCES auth.users(id),device_id uuid NOT NULL REFERENCES public.user_devices(id),
 fingerprint text NOT NULL CHECK(fingerprint ~ '^[0-9a-f]{64}$'),purchase_revision bigint NOT NULL CHECK(purchase_revision>1),
 amount_cents bigint NOT NULL CHECK(amount_cents>0),mode text NOT NULL DEFAULT 'credit_only' CHECK(mode='credit_only'),
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(workspace_id,op_id),UNIQUE(workspace_id,entry_id),
 FOREIGN KEY(workspace_id,op_id) REFERENCES public.sync_operations(workspace_id,op_id),
 FOREIGN KEY(workspace_id,plan_id) REFERENCES public.installment_plans(workspace_id,id),
 FOREIGN KEY(workspace_id,entry_id,purchase_entry_id) REFERENCES public.commercial_refund_links(workspace_id,refund_entry_id,purchase_entry_id) DEFERRABLE INITIALLY DEFERRED
);
CREATE TABLE public.msi_credit_refund_reversal_receipts (
 workspace_id uuid NOT NULL,op_id uuid NOT NULL,refund_entry_id uuid NOT NULL,purchase_entry_id uuid NOT NULL,reversal_entry_id uuid NOT NULL,
 actor_user_id uuid NOT NULL REFERENCES auth.users(id),device_id uuid NOT NULL REFERENCES public.user_devices(id),
 fingerprint text NOT NULL CHECK(fingerprint ~ '^[0-9a-f]{64}$'),purchase_revision bigint NOT NULL CHECK(purchase_revision>1),amount_cents bigint NOT NULL CHECK(amount_cents>0),
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(workspace_id,op_id),UNIQUE(workspace_id,refund_entry_id),UNIQUE(workspace_id,reversal_entry_id),
 FOREIGN KEY(workspace_id,op_id) REFERENCES public.sync_operations(workspace_id,op_id),
 FOREIGN KEY(workspace_id,refund_entry_id) REFERENCES public.msi_credit_refund_receipts(workspace_id,entry_id),
 FOREIGN KEY(workspace_id,refund_entry_id,purchase_entry_id) REFERENCES public.commercial_refund_links(workspace_id,refund_entry_id,purchase_entry_id),
 FOREIGN KEY(workspace_id,reversal_entry_id) REFERENCES public.journal_entries(workspace_id,id) DEFERRABLE INITIALLY DEFERRED
);
ALTER TABLE public.msi_credit_refund_receipts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.msi_credit_refund_reversal_receipts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.msi_credit_refund_receipts,public.msi_credit_refund_reversal_receipts FROM PUBLIC,anon,authenticated;
CREATE TRIGGER immutable_msi_credit_refund BEFORE UPDATE OR DELETE ON public.msi_credit_refund_receipts FOR EACH ROW EXECUTE FUNCTION public.prevent_allocation_history_change();
CREATE TRIGGER immutable_msi_credit_refund_reversal BEFORE UPDATE OR DELETE ON public.msi_credit_refund_reversal_receipts FOR EACH ROW EXECUTE FUNCTION public.prevent_allocation_history_change();

CREATE OR REPLACE FUNCTION public.guard_staged_msi_refund() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
BEGIN
 IF EXISTS(SELECT 1 FROM public.installment_plans WHERE workspace_id=NEW.workspace_id AND entry_id=NEW.purchase_entry_id)
 AND NOT EXISTS(
  SELECT 1 FROM public.msi_credit_refund_receipts r JOIN public.installment_plans p ON p.workspace_id=r.workspace_id AND p.id=r.plan_id
  JOIN public.journal_entries e ON e.workspace_id=r.workspace_id AND e.id=r.purchase_entry_id
  JOIN public.journal_entries re ON re.workspace_id=r.workspace_id AND re.id=r.entry_id
  WHERE r.workspace_id=NEW.workspace_id AND r.entry_id=NEW.refund_entry_id AND r.purchase_entry_id=NEW.purchase_entry_id
  AND p.entry_id=e.id AND r.actor_user_id=NEW.actor_user_id AND r.amount_cents=NEW.amount_cents AND NEW.currency='MXN'
  AND r.purchase_revision=e.refund_revision+1 AND re.op_id=r.op_id AND re.actor_user_id=r.actor_user_id
  AND (SELECT count(*) FROM public.journal_lines WHERE workspace_id=r.workspace_id AND entry_id=r.entry_id)=2
  AND EXISTS(SELECT 1 FROM public.journal_lines WHERE workspace_id=r.workspace_id AND entry_id=r.entry_id AND account_id=p.card_account_id AND signed_cents=r.amount_cents AND currency='MXN')
  AND EXISTS(SELECT 1 FROM public.journal_lines l JOIN public.accounts a ON a.workspace_id=l.workspace_id AND a.id=l.account_id WHERE l.workspace_id=r.workspace_id AND l.entry_id=r.entry_id AND l.signed_cents=-r.amount_cents AND l.currency='MXN' AND a.kind='gasto')
 ) THEN RAISE EXCEPTION 'MSI requiere contrato especializado.'; END IF;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION public.guard_staged_msi_refund() FROM PUBLIC,anon,authenticated;

CREATE FUNCTION public.guard_msi_credit_refund_reversal() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
BEGIN
 IF TG_OP='INSERT' AND NEW.reversed_entry_id IS NOT NULL AND EXISTS(SELECT 1 FROM public.msi_credit_refund_receipts WHERE workspace_id=NEW.workspace_id AND entry_id=NEW.reversed_entry_id) THEN
  IF NOT EXISTS(SELECT 1 FROM public.msi_credit_refund_reversal_receipts r JOIN public.journal_entries p ON p.workspace_id=r.workspace_id AND p.id=r.purchase_entry_id
   JOIN public.journal_entries o ON o.workspace_id=r.workspace_id AND o.id=r.refund_entry_id
   WHERE r.workspace_id=NEW.workspace_id AND r.refund_entry_id=NEW.reversed_entry_id AND r.reversal_entry_id=NEW.id AND r.op_id=NEW.op_id AND r.actor_user_id=NEW.actor_user_id
   AND r.purchase_revision=p.refund_revision+1 AND o.status='posted' AND NEW.operation_type='refund' AND NEW.status='posted' AND NEW.economic_date=o.economic_date) THEN RAISE EXCEPTION 'Reversión de devolución MSI requiere contrato especializado.'; END IF;
 ELSIF TG_OP='UPDATE' AND OLD.status IS DISTINCT FROM NEW.status AND EXISTS(SELECT 1 FROM public.msi_credit_refund_receipts WHERE workspace_id=OLD.workspace_id AND entry_id=OLD.id) THEN
  IF NEW.status<>'reversed' OR OLD.status<>'posted' OR NOT EXISTS(SELECT 1 FROM public.msi_credit_refund_reversal_receipts r JOIN public.journal_entries p ON p.workspace_id=r.workspace_id AND p.id=r.purchase_entry_id
   JOIN public.journal_entries e ON e.workspace_id=r.workspace_id AND e.id=r.reversal_entry_id
   WHERE r.workspace_id=OLD.workspace_id AND r.refund_entry_id=OLD.id AND r.purchase_revision=p.refund_revision+1 AND e.reversed_entry_id=OLD.id AND e.status='posted') THEN RAISE EXCEPTION 'Reversión de devolución MSI requiere contrato especializado.'; END IF;
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER trg_msi_credit_refund_reversal BEFORE INSERT OR UPDATE ON public.journal_entries FOR EACH ROW EXECUTE FUNCTION public.guard_msi_credit_refund_reversal();
REVOKE ALL ON FUNCTION public.guard_msi_credit_refund_reversal() FROM PUBLIC,anon,authenticated;

CREATE FUNCTION public.apply_msi_credit_refund(c jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE
 actor uuid:=auth.uid(); ws_currency text; fingerprint_value text;
 prior public.msi_credit_refund_receipts%ROWTYPE; p jsonb;
 p_workspace uuid; p_op uuid; p_purchase uuid; p_destination uuid; p_date date; p_items jsonb;
 device uuid; refund_id uuid; debit_id uuid; credit_id uuid; expected bigint; new_revision bigint;
 original public.journal_entries%ROWTYPE; purchase_total bigint; amount bigint;
 source_id uuid; expense_id uuid; source_kind text; dest public.accounts%ROWTYPE; plan public.installment_plans%ROWTYPE; used numeric;
BEGIN
 IF c->'type' IS DISTINCT FROM '"msi_credit_refund"'::jsonb THEN RAISE EXCEPTION 'Devolución MSI inválida.'; END IF;
 PERFORM public.validate_refund_envelope(jsonb_set(c,'{type}','"refund"'::jsonb));
 p:=c->'payload';
 p_workspace:=(c->>'workspaceId')::uuid; p_op:=(c->>'opId')::uuid; device:=(c->>'deviceId')::uuid;
 p_purchase:=(p->>'purchaseEntryId')::uuid; p_destination:=(p->>'destinationAccountId')::uuid;
 refund_id:=(p->>'refundEntryId')::uuid; debit_id:=(p->>'debitLineId')::uuid; credit_id:=(p->>'creditLineId')::uuid;
 p_date:=(p->>'economicDate')::date; p_items:=p->'items'; amount:=(p->>'amountCents')::bigint; expected:=(c->>'baseVersion')::bigint;
 IF expected>=9223372036854775807 OR p->>'currency'<>'MXN' OR p_items<>'[]'::jsonb OR (SELECT count(DISTINCT x) FROM unnest(ARRAY[p_workspace,p_op,p_purchase,p_destination,refund_id,debit_id,credit_id]) x)<>7 THEN RAISE EXCEPTION 'Devolución MSI incompatible.'; END IF;
 IF actor IS NULL OR NOT public.is_workspace_member(p_workspace,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Devolución no autorizada.' USING ERRCODE='42501'; END IF;
 SELECT currency INTO ws_currency FROM public.workspaces WHERE id=p_workspace FOR UPDATE;
 IF NOT FOUND OR NOT public.is_workspace_member(p_workspace,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Devolución no autorizada.' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.user_devices WHERE id=device AND user_id=actor AND revoked_at IS NULL FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Dispositivo no autorizado.' USING ERRCODE='42501'; END IF;
 fingerprint_value:=encode(sha256(convert_to(jsonb_build_object('actor',actor,'command',jsonb_set(jsonb_set(c,'{protocolVersion}','1'::jsonb),'{sourceSchemaVersion}','32'::jsonb))::text,'UTF8')),'hex');
 SELECT * INTO prior FROM public.msi_credit_refund_receipts WHERE workspace_id=p_workspace AND op_id=p_op;
 IF FOUND THEN
  IF prior.actor_user_id<>actor OR prior.device_id<>device OR prior.fingerprint<>fingerprint_value THEN RAISE EXCEPTION 'Conflicto de op_id de protocolo.' USING ERRCODE='23505'; END IF;
  RETURN jsonb_build_object('ok',true,'idempotent',true,'opId',p_op,'entryId',prior.entry_id,'purchaseRevision',prior.purchase_revision::text,'amountCents',prior.amount_cents::text);
 END IF;
 IF EXISTS(SELECT 1 FROM public.sync_operations WHERE workspace_id=p_workspace AND op_id=p_op)
 OR EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=p_workspace AND (id=refund_id OR op_id=p_op))
 OR EXISTS(SELECT 1 FROM public.journal_lines WHERE id IN(debit_id,credit_id)) THEN RAISE EXCEPTION 'Identificador de origen en conflicto.' USING ERRCODE='23505'; END IF;
 IF p->>'currency'<>ws_currency THEN RAISE EXCEPTION 'Moneda incompatible con evidencia.'; END IF;
 SELECT a.* INTO plan FROM public.installment_plans a JOIN public.msi_purchase_receipts m ON m.workspace_id=a.workspace_id AND m.plan_id=a.id WHERE a.workspace_id=p_workspace AND a.entry_id=p_purchase FOR UPDATE OF a;
 IF NOT FOUND OR plan.is_cancelled OR plan.is_historical_import THEN RAISE EXCEPTION 'Plan MSI activo requerido.'; END IF;
 SELECT * INTO original FROM public.journal_entries WHERE workspace_id=p_workspace AND id=p_purchase FOR UPDATE;
 IF NOT FOUND OR original.operation_type<>'expense' OR original.status NOT IN('posted','reconciled') OR original.installment_plan_id IS DISTINCT FROM plan.id
 OR original.reversed_entry_id IS NOT NULL OR original.replaces_entry_id IS NOT NULL OR original.economic_date<>plan.purchase_date
 OR EXISTS(SELECT 1 FROM public.expense_detail_headers WHERE workspace_id=p_workspace AND entry_id=p_purchase)
 OR EXISTS(SELECT 1 FROM public.purchase_attribution_revisions WHERE workspace_id=p_workspace AND entry_id=p_purchase)
 OR EXISTS(SELECT 1 FROM public.journal_lines WHERE workspace_id=p_workspace AND entry_id=p_purchase AND (original_currency IS NOT NULL OR original_amount_cents IS NOT NULL OR exchange_rate IS NOT NULL)) THEN RAISE EXCEPTION 'Compra MSI incompatible.'; END IF;
 purchase_total:=plan.total_cents;
 IF original.refund_revision<>expected THEN RAISE EXCEPTION 'Conflicto de revisión de compra.' USING ERRCODE='40001'; END IF;
 SELECT COALESCE(sum(l.amount_cents),0) INTO used FROM public.commercial_refund_links l JOIN public.journal_entries e ON e.workspace_id=l.workspace_id AND e.id=l.refund_entry_id
 WHERE l.workspace_id=p_workspace AND l.purchase_entry_id=p_purchase AND e.status IN('posted','reconciled');
 IF used+amount>purchase_total THEN RAISE EXCEPTION 'Devolución excede compra.'; END IF;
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
 IF expense_id IS NULL OR source_id IS DISTINCT FROM plan.card_account_id OR source_kind IS DISTINCT FROM 'tarjeta_credito' THEN RAISE EXCEPTION 'Compra no compatible con devolución ordinaria.'; END IF;
 SELECT * INTO dest FROM public.accounts WHERE workspace_id=p_workspace AND id=p_destination AND currency=ws_currency AND NOT is_archived;
 IF NOT FOUND OR (source_kind='tarjeta_credito' AND p_destination<>source_id)
 OR (source_kind<>'tarjeta_credito' AND dest.kind NOT IN('efectivo','debito','banco','ahorro','inversion')) THEN RAISE EXCEPTION 'Cuenta de devolución incompatible.'; END IF;

 IF original.refund_revision<>expected THEN RAISE EXCEPTION 'Conflicto de revisión de compra.' USING ERRCODE='40001'; END IF;
 -- Exactly two derived inverse expense/funding legs; preserve client UUIDs.
 INSERT INTO public.journal_entries(id,workspace_id,op_id,actor_user_id,operation_type,economic_date,status,description,merchant,category_id,credit_line_account_id,credit_instrument_id)
 VALUES(refund_id,p_workspace,p_op,actor,'refund',p_date,'posted','Devolución: '||original.description,original.merchant,original.category_id,original.credit_line_account_id,original.credit_instrument_id);
 INSERT INTO public.journal_lines(id,workspace_id,entry_id,account_id,signed_cents,currency)
 VALUES(debit_id,p_workspace,refund_id,p_destination,amount,ws_currency),
 (credit_id,p_workspace,refund_id,expense_id,-amount,ws_currency);
 new_revision:=expected+1;
 INSERT INTO public.sync_operations(workspace_id,op_id,actor_user_id,command_type,base_version,status,result_entry_id,command_fingerprint)
 VALUES(p_workspace,p_op,actor,'msi_credit_refund',expected,'applied',refund_id,fingerprint_value);
 INSERT INTO public.msi_credit_refund_receipts(workspace_id,op_id,plan_id,entry_id,purchase_entry_id,actor_user_id,device_id,fingerprint,purchase_revision,amount_cents)
 VALUES(p_workspace,p_op,plan.id,refund_id,p_purchase,actor,device,fingerprint_value,new_revision,amount);
 INSERT INTO public.commercial_refund_links(workspace_id,refund_entry_id,purchase_entry_id,amount_cents,currency,actor_user_id) VALUES(p_workspace,refund_id,p_purchase,amount,'MXN',actor);
 IF (SELECT refund_revision FROM public.journal_entries WHERE workspace_id=p_workspace AND id=p_purchase)<>new_revision THEN RAISE EXCEPTION 'Revisión resultante incompatible.'; END IF;
 INSERT INTO public.change_feed(workspace_id,entity_table,entity_id,action,actor_user_id)
 VALUES(p_workspace,'journal_entries',refund_id,'insert',actor),(p_workspace,'journal_entries',p_purchase,'update',actor);
 INSERT INTO public.audit_events(workspace_id,actor_user_id,event_type,metadata)
 VALUES(p_workspace,actor,'msi_credit_refund_posted',jsonb_build_object('entry_id',refund_id,'op_id',p_op,'purchase_entry_id',p_purchase,'device_id',device));
 RETURN jsonb_build_object('ok',true,'idempotent',false,'opId',p_op,'entryId',refund_id,'purchaseRevision',new_revision::text,'amountCents',amount::text);
END $$;
REVOKE ALL ON FUNCTION public.apply_msi_credit_refund(jsonb) FROM PUBLIC,anon,authenticated;



CREATE FUNCTION public.apply_msi_credit_refund_reversal(c jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid:=auth.uid(); w uuid; d uuid; op uuid; eid uuid; rid uuid; k text; v text; p jsonb; item jsonb;
 oi uuid; ri uuid; orig_ids uuid[]:=ARRAY[]::uuid[]; rev_ids uuid[]:=ARRAY[]::uuid[];
 expected bigint; revised bigint; fp text; credit public.journal_entries%ROWTYPE; purchase public.journal_entries%ROWTYPE;
 link public.commercial_refund_links%ROWTYPE; prior public.msi_credit_refund_reversal_receipts%ROWTYPE;
 uuid_pattern text:='^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$';
BEGIN
 IF jsonb_typeof(c) IS DISTINCT FROM 'object' OR octet_length(c::text)>20000 THEN RAISE EXCEPTION 'Reversión comercial inválida.'; END IF;
 IF (SELECT count(*) FROM jsonb_object_keys(c))<>9 OR NOT(c ?& ARRAY['protocolVersion','sourceSchemaVersion','workspaceId','deviceId','opId','baseVersion','createdAt','type','payload'])
 OR c->'protocolVersion' IS DISTINCT FROM '1'::jsonb OR c->'sourceSchemaVersion' IS DISTINCT FROM '32'::jsonb OR c->'type' IS DISTINCT FROM '"reverse_msi_credit_refund"'::jsonb
 OR jsonb_typeof(c->'baseVersion') IS DISTINCT FROM 'string' OR c->>'baseVersion' !~ '^[1-9][0-9]{0,18}$' OR (c->>'baseVersion')::numeric>=9223372036854775807 THEN RAISE EXCEPTION 'Reversión comercial inválida.'; END IF;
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
 IF (SELECT count(DISTINCT x) FROM unnest(ARRAY[w,op,eid,rid]) x)<>4 OR jsonb_array_length(p->'lines')<>2 THEN RAISE EXCEPTION 'Reversión comercial inválida.'; END IF;
 FOR item IN SELECT value FROM jsonb_array_elements(p->'lines') LOOP
  IF jsonb_typeof(item) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Partidas inválidas.'; END IF;
  IF (SELECT count(*) FROM jsonb_object_keys(item))<>2 OR jsonb_typeof(item->'originalLineId') IS DISTINCT FROM 'string' OR jsonb_typeof(item->'reversalLineId') IS DISTINCT FROM 'string' OR (item->>'originalLineId') COLLATE "C" !~ uuid_pattern OR (item->>'reversalLineId') COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'Partidas inválidas.'; END IF;
  oi:=(item->>'originalLineId')::uuid;ri:=(item->>'reversalLineId')::uuid;
  IF oi=ri OR oi IN(w,op,eid,rid) OR ri IN(w,op,eid,rid) OR oi=ANY(orig_ids) OR oi=ANY(rev_ids) OR ri=ANY(orig_ids) OR ri=ANY(rev_ids) THEN RAISE EXCEPTION 'Partidas duplicadas.'; END IF;
  orig_ids:=array_append(orig_ids,oi);rev_ids:=array_append(rev_ids,ri);
 END LOOP;
 IF actor IS NULL OR NOT public.is_workspace_member(w,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Reversión no autorizada.' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.workspaces WHERE id=w AND currency='MXN' FOR UPDATE;
 IF NOT FOUND OR NOT public.is_workspace_member(w,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Reversión no autorizada.' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.user_devices WHERE id=d AND user_id=actor AND revoked_at IS NULL FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Reversión no autorizada.' USING ERRCODE='42501'; END IF;
 fp:=encode(sha256(convert_to(jsonb_build_object('actor',actor,'command',jsonb_set(jsonb_set(c,'{protocolVersion}','1'::jsonb),'{sourceSchemaVersion}','32'::jsonb))::text,'UTF8')),'hex');
 SELECT * INTO prior FROM public.msi_credit_refund_reversal_receipts WHERE workspace_id=w AND op_id=op;
 IF FOUND THEN
  IF prior.actor_user_id<>actor OR prior.device_id<>d OR prior.fingerprint<>fp THEN RAISE EXCEPTION 'Conflicto de operación.' USING ERRCODE='23505'; END IF;
  RETURN jsonb_build_object('ok',true,'idempotent',true,'opId',op,'entryId',prior.reversal_entry_id,'purchaseEntryId',prior.purchase_entry_id,'purchaseRevision',prior.purchase_revision::text,'restoredCents',prior.amount_cents::text);
 END IF;
 IF EXISTS(SELECT 1 FROM public.sync_operations WHERE workspace_id=w AND op_id=op) OR EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=w AND (id=eid OR op_id=op)) OR EXISTS(SELECT 1 FROM public.journal_lines WHERE id=ANY(rev_ids)) THEN RAISE EXCEPTION 'Conflicto de operación.' USING ERRCODE='23505'; END IF;
 SELECT l.* INTO link FROM public.commercial_refund_links l JOIN public.msi_credit_refund_receipts cr ON cr.workspace_id=l.workspace_id AND cr.entry_id=l.refund_entry_id AND cr.purchase_entry_id=l.purchase_entry_id
 WHERE l.workspace_id=w AND l.refund_entry_id=rid;
 IF NOT FOUND THEN RAISE EXCEPTION 'Devolución MSI sin cambio de cuotas no disponible.'; END IF;
 SELECT * INTO credit FROM public.journal_entries WHERE workspace_id=w AND id=rid FOR UPDATE;
 SELECT * INTO purchase FROM public.journal_entries WHERE workspace_id=w AND id=link.purchase_entry_id FOR UPDATE;
 IF credit.status<>'posted' OR credit.operation_type<>'refund' OR credit.reversed_entry_id IS NOT NULL OR credit.replaces_entry_id IS NOT NULL
 OR purchase.status NOT IN('posted','reconciled') OR purchase.operation_type<>'expense' OR NOT EXISTS(SELECT 1 FROM public.installment_plans p WHERE p.workspace_id=w AND p.id=purchase.installment_plan_id AND p.entry_id=purchase.id AND NOT p.is_cancelled AND NOT p.is_historical_import)
 OR EXISTS(SELECT 1 FROM public.purchase_attribution_revisions WHERE workspace_id=w AND entry_id IN(rid,purchase.id)) THEN RAISE EXCEPTION 'Devolución requiere revisión auxiliar o no está vigente.'; END IF;
 IF purchase.refund_revision<>expected THEN RAISE EXCEPTION 'Revisión de compra desactualizada.' USING ERRCODE='40001'; END IF;
 IF (SELECT count(*) FROM public.journal_lines WHERE workspace_id=w AND entry_id=rid)<>2
 OR EXISTS(SELECT 1 FROM public.journal_lines WHERE workspace_id=w AND entry_id=rid AND (NOT(id=ANY(orig_ids)) OR currency<>link.currency OR abs(signed_cents::numeric)<>link.amount_cents OR original_currency IS NOT NULL OR exchange_rate IS NOT NULL OR original_amount_cents IS NOT NULL))
 OR (SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id=w AND entry_id=rid)<>0 THEN RAISE EXCEPTION 'Partidas originales incompatibles.'; END IF;
 revised:=expected+1;
 INSERT INTO public.sync_operations(workspace_id,op_id,actor_user_id,command_type,base_version,status,result_entry_id,command_fingerprint) VALUES(w,op,actor,'reverse_msi_credit_refund',expected,'applied',eid,fp);
 INSERT INTO public.msi_credit_refund_reversal_receipts(workspace_id,op_id,refund_entry_id,purchase_entry_id,reversal_entry_id,actor_user_id,device_id,fingerprint,purchase_revision,amount_cents) VALUES(w,op,rid,purchase.id,eid,actor,d,fp,revised,link.amount_cents);
 INSERT INTO public.journal_entries(id,workspace_id,op_id,actor_user_id,operation_type,economic_date,status,description,merchant,category_id,tags,notes,reversed_entry_id,created_at)
 VALUES(eid,w,op,actor,'refund',credit.economic_date,'posted','Reversa: '||credit.description,credit.merchant,credit.category_id,credit.tags||ARRAY['reversa'],p->>'reason',rid,(c->>'createdAt')::timestamptz);
 INSERT INTO public.journal_lines(id,workspace_id,entry_id,account_id,signed_cents,currency)
 SELECT rev_ids[array_position(orig_ids,l.id)],w,eid,l.account_id,-l.signed_cents,l.currency FROM public.journal_lines l WHERE l.workspace_id=w AND l.entry_id=rid;
 -- Existing status trigger increments the purchase's refund revision once.
 UPDATE public.journal_entries SET status='reversed',refund_revision=refund_revision+1 WHERE workspace_id=w AND id=rid;
 IF (SELECT refund_revision FROM public.journal_entries WHERE workspace_id=w AND id=purchase.id)<>revised THEN RAISE EXCEPTION 'Revisión resultante incompatible.'; END IF;
 INSERT INTO public.change_feed(workspace_id,entity_table,entity_id,action,actor_user_id) VALUES(w,'journal_entries',eid,'insert',actor),(w,'journal_entries',rid,'update',actor),(w,'journal_entries',purchase.id,'update',actor);
 INSERT INTO public.audit_events(workspace_id,actor_user_id,event_type,metadata) VALUES(w,actor,'msi_credit_refund_reversed',jsonb_build_object('refund_entry_id',rid,'purchase_entry_id',purchase.id,'reversal_entry_id',eid,'op_id',op,'device_id',d,'restored_cents',link.amount_cents::text));

 RETURN jsonb_build_object('ok',true,'idempotent',false,'opId',op,'entryId',eid,'purchaseEntryId',purchase.id,'purchaseRevision',revised::text,'restoredCents',link.amount_cents::text);
END $$;
REVOKE ALL ON FUNCTION public.apply_msi_credit_refund_reversal(jsonb) FROM PUBLIC,anon,authenticated;
