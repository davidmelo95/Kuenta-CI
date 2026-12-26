-- NUBE-02-C2e/C2f: link or unlink an existing payment without reposting,
-- or reverse a native quota payment exactly. No grants. Only initial MSI plans.
CREATE TABLE public.msi_payment_change_receipts (
 workspace_id uuid NOT NULL,op_id uuid NOT NULL,plan_id uuid NOT NULL,entry_id uuid NOT NULL,installment_number integer NOT NULL,
 action text NOT NULL CHECK(action IN('assign_msi_payment','unassign_msi_payment','reverse_msi_payment')),
 actor_user_id uuid NOT NULL REFERENCES auth.users(id),device_id uuid NOT NULL REFERENCES public.user_devices(id),
 fingerprint text NOT NULL CHECK(fingerprint ~ '^[0-9a-f]{64}$'),plan_version bigint NOT NULL CHECK(plan_version>1),
 original_quota_status text NOT NULL CHECK(original_quota_status IN('facturada','futura')),
 amount_cents bigint NOT NULL CHECK(amount_cents>0),remaining_cents bigint NOT NULL CHECK(remaining_cents>=0),
 reason text NOT NULL CHECK(char_length(reason) BETWEEN 1 AND 1000),
 reversal_entry_id uuid,prior_assignment_op_id uuid,created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(workspace_id,op_id),UNIQUE(workspace_id,plan_id,plan_version),UNIQUE(workspace_id,reversal_entry_id),
 UNIQUE(workspace_id,prior_assignment_op_id),
 CHECK((action='reverse_msi_payment')=(reversal_entry_id IS NOT NULL)),
 CHECK((action='unassign_msi_payment')=(prior_assignment_op_id IS NOT NULL)),
 FOREIGN KEY(workspace_id,op_id) REFERENCES public.sync_operations(workspace_id,op_id),
 FOREIGN KEY(workspace_id,entry_id) REFERENCES public.journal_entries(workspace_id,id),
 FOREIGN KEY(workspace_id,plan_id,installment_number) REFERENCES public.installment_schedule(workspace_id,plan_id,installment_number),
 FOREIGN KEY(workspace_id,prior_assignment_op_id) REFERENCES public.msi_payment_change_receipts(workspace_id,op_id),
 FOREIGN KEY(workspace_id,reversal_entry_id) REFERENCES public.journal_entries(workspace_id,id) DEFERRABLE INITIALLY DEFERRED
);
ALTER TABLE public.msi_payment_change_receipts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.msi_payment_change_receipts FROM PUBLIC,anon,authenticated;
CREATE TRIGGER immutable_msi_payment_change_receipt BEFORE UPDATE OR DELETE ON public.msi_payment_change_receipts FOR EACH ROW EXECUTE FUNCTION public.prevent_allocation_history_change();

-- Keep the historical native receipts, but uniqueness of a quota is about
-- effective payments. A reversed payment is never deleted or reactivated.
DO $$
DECLARE constraint_name text;
BEGIN
 SELECT c.conname INTO STRICT constraint_name FROM pg_constraint c
 WHERE c.conrelid='public.msi_installment_payment_receipts'::regclass AND c.contype='u'
 AND (SELECT array_agg(a.attname::text ORDER BY k.ordinality) FROM unnest(c.conkey) WITH ORDINALITY k(attnum,ordinality)
 JOIN pg_attribute a ON a.attrelid=c.conrelid AND a.attnum=k.attnum)=ARRAY['workspace_id','plan_id','installment_number'];
 EXECUTE format('ALTER TABLE public.msi_installment_payment_receipts DROP CONSTRAINT %I',constraint_name);
END $$;
DROP INDEX public.idx_msi_single_quota_payment;
CREATE UNIQUE INDEX idx_msi_single_quota_payment ON public.journal_entries(workspace_id,installment_plan_id,installment_number)
 WHERE installment_plan_id IS NOT NULL AND installment_number IS NOT NULL AND status IN('posted','reconciled');

CREATE OR REPLACE FUNCTION public.guard_staged_msi_entry() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE plan public.installment_plans%ROWTYPE;quota public.installment_schedule%ROWTYPE;original public.journal_entries%ROWTYPE;
BEGIN
 IF TG_OP='UPDATE' AND OLD.installment_plan_id IS NOT NULL AND (NEW.installment_plan_id,NEW.installment_number,NEW.status) IS DISTINCT FROM (OLD.installment_plan_id,OLD.installment_number,OLD.status) THEN
  IF OLD.operation_type='card_payment' AND OLD.installment_number IS NOT NULL AND OLD.status='posted' THEN
   IF NEW.status=OLD.status AND NEW.installment_plan_id IS NULL AND NEW.installment_number IS NULL AND EXISTS(
    SELECT 1 FROM public.msi_payment_change_receipts e JOIN public.installment_plans p ON p.workspace_id=e.workspace_id AND p.id=e.plan_id
    WHERE e.workspace_id=OLD.workspace_id AND e.entry_id=OLD.id AND e.plan_id=OLD.installment_plan_id AND e.installment_number=OLD.installment_number
    AND e.action='unassign_msi_payment' AND e.plan_version=p.version+1) THEN RETURN NEW; END IF;
   IF NEW.status='reversed' AND (NEW.installment_plan_id,NEW.installment_number) IS NOT DISTINCT FROM (OLD.installment_plan_id,OLD.installment_number) AND EXISTS(
    SELECT 1 FROM public.msi_payment_change_receipts e JOIN public.installment_plans p ON p.workspace_id=e.workspace_id AND p.id=e.plan_id
    JOIN public.journal_entries re ON re.workspace_id=e.workspace_id AND re.id=e.reversal_entry_id AND re.reversed_entry_id=OLD.id AND re.status='posted'
    WHERE e.workspace_id=OLD.workspace_id AND e.entry_id=OLD.id AND e.plan_id=OLD.installment_plan_id AND e.installment_number=OLD.installment_number
    AND e.action='reverse_msi_payment' AND e.plan_version=p.version+1) THEN RETURN NEW; END IF;
  END IF;
  RAISE EXCEPTION 'MSI requiere contrato especializado.';
 END IF;
 IF NEW.reversed_entry_id IS NOT NULL THEN
  SELECT * INTO original FROM public.journal_entries WHERE workspace_id=NEW.workspace_id AND id=NEW.reversed_entry_id;
  IF original.installment_plan_id IS NOT NULL AND NOT(TG_OP='INSERT' AND NEW.operation_type='card_payment' AND NEW.status='posted'
   AND NEW.installment_plan_id IS NULL AND NEW.installment_number IS NULL AND NEW.economic_date=original.economic_date AND EXISTS(
    SELECT 1 FROM public.msi_payment_change_receipts e JOIN public.installment_plans p ON p.workspace_id=e.workspace_id AND p.id=e.plan_id
    WHERE e.workspace_id=NEW.workspace_id AND e.entry_id=original.id AND e.plan_id=original.installment_plan_id AND e.installment_number=original.installment_number
    AND e.action='reverse_msi_payment' AND e.plan_version=p.version+1 AND e.reversal_entry_id=NEW.id AND e.op_id=NEW.op_id AND e.actor_user_id=NEW.actor_user_id)) THEN RAISE EXCEPTION 'MSI requiere contrato especializado.'; END IF;
 END IF;
 IF NEW.installment_plan_id IS NULL THEN
  IF NEW.installment_number IS NOT NULL THEN RAISE EXCEPTION 'Vínculo MSI incompatible.'; END IF;
  RETURN NEW;
 END IF;
 SELECT * INTO plan FROM public.installment_plans WHERE workspace_id=NEW.workspace_id AND id=NEW.installment_plan_id;
 IF NOT FOUND THEN RAISE EXCEPTION 'Vínculo MSI incompatible.'; END IF;
 IF NEW.operation_type='expense' AND NEW.installment_number IS NULL AND plan.entry_id=NEW.id THEN RETURN NEW; END IF;
 IF NEW.operation_type<>'card_payment' OR NEW.installment_number IS NULL OR NEW.id=plan.entry_id OR NEW.reversed_entry_id IS NOT NULL OR NEW.replaces_entry_id IS NOT NULL THEN RAISE EXCEPTION 'Vínculo MSI incompatible.'; END IF;
 SELECT * INTO quota FROM public.installment_schedule WHERE workspace_id=NEW.workspace_id AND plan_id=plan.id AND installment_number=NEW.installment_number;
 IF NOT FOUND OR NEW.economic_date<plan.purchase_date OR (SELECT count(*) FROM public.journal_lines WHERE workspace_id=NEW.workspace_id AND entry_id=NEW.id)<>2
 OR NOT EXISTS(SELECT 1 FROM public.journal_lines WHERE workspace_id=NEW.workspace_id AND entry_id=NEW.id AND account_id=plan.card_account_id AND signed_cents=quota.amount_cents AND currency='MXN')
 OR NOT EXISTS(SELECT 1 FROM public.journal_lines l JOIN public.accounts a ON a.workspace_id=l.workspace_id AND a.id=l.account_id WHERE l.workspace_id=NEW.workspace_id AND l.entry_id=NEW.id AND l.signed_cents=-quota.amount_cents AND l.currency='MXN' AND a.kind IN('efectivo','debito','banco','ahorro','inversion')) THEN RAISE EXCEPTION 'Partidas de pago MSI incompatibles.'; END IF;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION public.guard_staged_msi_entry() FROM PUBLIC,anon,authenticated;

CREATE FUNCTION public.apply_msi_payment_change(c jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid:=auth.uid();w uuid;d uuid;op uuid;pid uuid;eid uuid;rid uuid;assignment_op uuid;
 p jsonb;k text;v text;typ text;fp text;reason_text text;n integer;expected bigint;revised bigint;remaining bigint;restore_status text;
 plan public.installment_plans%ROWTYPE;quota public.installment_schedule%ROWTYPE;original public.journal_entries%ROWTYPE;prior public.msi_payment_change_receipts%ROWTYPE;
 item jsonb;oi uuid;ri uuid;orig_ids uuid[]:=ARRAY[]::uuid[];rev_ids uuid[]:=ARRAY[]::uuid[];
 uuid_pattern text:='^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$';
BEGIN
 IF jsonb_typeof(c) IS DISTINCT FROM 'object' OR octet_length(c::text)>20000 THEN RAISE EXCEPTION 'Cambio MSI inválido.'; END IF;
 IF (SELECT count(*) FROM jsonb_object_keys(c))<>9 OR NOT(c ?& ARRAY['protocolVersion','sourceSchemaVersion','workspaceId','deviceId','opId','baseVersion','createdAt','type','payload'])
 OR c->'protocolVersion' IS DISTINCT FROM '1'::jsonb OR c->'sourceSchemaVersion' IS DISTINCT FROM '32'::jsonb OR jsonb_typeof(c->'type') IS DISTINCT FROM 'string' OR c->>'type' NOT IN('assign_msi_payment','unassign_msi_payment','reverse_msi_payment')
 OR jsonb_typeof(c->'baseVersion') IS DISTINCT FROM 'string' OR c->>'baseVersion' !~ '^[1-9][0-9]{0,18}$' OR (c->>'baseVersion')::numeric>=9223372036854775807 THEN RAISE EXCEPTION 'Cambio MSI inválido.'; END IF;
 FOREACH k IN ARRAY ARRAY['workspaceId','deviceId','opId'] LOOP
  IF jsonb_typeof(c->k) IS DISTINCT FROM 'string' OR (c->>k) COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'UUID inválido.'; END IF;
 END LOOP;
 v:=c->>'createdAt';
 IF jsonb_typeof(c->'createdAt') IS DISTINCT FROM 'string' OR v !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}Z$' OR left(v,4)='0000' OR to_char(v::timestamptz AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')<>v THEN RAISE EXCEPTION 'Fecha inválida.'; END IF;
 w:=(c->>'workspaceId')::uuid;d:=(c->>'deviceId')::uuid;op:=(c->>'opId')::uuid;expected:=(c->>'baseVersion')::bigint;typ:=c->>'type';p:=c->'payload';
 IF jsonb_typeof(p) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Cambio MSI inválido.'; END IF;
 IF (SELECT count(*) FROM jsonb_object_keys(p))<>(CASE WHEN typ='reverse_msi_payment' THEN 6 ELSE 4 END) OR NOT(p ?& ARRAY['planId','entryId','installmentNumber','reason'])
 OR jsonb_typeof(p->'installmentNumber') IS DISTINCT FROM 'number' OR (p->>'installmentNumber')::numeric NOT BETWEEN 1 AND 60 OR trunc((p->>'installmentNumber')::numeric)<>(p->>'installmentNumber')::numeric
 OR jsonb_typeof(p->'reason') IS DISTINCT FROM 'string' OR char_length(p->>'reason') NOT BETWEEN 1 AND 1000 OR p->>'reason'<>btrim(p->>'reason') OR (p->>'reason') COLLATE "C" ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Cambio MSI inválido.'; END IF;
 FOREACH k IN ARRAY ARRAY['planId','entryId'] LOOP
  IF jsonb_typeof(p->k) IS DISTINCT FROM 'string' OR (p->>k) COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'UUID inválido.'; END IF;
 END LOOP;
 pid:=(p->>'planId')::uuid;eid:=(p->>'entryId')::uuid;n:=(p->>'installmentNumber')::numeric::integer;reason_text:=p->>'reason';
 IF pid IN(w,eid) OR eid=w THEN RAISE EXCEPTION 'Identidad MSI incompatible.'; END IF;
 IF typ='reverse_msi_payment' THEN
  IF jsonb_typeof(p->'reversalEntryId') IS DISTINCT FROM 'string' OR (p->>'reversalEntryId') COLLATE "C" !~ uuid_pattern OR jsonb_typeof(p->'lines') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Reversión MSI inválida.'; END IF;
  rid:=(p->>'reversalEntryId')::uuid;
  IF rid IN(w,pid,eid) OR jsonb_array_length(p->'lines')<>2 THEN RAISE EXCEPTION 'Reversión MSI inválida.'; END IF;
  FOR item IN SELECT value FROM jsonb_array_elements(p->'lines') LOOP
   IF jsonb_typeof(item) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Partidas inválidas.'; END IF;
   IF (SELECT count(*) FROM jsonb_object_keys(item))<>2 OR jsonb_typeof(item->'originalLineId') IS DISTINCT FROM 'string' OR jsonb_typeof(item->'reversalLineId') IS DISTINCT FROM 'string' OR (item->>'originalLineId') COLLATE "C" !~ uuid_pattern OR (item->>'reversalLineId') COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'Partidas inválidas.'; END IF;
   oi:=(item->>'originalLineId')::uuid;ri:=(item->>'reversalLineId')::uuid;
   IF oi=ri OR oi IN(w,pid,eid,rid) OR ri IN(w,pid,eid,rid) OR oi=ANY(orig_ids) OR oi=ANY(rev_ids) OR ri=ANY(orig_ids) OR ri=ANY(rev_ids) THEN RAISE EXCEPTION 'Partidas duplicadas.'; END IF;
   orig_ids:=array_append(orig_ids,oi);rev_ids:=array_append(rev_ids,ri);
  END LOOP;
 END IF;
 IF actor IS NULL OR NOT public.is_workspace_member(w,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Cambio MSI no autorizado.' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.workspaces WHERE id=w AND currency='MXN' FOR UPDATE;
 IF NOT FOUND OR NOT public.is_workspace_member(w,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Cambio MSI no autorizado.' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.user_devices WHERE id=d AND user_id=actor AND revoked_at IS NULL FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Cambio MSI no autorizado.' USING ERRCODE='42501'; END IF;
 fp:=encode(sha256(convert_to(jsonb_build_object('actor',actor,'command',jsonb_set(jsonb_set(jsonb_set(c,'{protocolVersion}','1'::jsonb),'{sourceSchemaVersion}','32'::jsonb),'{payload,installmentNumber}',to_jsonb(n)))::text,'UTF8')),'hex');
 SELECT * INTO prior FROM public.msi_payment_change_receipts WHERE workspace_id=w AND op_id=op;
 IF FOUND THEN
  IF prior.actor_user_id<>actor OR prior.device_id<>d OR prior.fingerprint<>fp THEN RAISE EXCEPTION 'Conflicto de operación.' USING ERRCODE='23505'; END IF;
  RETURN jsonb_build_object('ok',true,'idempotent',true,'opId',op,'entryId',prior.entry_id,'planId',prior.plan_id,'planVersion',prior.plan_version::text,'remainingCents',prior.remaining_cents::text,'reversalEntryId',prior.reversal_entry_id);
 END IF;
 IF EXISTS(SELECT 1 FROM public.sync_operations WHERE workspace_id=w AND op_id=op) OR EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=w AND (op_id=op OR id=rid)) OR EXISTS(SELECT 1 FROM public.journal_lines WHERE id=ANY(rev_ids)) THEN RAISE EXCEPTION 'Conflicto de operación.' USING ERRCODE='23505'; END IF;
 SELECT a.* INTO plan FROM public.installment_plans a JOIN public.msi_purchase_receipts mr ON mr.workspace_id=a.workspace_id AND mr.plan_id=a.id WHERE a.workspace_id=w AND a.id=pid FOR UPDATE OF a;
 IF NOT FOUND OR plan.is_cancelled OR plan.is_historical_import OR NOT EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=w AND id=plan.entry_id AND installment_plan_id=pid AND status IN('posted','reconciled')) THEN RAISE EXCEPTION 'Plan MSI activo requerido.'; END IF;
 IF plan.version<>expected THEN RAISE EXCEPTION 'Versión MSI desactualizada.' USING ERRCODE='40001'; END IF;
 SELECT * INTO quota FROM public.installment_schedule WHERE workspace_id=w AND plan_id=pid AND installment_number=n FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Cuota MSI no disponible.'; END IF;
 SELECT e.* INTO original FROM public.journal_entries e JOIN public.ordinary_ledger_receipts o ON o.workspace_id=e.workspace_id AND o.entry_id=e.id WHERE e.workspace_id=w AND e.id=eid FOR UPDATE OF e;
 IF NOT FOUND OR original.operation_type<>'card_payment' OR original.status<>'posted' OR original.reversed_entry_id IS NOT NULL OR original.replaces_entry_id IS NOT NULL OR original.loan_id IS NOT NULL OR original.shared_expense_id IS NOT NULL OR original.shared_participant_id IS NOT NULL OR original.credit_instrument_id IS NOT NULL OR original.economic_date<plan.purchase_date OR original.economic_date>(clock_timestamp() AT TIME ZONE (SELECT timezone FROM public.workspaces WHERE id=w))::date
 OR EXISTS(SELECT 1 FROM public.purchase_attribution_revisions WHERE workspace_id=w AND entry_id=eid) THEN RAISE EXCEPTION 'Pago ordinario vigente requerido.'; END IF;
 IF (SELECT count(*) FROM public.journal_lines WHERE workspace_id=w AND entry_id=eid)<>2
 OR NOT EXISTS(SELECT 1 FROM public.journal_lines WHERE workspace_id=w AND entry_id=eid AND account_id=plan.card_account_id AND signed_cents=quota.amount_cents AND currency='MXN')
 OR NOT EXISTS(SELECT 1 FROM public.journal_lines l JOIN public.accounts a ON a.workspace_id=l.workspace_id AND a.id=l.account_id WHERE l.workspace_id=w AND l.entry_id=eid AND l.signed_cents=-quota.amount_cents AND l.currency='MXN' AND a.kind IN('efectivo','debito','banco','ahorro','inversion') AND a.currency='MXN')
 OR EXISTS(SELECT 1 FROM public.journal_lines WHERE workspace_id=w AND entry_id=eid AND (original_currency IS NOT NULL OR original_amount_cents IS NOT NULL OR exchange_rate IS NOT NULL)) THEN RAISE EXCEPTION 'Partidas de pago MSI incompatibles.'; END IF;
 SELECT COALESCE(sum(amount_cents),0)::bigint INTO remaining FROM public.installment_schedule WHERE workspace_id=w AND plan_id=pid AND status IN('facturada','futura');
 IF typ='assign_msi_payment' THEN
  IF original.installment_plan_id IS NOT NULL OR original.installment_number IS NOT NULL OR EXISTS(SELECT 1 FROM public.msi_installment_payment_receipts WHERE workspace_id=w AND entry_id=eid) OR quota.status NOT IN('facturada','futura') THEN RAISE EXCEPTION 'Pago o cuota ya vinculados.'; END IF;
  IF n IS DISTINCT FROM (SELECT min(installment_number) FROM public.installment_schedule WHERE workspace_id=w AND plan_id=pid AND status IN('facturada','futura'))
  OR EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=w AND installment_plan_id=pid AND installment_number IS NOT NULL AND status IN('posted','reconciled') AND (installment_number>=n OR economic_date>original.economic_date)) THEN RAISE EXCEPTION 'Orden de pagos MSI incompatible.'; END IF;
  restore_status:=quota.status;remaining:=remaining-quota.amount_cents;
 ELSE
  IF original.installment_plan_id IS DISTINCT FROM pid OR original.installment_number IS DISTINCT FROM n OR quota.status<>'pagada' THEN RAISE EXCEPTION 'Pago MSI vinculado requerido.'; END IF;
  IF EXISTS(SELECT 1 FROM public.installment_schedule WHERE workspace_id=w AND plan_id=pid AND installment_number>n AND status='pagada') THEN RAISE EXCEPTION 'Revierte o desasigna primero las cuotas posteriores.'; END IF;
  IF typ='unassign_msi_payment' THEN
   SELECT e.op_id,e.original_quota_status INTO assignment_op,restore_status FROM public.msi_payment_change_receipts e
   WHERE e.workspace_id=w AND e.entry_id=eid AND e.plan_id=pid AND e.installment_number=n AND e.action='assign_msi_payment'
   AND NOT EXISTS(SELECT 1 FROM public.msi_payment_change_receipts undo WHERE undo.workspace_id=e.workspace_id AND undo.prior_assignment_op_id=e.op_id)
   ORDER BY e.plan_version DESC LIMIT 1;
   IF NOT FOUND OR EXISTS(SELECT 1 FROM public.msi_installment_payment_receipts WHERE workspace_id=w AND entry_id=eid) THEN RAISE EXCEPTION 'Solo se desasignan pagos existentes.'; END IF;
  ELSE
   IF NOT EXISTS(SELECT 1 FROM public.msi_installment_payment_receipts WHERE workspace_id=w AND entry_id=eid AND plan_id=pid AND installment_number=n) THEN RAISE EXCEPTION 'Desasigna primero el pago existente.'; END IF;
   IF EXISTS(SELECT 1 FROM public.journal_lines WHERE workspace_id=w AND entry_id=eid AND NOT(id=ANY(orig_ids))) THEN RAISE EXCEPTION 'Partidas originales incompatibles.'; END IF;
   -- Initial calendars have exactly one billed quota; no revisions are supported yet.
   restore_status:=CASE WHEN n=1 THEN 'facturada' ELSE 'futura' END;
  END IF;
  remaining:=remaining+quota.amount_cents;
 END IF;
 revised:=expected+1;
 INSERT INTO public.sync_operations(workspace_id,op_id,actor_user_id,command_type,base_version,status,result_entry_id,command_fingerprint) VALUES(w,op,actor,typ,expected,'applied',COALESCE(rid,eid),fp);
 INSERT INTO public.msi_payment_change_receipts(workspace_id,op_id,plan_id,entry_id,installment_number,action,actor_user_id,device_id,fingerprint,plan_version,original_quota_status,amount_cents,remaining_cents,reason,reversal_entry_id,prior_assignment_op_id)
 VALUES(w,op,pid,eid,n,typ,actor,d,fp,revised,restore_status,quota.amount_cents,remaining,reason_text,rid,assignment_op);
 IF typ='assign_msi_payment' THEN
  UPDATE public.journal_entries SET installment_plan_id=pid,installment_number=n WHERE workspace_id=w AND id=eid;
  UPDATE public.installment_schedule SET status='pagada' WHERE workspace_id=w AND plan_id=pid AND installment_number=n;
 ELSE
  IF typ='unassign_msi_payment' THEN
   UPDATE public.journal_entries SET installment_plan_id=NULL,installment_number=NULL WHERE workspace_id=w AND id=eid;
  ELSE
   INSERT INTO public.journal_entries(id,workspace_id,op_id,actor_user_id,operation_type,economic_date,status,description,tags,notes,reversed_entry_id,created_at)
   VALUES(rid,w,op,actor,'card_payment',original.economic_date,'posted','Reversa: '||original.description,original.tags||ARRAY['reversa'],reason_text,eid,(c->>'createdAt')::timestamptz);
   INSERT INTO public.journal_lines(id,workspace_id,entry_id,account_id,signed_cents,currency)
   SELECT rev_ids[array_position(orig_ids,l.id)],w,rid,l.account_id,-l.signed_cents,l.currency FROM public.journal_lines l WHERE l.workspace_id=w AND l.entry_id=eid;
   UPDATE public.journal_entries SET status='reversed',refund_revision=refund_revision+1 WHERE workspace_id=w AND id=eid;
   INSERT INTO public.change_feed(workspace_id,entity_table,entity_id,action,actor_user_id) VALUES(w,'journal_entries',rid,'insert',actor);
  END IF;
  UPDATE public.installment_schedule SET status=restore_status WHERE workspace_id=w AND plan_id=pid AND installment_number=n;
 END IF;
 UPDATE public.installment_plans SET version=revised WHERE workspace_id=w AND id=pid;
 INSERT INTO public.change_feed(workspace_id,entity_table,entity_id,action,actor_user_id) VALUES(w,'journal_entries',eid,'update',actor);
 INSERT INTO public.audit_events(workspace_id,actor_user_id,event_type,metadata) VALUES(w,actor,typ,jsonb_build_object('entry_id',eid,'plan_id',pid,'installment_number',n,'op_id',op,'device_id',d,'reason',reason_text,'reversal_entry_id',rid,'prior_assignment_op_id',assignment_op));
 RETURN jsonb_build_object('ok',true,'idempotent',false,'opId',op,'entryId',eid,'planId',pid,'planVersion',revised::text,'remainingCents',remaining::text,'reversalEntryId',rid);
END $$;
REVOKE ALL ON FUNCTION public.apply_msi_payment_change(jsonb) FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION public.apply_msi_installment_payment(c jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid:=auth.uid();w uuid;d uuid;op uuid;pop uuid;pid uuid;eid uuid;
 p jsonb;payment jsonb;q jsonb;k text;v text;fp text;n integer;expected bigint;revised bigint;remaining bigint;reply jsonb;
 prior public.msi_installment_payment_receipts%ROWTYPE;plan public.installment_plans%ROWTYPE;quota public.installment_schedule%ROWTYPE;
 uuid_pattern text:='^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$';
BEGIN
 IF jsonb_typeof(c) IS DISTINCT FROM 'object' OR octet_length(c::text)>50000 THEN RAISE EXCEPTION 'Pago MSI inválido.'; END IF;
 IF (SELECT count(*) FROM jsonb_object_keys(c))<>9 OR NOT(c ?& ARRAY['protocolVersion','sourceSchemaVersion','workspaceId','deviceId','opId','baseVersion','createdAt','type','payload'])
 OR c->'protocolVersion' IS DISTINCT FROM '1'::jsonb OR c->'sourceSchemaVersion' IS DISTINCT FROM '32'::jsonb OR c->'type' IS DISTINCT FROM '"pay_msi_installment"'::jsonb
 OR jsonb_typeof(c->'baseVersion') IS DISTINCT FROM 'string' OR c->>'baseVersion' !~ '^[1-9][0-9]{0,18}$' OR (c->>'baseVersion')::numeric>=9223372036854775807 THEN RAISE EXCEPTION 'Pago MSI inválido.'; END IF;
 FOREACH k IN ARRAY ARRAY['workspaceId','deviceId','opId'] LOOP
  IF jsonb_typeof(c->k) IS DISTINCT FROM 'string' OR (c->>k) COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'UUID inválido.'; END IF;
 END LOOP;
 v:=c->>'createdAt';
 IF jsonb_typeof(c->'createdAt') IS DISTINCT FROM 'string' OR v !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}Z$' OR left(v,4)='0000' OR to_char(v::timestamptz AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')<>v THEN RAISE EXCEPTION 'Fecha inválida.'; END IF;
 w:=(c->>'workspaceId')::uuid;d:=(c->>'deviceId')::uuid;op:=(c->>'opId')::uuid;expected:=(c->>'baseVersion')::bigint;p:=c->'payload';
 IF jsonb_typeof(p) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Pago MSI inválido.'; END IF;
 IF (SELECT count(*) FROM jsonb_object_keys(p))<>3 OR NOT(p ?& ARRAY['planId','installmentNumber','payment'])
 OR jsonb_typeof(p->'planId') IS DISTINCT FROM 'string' OR (p->>'planId') COLLATE "C" !~ uuid_pattern
 OR jsonb_typeof(p->'installmentNumber') IS DISTINCT FROM 'number' OR (p->>'installmentNumber')::numeric NOT BETWEEN 1 AND 60 OR trunc((p->>'installmentNumber')::numeric)<>(p->>'installmentNumber')::numeric THEN RAISE EXCEPTION 'Pago MSI inválido.'; END IF;
 pid:=(p->>'planId')::uuid;n:=(p->>'installmentNumber')::numeric::integer;payment:=p->'payment';
 IF jsonb_typeof(payment) IS DISTINCT FROM 'object' OR payment->'type' IS DISTINCT FROM '"card_payment"'::jsonb OR payment->'workspaceId' IS DISTINCT FROM c->'workspaceId' OR payment->'deviceId' IS DISTINCT FROM c->'deviceId' OR payment->'protocolVersion' IS DISTINCT FROM c->'protocolVersion' OR payment->'sourceSchemaVersion' IS DISTINCT FROM c->'sourceSchemaVersion' OR payment->'baseVersion' IS DISTINCT FROM '"0"'::jsonb OR jsonb_typeof(payment->'opId') IS DISTINCT FROM 'string' OR (payment->>'opId') COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'Pago MSI incompatible.'; END IF;
 pop:=(payment->>'opId')::uuid;q:=payment->'payload';
 IF pop=op OR jsonb_typeof(q) IS DISTINCT FROM 'object' OR q->'feeCents' IS DISTINCT FROM '"0"'::jsonb OR q->'feeLineId' IS DISTINCT FROM 'null'::jsonb OR q->'notes' IS DISTINCT FROM 'null'::jsonb OR q->'tags' IS DISTINCT FROM '[]'::jsonb OR q?'creditInstrumentId' THEN RAISE EXCEPTION 'Pago MSI incompatible.'; END IF;
 IF actor IS NULL OR NOT public.is_workspace_member(w,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Pago MSI no autorizado.' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.workspaces WHERE id=w AND currency='MXN' FOR UPDATE;
 IF NOT FOUND OR NOT public.is_workspace_member(w,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Pago MSI no autorizado.' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.user_devices WHERE id=d AND user_id=actor AND revoked_at IS NULL FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Pago MSI no autorizado.' USING ERRCODE='42501'; END IF;
 fp:=encode(sha256(convert_to(jsonb_build_object('actor',actor,'command',jsonb_set(jsonb_set(jsonb_set(jsonb_set(jsonb_set(c,'{protocolVersion}','1'::jsonb),'{sourceSchemaVersion}','32'::jsonb),'{payload,installmentNumber}',to_jsonb(n)),'{payload,payment,protocolVersion}','1'::jsonb),'{payload,payment,sourceSchemaVersion}','32'::jsonb))::text,'UTF8')),'hex');
 SELECT * INTO prior FROM public.msi_installment_payment_receipts WHERE workspace_id=w AND op_id=op;
 IF FOUND THEN
  IF prior.actor_user_id<>actor OR prior.device_id<>d OR prior.fingerprint<>fp THEN RAISE EXCEPTION 'Conflicto de operación.' USING ERRCODE='23505'; END IF;
  RETURN jsonb_build_object('ok',true,'idempotent',true,'opId',op,'entryId',prior.entry_id,'planId',prior.plan_id,'planVersion',prior.plan_version::text,'paidCents',prior.amount_cents::text,'remainingCents',prior.remaining_cents::text);
 END IF;
 IF EXISTS(SELECT 1 FROM public.sync_operations WHERE workspace_id=w AND op_id IN(op,pop)) OR EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=w AND op_id IN(op,pop)) THEN RAISE EXCEPTION 'Conflicto de operación.' USING ERRCODE='23505'; END IF;
 SELECT a.* INTO plan FROM public.installment_plans a JOIN public.msi_purchase_receipts mr ON mr.workspace_id=a.workspace_id AND mr.plan_id=a.id WHERE a.workspace_id=w AND a.id=pid FOR UPDATE OF a;
 IF NOT FOUND OR plan.is_cancelled OR plan.is_historical_import OR NOT EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=w AND id=plan.entry_id AND installment_plan_id=pid AND status IN('posted','reconciled')) THEN RAISE EXCEPTION 'Plan MSI activo requerido.'; END IF;
 IF plan.version<>expected THEN RAISE EXCEPTION 'Versión MSI desactualizada.' USING ERRCODE='40001'; END IF;
 SELECT * INTO quota FROM public.installment_schedule WHERE workspace_id=w AND plan_id=pid AND installment_number=n FOR UPDATE;
 IF NOT FOUND OR quota.status NOT IN('facturada','futura') OR EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=w AND installment_plan_id=pid AND installment_number=n AND status IN('posted','reconciled')) THEN RAISE EXCEPTION 'Cuota MSI no disponible.'; END IF;
 IF n IS DISTINCT FROM (SELECT min(installment_number) FROM public.installment_schedule WHERE workspace_id=w AND plan_id=pid AND status IN('facturada','futura')) THEN RAISE EXCEPTION 'Registra primero la cuota pendiente anterior.'; END IF;
 IF q->>'amountCents' IS DISTINCT FROM quota.amount_cents::text OR q->>'toAccountId' IS DISTINCT FROM plan.card_account_id::text THEN RAISE EXCEPTION 'Importe o tarjeta de pago MSI incompatible.'; END IF;
 reply:=public.apply_ordinary_ledger(payment);
 IF reply->>'idempotent' IS DISTINCT FROM 'false' THEN RAISE EXCEPTION 'Pago previamente aplicado.'; END IF;
 eid:=(reply->>'entryId')::uuid;
 IF pid IN(w,eid,(q->>'debitLineId')::uuid,(q->>'creditLineId')::uuid,(q->>'fromAccountId')::uuid,(q->>'toAccountId')::uuid)
 OR (q->>'economicDate')::date<plan.purchase_date THEN RAISE EXCEPTION 'Fecha o identidad de pago MSI incompatible.'; END IF;
 UPDATE public.journal_entries SET installment_plan_id=pid,installment_number=n WHERE workspace_id=w AND id=eid;
 UPDATE public.installment_schedule SET status='pagada' WHERE workspace_id=w AND plan_id=pid AND installment_number=n;
 UPDATE public.installment_plans SET version=version+1 WHERE workspace_id=w AND id=pid RETURNING version INTO revised;
 SELECT COALESCE(sum(amount_cents),0)::bigint INTO remaining FROM public.installment_schedule WHERE workspace_id=w AND plan_id=pid AND status IN('facturada','futura');
 INSERT INTO public.change_feed(workspace_id,entity_table,entity_id,action,actor_user_id) VALUES(w,'journal_entries',eid,'update',actor);
 INSERT INTO public.sync_operations(workspace_id,op_id,actor_user_id,command_type,base_version,status,result_entry_id,command_fingerprint) VALUES(w,op,actor,'pay_msi_installment',expected,'applied',eid,fp);
 INSERT INTO public.audit_events(workspace_id,actor_user_id,event_type,metadata) VALUES(w,actor,'msi_installment_paid',jsonb_build_object('entry_id',eid,'plan_id',pid,'installment_number',n,'op_id',op,'device_id',d,'amount_cents',quota.amount_cents::text));
 INSERT INTO public.msi_installment_payment_receipts(workspace_id,op_id,payment_op_id,entry_id,plan_id,installment_number,actor_user_id,device_id,fingerprint,plan_version,amount_cents,remaining_cents) VALUES(w,op,pop,eid,pid,n,actor,d,fp,revised,quota.amount_cents,remaining);
 RETURN jsonb_build_object('ok',true,'idempotent',false,'opId',op,'entryId',eid,'planId',pid,'planVersion',revised::text,'paidCents',quota.amount_cents::text,'remainingCents',remaining::text);
END $$;
REVOKE ALL ON FUNCTION public.apply_msi_installment_payment(jsonb) FROM PUBLIC,anon,authenticated;
