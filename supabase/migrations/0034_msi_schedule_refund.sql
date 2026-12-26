-- C2h4/C2h5: atomic commercial credit and explicit reduction of future principal.
-- Original purchase principal remains immutable; zero quotas are cancelled.
ALTER TABLE public.installment_schedule DROP CONSTRAINT installment_schedule_amount_cents_check;
ALTER TABLE public.installment_schedule ADD CONSTRAINT msi_quota_amount_status CHECK((status='cancelada' AND amount_cents=0) OR (status<>'cancelada' AND amount_cents>0));
CREATE TABLE public.msi_schedule_refund_receipts (
 workspace_id uuid NOT NULL,op_id uuid NOT NULL,plan_id uuid NOT NULL,credit_op_id uuid NOT NULL,entry_id uuid NOT NULL,
 actor_user_id uuid NOT NULL REFERENCES auth.users(id),device_id uuid NOT NULL REFERENCES public.user_devices(id),
 fingerprint text NOT NULL CHECK(fingerprint ~ '^[0-9a-f]{64}$'),plan_version bigint NOT NULL CHECK(plan_version>1),
 purchase_revision bigint NOT NULL CHECK(purchase_revision>1),effective_date date NOT NULL,
 credit_cents bigint NOT NULL CHECK(credit_cents>0),reduction_cents bigint NOT NULL CHECK(reduction_cents>0 AND reduction_cents<=credit_cents),
 remaining_cents bigint NOT NULL CHECK(remaining_cents>=0),reason text NOT NULL CHECK(char_length(reason) BETWEEN 1 AND 1000),
 PRIMARY KEY(workspace_id,op_id),UNIQUE(workspace_id,credit_op_id),UNIQUE(workspace_id,entry_id),UNIQUE(workspace_id,op_id,plan_id),
 FOREIGN KEY(workspace_id,op_id) REFERENCES public.sync_operations(workspace_id,op_id),
 FOREIGN KEY(workspace_id,credit_op_id) REFERENCES public.msi_credit_refund_receipts(workspace_id,op_id),
 FOREIGN KEY(workspace_id,plan_id) REFERENCES public.installment_plans(workspace_id,id),
 FOREIGN KEY(workspace_id,entry_id) REFERENCES public.journal_entries(workspace_id,id)
);
CREATE TABLE public.msi_schedule_refund_items (
 workspace_id uuid NOT NULL,op_id uuid NOT NULL,plan_id uuid NOT NULL,installment_number integer NOT NULL,
 before_date date NOT NULL,after_date date NOT NULL,before_cents bigint NOT NULL CHECK(before_cents>0),after_cents bigint NOT NULL CHECK(after_cents>=0),
 PRIMARY KEY(workspace_id,op_id,installment_number),
 FOREIGN KEY(workspace_id,op_id,plan_id) REFERENCES public.msi_schedule_refund_receipts(workspace_id,op_id,plan_id),
 FOREIGN KEY(workspace_id,plan_id,installment_number) REFERENCES public.installment_schedule(workspace_id,plan_id,installment_number)
);
CREATE TABLE public.msi_schedule_refund_undo (
 workspace_id uuid NOT NULL,op_id uuid NOT NULL,adjustment_op_id uuid NOT NULL,plan_id uuid NOT NULL,credit_reversal_op_id uuid NOT NULL,reversal_entry_id uuid NOT NULL,
 actor_user_id uuid NOT NULL REFERENCES auth.users(id),device_id uuid NOT NULL REFERENCES public.user_devices(id),
 fingerprint text NOT NULL CHECK(fingerprint ~ '^[0-9a-f]{64}$'),plan_version bigint NOT NULL CHECK(plan_version>2),
 purchase_revision bigint NOT NULL CHECK(purchase_revision>2),remaining_cents bigint NOT NULL CHECK(remaining_cents>0),
 PRIMARY KEY(workspace_id,op_id),UNIQUE(workspace_id,adjustment_op_id),UNIQUE(workspace_id,credit_reversal_op_id),
 FOREIGN KEY(workspace_id,op_id) REFERENCES public.sync_operations(workspace_id,op_id),
 FOREIGN KEY(workspace_id,adjustment_op_id,plan_id) REFERENCES public.msi_schedule_refund_receipts(workspace_id,op_id,plan_id),
 FOREIGN KEY(workspace_id,credit_reversal_op_id) REFERENCES public.msi_credit_refund_reversal_receipts(workspace_id,op_id) DEFERRABLE INITIALLY DEFERRED,
 FOREIGN KEY(workspace_id,reversal_entry_id) REFERENCES public.journal_entries(workspace_id,id) DEFERRABLE INITIALLY DEFERRED
);
ALTER TABLE public.msi_schedule_refund_receipts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.msi_schedule_refund_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.msi_schedule_refund_undo ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.msi_schedule_refund_receipts,public.msi_schedule_refund_items,public.msi_schedule_refund_undo FROM PUBLIC,anon,authenticated;
CREATE TRIGGER immutable_msi_schedule_refund BEFORE UPDATE OR DELETE ON public.msi_schedule_refund_receipts FOR EACH ROW EXECUTE FUNCTION public.prevent_allocation_history_change();
CREATE TRIGGER immutable_msi_schedule_refund_item BEFORE UPDATE OR DELETE ON public.msi_schedule_refund_items FOR EACH ROW EXECUTE FUNCTION public.prevent_allocation_history_change();
CREATE TRIGGER immutable_msi_schedule_refund_undo BEFORE UPDATE OR DELETE ON public.msi_schedule_refund_undo FOR EACH ROW EXECUTE FUNCTION public.prevent_allocation_history_change();

CREATE FUNCTION public.msi_active_reduction(w uuid,pid uuid) RETURNS numeric
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
 SELECT COALESCE(sum(r.reduction_cents),0) FROM public.msi_schedule_refund_receipts r WHERE r.workspace_id=w AND r.plan_id=pid
 AND NOT EXISTS(SELECT 1 FROM public.msi_schedule_refund_undo u WHERE u.workspace_id=r.workspace_id AND u.adjustment_op_id=r.op_id)
$$;
REVOKE ALL ON FUNCTION public.msi_active_reduction(uuid,uuid) FROM PUBLIC,anon,authenticated;

-- The nested credit is internal evidence; its standalone reversal is forbidden.
CREATE FUNCTION public.guard_msi_adjusted_credit_reversal() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
BEGIN
 IF NEW.reversed_entry_id IS NOT NULL AND EXISTS(SELECT 1 FROM public.msi_schedule_refund_receipts r WHERE r.workspace_id=NEW.workspace_id AND r.entry_id=NEW.reversed_entry_id)
 AND NOT EXISTS(SELECT 1 FROM public.msi_schedule_refund_receipts r JOIN public.msi_schedule_refund_undo u ON u.workspace_id=r.workspace_id AND u.adjustment_op_id=r.op_id
 JOIN public.installment_plans p ON p.workspace_id=r.workspace_id AND p.id=r.plan_id
 WHERE r.workspace_id=NEW.workspace_id AND r.entry_id=NEW.reversed_entry_id AND u.credit_reversal_op_id=NEW.op_id AND u.reversal_entry_id=NEW.id AND u.actor_user_id=NEW.actor_user_id AND u.plan_version=p.version+1)
 THEN RAISE EXCEPTION 'Devolución ajustada requiere restauración del calendario.'; END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER trg_msi_adjusted_credit_reversal BEFORE INSERT ON public.journal_entries FOR EACH ROW EXECUTE FUNCTION public.guard_msi_adjusted_credit_reversal();
REVOKE ALL ON FUNCTION public.guard_msi_adjusted_credit_reversal() FROM PUBLIC,anon,authenticated;

CREATE FUNCTION public.apply_msi_schedule_refund(c jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid:=auth.uid();w uuid;d uuid;op uuid;pid uuid;cop uuid;eid uuid;sid uuid;p jsonb;child jsonb;q jsonb;it jsonb;
 typ text;fp text;k text;v text;dt date;expected bigint;revised bigint;prev numeric;after_sum numeric:=0;reduction bigint;remaining bigint;credit bigint;pr bigint;
 n integer;amount bigint;due date;nums integer[]:=ARRAY[]::integer[];evidence jsonb:='[]';normalized jsonb:='[]';reply jsonb;
 plan public.installment_plans%ROWTYPE;quota public.installment_schedule%ROWTYPE;r public.msi_schedule_refund_receipts%ROWTYPE;u public.msi_schedule_refund_undo%ROWTYPE;
 uuid_pattern text:='^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$';
BEGIN
 IF jsonb_typeof(c) IS DISTINCT FROM 'object' OR octet_length(c::text)>50000 THEN RAISE EXCEPTION 'Ajuste MSI inválido.'; END IF;
 IF (SELECT count(*) FROM jsonb_object_keys(c))<>9 OR NOT(c ?& ARRAY['protocolVersion','sourceSchemaVersion','workspaceId','deviceId','opId','baseVersion','createdAt','type','payload'])
 OR c->'protocolVersion' IS DISTINCT FROM '1'::jsonb OR c->'sourceSchemaVersion' IS DISTINCT FROM '32'::jsonb OR jsonb_typeof(c->'type') IS DISTINCT FROM 'string' OR c->>'type' NOT IN('msi_schedule_refund','reverse_msi_schedule_refund')
 OR jsonb_typeof(c->'baseVersion') IS DISTINCT FROM 'string' OR c->>'baseVersion' !~ '^[1-9][0-9]{0,18}$' OR (c->>'baseVersion')::numeric>=9223372036854775807 THEN RAISE EXCEPTION 'Ajuste MSI inválido.'; END IF;
 FOREACH k IN ARRAY ARRAY['workspaceId','deviceId','opId'] LOOP
  IF jsonb_typeof(c->k) IS DISTINCT FROM 'string' OR (c->>k) COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'UUID inválido.'; END IF;
 END LOOP;
 v:=c->>'createdAt';
 IF jsonb_typeof(c->'createdAt') IS DISTINCT FROM 'string' OR v !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}Z$' OR left(v,4)='0000' OR to_char(v::timestamptz AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')<>v THEN RAISE EXCEPTION 'Fecha inválida.'; END IF;
 w:=(c->>'workspaceId')::uuid;d:=(c->>'deviceId')::uuid;op:=(c->>'opId')::uuid;expected:=(c->>'baseVersion')::bigint;typ:=c->>'type';p:=c->'payload';
 IF jsonb_typeof(p) IS DISTINCT FROM 'object' OR jsonb_typeof(p->'planId') IS DISTINCT FROM 'string' OR (p->>'planId') COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'Ajuste MSI inválido.'; END IF;
 pid:=(p->>'planId')::uuid;child:=p->'credit';q:=child->'payload';
 IF jsonb_typeof(child) IS DISTINCT FROM 'object' OR child->'workspaceId' IS DISTINCT FROM c->'workspaceId' OR child->'deviceId' IS DISTINCT FROM c->'deviceId'
 OR jsonb_typeof(child->'opId') IS DISTINCT FROM 'string' OR (child->>'opId') COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'Crédito MSI incompatible.'; END IF;
 cop:=(child->>'opId')::uuid;
 IF (SELECT count(DISTINCT x) FROM unnest(ARRAY[w,op,pid,cop]) x)<>4 THEN RAISE EXCEPTION 'Identidad MSI incompatible.'; END IF;
 IF typ='msi_schedule_refund' THEN
  IF (SELECT count(*) FROM jsonb_object_keys(p))<>4 OR NOT(p ?& ARRAY['planId','credit','reason','changes']) OR child->'type' IS DISTINCT FROM '"msi_credit_refund"'::jsonb
  OR jsonb_typeof(p->'reason') IS DISTINCT FROM 'string' OR char_length(p->>'reason') NOT BETWEEN 1 AND 1000 OR p->>'reason'<>btrim(p->>'reason') OR (p->>'reason') COLLATE "C" ~ '[[:cntrl:]]'
  OR jsonb_typeof(p->'changes') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Ajuste MSI inválido.'; END IF;
  PERFORM public.validate_refund_envelope(jsonb_set(child,'{type}','"refund"'));
  IF jsonb_array_length(p->'changes') NOT BETWEEN 1 AND 60 THEN RAISE EXCEPTION 'Ajuste MSI inválido.'; END IF;
  dt:=(q->>'economicDate')::date;credit:=(q->>'amountCents')::bigint;eid:=(q->>'refundEntryId')::uuid;
  FOR it IN SELECT value FROM jsonb_array_elements(p->'changes') LOOP
   IF jsonb_typeof(it) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Cuota MSI inválida.'; END IF;
   IF (SELECT count(*) FROM jsonb_object_keys(it))<>3 OR NOT(it ?& ARRAY['number','dueDate','amountCents'])
   OR jsonb_typeof(it->'number') IS DISTINCT FROM 'number' OR (it->>'number')::numeric NOT BETWEEN 1 AND 60 OR trunc((it->>'number')::numeric)<>(it->>'number')::numeric
   OR jsonb_typeof(it->'amountCents') IS DISTINCT FROM 'string' OR it->>'amountCents' !~ '^(0|[1-9][0-9]{0,18})$' OR (it->>'amountCents')::numeric>9223372036854775807 THEN RAISE EXCEPTION 'Cuota MSI inválida.'; END IF;
   n:=(it->>'number')::numeric::integer;v:=it->>'dueDate';
   IF jsonb_typeof(it->'dueDate') IS DISTINCT FROM 'string' OR v !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' OR left(v,4)='0000' OR to_char(v::date,'YYYY-MM-DD')<>v OR v::date<=dt OR n=ANY(nums) THEN RAISE EXCEPTION 'Cuota duplicada o no futura.'; END IF;
   nums:=array_append(nums,n);normalized:=normalized||jsonb_build_array(jsonb_set(it,'{number}',to_jsonb(n)));
  END LOOP;
  c:=jsonb_set(c,'{payload,changes}',normalized);
 ELSE
  IF (SELECT count(*) FROM jsonb_object_keys(p))<>3 OR NOT(p ?& ARRAY['planId','credit','adjustmentOpId']) OR child->'type' IS DISTINCT FROM '"reverse_msi_credit_refund"'::jsonb OR jsonb_typeof(p->'adjustmentOpId') IS DISTINCT FROM 'string' OR (p->>'adjustmentOpId') COLLATE "C" !~ uuid_pattern
  OR jsonb_typeof(q->'entryId') IS DISTINCT FROM 'string' OR (q->>'entryId') COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'Restauración MSI inválida.'; END IF;
  sid:=(p->>'adjustmentOpId')::uuid;eid:=(q->>'entryId')::uuid;
 END IF;
 IF actor IS NULL OR NOT public.is_workspace_member(w,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Ajuste MSI no autorizado.' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.workspaces WHERE id=w AND currency='MXN' FOR UPDATE;
 IF NOT FOUND OR NOT public.is_workspace_member(w,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Ajuste MSI no autorizado.' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.user_devices WHERE id=d AND user_id=actor AND revoked_at IS NULL FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Ajuste MSI no autorizado.' USING ERRCODE='42501'; END IF;
 fp:=encode(sha256(convert_to(jsonb_build_object('actor',actor,'command',jsonb_set(jsonb_set(jsonb_set(jsonb_set(c,'{protocolVersion}','1'),'{sourceSchemaVersion}','32'),'{payload,credit,protocolVersion}','1'),'{payload,credit,sourceSchemaVersion}','32'))::text,'UTF8')),'hex');
 IF typ='msi_schedule_refund' THEN
  SELECT * INTO r FROM public.msi_schedule_refund_receipts WHERE workspace_id=w AND op_id=op;
  IF FOUND THEN
   IF r.actor_user_id<>actor OR r.device_id<>d OR r.fingerprint<>fp THEN RAISE EXCEPTION 'Conflicto de operación.' USING ERRCODE='23505'; END IF;
   RETURN jsonb_build_object('ok',true,'idempotent',true,'opId',op,'entryId',r.entry_id,'planVersion',r.plan_version::text,'purchaseRevision',r.purchase_revision::text,'remainingCents',r.remaining_cents::text,'reductionCents',r.reduction_cents::text);
  END IF;
 ELSE
  SELECT * INTO u FROM public.msi_schedule_refund_undo WHERE workspace_id=w AND op_id=op;
  IF FOUND THEN
   IF u.actor_user_id<>actor OR u.device_id<>d OR u.fingerprint<>fp THEN RAISE EXCEPTION 'Conflicto de operación.' USING ERRCODE='23505'; END IF;
   RETURN jsonb_build_object('ok',true,'idempotent',true,'opId',op,'entryId',u.reversal_entry_id,'planVersion',u.plan_version::text,'purchaseRevision',u.purchase_revision::text,'remainingCents',u.remaining_cents::text);
  END IF;
 END IF;
 IF EXISTS(SELECT 1 FROM public.sync_operations WHERE workspace_id=w AND op_id IN(op,cop)) OR EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=w AND op_id IN(op,cop)) THEN RAISE EXCEPTION 'Conflicto de operación.' USING ERRCODE='23505'; END IF;
 SELECT a.* INTO plan FROM public.installment_plans a JOIN public.msi_purchase_receipts m ON m.workspace_id=a.workspace_id AND m.plan_id=a.id WHERE a.workspace_id=w AND a.id=pid FOR UPDATE OF a;
 IF NOT FOUND OR plan.is_cancelled OR plan.is_historical_import THEN RAISE EXCEPTION 'Plan MSI activo requerido.'; END IF;
 IF plan.version<>expected THEN RAISE EXCEPTION 'Versión MSI desactualizada.' USING ERRCODE='40001'; END IF;
 revised:=expected+1;
 IF typ='msi_schedule_refund' THEN
  IF q->>'purchaseEntryId' IS DISTINCT FROM plan.entry_id::text OR dt<plan.purchase_date OR dt>(clock_timestamp() AT TIME ZONE (SELECT timezone FROM public.workspaces WHERE id=w))::date
  OR EXISTS(SELECT 1 FROM public.msi_calendar_revision_receipts WHERE workspace_id=w AND plan_id=pid AND effective_date>dt)
  OR EXISTS(SELECT 1 FROM public.commercial_refund_links l JOIN public.journal_entries e ON e.workspace_id=l.workspace_id AND e.id=l.refund_entry_id WHERE l.workspace_id=w AND l.purchase_entry_id=plan.entry_id AND e.status IN('posted','reconciled'))
  OR EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=w AND installment_plan_id=pid AND operation_type='card_payment' AND status IN('posted','reconciled') AND (economic_date>dt OR installment_number IS NULL))
  OR (SELECT count(*) FROM public.installment_schedule WHERE workspace_id=w AND plan_id=pid)<>plan.months
  OR (SELECT sum(amount_cents) FROM public.installment_schedule WHERE workspace_id=w AND plan_id=pid) IS DISTINCT FROM plan.total_cents::numeric
  OR EXISTS(SELECT 1 FROM public.installment_schedule s WHERE s.workspace_id=w AND s.plan_id=pid AND (s.status NOT IN('pagada','futura') OR (s.status='pagada' AND NOT EXISTS(SELECT 1 FROM public.journal_entries e WHERE e.workspace_id=w AND e.installment_plan_id=pid AND e.installment_number=s.installment_number AND e.status IN('posted','reconciled')))))
  THEN RAISE EXCEPTION 'Historial MSI incompatible con reducción.'; END IF;
  SELECT COALESCE(sum(amount_cents),0) INTO prev FROM public.installment_schedule WHERE workspace_id=w AND plan_id=pid AND status='futura';
  IF (SELECT count(*) FROM public.installment_schedule WHERE workspace_id=w AND plan_id=pid AND status='futura')<>cardinality(nums) THEN RAISE EXCEPTION 'Incluye exactamente las cuotas futuras.'; END IF;
  FOR it IN SELECT value FROM jsonb_array_elements(normalized) LOOP
   n:=(it->>'number')::integer;due:=(it->>'dueDate')::date;amount:=(it->>'amountCents')::bigint;
   SELECT * INTO quota FROM public.installment_schedule WHERE workspace_id=w AND plan_id=pid AND installment_number=n FOR UPDATE;
   IF NOT FOUND OR quota.status<>'futura' OR quota.due_date<=dt THEN RAISE EXCEPTION 'Solo se reducen cuotas futuras.'; END IF;
   after_sum:=after_sum+amount;
   evidence:=evidence||jsonb_build_array(jsonb_build_object('number',n,'beforeDate',quota.due_date,'afterDate',due,'beforeCents',quota.amount_cents::text,'afterCents',amount::text));
  END LOOP;
  IF prev-after_sum<=0 OR prev-after_sum>credit THEN RAISE EXCEPTION 'Reducción excede abono o no reduce principal.'; END IF;
  reduction:=(prev-after_sum)::bigint;remaining:=after_sum::bigint;
  IF EXISTS(SELECT 1 FROM (SELECT due_date,lag(due_date) OVER(ORDER BY installment_number) AS prev_due FROM (
   SELECT s.installment_number,COALESCE((i.value->>'dueDate')::date,s.due_date) AS due_date FROM public.installment_schedule s LEFT JOIN LATERAL
   (SELECT value FROM jsonb_array_elements(normalized) WHERE (value->>'number')::integer=s.installment_number) i ON true WHERE s.workspace_id=w AND s.plan_id=pid) x) y WHERE due_date<=prev_due) THEN RAISE EXCEPTION 'Vencimientos MSI fuera de orden.'; END IF;
  reply:=public.apply_msi_credit_refund(child);
  IF reply->>'idempotent' IS DISTINCT FROM 'false' THEN RAISE EXCEPTION 'Crédito previamente aplicado.'; END IF;
  pr:=(reply->>'purchaseRevision')::bigint;
  INSERT INTO public.sync_operations(workspace_id,op_id,actor_user_id,command_type,base_version,status,result_entry_id,command_fingerprint) VALUES(w,op,actor,typ,expected,'applied',eid,fp);
  INSERT INTO public.msi_schedule_refund_receipts(workspace_id,op_id,plan_id,credit_op_id,entry_id,actor_user_id,device_id,fingerprint,plan_version,purchase_revision,effective_date,credit_cents,reduction_cents,remaining_cents,reason)
  VALUES(w,op,pid,cop,eid,actor,d,fp,revised,pr,dt,credit,reduction,remaining,p->>'reason');
  FOR it IN SELECT value FROM jsonb_array_elements(evidence) LOOP
   n:=(it->>'number')::integer;amount:=(it->>'afterCents')::bigint;
   INSERT INTO public.msi_schedule_refund_items VALUES(w,op,pid,n,(it->>'beforeDate')::date,(it->>'afterDate')::date,(it->>'beforeCents')::bigint,amount);
   UPDATE public.installment_schedule SET amount_cents=amount,due_date=(it->>'afterDate')::date,status=CASE WHEN amount=0 THEN 'cancelada' ELSE 'futura' END WHERE workspace_id=w AND plan_id=pid AND installment_number=n;
  END LOOP;
 ELSE
  SELECT * INTO r FROM public.msi_schedule_refund_receipts WHERE workspace_id=w AND op_id=sid AND plan_id=pid;
  IF NOT FOUND OR EXISTS(SELECT 1 FROM public.msi_schedule_refund_undo WHERE workspace_id=w AND adjustment_op_id=sid) OR q->>'originalEntryId' IS DISTINCT FROM r.entry_id::text THEN RAISE EXCEPTION 'Reducción vigente requerida.'; END IF;
  IF r.plan_version<>expected THEN RAISE EXCEPTION 'Corrección requiere resolver cambios posteriores del plan.'; END IF;
  IF EXISTS(SELECT 1 FROM public.msi_schedule_refund_items i JOIN public.installment_schedule s ON s.workspace_id=i.workspace_id AND s.plan_id=i.plan_id AND s.installment_number=i.installment_number WHERE i.workspace_id=w AND i.op_id=sid AND (s.amount_cents,s.due_date,s.status) IS DISTINCT FROM (i.after_cents,i.after_date,CASE WHEN i.after_cents=0 THEN 'cancelada' ELSE 'futura' END)) THEN RAISE EXCEPTION 'Calendario de reducción incompatible.'; END IF;
  IF jsonb_typeof(child->'baseVersion') IS DISTINCT FROM 'string' OR child->>'baseVersion' !~ '^[1-9][0-9]{0,18}$' OR (child->>'baseVersion')::numeric>=9223372036854775807 THEN RAISE EXCEPTION 'Revisión de devolución inválida.'; END IF;
  pr:=(child->>'baseVersion')::bigint+1;remaining:=r.remaining_cents+r.reduction_cents;
  INSERT INTO public.sync_operations(workspace_id,op_id,actor_user_id,command_type,base_version,status,result_entry_id,command_fingerprint) VALUES(w,op,actor,typ,expected,'applied',eid,fp);
  INSERT INTO public.msi_schedule_refund_undo VALUES(w,op,sid,pid,cop,eid,actor,d,fp,revised,pr,remaining);
  reply:=public.apply_msi_credit_refund_reversal(child);
  IF reply->>'idempotent' IS DISTINCT FROM 'false' OR reply->>'purchaseRevision' IS DISTINCT FROM pr::text THEN RAISE EXCEPTION 'Reversión incompatible.'; END IF;
  UPDATE public.installment_schedule s SET amount_cents=i.before_cents,due_date=i.before_date,status='futura' FROM public.msi_schedule_refund_items i WHERE i.workspace_id=w AND i.op_id=sid AND s.workspace_id=i.workspace_id AND s.plan_id=i.plan_id AND s.installment_number=i.installment_number;
 END IF;
 UPDATE public.installment_plans SET version=revised WHERE workspace_id=w AND id=pid;
 INSERT INTO public.audit_events(workspace_id,actor_user_id,event_type,metadata) VALUES(w,actor,typ,jsonb_build_object('op_id',op,'plan_id',pid,'entry_id',eid,'credit_op_id',cop,'device_id',d));
 RETURN jsonb_build_object('ok',true,'idempotent',false,'opId',op,'entryId',eid,'planVersion',revised::text,'purchaseRevision',pr::text,'remainingCents',remaining::text) || CASE WHEN typ='msi_schedule_refund' THEN jsonb_build_object('reductionCents',reduction::text) ELSE '{}'::jsonb END;
END $$;
REVOKE ALL ON FUNCTION public.apply_msi_schedule_refund(jsonb) FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION public.guard_msi_calendar_terms() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
BEGIN
 IF (NEW.id,NEW.workspace_id,NEW.plan_id,NEW.installment_number) IS DISTINCT FROM (OLD.id,OLD.workspace_id,OLD.plan_id,OLD.installment_number) THEN RAISE EXCEPTION 'Identidad de cuota MSI inmutable.'; END IF;
 IF (NEW.due_date,NEW.amount_cents,NEW.status) IS DISTINCT FROM (OLD.due_date,OLD.amount_cents,OLD.status) THEN
  IF EXISTS(SELECT 1 FROM public.msi_schedule_refund_items i JOIN public.msi_schedule_refund_receipts r ON r.workspace_id=i.workspace_id AND r.op_id=i.op_id JOIN public.installment_plans p ON p.workspace_id=i.workspace_id AND p.id=i.plan_id
   WHERE i.workspace_id=OLD.workspace_id AND i.plan_id=OLD.plan_id AND i.installment_number=OLD.installment_number AND r.plan_version=p.version+1
   AND (OLD.due_date,OLD.amount_cents,OLD.status)=(i.before_date,i.before_cents,'futura'::text) AND (NEW.due_date,NEW.amount_cents,NEW.status)=(i.after_date,i.after_cents,CASE WHEN i.after_cents=0 THEN 'cancelada' ELSE 'futura' END)) THEN RETURN NEW; END IF;
  IF EXISTS(SELECT 1 FROM public.msi_schedule_refund_items i JOIN public.msi_schedule_refund_undo u ON u.workspace_id=i.workspace_id AND u.adjustment_op_id=i.op_id JOIN public.installment_plans p ON p.workspace_id=i.workspace_id AND p.id=i.plan_id
   WHERE i.workspace_id=OLD.workspace_id AND i.plan_id=OLD.plan_id AND i.installment_number=OLD.installment_number AND u.plan_version=p.version+1
   AND (OLD.due_date,OLD.amount_cents,OLD.status)=(i.after_date,i.after_cents,CASE WHEN i.after_cents=0 THEN 'cancelada' ELSE 'futura' END) AND (NEW.due_date,NEW.amount_cents,NEW.status)=(i.before_date,i.before_cents,'futura'::text)) THEN RETURN NEW; END IF;
  IF OLD.status='cancelada' OR NEW.status='cancelada' THEN RAISE EXCEPTION 'Cancelación de cuota requiere evidencia MSI.'; END IF;
 END IF;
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

CREATE OR REPLACE FUNCTION public.guard_msi_calendar_payment_chronology() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
BEGIN
 IF NEW.operation_type='card_payment' THEN
  IF NEW.installment_plan_id IS NOT NULL AND (NEW.installment_plan_id,NEW.installment_number) IS DISTINCT FROM (OLD.installment_plan_id,OLD.installment_number)
   AND (EXISTS(SELECT 1 FROM public.msi_calendar_revision_receipts r WHERE r.workspace_id=NEW.workspace_id AND r.plan_id=NEW.installment_plan_id AND r.effective_date>NEW.economic_date) OR EXISTS(SELECT 1 FROM public.msi_schedule_refund_receipts r WHERE r.workspace_id=NEW.workspace_id AND r.plan_id=NEW.installment_plan_id AND r.effective_date>NEW.economic_date AND NOT EXISTS(SELECT 1 FROM public.msi_schedule_refund_undo u WHERE u.workspace_id=r.workspace_id AND u.adjustment_op_id=r.op_id))) THEN RAISE EXCEPTION 'Pago anterior a revisión MSI vigente.'; END IF;
  IF OLD.installment_plan_id IS NOT NULL AND (NEW.installment_plan_id,NEW.installment_number,NEW.status) IS DISTINCT FROM (OLD.installment_plan_id,OLD.installment_number,OLD.status)
   AND (EXISTS(SELECT 1 FROM public.msi_calendar_revision_receipts r WHERE r.workspace_id=OLD.workspace_id AND r.plan_id=OLD.installment_plan_id AND r.effective_date>=OLD.economic_date) OR EXISTS(SELECT 1 FROM public.msi_schedule_refund_receipts r WHERE r.workspace_id=OLD.workspace_id AND r.plan_id=OLD.installment_plan_id AND r.effective_date>=OLD.economic_date AND NOT EXISTS(SELECT 1 FROM public.msi_schedule_refund_undo u WHERE u.workspace_id=r.workspace_id AND u.adjustment_op_id=r.op_id))) THEN RAISE EXCEPTION 'Corrección alcanza una revisión MSI posterior.'; END IF;
 END IF;
 RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION public.apply_msi_calendar_revision(c jsonb) RETURNS jsonb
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
 OR EXISTS(SELECT 1 FROM public.msi_calendar_revision_receipts WHERE workspace_id=w AND plan_id=pid AND effective_date>dt) OR EXISTS(SELECT 1 FROM public.msi_schedule_refund_receipts r WHERE r.workspace_id=w AND r.plan_id=pid AND r.effective_date>dt AND NOT EXISTS(SELECT 1 FROM public.msi_schedule_refund_undo u WHERE u.workspace_id=w AND u.adjustment_op_id=r.op_id))
 OR EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=w AND installment_plan_id=pid AND operation_type='card_payment' AND status IN('posted','reconciled') AND economic_date>=dt)
 OR EXISTS(SELECT 1 FROM public.msi_settlement_receipts s WHERE s.workspace_id=w AND s.plan_id=pid AND NOT EXISTS(SELECT 1 FROM public.msi_settlement_undo_receipts u WHERE u.workspace_id=s.workspace_id AND u.settlement_op_id=s.op_id)) THEN RAISE EXCEPTION 'Fecha o historial de revisión MSI incompatible.'; END IF;
 IF (SELECT count(*) FROM public.installment_schedule WHERE workspace_id=w AND plan_id=pid)<>plan.months
 OR (SELECT sum(amount_cents) FROM public.installment_schedule WHERE workspace_id=w AND plan_id=pid) IS DISTINCT FROM plan.total_cents::numeric-public.msi_active_reduction(w,pid)
 OR EXISTS(SELECT 1 FROM public.installment_schedule WHERE workspace_id=w AND plan_id=pid AND (installment_number>plan.months)) THEN RAISE EXCEPTION 'Calendario MSI incompatible.'; END IF;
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

CREATE OR REPLACE FUNCTION public.apply_msi_settlement(c jsonb) RETURNS jsonb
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
 IF EXISTS(SELECT 1 FROM public.msi_settlement_receipts sr WHERE sr.workspace_id=w AND sr.plan_id=pid AND NOT EXISTS(SELECT 1 FROM public.msi_settlement_undo_receipts u WHERE u.workspace_id=sr.workspace_id AND u.settlement_op_id=sr.op_id)) THEN RAISE EXCEPTION 'Plan ya liquidado.'; END IF;
 IF (SELECT count(*) FROM public.installment_schedule WHERE workspace_id=w AND plan_id=pid)<>plan.months OR (SELECT sum(amount_cents) FROM public.installment_schedule WHERE workspace_id=w AND plan_id=pid) IS DISTINCT FROM plan.total_cents::numeric-public.msi_active_reduction(w,pid)
 OR EXISTS(SELECT 1 FROM public.installment_schedule s WHERE s.workspace_id=w AND s.plan_id=pid AND (s.status NOT IN('pagada','futura','cancelada') OR s.installment_number>plan.months OR (s.status='pagada' AND NOT EXISTS(SELECT 1 FROM public.journal_entries e WHERE e.workspace_id=w AND e.installment_plan_id=pid AND e.installment_number=s.installment_number AND e.status IN('posted','reconciled'))))) THEN RAISE EXCEPTION 'Solo se liquidan cuotas futuras con historial verificable.'; END IF;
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
 OR EXISTS(SELECT 1 FROM public.msi_settlement_receipts sr WHERE sr.workspace_id=w AND sr.entry_id=eid AND NOT EXISTS(SELECT 1 FROM public.msi_settlement_undo_receipts u WHERE u.workspace_id=sr.workspace_id AND u.settlement_op_id=sr.op_id))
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


CREATE OR REPLACE FUNCTION public.apply_msi_settlement_undo(c jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid:=auth.uid();w uuid;d uuid;op uuid;pid uuid;eid uuid;rid uuid;sid uuid;
 p jsonb;k text;v text;typ text;fp text;reason_text text;expected bigint;revised bigint;remaining bigint;
 plan public.installment_plans%ROWTYPE;original public.journal_entries%ROWTYPE;prior public.msi_settlement_undo_receipts%ROWTYPE;sr public.msi_settlement_receipts%ROWTYPE;
 item jsonb;oi uuid;ri uuid;orig_ids uuid[]:=ARRAY[]::uuid[];rev_ids uuid[]:=ARRAY[]::uuid[];
 uuid_pattern text:='^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$';
BEGIN
 IF jsonb_typeof(c) IS DISTINCT FROM 'object' OR octet_length(c::text)>20000 THEN RAISE EXCEPTION 'Corrección de liquidación MSI inválido.'; END IF;
 IF (SELECT count(*) FROM jsonb_object_keys(c))<>9 OR NOT(c ?& ARRAY['protocolVersion','sourceSchemaVersion','workspaceId','deviceId','opId','baseVersion','createdAt','type','payload'])
 OR c->'protocolVersion' IS DISTINCT FROM '1'::jsonb OR c->'sourceSchemaVersion' IS DISTINCT FROM '32'::jsonb OR jsonb_typeof(c->'type') IS DISTINCT FROM 'string' OR c->>'type' NOT IN('unassign_msi_settlement','reverse_msi_settlement')
 OR jsonb_typeof(c->'baseVersion') IS DISTINCT FROM 'string' OR c->>'baseVersion' !~ '^[1-9][0-9]{0,18}$' OR (c->>'baseVersion')::numeric>=9223372036854775807 THEN RAISE EXCEPTION 'Corrección de liquidación MSI inválido.'; END IF;
 FOREACH k IN ARRAY ARRAY['workspaceId','deviceId','opId'] LOOP
  IF jsonb_typeof(c->k) IS DISTINCT FROM 'string' OR (c->>k) COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'UUID inválido.'; END IF;
 END LOOP;
 v:=c->>'createdAt';
 IF jsonb_typeof(c->'createdAt') IS DISTINCT FROM 'string' OR v !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}Z$' OR left(v,4)='0000' OR to_char(v::timestamptz AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')<>v THEN RAISE EXCEPTION 'Fecha inválida.'; END IF;
 w:=(c->>'workspaceId')::uuid;d:=(c->>'deviceId')::uuid;op:=(c->>'opId')::uuid;expected:=(c->>'baseVersion')::bigint;typ:=c->>'type';p:=c->'payload';
 IF jsonb_typeof(p) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Corrección de liquidación MSI inválido.'; END IF;
 IF (SELECT count(*) FROM jsonb_object_keys(p))<>(CASE WHEN typ='reverse_msi_settlement' THEN 6 ELSE 4 END) OR NOT(p ?& ARRAY['planId','entryId','settlementOpId','reason'])
 OR jsonb_typeof(p->'reason') IS DISTINCT FROM 'string' OR char_length(p->>'reason') NOT BETWEEN 1 AND 1000 OR p->>'reason'<>btrim(p->>'reason') OR (p->>'reason') COLLATE "C" ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Corrección de liquidación MSI inválido.'; END IF;
 FOREACH k IN ARRAY ARRAY['planId','entryId','settlementOpId'] LOOP
  IF jsonb_typeof(p->k) IS DISTINCT FROM 'string' OR (p->>k) COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'UUID inválido.'; END IF;
 END LOOP;
 pid:=(p->>'planId')::uuid;eid:=(p->>'entryId')::uuid;sid:=(p->>'settlementOpId')::uuid;reason_text:=p->>'reason';
 IF (SELECT count(DISTINCT x) FROM unnest(ARRAY[w,op,pid,eid,sid]) x)<>5 THEN RAISE EXCEPTION 'Identidad MSI incompatible.'; END IF;
 IF typ='reverse_msi_settlement' THEN
  IF jsonb_typeof(p->'reversalEntryId') IS DISTINCT FROM 'string' OR (p->>'reversalEntryId') COLLATE "C" !~ uuid_pattern OR jsonb_typeof(p->'lines') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Reversión MSI inválida.'; END IF;
  rid:=(p->>'reversalEntryId')::uuid;
  IF rid IN(w,op,pid,eid,sid) OR jsonb_array_length(p->'lines')<>2 THEN RAISE EXCEPTION 'Reversión MSI inválida.'; END IF;
  FOR item IN SELECT value FROM jsonb_array_elements(p->'lines') LOOP
   IF jsonb_typeof(item) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Partidas inválidas.'; END IF;
   IF (SELECT count(*) FROM jsonb_object_keys(item))<>2 OR jsonb_typeof(item->'originalLineId') IS DISTINCT FROM 'string' OR jsonb_typeof(item->'reversalLineId') IS DISTINCT FROM 'string' OR (item->>'originalLineId') COLLATE "C" !~ uuid_pattern OR (item->>'reversalLineId') COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'Partidas inválidas.'; END IF;
   oi:=(item->>'originalLineId')::uuid;ri:=(item->>'reversalLineId')::uuid;
   IF oi=ri OR oi IN(w,op,pid,eid,sid,rid) OR ri IN(w,op,pid,eid,sid,rid) OR oi=ANY(orig_ids) OR oi=ANY(rev_ids) OR ri=ANY(orig_ids) OR ri=ANY(rev_ids) THEN RAISE EXCEPTION 'Partidas duplicadas.'; END IF;
   orig_ids:=array_append(orig_ids,oi);rev_ids:=array_append(rev_ids,ri);
  END LOOP;
 END IF;
 IF actor IS NULL OR NOT public.is_workspace_member(w,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Corrección de liquidación MSI no autorizado.' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.workspaces WHERE id=w AND currency='MXN' FOR UPDATE;
 IF NOT FOUND OR NOT public.is_workspace_member(w,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Corrección de liquidación MSI no autorizado.' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.user_devices WHERE id=d AND user_id=actor AND revoked_at IS NULL FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Corrección de liquidación MSI no autorizado.' USING ERRCODE='42501'; END IF;
 fp:=encode(sha256(convert_to(jsonb_build_object('actor',actor,'command',jsonb_set(jsonb_set(c,'{protocolVersion}','1'::jsonb),'{sourceSchemaVersion}','32'::jsonb))::text,'UTF8')),'hex');
 SELECT * INTO prior FROM public.msi_settlement_undo_receipts WHERE workspace_id=w AND op_id=op;
 IF FOUND THEN
  IF prior.actor_user_id<>actor OR prior.device_id<>d OR prior.fingerprint<>fp THEN RAISE EXCEPTION 'Conflicto de operación.' USING ERRCODE='23505'; END IF;
  RETURN jsonb_build_object('ok',true,'idempotent',true,'opId',op,'entryId',prior.entry_id,'planId',prior.plan_id,'planVersion',prior.plan_version::text,'remainingCents',prior.restored_cents::text,'reversalEntryId',prior.reversal_entry_id);
 END IF;
 IF EXISTS(SELECT 1 FROM public.sync_operations WHERE workspace_id=w AND op_id=op) OR EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=w AND (op_id=op OR id=rid)) OR EXISTS(SELECT 1 FROM public.journal_lines WHERE id=ANY(rev_ids)) THEN RAISE EXCEPTION 'Conflicto de operación.' USING ERRCODE='23505'; END IF;
 SELECT * INTO plan FROM public.installment_plans WHERE workspace_id=w AND id=pid FOR UPDATE;
 IF NOT FOUND OR plan.is_cancelled OR plan.is_historical_import OR NOT EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=w AND id=plan.entry_id AND installment_plan_id=pid AND status IN('posted','reconciled')) THEN RAISE EXCEPTION 'Plan MSI activo requerido.'; END IF;
 IF plan.version<>expected THEN RAISE EXCEPTION 'Versión MSI desactualizada.' USING ERRCODE='40001'; END IF;
 SELECT * INTO sr FROM public.msi_settlement_receipts WHERE workspace_id=w AND op_id=sid AND plan_id=pid AND entry_id=eid;
 IF NOT FOUND OR EXISTS(SELECT 1 FROM public.msi_settlement_undo_receipts WHERE workspace_id=w AND settlement_op_id=sid) THEN RAISE EXCEPTION 'Liquidación vigente requerida.'; END IF;
 IF sr.plan_version<>plan.version THEN RAISE EXCEPTION 'Revierte primero los cambios posteriores.'; END IF;
 IF (typ='unassign_msi_settlement') IS DISTINCT FROM (sr.action='assign_msi_settlement') THEN RAISE EXCEPTION 'Corrección incompatible con origen de liquidación.'; END IF;
 SELECT * INTO original FROM public.journal_entries WHERE workspace_id=w AND id=eid FOR UPDATE;
 IF NOT FOUND OR original.status<>'posted' OR original.operation_type<>'card_payment' OR original.installment_plan_id IS DISTINCT FROM pid OR original.installment_number IS NOT NULL OR original.reversed_entry_id IS NOT NULL OR original.replaces_entry_id IS NOT NULL THEN RAISE EXCEPTION 'Liquidación contabilizada no conciliada requerida.'; END IF;
 IF (SELECT count(*) FROM public.msi_settlement_quotas WHERE workspace_id=w AND op_id=sid)<>sr.quota_count
 OR (SELECT sum(amount_cents) FROM public.msi_settlement_quotas WHERE workspace_id=w AND op_id=sid) IS DISTINCT FROM sr.amount_cents::numeric
 OR EXISTS(SELECT 1 FROM public.installment_schedule WHERE workspace_id=w AND plan_id=pid AND status NOT IN('pagada','cancelada'))
 OR EXISTS(SELECT 1 FROM public.msi_settlement_quotas q JOIN public.installment_schedule s ON s.workspace_id=q.workspace_id AND s.plan_id=q.plan_id AND s.installment_number=q.installment_number WHERE q.workspace_id=w AND q.op_id=sid AND (s.amount_cents,s.due_date,s.status) IS DISTINCT FROM (q.amount_cents,q.due_date,'pagada'::text))
 OR EXISTS(SELECT 1 FROM public.msi_settlement_quotas q JOIN public.journal_entries e ON e.workspace_id=q.workspace_id AND e.installment_plan_id=q.plan_id AND e.installment_number=q.installment_number AND e.status IN('posted','reconciled') WHERE q.workspace_id=w AND q.op_id=sid) THEN RAISE EXCEPTION 'Calendario de liquidación incompatible.'; END IF;
 IF (SELECT count(*) FROM public.journal_lines WHERE workspace_id=w AND entry_id=eid)<>2
 OR NOT EXISTS(SELECT 1 FROM public.journal_lines WHERE workspace_id=w AND entry_id=eid AND account_id=plan.card_account_id AND signed_cents=sr.amount_cents AND currency='MXN')
 OR NOT EXISTS(SELECT 1 FROM public.journal_lines l JOIN public.accounts a ON a.workspace_id=l.workspace_id AND a.id=l.account_id WHERE l.workspace_id=w AND l.entry_id=eid AND l.signed_cents=-sr.amount_cents AND l.currency='MXN' AND a.kind IN('efectivo','debito','banco','ahorro','inversion'))
 OR EXISTS(SELECT 1 FROM public.journal_lines WHERE workspace_id=w AND entry_id=eid AND (original_currency IS NOT NULL OR original_amount_cents IS NOT NULL OR exchange_rate IS NOT NULL)) THEN RAISE EXCEPTION 'Partidas de liquidación incompatibles.'; END IF;
 IF typ='reverse_msi_settlement' AND EXISTS(SELECT 1 FROM public.journal_lines WHERE workspace_id=w AND entry_id=eid AND NOT(id=ANY(orig_ids))) THEN RAISE EXCEPTION 'Partidas originales incompatibles.'; END IF;
 revised:=expected+1;
 INSERT INTO public.sync_operations(workspace_id,op_id,actor_user_id,command_type,base_version,status,result_entry_id,command_fingerprint) VALUES(w,op,actor,typ,expected,'applied',COALESCE(rid,eid),fp);
 INSERT INTO public.msi_settlement_undo_receipts(workspace_id,op_id,settlement_op_id,plan_id,entry_id,action,actor_user_id,device_id,fingerprint,plan_version,restored_cents,reason,reversal_entry_id)
 VALUES(w,op,sid,pid,eid,typ,actor,d,fp,revised,sr.amount_cents,reason_text,rid);
 IF typ='unassign_msi_settlement' THEN
  UPDATE public.journal_entries SET installment_plan_id=NULL WHERE workspace_id=w AND id=eid;
 ELSE
  INSERT INTO public.journal_entries(id,workspace_id,op_id,actor_user_id,operation_type,economic_date,status,description,tags,notes,reversed_entry_id,created_at)
  VALUES(rid,w,op,actor,'card_payment',original.economic_date,'posted','Reversa: '||original.description,original.tags||ARRAY['reversa'],reason_text,eid,(c->>'createdAt')::timestamptz);
  INSERT INTO public.journal_lines(id,workspace_id,entry_id,account_id,signed_cents,currency)
  SELECT rev_ids[array_position(orig_ids,l.id)],w,rid,l.account_id,-l.signed_cents,l.currency FROM public.journal_lines l WHERE l.workspace_id=w AND l.entry_id=eid;
  UPDATE public.journal_entries SET status='reversed',refund_revision=refund_revision+1 WHERE workspace_id=w AND id=eid;
  INSERT INTO public.change_feed(workspace_id,entity_table,entity_id,action,actor_user_id) VALUES(w,'journal_entries',rid,'insert',actor);
 END IF;
 UPDATE public.installment_schedule s SET status=q.before_status FROM public.msi_settlement_quotas q WHERE q.workspace_id=w AND q.op_id=sid AND s.workspace_id=q.workspace_id AND s.plan_id=q.plan_id AND s.installment_number=q.installment_number;
 UPDATE public.installment_plans SET version=revised WHERE workspace_id=w AND id=pid;
 INSERT INTO public.change_feed(workspace_id,entity_table,entity_id,action,actor_user_id) VALUES(w,'journal_entries',eid,'update',actor);
 INSERT INTO public.audit_events(workspace_id,actor_user_id,event_type,metadata) VALUES(w,actor,typ,jsonb_build_object('entry_id',eid,'plan_id',pid,'settlement_op_id',sid,'op_id',op,'device_id',d,'reason',reason_text,'reversal_entry_id',rid));
 RETURN jsonb_build_object('ok',true,'idempotent',false,'opId',op,'entryId',eid,'planId',pid,'planVersion',revised::text,'remainingCents',sr.amount_cents::text,'reversalEntryId',rid);
END $$;
REVOKE ALL ON FUNCTION public.apply_msi_settlement_undo(jsonb) FROM PUBLIC,anon,authenticated;
