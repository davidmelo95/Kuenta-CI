-- NUBE-02-C2g: explicit whole settlement of future quotas only.
-- A recorded bank payment is assigned, not posted a second time.
CREATE TABLE public.msi_settlement_receipts (
 workspace_id uuid NOT NULL,op_id uuid NOT NULL,plan_id uuid NOT NULL,entry_id uuid NOT NULL,payment_op_id uuid,
 action text NOT NULL CHECK(action IN('settle_msi','assign_msi_settlement')),
 actor_user_id uuid NOT NULL REFERENCES auth.users(id),device_id uuid NOT NULL REFERENCES public.user_devices(id),
 fingerprint text NOT NULL CHECK(fingerprint ~ '^[0-9a-f]{64}$'),
 plan_version bigint NOT NULL CHECK(plan_version>1),amount_cents bigint NOT NULL CHECK(amount_cents>0),quota_count integer NOT NULL CHECK(quota_count BETWEEN 1 AND 60),
 reason text NOT NULL CHECK(char_length(reason) BETWEEN 1 AND 1000),created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(workspace_id,op_id),UNIQUE(workspace_id,plan_id),UNIQUE(workspace_id,entry_id),UNIQUE(workspace_id,payment_op_id),UNIQUE(workspace_id,op_id,plan_id),
 CHECK((action='settle_msi')=(payment_op_id IS NOT NULL)),CHECK(payment_op_id IS NULL OR payment_op_id<>op_id),
 FOREIGN KEY(workspace_id,op_id) REFERENCES public.sync_operations(workspace_id,op_id),
 FOREIGN KEY(workspace_id,payment_op_id) REFERENCES public.sync_operations(workspace_id,op_id),
 FOREIGN KEY(workspace_id,entry_id) REFERENCES public.journal_entries(workspace_id,id),
 FOREIGN KEY(workspace_id,plan_id) REFERENCES public.installment_plans(workspace_id,id)
);
CREATE TABLE public.msi_settlement_quotas (
 workspace_id uuid NOT NULL,op_id uuid NOT NULL,plan_id uuid NOT NULL,installment_number integer NOT NULL,
 amount_cents bigint NOT NULL CHECK(amount_cents>0),due_date date NOT NULL,before_status text NOT NULL CHECK(before_status='futura'),
 PRIMARY KEY(workspace_id,op_id,installment_number),
 FOREIGN KEY(workspace_id,op_id,plan_id) REFERENCES public.msi_settlement_receipts(workspace_id,op_id,plan_id),
 FOREIGN KEY(workspace_id,plan_id,installment_number) REFERENCES public.installment_schedule(workspace_id,plan_id,installment_number)
);
ALTER TABLE public.msi_settlement_receipts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.msi_settlement_quotas ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.msi_settlement_receipts,public.msi_settlement_quotas FROM PUBLIC,anon,authenticated;
CREATE TRIGGER immutable_msi_settlement_receipt BEFORE UPDATE OR DELETE ON public.msi_settlement_receipts FOR EACH ROW EXECUTE FUNCTION public.prevent_allocation_history_change();
CREATE TRIGGER immutable_msi_settlement_quota BEFORE UPDATE OR DELETE ON public.msi_settlement_quotas FOR EACH ROW EXECUTE FUNCTION public.prevent_allocation_history_change();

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
 IF NEW.operation_type='card_payment' AND NEW.installment_number IS NULL AND NEW.id<>plan.entry_id AND NEW.reversed_entry_id IS NULL AND NEW.replaces_entry_id IS NULL AND NEW.status='posted' THEN
  IF NOT EXISTS(SELECT 1 FROM public.msi_settlement_receipts sr WHERE sr.workspace_id=NEW.workspace_id AND sr.plan_id=plan.id AND sr.entry_id=NEW.id
   AND sr.amount_cents=(SELECT COALESCE(sum(amount_cents),0) FROM public.msi_settlement_quotas sq WHERE sq.workspace_id=sr.workspace_id AND sq.op_id=sr.op_id)
   AND sr.quota_count=(SELECT count(*) FROM public.msi_settlement_quotas sq WHERE sq.workspace_id=sr.workspace_id AND sq.op_id=sr.op_id)
   AND (SELECT count(*) FROM public.journal_lines WHERE workspace_id=NEW.workspace_id AND entry_id=NEW.id)=2
   AND EXISTS(SELECT 1 FROM public.journal_lines WHERE workspace_id=NEW.workspace_id AND entry_id=NEW.id AND account_id=plan.card_account_id AND signed_cents=sr.amount_cents AND currency='MXN')
   AND EXISTS(SELECT 1 FROM public.journal_lines l JOIN public.accounts a ON a.workspace_id=l.workspace_id AND a.id=l.account_id WHERE l.workspace_id=NEW.workspace_id AND l.entry_id=NEW.id AND l.signed_cents=-sr.amount_cents AND l.currency='MXN' AND a.kind IN('efectivo','debito','banco','ahorro','inversion'))
  ) THEN RAISE EXCEPTION 'Liquidación MSI sin evidencia.'; END IF;
  RETURN NEW;
 END IF;
 IF NEW.operation_type<>'card_payment' OR NEW.installment_number IS NULL OR NEW.id=plan.entry_id OR NEW.reversed_entry_id IS NOT NULL OR NEW.replaces_entry_id IS NOT NULL THEN RAISE EXCEPTION 'Vínculo MSI incompatible.'; END IF;
 SELECT * INTO quota FROM public.installment_schedule WHERE workspace_id=NEW.workspace_id AND plan_id=plan.id AND installment_number=NEW.installment_number;
 IF NOT FOUND OR NEW.economic_date<plan.purchase_date OR (SELECT count(*) FROM public.journal_lines WHERE workspace_id=NEW.workspace_id AND entry_id=NEW.id)<>2
 OR NOT EXISTS(SELECT 1 FROM public.journal_lines WHERE workspace_id=NEW.workspace_id AND entry_id=NEW.id AND account_id=plan.card_account_id AND signed_cents=quota.amount_cents AND currency='MXN')
 OR NOT EXISTS(SELECT 1 FROM public.journal_lines l JOIN public.accounts a ON a.workspace_id=l.workspace_id AND a.id=l.account_id WHERE l.workspace_id=NEW.workspace_id AND l.entry_id=NEW.id AND l.signed_cents=-quota.amount_cents AND l.currency='MXN' AND a.kind IN('efectivo','debito','banco','ahorro','inversion')) THEN RAISE EXCEPTION 'Partidas de pago MSI incompatibles.'; END IF;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION public.guard_staged_msi_entry() FROM PUBLIC,anon,authenticated;



CREATE FUNCTION public.apply_msi_settlement(c jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid:=auth.uid();w uuid;d uuid;op uuid;pid uuid;eid uuid;pop uuid;
 p jsonb;payment jsonb;q jsonb;k text;v text;typ text;fp text;reason_text text;expected bigint;revised bigint;
 pending_amount bigint;pending_count integer;debt_before numeric;reply jsonb;
 plan public.installment_plans%ROWTYPE;original public.journal_entries%ROWTYPE;prior public.msi_settlement_receipts%ROWTYPE;
 uuid_pattern text:='^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$';
BEGIN
 IF jsonb_typeof(c) IS DISTINCT FROM 'object' OR octet_length(c::text)>50000 THEN RAISE EXCEPTION 'Liquidación MSI inválida.'; END IF;
 IF (SELECT count(*) FROM jsonb_object_keys(c))<>9 OR NOT(c ?& ARRAY['protocolVersion','sourceSchemaVersion','workspaceId','deviceId','opId','baseVersion','createdAt','type','payload'])
 OR c->'protocolVersion' IS DISTINCT FROM '1'::jsonb OR c->'sourceSchemaVersion' IS DISTINCT FROM '32'::jsonb OR jsonb_typeof(c->'type') IS DISTINCT FROM 'string' OR c->>'type' NOT IN('settle_msi','assign_msi_settlement')
 OR jsonb_typeof(c->'baseVersion') IS DISTINCT FROM 'string' OR c->>'baseVersion' !~ '^[1-9][0-9]{0,18}$' OR (c->>'baseVersion')::numeric>=9223372036854775807 THEN RAISE EXCEPTION 'Liquidación MSI inválida.'; END IF;
 FOREACH k IN ARRAY ARRAY['workspaceId','deviceId','opId'] LOOP
  IF jsonb_typeof(c->k) IS DISTINCT FROM 'string' OR (c->>k) COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'UUID inválido.'; END IF;
 END LOOP;
 v:=c->>'createdAt';
 IF jsonb_typeof(c->'createdAt') IS DISTINCT FROM 'string' OR v !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}Z$' OR left(v,4)='0000' OR to_char(v::timestamptz AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')<>v THEN RAISE EXCEPTION 'Fecha inválida.'; END IF;
 w:=(c->>'workspaceId')::uuid;d:=(c->>'deviceId')::uuid;op:=(c->>'opId')::uuid;expected:=(c->>'baseVersion')::bigint;typ:=c->>'type';p:=c->'payload';
 IF jsonb_typeof(p) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Liquidación MSI inválida.'; END IF;
 IF (SELECT count(*) FROM jsonb_object_keys(p))<>3 OR NOT(p ?& ARRAY['planId','reason'])
 OR jsonb_typeof(p->'planId') IS DISTINCT FROM 'string' OR (p->>'planId') COLLATE "C" !~ uuid_pattern
 OR jsonb_typeof(p->'reason') IS DISTINCT FROM 'string' OR char_length(p->>'reason') NOT BETWEEN 1 AND 1000 OR p->>'reason'<>btrim(p->>'reason') OR (p->>'reason') COLLATE "C" ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Liquidación MSI inválida.'; END IF;
 pid:=(p->>'planId')::uuid;reason_text:=p->>'reason';
 IF pid=w THEN RAISE EXCEPTION 'Identidad MSI incompatible.'; END IF;
 IF typ='settle_msi' THEN
  payment:=p->'payment';
  IF jsonb_typeof(payment) IS DISTINCT FROM 'object' OR payment->'type' IS DISTINCT FROM '"card_payment"'::jsonb OR payment->'workspaceId' IS DISTINCT FROM c->'workspaceId' OR payment->'deviceId' IS DISTINCT FROM c->'deviceId' OR payment->'protocolVersion' IS DISTINCT FROM c->'protocolVersion' OR payment->'sourceSchemaVersion' IS DISTINCT FROM c->'sourceSchemaVersion' OR payment->'baseVersion' IS DISTINCT FROM '"0"'::jsonb OR jsonb_typeof(payment->'opId') IS DISTINCT FROM 'string' OR (payment->>'opId') COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'Liquidación MSI incompatible.'; END IF;
  pop:=(payment->>'opId')::uuid;q:=payment->'payload';
  IF pop=op OR jsonb_typeof(q) IS DISTINCT FROM 'object' OR q->'feeCents' IS DISTINCT FROM '"0"'::jsonb OR q->'feeLineId' IS DISTINCT FROM 'null'::jsonb OR q->'notes' IS DISTINCT FROM 'null'::jsonb OR q->'tags' IS DISTINCT FROM '[]'::jsonb OR q?'creditInstrumentId' THEN RAISE EXCEPTION 'Liquidación MSI incompatible.'; END IF;
 ELSE
  IF jsonb_typeof(p->'entryId') IS DISTINCT FROM 'string' OR (p->>'entryId') COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'UUID inválido.'; END IF;
  eid:=(p->>'entryId')::uuid;
  IF eid IN(w,pid) THEN RAISE EXCEPTION 'Identidad MSI incompatible.'; END IF;
 END IF;
 IF actor IS NULL OR NOT public.is_workspace_member(w,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Liquidación MSI no autorizada.' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.workspaces WHERE id=w AND currency='MXN' FOR UPDATE;
 IF NOT FOUND OR NOT public.is_workspace_member(w,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Liquidación MSI no autorizada.' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.user_devices WHERE id=d AND user_id=actor AND revoked_at IS NULL FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Liquidación MSI no autorizada.' USING ERRCODE='42501'; END IF;
 v:=jsonb_set(jsonb_set(c,'{protocolVersion}','1'::jsonb),'{sourceSchemaVersion}','32'::jsonb)::text;
 IF typ='settle_msi' THEN v:=jsonb_set(jsonb_set(v::jsonb,'{payload,payment,protocolVersion}','1'::jsonb),'{payload,payment,sourceSchemaVersion}','32'::jsonb)::text; END IF;
 fp:=encode(sha256(convert_to(jsonb_build_object('actor',actor,'command',v::jsonb)::text,'UTF8')),'hex');
 SELECT * INTO prior FROM public.msi_settlement_receipts WHERE workspace_id=w AND op_id=op;
 IF FOUND THEN
  IF prior.actor_user_id<>actor OR prior.device_id<>d OR prior.fingerprint<>fp THEN RAISE EXCEPTION 'Conflicto de operación.' USING ERRCODE='23505'; END IF;
  RETURN jsonb_build_object('ok',true,'idempotent',true,'opId',op,'entryId',prior.entry_id,'planId',prior.plan_id,'planVersion',prior.plan_version::text,'paidCents',prior.amount_cents::text,'quotaCount',prior.quota_count,'remainingCents','0');
 END IF;
 IF EXISTS(SELECT 1 FROM public.sync_operations WHERE workspace_id=w AND op_id IN(op,pop)) OR EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=w AND op_id IN(op,pop)) THEN RAISE EXCEPTION 'Conflicto de operación.' USING ERRCODE='23505'; END IF;
 SELECT a.* INTO plan FROM public.installment_plans a JOIN public.msi_purchase_receipts mr ON mr.workspace_id=a.workspace_id AND mr.plan_id=a.id WHERE a.workspace_id=w AND a.id=pid FOR UPDATE OF a;
 IF NOT FOUND OR plan.is_cancelled OR plan.is_historical_import OR NOT EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=w AND id=plan.entry_id AND installment_plan_id=pid AND status IN('posted','reconciled')) THEN RAISE EXCEPTION 'Plan MSI activo requerido.'; END IF;
 IF plan.version<>expected THEN RAISE EXCEPTION 'Versión MSI desactualizada.' USING ERRCODE='40001'; END IF;
 IF EXISTS(SELECT 1 FROM public.msi_settlement_receipts WHERE workspace_id=w AND plan_id=pid) THEN RAISE EXCEPTION 'Plan ya liquidado.'; END IF;
 IF (SELECT count(*) FROM public.installment_schedule WHERE workspace_id=w AND plan_id=pid)<>plan.months OR (SELECT sum(amount_cents) FROM public.installment_schedule WHERE workspace_id=w AND plan_id=pid) IS DISTINCT FROM plan.total_cents::numeric
 OR EXISTS(SELECT 1 FROM public.installment_schedule s WHERE s.workspace_id=w AND s.plan_id=pid AND (s.status NOT IN('pagada','futura') OR s.installment_number>plan.months OR (s.status='pagada' AND NOT EXISTS(SELECT 1 FROM public.journal_entries e WHERE e.workspace_id=w AND e.installment_plan_id=pid AND e.installment_number=s.installment_number AND e.status IN('posted','reconciled'))))) THEN RAISE EXCEPTION 'Solo se liquidan cuotas futuras con historial verificable.'; END IF;
 SELECT COALESCE(sum(amount_cents),0)::bigint,count(*)::integer INTO pending_amount,pending_count FROM public.installment_schedule WHERE workspace_id=w AND plan_id=pid AND status='futura';
 IF pending_amount<=0 OR pending_count=0 THEN RAISE EXCEPTION 'No hay cuotas futuras por liquidar.'; END IF;
 IF typ='settle_msi' THEN
  IF q->>'amountCents' IS DISTINCT FROM pending_amount::text OR q->>'toAccountId' IS DISTINCT FROM plan.card_account_id::text THEN RAISE EXCEPTION 'Importe o tarjeta de liquidación incompatible.'; END IF;
  reply:=public.apply_ordinary_ledger(payment);
  IF reply->>'idempotent' IS DISTINCT FROM 'false' THEN RAISE EXCEPTION 'Pago previamente aplicado.'; END IF;
  eid:=(reply->>'entryId')::uuid;
  IF pid IN(w,eid,(q->>'debitLineId')::uuid,(q->>'creditLineId')::uuid,(q->>'fromAccountId')::uuid,(q->>'toAccountId')::uuid) THEN RAISE EXCEPTION 'Identidad MSI incompatible.'; END IF;
 END IF;
 SELECT e.* INTO original FROM public.journal_entries e JOIN public.ordinary_ledger_receipts o ON o.workspace_id=e.workspace_id AND o.entry_id=e.id WHERE e.workspace_id=w AND e.id=eid FOR UPDATE OF e;
 IF NOT FOUND OR original.operation_type<>'card_payment' OR original.status<>'posted' OR original.reversed_entry_id IS NOT NULL OR original.replaces_entry_id IS NOT NULL OR original.installment_plan_id IS NOT NULL OR original.installment_number IS NOT NULL OR original.loan_id IS NOT NULL OR original.shared_expense_id IS NOT NULL OR original.shared_participant_id IS NOT NULL OR original.credit_instrument_id IS NOT NULL OR original.economic_date<plan.purchase_date OR original.economic_date>(clock_timestamp() AT TIME ZONE (SELECT timezone FROM public.workspaces WHERE id=w))::date
 OR EXISTS(SELECT 1 FROM public.msi_installment_payment_receipts WHERE workspace_id=w AND entry_id=eid)
 OR EXISTS(SELECT 1 FROM public.msi_settlement_receipts WHERE workspace_id=w AND entry_id=eid)
 OR EXISTS(SELECT 1 FROM public.purchase_attribution_revisions WHERE workspace_id=w AND entry_id=eid) THEN RAISE EXCEPTION 'Pago ordinario vigente requerido.'; END IF;
 IF (SELECT count(*) FROM public.journal_lines WHERE workspace_id=w AND entry_id=eid)<>2
 OR NOT EXISTS(SELECT 1 FROM public.journal_lines WHERE workspace_id=w AND entry_id=eid AND account_id=plan.card_account_id AND signed_cents=pending_amount AND currency='MXN')
 OR NOT EXISTS(SELECT 1 FROM public.journal_lines l JOIN public.accounts a ON a.workspace_id=l.workspace_id AND a.id=l.account_id WHERE l.workspace_id=w AND l.entry_id=eid AND l.signed_cents=-pending_amount AND l.currency='MXN' AND a.kind IN('efectivo','debito','banco','ahorro','inversion') AND a.currency='MXN')
 OR EXISTS(SELECT 1 FROM public.journal_lines WHERE workspace_id=w AND entry_id=eid AND (original_currency IS NOT NULL OR original_amount_cents IS NOT NULL OR exchange_rate IS NOT NULL)) THEN RAISE EXCEPTION 'Partidas de liquidación incompatibles.'; END IF;
 IF EXISTS(SELECT 1 FROM public.installment_schedule WHERE workspace_id=w AND plan_id=pid AND status='futura' AND due_date<=original.economic_date)
 OR EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=w AND installment_plan_id=pid AND installment_number IS NOT NULL AND status IN('posted','reconciled') AND economic_date>original.economic_date) THEN RAISE EXCEPTION 'Liquidación requiere cuotas estrictamente futuras y pagos anteriores.'; END IF;
 SELECT -COALESCE(sum(l.signed_cents),0) INTO debt_before FROM public.journal_lines l JOIN public.journal_entries e ON e.workspace_id=l.workspace_id AND e.id=l.entry_id
 WHERE l.workspace_id=w AND l.account_id=plan.card_account_id AND l.currency='MXN' AND e.id<>eid AND e.status IN('posted','reconciled','reversed') AND e.economic_date<=original.economic_date;
 IF debt_before<pending_amount THEN RAISE EXCEPTION 'Liquidación excede deuda contable previa.'; END IF;
 revised:=expected+1;
 INSERT INTO public.sync_operations(workspace_id,op_id,actor_user_id,command_type,base_version,status,result_entry_id,command_fingerprint) VALUES(w,op,actor,typ,expected,'applied',eid,fp);
 INSERT INTO public.msi_settlement_receipts(workspace_id,op_id,plan_id,entry_id,payment_op_id,action,actor_user_id,device_id,fingerprint,plan_version,amount_cents,quota_count,reason)
 VALUES(w,op,pid,eid,pop,typ,actor,d,fp,revised,pending_amount,pending_count,reason_text);
 INSERT INTO public.msi_settlement_quotas(workspace_id,op_id,plan_id,installment_number,amount_cents,due_date,before_status)
 SELECT w,op,pid,installment_number,amount_cents,due_date,status FROM public.installment_schedule WHERE workspace_id=w AND plan_id=pid AND status='futura';
 UPDATE public.journal_entries SET installment_plan_id=pid WHERE workspace_id=w AND id=eid;
 UPDATE public.installment_schedule SET status='pagada' WHERE workspace_id=w AND plan_id=pid AND status='futura';
 UPDATE public.installment_plans SET version=revised WHERE workspace_id=w AND id=pid;
 INSERT INTO public.change_feed(workspace_id,entity_table,entity_id,action,actor_user_id) VALUES(w,'journal_entries',eid,'update',actor);
 INSERT INTO public.audit_events(workspace_id,actor_user_id,event_type,metadata) VALUES(w,actor,typ,jsonb_build_object('entry_id',eid,'plan_id',pid,'op_id',op,'device_id',d,'reason',reason_text,'amount_cents',pending_amount::text,'quota_count',pending_count));
 RETURN jsonb_build_object('ok',true,'idempotent',false,'opId',op,'entryId',eid,'planId',pid,'planVersion',revised::text,'paidCents',pending_amount::text,'quotaCount',pending_count,'remainingCents','0');
END $$;
REVOKE ALL ON FUNCTION public.apply_msi_settlement(jsonb) FROM PUBLIC,anon,authenticated;
