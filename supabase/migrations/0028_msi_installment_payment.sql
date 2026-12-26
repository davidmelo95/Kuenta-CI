-- NUBE-02-C2d: a newly recorded real card payment, allocated to exactly one MSI quota.
-- Existing bank payments must be assigned, not posted again; that is a later contract.
CREATE UNIQUE INDEX idx_msi_single_quota_payment ON public.journal_entries(workspace_id,installment_plan_id,installment_number)
 WHERE installment_plan_id IS NOT NULL AND installment_number IS NOT NULL;
CREATE TABLE public.msi_installment_payment_receipts (
 workspace_id uuid NOT NULL,op_id uuid NOT NULL,payment_op_id uuid NOT NULL,entry_id uuid NOT NULL,plan_id uuid NOT NULL,installment_number integer NOT NULL,
 actor_user_id uuid NOT NULL REFERENCES auth.users(id),device_id uuid NOT NULL REFERENCES public.user_devices(id),
 fingerprint text NOT NULL CHECK(fingerprint ~ '^[0-9a-f]{64}$'),plan_version bigint NOT NULL CHECK(plan_version>1),amount_cents bigint NOT NULL CHECK(amount_cents>0),remaining_cents bigint NOT NULL CHECK(remaining_cents>=0),
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(workspace_id,op_id),UNIQUE(workspace_id,entry_id),UNIQUE(workspace_id,payment_op_id),UNIQUE(workspace_id,plan_id,installment_number),
 CHECK(op_id<>payment_op_id),
 FOREIGN KEY(workspace_id,op_id) REFERENCES public.sync_operations(workspace_id,op_id),
 FOREIGN KEY(workspace_id,payment_op_id) REFERENCES public.sync_operations(workspace_id,op_id),
 FOREIGN KEY(workspace_id,entry_id) REFERENCES public.journal_entries(workspace_id,id),
 FOREIGN KEY(workspace_id,plan_id,installment_number) REFERENCES public.installment_schedule(workspace_id,plan_id,installment_number)
);
ALTER TABLE public.msi_installment_payment_receipts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.msi_installment_payment_receipts FROM PUBLIC,anon,authenticated;
CREATE TRIGGER immutable_msi_payment_receipt BEFORE UPDATE OR DELETE ON public.msi_installment_payment_receipts FOR EACH ROW EXECUTE FUNCTION public.prevent_allocation_history_change();

CREATE OR REPLACE FUNCTION public.guard_staged_msi_entry() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE plan public.installment_plans%ROWTYPE; quota public.installment_schedule%ROWTYPE;
BEGIN
 IF TG_OP='UPDATE' THEN
  IF OLD.installment_plan_id IS NOT NULL AND (NEW.installment_plan_id,NEW.installment_number,NEW.status) IS DISTINCT FROM (OLD.installment_plan_id,OLD.installment_number,OLD.status) THEN RAISE EXCEPTION 'MSI requiere contrato especializado.'; END IF;
 END IF;
 IF NEW.reversed_entry_id IS NOT NULL AND EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=NEW.workspace_id AND id=NEW.reversed_entry_id AND installment_plan_id IS NOT NULL) THEN RAISE EXCEPTION 'MSI requiere contrato especializado.'; END IF;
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

CREATE FUNCTION public.apply_msi_installment_payment(c jsonb) RETURNS jsonb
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
 IF NOT FOUND OR quota.status NOT IN('facturada','futura') OR EXISTS(SELECT 1 FROM public.msi_installment_payment_receipts WHERE workspace_id=w AND plan_id=pid AND installment_number=n) THEN RAISE EXCEPTION 'Cuota MSI no disponible.'; END IF;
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
