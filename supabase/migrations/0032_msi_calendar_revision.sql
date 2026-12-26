-- NUBE-02-C2h2: prospective, principal-neutral calendar changes.
-- Official statement and refund adjustments require separate contracts.
CREATE TABLE public.msi_calendar_revision_receipts (
 workspace_id uuid NOT NULL,op_id uuid NOT NULL,plan_id uuid NOT NULL,
 actor_user_id uuid NOT NULL REFERENCES auth.users(id),device_id uuid NOT NULL REFERENCES public.user_devices(id),
 fingerprint text NOT NULL CHECK(fingerprint ~ '^[0-9a-f]{64}$'),plan_version bigint NOT NULL CHECK(plan_version>1),
 effective_date date NOT NULL,reason text NOT NULL CHECK(char_length(reason) BETWEEN 1 AND 1000),
 change_count integer NOT NULL CHECK(change_count BETWEEN 1 AND 60),remaining_cents bigint NOT NULL CHECK(remaining_cents>0),
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(workspace_id,op_id),UNIQUE(workspace_id,op_id,plan_id),UNIQUE(workspace_id,plan_id,plan_version),
 FOREIGN KEY(workspace_id,op_id) REFERENCES public.sync_operations(workspace_id,op_id),
 FOREIGN KEY(workspace_id,plan_id) REFERENCES public.installment_plans(workspace_id,id)
);
CREATE TABLE public.msi_calendar_revision_items (
 workspace_id uuid NOT NULL,op_id uuid NOT NULL,plan_id uuid NOT NULL,installment_number integer NOT NULL,
 before_due_date date NOT NULL,after_due_date date NOT NULL,before_amount_cents bigint NOT NULL CHECK(before_amount_cents>0),after_amount_cents bigint NOT NULL CHECK(after_amount_cents>0),
 before_status text NOT NULL CHECK(before_status='futura'),
 PRIMARY KEY(workspace_id,op_id,installment_number),
 CHECK((before_due_date,before_amount_cents) IS DISTINCT FROM (after_due_date,after_amount_cents)),
 FOREIGN KEY(workspace_id,op_id,plan_id) REFERENCES public.msi_calendar_revision_receipts(workspace_id,op_id,plan_id),
 FOREIGN KEY(workspace_id,plan_id,installment_number) REFERENCES public.installment_schedule(workspace_id,plan_id,installment_number)
);
ALTER TABLE public.msi_calendar_revision_receipts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.msi_calendar_revision_items ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.msi_calendar_revision_receipts,public.msi_calendar_revision_items FROM PUBLIC,anon,authenticated;
CREATE TRIGGER immutable_msi_calendar_revision BEFORE UPDATE OR DELETE ON public.msi_calendar_revision_receipts FOR EACH ROW EXECUTE FUNCTION public.prevent_allocation_history_change();
CREATE TRIGGER immutable_msi_calendar_revision_item BEFORE UPDATE OR DELETE ON public.msi_calendar_revision_items FOR EACH ROW EXECUTE FUNCTION public.prevent_allocation_history_change();

CREATE FUNCTION public.guard_msi_calendar_terms() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
BEGIN
 IF (NEW.id,NEW.workspace_id,NEW.plan_id,NEW.installment_number) IS DISTINCT FROM (OLD.id,OLD.workspace_id,OLD.plan_id,OLD.installment_number) THEN RAISE EXCEPTION 'Identidad de cuota MSI inmutable.'; END IF;
 IF (NEW.due_date,NEW.amount_cents) IS DISTINCT FROM (OLD.due_date,OLD.amount_cents) THEN
  IF OLD.status<>'futura' OR NEW.status<>OLD.status OR NOT EXISTS(
   SELECT 1 FROM public.msi_calendar_revision_items i JOIN public.msi_calendar_revision_receipts r ON r.workspace_id=i.workspace_id AND r.op_id=i.op_id AND r.plan_id=i.plan_id
   JOIN public.installment_plans p ON p.workspace_id=i.workspace_id AND p.id=i.plan_id
   WHERE i.workspace_id=OLD.workspace_id AND i.plan_id=OLD.plan_id AND i.installment_number=OLD.installment_number AND r.plan_version=p.version+1
   AND (i.before_due_date,i.before_amount_cents,i.before_status)=(OLD.due_date,OLD.amount_cents,OLD.status)
   AND (i.after_due_date,i.after_amount_cents)=(NEW.due_date,NEW.amount_cents)) THEN RAISE EXCEPTION 'Cambio de calendario MSI sin revisión autorizada.'; END IF;
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER trg_msi_calendar_terms BEFORE UPDATE ON public.installment_schedule FOR EACH ROW EXECUTE FUNCTION public.guard_msi_calendar_terms();
REVOKE ALL ON FUNCTION public.guard_msi_calendar_terms() FROM PUBLIC,anon,authenticated;

-- Conservative whole-plan chronology: historical payment application and undo
-- cannot cross an already recorded calendar revision. Retry receipts do not write.
CREATE FUNCTION public.guard_msi_calendar_payment_chronology() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
BEGIN
 IF NEW.operation_type='card_payment' THEN
  IF NEW.installment_plan_id IS NOT NULL AND (NEW.installment_plan_id,NEW.installment_number) IS DISTINCT FROM (OLD.installment_plan_id,OLD.installment_number)
   AND EXISTS(SELECT 1 FROM public.msi_calendar_revision_receipts r WHERE r.workspace_id=NEW.workspace_id AND r.plan_id=NEW.installment_plan_id AND r.effective_date>NEW.economic_date) THEN RAISE EXCEPTION 'Pago anterior a revisión MSI vigente.'; END IF;
  IF OLD.installment_plan_id IS NOT NULL AND (NEW.installment_plan_id,NEW.installment_number,NEW.status) IS DISTINCT FROM (OLD.installment_plan_id,OLD.installment_number,OLD.status)
   AND EXISTS(SELECT 1 FROM public.msi_calendar_revision_receipts r WHERE r.workspace_id=OLD.workspace_id AND r.plan_id=OLD.installment_plan_id AND r.effective_date>=OLD.economic_date) THEN RAISE EXCEPTION 'Corrección alcanza una revisión MSI posterior.'; END IF;
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER trg_msi_calendar_payment_chronology BEFORE UPDATE ON public.journal_entries FOR EACH ROW EXECUTE FUNCTION public.guard_msi_calendar_payment_chronology();
REVOKE ALL ON FUNCTION public.guard_msi_calendar_payment_chronology() FROM PUBLIC,anon,authenticated;

CREATE FUNCTION public.apply_msi_calendar_revision(c jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid:=auth.uid();w uuid;d uuid;op uuid;pid uuid;p jsonb;k text;v text;reason_text text;fp text;dt date;due date;
 expected bigint;revised bigint;remaining bigint;n integer;amount bigint;delta numeric:=0;
 nums integer[]:=ARRAY[]::integer[];item jsonb;normalized jsonb:='[]'::jsonb;evidence jsonb:='[]'::jsonb;
 plan public.installment_plans%ROWTYPE;quota public.installment_schedule%ROWTYPE;prior public.msi_calendar_revision_receipts%ROWTYPE;
 uuid_pattern text:='^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$';
BEGIN
 IF jsonb_typeof(c) IS DISTINCT FROM 'object' OR octet_length(c::text)>20000 THEN RAISE EXCEPTION 'Revisión MSI inválida.'; END IF;
 IF (SELECT count(*) FROM jsonb_object_keys(c))<>9 OR NOT(c ?& ARRAY['protocolVersion','sourceSchemaVersion','workspaceId','deviceId','opId','baseVersion','createdAt','type','payload'])
 OR c->'protocolVersion' IS DISTINCT FROM '1'::jsonb OR c->'sourceSchemaVersion' IS DISTINCT FROM '32'::jsonb OR c->'type' IS DISTINCT FROM '"revise_msi_calendar"'::jsonb
 OR jsonb_typeof(c->'baseVersion') IS DISTINCT FROM 'string' OR c->>'baseVersion' !~ '^[1-9][0-9]{0,18}$' OR (c->>'baseVersion')::numeric>=9223372036854775807 THEN RAISE EXCEPTION 'Revisión MSI inválida.'; END IF;
 FOREACH k IN ARRAY ARRAY['workspaceId','deviceId','opId'] LOOP
  IF jsonb_typeof(c->k) IS DISTINCT FROM 'string' OR (c->>k) COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'UUID inválido.'; END IF;
 END LOOP;
 v:=c->>'createdAt';
 IF jsonb_typeof(c->'createdAt') IS DISTINCT FROM 'string' OR v !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}Z$' OR left(v,4)='0000' OR to_char(v::timestamptz AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')<>v THEN RAISE EXCEPTION 'Fecha inválida.'; END IF;
 w:=(c->>'workspaceId')::uuid;d:=(c->>'deviceId')::uuid;op:=(c->>'opId')::uuid;expected:=(c->>'baseVersion')::bigint;p:=c->'payload';
 IF jsonb_typeof(p) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Revisión MSI inválida.'; END IF;
 IF (SELECT count(*) FROM jsonb_object_keys(p))<>4 OR NOT(p ?& ARRAY['planId','effectiveDate','reason','changes'])
 OR jsonb_typeof(p->'planId') IS DISTINCT FROM 'string' OR (p->>'planId') COLLATE "C" !~ uuid_pattern
 OR jsonb_typeof(p->'reason') IS DISTINCT FROM 'string' OR char_length(p->>'reason') NOT BETWEEN 1 AND 1000 OR p->>'reason'<>btrim(p->>'reason') OR (p->>'reason') COLLATE "C" ~ '[[:cntrl:]]'
 OR jsonb_typeof(p->'changes') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Revisión MSI inválida.'; END IF;
 IF jsonb_array_length(p->'changes') NOT BETWEEN 1 AND 60 THEN RAISE EXCEPTION 'Revisión MSI inválida.'; END IF;
 pid:=(p->>'planId')::uuid;reason_text:=p->>'reason';
 IF pid IN(w,op) OR w=op THEN RAISE EXCEPTION 'Identidad MSI incompatible.'; END IF;
 v:=p->>'effectiveDate';
 IF jsonb_typeof(p->'effectiveDate') IS DISTINCT FROM 'string' OR v !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' OR left(v,4)='0000' OR to_char(v::date,'YYYY-MM-DD')<>v THEN RAISE EXCEPTION 'Fecha inválida.'; END IF;
 dt:=v::date;
 FOR item IN SELECT value FROM jsonb_array_elements(p->'changes') LOOP
  IF jsonb_typeof(item) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Cuota MSI inválida.'; END IF;
  IF (SELECT count(*) FROM jsonb_object_keys(item))<>3 OR NOT(item ?& ARRAY['number','dueDate','amountCents'])
  OR jsonb_typeof(item->'number') IS DISTINCT FROM 'number' OR (item->>'number')::numeric NOT BETWEEN 1 AND 60 OR trunc((item->>'number')::numeric)<>(item->>'number')::numeric
  OR jsonb_typeof(item->'amountCents') IS DISTINCT FROM 'string' OR item->>'amountCents' !~ '^[1-9][0-9]{0,18}$' OR (item->>'amountCents')::numeric>9223372036854775807 THEN RAISE EXCEPTION 'Cuota MSI inválida.'; END IF;
  n:=(item->>'number')::numeric::integer;v:=item->>'dueDate';
  IF jsonb_typeof(item->'dueDate') IS DISTINCT FROM 'string' OR v !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' OR left(v,4)='0000' OR to_char(v::date,'YYYY-MM-DD')<>v THEN RAISE EXCEPTION 'Fecha inválida.'; END IF;
  IF n=ANY(nums) OR v::date<=dt THEN RAISE EXCEPTION 'Cuota duplicada o no futura.'; END IF;
  nums:=array_append(nums,n);normalized:=normalized||jsonb_build_array(jsonb_set(item,'{number}',to_jsonb(n)));
 END LOOP;
 IF actor IS NULL OR NOT public.is_workspace_member(w,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Revisión MSI no autorizada.' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.workspaces WHERE id=w AND currency='MXN' FOR UPDATE;
 IF NOT FOUND OR NOT public.is_workspace_member(w,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Revisión MSI no autorizada.' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.user_devices WHERE id=d AND user_id=actor AND revoked_at IS NULL FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Revisión MSI no autorizada.' USING ERRCODE='42501'; END IF;
 fp:=encode(sha256(convert_to(jsonb_build_object('actor',actor,'command',jsonb_set(jsonb_set(jsonb_set(c,'{protocolVersion}','1'::jsonb),'{sourceSchemaVersion}','32'::jsonb),'{payload,changes}',normalized))::text,'UTF8')),'hex');
 SELECT * INTO prior FROM public.msi_calendar_revision_receipts WHERE workspace_id=w AND op_id=op;
 IF FOUND THEN
  IF prior.actor_user_id<>actor OR prior.device_id<>d OR prior.fingerprint<>fp THEN RAISE EXCEPTION 'Conflicto de operación.' USING ERRCODE='23505'; END IF;
  RETURN jsonb_build_object('ok',true,'idempotent',true,'opId',op,'planId',prior.plan_id,'planVersion',prior.plan_version::text,'remainingCents',prior.remaining_cents::text,'changeCount',prior.change_count);
 END IF;
 IF EXISTS(SELECT 1 FROM public.sync_operations WHERE workspace_id=w AND op_id=op) OR EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=w AND op_id=op) THEN RAISE EXCEPTION 'Conflicto de operación.' USING ERRCODE='23505'; END IF;
 SELECT a.* INTO plan FROM public.installment_plans a JOIN public.msi_purchase_receipts mr ON mr.workspace_id=a.workspace_id AND mr.plan_id=a.id WHERE a.workspace_id=w AND a.id=pid FOR UPDATE OF a;
 IF NOT FOUND OR plan.is_cancelled OR plan.is_historical_import OR NOT EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=w AND id=plan.entry_id AND installment_plan_id=pid AND status IN('posted','reconciled')) THEN RAISE EXCEPTION 'Plan MSI activo requerido.'; END IF;
 IF plan.version<>expected THEN RAISE EXCEPTION 'Versión MSI desactualizada.' USING ERRCODE='40001'; END IF;
 IF dt<plan.purchase_date OR dt>(clock_timestamp() AT TIME ZONE (SELECT timezone FROM public.workspaces WHERE id=w))::date
 OR EXISTS(SELECT 1 FROM public.msi_calendar_revision_receipts WHERE workspace_id=w AND plan_id=pid AND effective_date>dt)
 OR EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=w AND installment_plan_id=pid AND operation_type='card_payment' AND status IN('posted','reconciled') AND economic_date>=dt)
 OR EXISTS(SELECT 1 FROM public.msi_settlement_receipts s WHERE s.workspace_id=w AND s.plan_id=pid AND NOT EXISTS(SELECT 1 FROM public.msi_settlement_undo_receipts u WHERE u.workspace_id=s.workspace_id AND u.settlement_op_id=s.op_id)) THEN RAISE EXCEPTION 'Fecha o historial de revisión MSI incompatible.'; END IF;
 IF (SELECT count(*) FROM public.installment_schedule WHERE workspace_id=w AND plan_id=pid)<>plan.months
 OR (SELECT sum(amount_cents) FROM public.installment_schedule WHERE workspace_id=w AND plan_id=pid) IS DISTINCT FROM plan.total_cents::numeric
 OR EXISTS(SELECT 1 FROM public.installment_schedule WHERE workspace_id=w AND plan_id=pid AND (status='cancelada' OR installment_number>plan.months)) THEN RAISE EXCEPTION 'Calendario MSI incompatible.'; END IF;
 FOR item IN SELECT value FROM jsonb_array_elements(normalized) LOOP
  n:=(item->>'number')::integer;due:=(item->>'dueDate')::date;amount:=(item->>'amountCents')::bigint;
  SELECT * INTO quota FROM public.installment_schedule WHERE workspace_id=w AND plan_id=pid AND installment_number=n FOR UPDATE;
  IF NOT FOUND OR quota.status<>'futura' OR quota.due_date<=dt OR (quota.due_date,quota.amount_cents)=(due,amount) THEN RAISE EXCEPTION 'Solo se modifican cuotas futuras con cambios reales.'; END IF;
  delta:=delta+amount::numeric-quota.amount_cents;
  evidence:=evidence||jsonb_build_array(jsonb_build_object('number',n,'beforeDate',quota.due_date,'afterDate',due,'beforeAmount',quota.amount_cents::text,'afterAmount',amount::text,'beforeStatus',quota.status));
 END LOOP;
 IF delta<>0 THEN RAISE EXCEPTION 'Una revisión sin devolución no cambia el principal.'; END IF;
 IF EXISTS(
  SELECT 1 FROM (
   SELECT installment_number,new_due,lag(new_due) OVER(ORDER BY installment_number) AS previous_due FROM (
    SELECT s.installment_number,COALESCE((i.value->>'dueDate')::date,s.due_date) AS new_due FROM public.installment_schedule s LEFT JOIN LATERAL
    (SELECT value FROM jsonb_array_elements(normalized) WHERE (value->>'number')::integer=s.installment_number) i ON true
    WHERE s.workspace_id=w AND s.plan_id=pid
   ) x
  ) y WHERE new_due<=previous_due
 ) THEN RAISE EXCEPTION 'Vencimientos MSI fuera de orden.'; END IF;
 SELECT sum(amount_cents)::bigint INTO remaining FROM public.installment_schedule WHERE workspace_id=w AND plan_id=pid AND status IN('facturada','futura');
 revised:=expected+1;
 INSERT INTO public.sync_operations(workspace_id,op_id,actor_user_id,command_type,base_version,status,result_entry_id,command_fingerprint) VALUES(w,op,actor,'revise_msi_calendar',expected,'applied',plan.entry_id,fp);
 INSERT INTO public.msi_calendar_revision_receipts(workspace_id,op_id,plan_id,actor_user_id,device_id,fingerprint,plan_version,effective_date,reason,change_count,remaining_cents)
 VALUES(w,op,pid,actor,d,fp,revised,dt,reason_text,cardinality(nums),remaining);
 FOR item IN SELECT value FROM jsonb_array_elements(evidence) LOOP
  n:=(item->>'number')::integer;due:=(item->>'afterDate')::date;amount:=(item->>'afterAmount')::bigint;
  INSERT INTO public.msi_calendar_revision_items(workspace_id,op_id,plan_id,installment_number,before_due_date,after_due_date,before_amount_cents,after_amount_cents,before_status)
  VALUES(w,op,pid,n,(item->>'beforeDate')::date,due,(item->>'beforeAmount')::bigint,amount,item->>'beforeStatus');
  UPDATE public.installment_schedule SET due_date=due,amount_cents=amount WHERE workspace_id=w AND plan_id=pid AND installment_number=n;
 END LOOP;
 UPDATE public.installment_plans SET version=revised WHERE workspace_id=w AND id=pid;
 INSERT INTO public.audit_events(workspace_id,actor_user_id,event_type,metadata) VALUES(w,actor,'msi_calendar_revised',jsonb_build_object('plan_id',pid,'op_id',op,'device_id',d,'effective_date',dt,'reason',reason_text,'changes',evidence));
 RETURN jsonb_build_object('ok',true,'idempotent',false,'opId',op,'planId',pid,'planVersion',revised::text,'remainingCents',remaining::text,'changeCount',cardinality(nums));
END $$;
REVOKE ALL ON FUNCTION public.apply_msi_calendar_revision(jsonb) FROM PUBLIC,anon,authenticated;
