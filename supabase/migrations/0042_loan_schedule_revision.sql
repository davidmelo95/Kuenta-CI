-- C3h/C3i: first confirmed prospective loan revision, and correction without new cash.
CREATE TABLE public.loan_schedule_revision_receipts (
 workspace_id uuid NOT NULL,op_id uuid NOT NULL,loan_id uuid NOT NULL,payment_entry_id uuid NOT NULL,
 actor_user_id uuid NOT NULL REFERENCES auth.users(id),device_id uuid NOT NULL REFERENCES public.user_devices(id),
 fingerprint text NOT NULL CHECK(fingerprint ~ '^[0-9a-f]{64}$'),loan_version bigint NOT NULL CHECK(loan_version>1),
 mode text NOT NULL CHECK(mode IN('fixed','replacement')),effective_date date NOT NULL,
 reason text NOT NULL CHECK(char_length(reason) BETWEEN 1 AND 1000),remaining_principal_cents bigint NOT NULL CHECK(remaining_principal_cents>0),
 before_schedule jsonb NOT NULL CHECK(jsonb_typeof(before_schedule)='array'),after_schedule jsonb NOT NULL CHECK(jsonb_typeof(after_schedule)='array'),
 PRIMARY KEY(workspace_id,op_id),UNIQUE(workspace_id,loan_id),UNIQUE(workspace_id,op_id,loan_id),
 FOREIGN KEY(workspace_id,op_id) REFERENCES public.sync_operations(workspace_id,op_id),
 FOREIGN KEY(workspace_id,loan_id) REFERENCES public.loans_and_debts(workspace_id,id),
 FOREIGN KEY(workspace_id,payment_entry_id) REFERENCES public.loan_command_receipts(workspace_id,entry_id)
);
CREATE TABLE public.loan_schedule_void_receipts (
 workspace_id uuid NOT NULL,op_id uuid NOT NULL,loan_id uuid NOT NULL,revision_op_id uuid NOT NULL,
 actor_user_id uuid NOT NULL REFERENCES auth.users(id),device_id uuid NOT NULL REFERENCES public.user_devices(id),
 fingerprint text NOT NULL CHECK(fingerprint ~ '^[0-9a-f]{64}$'),loan_version bigint NOT NULL CHECK(loan_version>2),
 reason text NOT NULL CHECK(char_length(reason) BETWEEN 1 AND 1000),remaining_principal_cents bigint NOT NULL CHECK(remaining_principal_cents>0),
 PRIMARY KEY(workspace_id,op_id),UNIQUE(workspace_id,revision_op_id),
 FOREIGN KEY(workspace_id,op_id) REFERENCES public.sync_operations(workspace_id,op_id),
 FOREIGN KEY(workspace_id,revision_op_id,loan_id) REFERENCES public.loan_schedule_revision_receipts(workspace_id,op_id,loan_id)
);
ALTER TABLE public.loan_schedule_revision_receipts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.loan_schedule_void_receipts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.loan_schedule_revision_receipts,public.loan_schedule_void_receipts FROM PUBLIC,anon,authenticated;
CREATE TRIGGER immutable_loan_schedule_revision BEFORE UPDATE OR DELETE ON public.loan_schedule_revision_receipts FOR EACH ROW EXECUTE FUNCTION public.prevent_allocation_history_change();
CREATE TRIGGER immutable_loan_schedule_void BEFORE UPDATE OR DELETE ON public.loan_schedule_void_receipts FOR EACH ROW EXECUTE FUNCTION public.prevent_allocation_history_change();

CREATE FUNCTION public.apply_loan_schedule_revision(c jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid:=auth.uid();w uuid;d uuid;op uuid;lid uuid;anchor uuid;revision_id uuid;p jsonb;t jsonb;
 typ text;mode_text text;reason_text text;fp text;v text;k text;dt date;today_date date;due date;previous_due date;expected bigint;revised bigint;
 original_schedule jsonb;new_schedule jsonb;normalized jsonb:='[]';nums integer[]:=ARRAY[]::integer[];
 historical integer;future_count integer;n integer;parts bigint[];sum_principal numeric:=0;total numeric;ended boolean:=false;next_due date;next_amount bigint;
 loan public.loans_and_debts%ROWTYPE;q public.loan_contract_installments%ROWTYPE;
 prior public.loan_schedule_revision_receipts%ROWTYPE;u public.loan_schedule_void_receipts%ROWTYPE;
 uuid_pattern text:='^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$';
BEGIN
 IF jsonb_typeof(c) IS DISTINCT FROM 'object' OR octet_length(c::text)>200000 THEN RAISE EXCEPTION 'Revisión contractual inválida.'; END IF;
 IF (SELECT count(*) FROM jsonb_object_keys(c))<>9 OR NOT(c ?& ARRAY['protocolVersion','sourceSchemaVersion','workspaceId','deviceId','opId','baseVersion','createdAt','type','payload'])
 OR c->'protocolVersion' IS DISTINCT FROM '1'::jsonb OR c->'sourceSchemaVersion' IS DISTINCT FROM '32'::jsonb OR jsonb_typeof(c->'type') IS DISTINCT FROM 'string' OR c->>'type' NOT IN('revise_loan_schedule','renegotiate_loan_schedule','void_loan_schedule_revision')
 OR jsonb_typeof(c->'baseVersion') IS DISTINCT FROM 'string' OR c->>'baseVersion' !~ '^[1-9][0-9]{0,18}$' OR (c->>'baseVersion')::numeric>=9223372036854775807 THEN RAISE EXCEPTION 'Revisión contractual inválida.'; END IF;
 FOREACH k IN ARRAY ARRAY['workspaceId','deviceId','opId'] LOOP
  IF jsonb_typeof(c->k) IS DISTINCT FROM 'string' OR (c->>k) COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'UUID inválido.'; END IF;
 END LOOP;
 v:=c->>'createdAt';
 IF jsonb_typeof(c->'createdAt') IS DISTINCT FROM 'string' OR v !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}Z$' OR left(v,4)='0000' OR to_char(v::timestamptz AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')<>v THEN RAISE EXCEPTION 'Fecha inválida.'; END IF;
 w:=(c->>'workspaceId')::uuid;d:=(c->>'deviceId')::uuid;op:=(c->>'opId')::uuid;expected:=(c->>'baseVersion')::bigint;typ:=c->>'type';p:=c->'payload';
 IF jsonb_typeof(p) IS DISTINCT FROM 'object' OR jsonb_typeof(p->'loanId') IS DISTINCT FROM 'string' OR (p->>'loanId') COLLATE "C" !~ uuid_pattern
 OR jsonb_typeof(p->'reason') IS DISTINCT FROM 'string' OR char_length(p->>'reason') NOT BETWEEN 1 AND 1000 OR p->>'reason'<>btrim(p->>'reason') OR (p->>'reason') COLLATE "C" ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Revisión contractual inválida.'; END IF;
 lid:=(p->>'loanId')::uuid;reason_text:=p->>'reason';
 IF typ='void_loan_schedule_revision' THEN
  IF (SELECT count(*) FROM jsonb_object_keys(p))<>3 OR jsonb_typeof(p->'revisionOpId') IS DISTINCT FROM 'string' OR (p->>'revisionOpId') COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'Corrección contractual inválida.'; END IF;
  revision_id:=(p->>'revisionOpId')::uuid;
 ELSE
  IF (SELECT count(*) FROM jsonb_object_keys(p))<>5 OR jsonb_typeof(p->'paymentEntryId') IS DISTINCT FROM 'string' OR (p->>'paymentEntryId') COLLATE "C" !~ uuid_pattern
  OR jsonb_typeof(p->'effectiveDate') IS DISTINCT FROM 'string' OR p->>'effectiveDate' !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' OR left(p->>'effectiveDate',4)='0000' OR to_char((p->>'effectiveDate')::date,'YYYY-MM-DD')<>p->>'effectiveDate'
  OR jsonb_typeof(p->'terms') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Revisión contractual inválida.'; END IF;
  anchor:=(p->>'paymentEntryId')::uuid;dt:=(p->>'effectiveDate')::date;mode_text:=CASE WHEN typ='revise_loan_schedule' THEN 'fixed' ELSE 'replacement' END;
  IF jsonb_array_length(p->'terms') NOT BETWEEN 1 AND 600 THEN RAISE EXCEPTION 'Cuotas de revisión inválidas.'; END IF;
  FOR t IN SELECT value FROM jsonb_array_elements(p->'terms') LOOP
   IF jsonb_typeof(t) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Cuota de revisión inválida.'; END IF;
   IF mode_text='fixed' THEN
    IF (SELECT count(*) FROM jsonb_object_keys(t))<>3 OR NOT(t ?& ARRAY['number','principalCents','interestCents']) OR jsonb_typeof(t->'number') IS DISTINCT FROM 'number' OR (t->>'number')::numeric NOT BETWEEN 1 AND 600 OR trunc((t->>'number')::numeric)<>(t->>'number')::numeric THEN RAISE EXCEPTION 'Cuota de revisión inválida.'; END IF;
    n:=(t->>'number')::numeric::integer;
    IF n=ANY(nums) THEN RAISE EXCEPTION 'Cuota duplicada.'; END IF;
    nums:=array_append(nums,n);t:=jsonb_set(t,'{number}',to_jsonb(n));
   ELSE
    IF (SELECT count(*) FROM jsonb_object_keys(t))<>6 OR NOT(t ?& ARRAY['dueDate','principalCents','interestCents','feeCents','taxCents','penaltyCents']) THEN RAISE EXCEPTION 'Cuota de renegociación inválida.'; END IF;
    v:=t->>'dueDate';
    IF jsonb_typeof(t->'dueDate') IS DISTINCT FROM 'string' OR v !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' OR left(v,4)='0000' OR to_char(v::date,'YYYY-MM-DD')<>v THEN RAISE EXCEPTION 'Fecha inválida.'; END IF;
    due:=v::date;
    IF due<=dt OR (previous_due IS NOT NULL AND due<=previous_due) THEN RAISE EXCEPTION 'Vencimientos de renegociación fuera de orden.'; END IF;
    previous_due:=due;
   END IF;
   parts:=ARRAY[]::bigint[];
   FOREACH k IN ARRAY CASE WHEN mode_text='fixed' THEN ARRAY['principalCents','interestCents'] ELSE ARRAY['principalCents','interestCents','feeCents','taxCents','penaltyCents'] END LOOP
    IF jsonb_typeof(t->k) IS DISTINCT FROM 'string' OR t->>k !~ '^(0|[1-9][0-9]{0,18})$' OR (t->>k)::numeric>9223372036854775807 THEN RAISE EXCEPTION 'Centavos inválidos.'; END IF;
    parts:=array_append(parts,(t->>k)::bigint);
   END LOOP;
   SELECT sum(x) INTO total FROM unnest(parts) x;
   IF total>9223372036854775807 OR (mode_text='replacement' AND total=0) OR (mode_text='fixed' AND parts[1]=0 AND parts[2]>0) THEN RAISE EXCEPTION 'Importe de cuota incompatible.'; END IF;
   sum_principal:=sum_principal+parts[1];normalized:=normalized||jsonb_build_array(t);
  END LOOP;
  c:=jsonb_set(c,'{payload,terms}',normalized);
 END IF;
 IF (SELECT count(DISTINCT x) FROM unnest(ARRAY[w,d,op,lid,COALESCE(anchor,revision_id)]) x)<>5 THEN RAISE EXCEPTION 'Identidad de revisión incompatible.'; END IF;
 IF actor IS NULL OR NOT public.is_workspace_member(w,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Préstamo no autorizado.' USING ERRCODE='42501'; END IF;
 SELECT (clock_timestamp() AT TIME ZONE timezone)::date INTO today_date FROM public.workspaces WHERE id=w AND currency='MXN' FOR UPDATE;
 IF NOT FOUND OR NOT public.is_workspace_member(w,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Préstamo no autorizado.' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.user_devices WHERE id=d AND user_id=actor AND revoked_at IS NULL FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Préstamo no autorizado.' USING ERRCODE='42501'; END IF;
 fp:=encode(sha256(convert_to(jsonb_build_object('actor',actor,'command',jsonb_set(jsonb_set(c,'{protocolVersion}','1'),'{sourceSchemaVersion}','32'))::text,'UTF8')),'hex');
 IF typ='void_loan_schedule_revision' THEN
  SELECT * INTO u FROM public.loan_schedule_void_receipts WHERE workspace_id=w AND op_id=op;
  IF FOUND THEN
   IF u.actor_user_id<>actor OR u.device_id<>d OR u.fingerprint<>fp THEN RAISE EXCEPTION 'Conflicto de operación.' USING ERRCODE='23505'; END IF;
   RETURN jsonb_build_object('ok',true,'idempotent',true,'opId',op,'loanId',u.loan_id,'loanVersion',u.loan_version::text,'remainingPrincipalCents',u.remaining_principal_cents::text,'revisionActive',false);
  END IF;
 ELSE
  SELECT * INTO prior FROM public.loan_schedule_revision_receipts WHERE workspace_id=w AND op_id=op;
  IF FOUND THEN
   IF prior.actor_user_id<>actor OR prior.device_id<>d OR prior.fingerprint<>fp THEN RAISE EXCEPTION 'Conflicto de operación.' USING ERRCODE='23505'; END IF;
   RETURN jsonb_build_object('ok',true,'idempotent',true,'opId',op,'loanId',prior.loan_id,'loanVersion',prior.loan_version::text,'remainingPrincipalCents',prior.remaining_principal_cents::text,'revisionActive',true);
  END IF;
 END IF;
 IF EXISTS(SELECT 1 FROM public.sync_operations WHERE workspace_id=w AND op_id=op) OR EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=w AND op_id=op) THEN RAISE EXCEPTION 'Conflicto de operación.' USING ERRCODE='23505'; END IF;
 SELECT * INTO loan FROM public.loans_and_debts WHERE workspace_id=w AND id=lid FOR UPDATE;
 IF NOT FOUND OR loan.status<>'active' OR loan.principal_cents<=0 OR loan.disbursement_entry_id IS NULL THEN RAISE EXCEPTION 'Préstamo contractual activo requerido.'; END IF;
 IF loan.version<>expected THEN RAISE EXCEPTION 'Versión de préstamo desactualizada.' USING ERRCODE='40001'; END IF;
 PERFORM 1 FROM public.loan_contract_installments WHERE workspace_id=w AND loan_id=lid ORDER BY number FOR UPDATE;
 SELECT jsonb_agg(to_jsonb(s) ORDER BY number) INTO original_schedule FROM public.loan_contract_installments s WHERE workspace_id=w AND loan_id=lid;
 IF original_schedule IS NULL OR jsonb_array_length(original_schedule)<>loan.term_months
 OR (SELECT COALESCE(sum(principal_cents-paid_principal_cents),0) FROM public.loan_contract_installments WHERE workspace_id=w AND loan_id=lid)<>loan.principal_cents
 OR (SELECT COALESCE(sum(signed_cents),0) FROM public.journal_lines WHERE workspace_id=w AND account_id=loan.account_id)<>(CASE WHEN loan.direction='taken' THEN -loan.principal_cents ELSE loan.principal_cents END) THEN RAISE EXCEPTION 'Capital de préstamo inconsistente.'; END IF;
 revised:=expected+1;
 IF typ='void_loan_schedule_revision' THEN
  SELECT * INTO prior FROM public.loan_schedule_revision_receipts WHERE workspace_id=w AND op_id=revision_id AND loan_id=lid;
  IF NOT FOUND OR EXISTS(SELECT 1 FROM public.loan_schedule_void_receipts WHERE workspace_id=w AND revision_op_id=revision_id) THEN RAISE EXCEPTION 'Revisión activa requerida.'; END IF;
  IF expected<>prior.loan_version OR original_schedule IS DISTINCT FROM prior.after_schedule OR loan.principal_cents<>prior.remaining_principal_cents THEN RAISE EXCEPTION 'Existen cambios posteriores que requieren conciliación.'; END IF;
  IF today_date<prior.effective_date OR EXISTS(SELECT 1 FROM jsonb_array_elements(prior.before_schedule||prior.after_schedule) x WHERE (x->>'due_date')::date>prior.effective_date AND (x->>'due_date')::date<=today_date) THEN RAISE EXCEPTION 'Vencimiento alcanzado; requiere conciliación.'; END IF;
  IF prior.mode='replacement' THEN
   DELETE FROM public.loan_contract_installments WHERE workspace_id=w AND loan_id=lid AND due_date>prior.effective_date;
   INSERT INTO public.loan_contract_installments SELECT s.* FROM jsonb_populate_recordset(NULL::public.loan_contract_installments,prior.before_schedule) s WHERE s.due_date>prior.effective_date;
  ELSE
   UPDATE public.loan_contract_installments s SET principal_cents=x.principal_cents,interest_cents=x.interest_cents FROM jsonb_populate_recordset(NULL::public.loan_contract_installments,prior.before_schedule) x WHERE s.workspace_id=w AND s.loan_id=lid AND s.number=x.number AND s.due_date>prior.effective_date;
  END IF;
  new_schedule:=prior.before_schedule;
 ELSE
  IF EXISTS(SELECT 1 FROM public.loan_schedule_revision_receipts WHERE workspace_id=w AND loan_id=lid) OR (mode_text='fixed' AND (loan.generation_parameters->>'method') IS DISTINCT FROM 'fixed_annuity') OR (mode_text='replacement' AND loan.generation_parameters IS NOT NULL) THEN RAISE EXCEPTION 'Primera revisión contractual no disponible.'; END IF;
  IF dt<loan.start_date OR dt>today_date OR NOT EXISTS(SELECT 1 FROM public.loan_command_receipts r JOIN public.journal_entries e ON e.workspace_id=r.workspace_id AND e.id=r.entry_id WHERE r.workspace_id=w AND r.loan_id=lid AND r.entry_id=anchor AND r.action='pay_loan_quota' AND r.principal_cents>0 AND (mode_text='replacement' OR r.interest_cents=0) AND e.economic_date=dt AND e.status IN('posted','reconciled') AND e.reversed_entry_id IS NULL)
  OR EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=w AND loan_id=lid AND reversed_entry_id IS NULL AND status IN('posted','reconciled') AND economic_date>dt) THEN RAISE EXCEPTION 'Abono vigente de la fecha de revisión requerido.'; END IF;
  IF sum_principal<>loan.principal_cents THEN RAISE EXCEPTION 'Capital futuro no coincide con saldo pendiente.'; END IF;
  IF EXISTS(SELECT 1 FROM public.loan_contract_installments WHERE workspace_id=w AND loan_id=lid AND (waived_interest_cents<>0 OR (due_date<=dt AND (paid_principal_cents,paid_interest_cents,paid_fee_cents,paid_tax_cents,paid_penalty_cents) IS DISTINCT FROM (principal_cents,interest_cents,fee_cents,tax_cents,penalty_cents)))) THEN RAISE EXCEPTION 'Obligaciones devengadas pendientes o descuentos vigentes.'; END IF;
  SELECT count(*) FILTER(WHERE due_date<=dt),count(*) FILTER(WHERE due_date>dt) INTO historical,future_count FROM public.loan_contract_installments WHERE workspace_id=w AND loan_id=lid;
  IF future_count=0 THEN RAISE EXCEPTION 'Calendario futuro requerido.'; END IF;
  IF mode_text='fixed' THEN
   IF cardinality(nums)<>future_count OR EXISTS(SELECT 1 FROM public.loan_contract_installments WHERE workspace_id=w AND loan_id=lid AND due_date>dt AND (NOT(number=ANY(nums)) OR paid_interest_cents<>0 OR fee_cents<>0 OR tax_cents<>0 OR penalty_cents<>0)) THEN RAISE EXCEPTION 'Calendario futuro incompleto o incompatible.'; END IF;
   FOR q IN SELECT * FROM public.loan_contract_installments WHERE workspace_id=w AND loan_id=lid AND due_date>dt ORDER BY number LOOP
    SELECT value INTO STRICT t FROM jsonb_array_elements(normalized) WHERE (value->>'number')::integer=q.number;
    parts:=ARRAY[(t->>'principalCents')::bigint,(t->>'interestCents')::bigint];
    IF (ended AND parts[1]>0) OR q.paid_principal_cents::numeric+parts[1]+parts[2]>9223372036854775807 THEN RAISE EXCEPTION 'Importes futuros incompatibles.'; END IF;
    IF parts[1]=0 THEN ended:=true; END IF;
    UPDATE public.loan_contract_installments SET principal_cents=q.paid_principal_cents+parts[1],interest_cents=parts[2] WHERE workspace_id=w AND loan_id=lid AND number=q.number;
   END LOOP;
  ELSE
   IF historical+jsonb_array_length(normalized)>600 OR EXISTS(SELECT 1 FROM public.loan_contract_installments s WHERE s.workspace_id=w AND s.loan_id=lid AND s.due_date>dt AND (s.paid_principal_cents<>0 OR s.paid_interest_cents<>0 OR s.paid_fee_cents<>0 OR s.paid_tax_cents<>0 OR s.paid_penalty_cents<>0
    OR EXISTS(SELECT 1 FROM public.loan_payment_allocations x WHERE x.workspace_id=w AND x.loan_id=lid AND x.quota_number=s.number)
    OR EXISTS(SELECT 1 FROM public.loan_command_receipts x WHERE x.workspace_id=w AND x.loan_id=lid AND x.quota_number=s.number)
    OR EXISTS(SELECT 1 FROM public.loan_interest_waivers x WHERE x.workspace_id=w AND x.loan_id=lid AND x.quota_number=s.number))) THEN RAISE EXCEPTION 'Cuotas futuras con historial requieren conciliación específica.'; END IF;
   DELETE FROM public.loan_contract_installments WHERE workspace_id=w AND loan_id=lid AND due_date>dt;
   n:=historical;
   FOR t IN SELECT value FROM jsonb_array_elements(normalized) LOOP
    n:=n+1;
    INSERT INTO public.loan_contract_installments(workspace_id,loan_id,number,due_date,principal_cents,interest_cents,fee_cents,tax_cents,penalty_cents)
    VALUES(w,lid,n,(t->>'dueDate')::date,(t->>'principalCents')::bigint,(t->>'interestCents')::bigint,(t->>'feeCents')::bigint,(t->>'taxCents')::bigint,(t->>'penaltyCents')::bigint);
   END LOOP;
  END IF;
  SELECT jsonb_agg(to_jsonb(s) ORDER BY number) INTO new_schedule FROM public.loan_contract_installments s WHERE workspace_id=w AND loan_id=lid;
 END IF;
 IF (SELECT jsonb_agg(to_jsonb(s) ORDER BY number) FROM public.loan_contract_installments s WHERE workspace_id=w AND loan_id=lid) IS DISTINCT FROM new_schedule
 OR (SELECT sum(principal_cents-paid_principal_cents) FROM public.loan_contract_installments WHERE workspace_id=w AND loan_id=lid)<>loan.principal_cents THEN RAISE EXCEPTION 'Calendario resultante incompatible.'; END IF;
 SELECT due_date,(principal_cents::numeric+interest_cents-waived_interest_cents+fee_cents+tax_cents+penalty_cents)::bigint INTO STRICT next_due,next_amount FROM public.loan_contract_installments WHERE workspace_id=w AND loan_id=lid AND (paid_principal_cents,paid_interest_cents,paid_fee_cents,paid_tax_cents,paid_penalty_cents) IS DISTINCT FROM (principal_cents,interest_cents-waived_interest_cents,fee_cents,tax_cents,penalty_cents) ORDER BY number LIMIT 1;
 UPDATE public.loans_and_debts SET term_months=jsonb_array_length(new_schedule),version=revised,next_due_date=next_due,monthly_payment_cents=next_amount WHERE workspace_id=w AND id=lid;
 INSERT INTO public.sync_operations(workspace_id,op_id,actor_user_id,command_type,base_version,status,command_fingerprint) VALUES(w,op,actor,typ,expected,'applied',fp);
 IF typ='void_loan_schedule_revision' THEN
  INSERT INTO public.loan_schedule_void_receipts VALUES(w,op,lid,revision_id,actor,d,fp,revised,reason_text,loan.principal_cents);
 ELSE
  INSERT INTO public.loan_schedule_revision_receipts VALUES(w,op,lid,anchor,actor,d,fp,revised,mode_text,dt,reason_text,loan.principal_cents,original_schedule,new_schedule);
 END IF;
 INSERT INTO public.audit_events(workspace_id,actor_user_id,event_type,metadata) VALUES(w,actor,typ,jsonb_build_object('loan_id',lid,'op_id',op,'device_id',d,'reason',reason_text,'anchor_entry_id',COALESCE(anchor,prior.payment_entry_id),'principal_cents',loan.principal_cents::text));
 RETURN jsonb_build_object('ok',true,'idempotent',false,'opId',op,'loanId',lid,'loanVersion',revised::text,'remainingPrincipalCents',loan.principal_cents::text,'revisionActive',typ<>'void_loan_schedule_revision');
END $$;
REVOKE ALL ON FUNCTION public.apply_loan_schedule_revision(jsonb) FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION public.apply_contract_loan(c jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid:=auth.uid();w uuid;d uuid;op uuid;lid uuid;eid uuid;cash uuid;acc uuid;cl uuid;pl uuid;nl uuid;system_acc uuid;
 typ text;v text;k text;p jsonb;t jsonb;fp text;gen jsonb;multi boolean:=false; early boolean:=false; extended boolean:=false; extra jsonb; extra_reason text; extras bigint[]:=ARRAY[]::bigint[]; waiver_expected bigint; waiver_total numeric:=0; waiver_reason text; waivers jsonb:='[]'; allocations jsonb:='[]'; ap bigint;ai bigint;af bigint;at bigint;am bigint;rp bigint;ri bigint;rf bigint;rt bigint;rm bigint;dt date;due date;previous_due date;expected bigint;revised bigint;
 amounts bigint[];parts bigint[];principal bigint;interest bigint;fee bigint;tax bigint;penalty bigint;nonprincipal numeric;total numeric;
 sum_principal numeric:=0;first_total bigint;n integer:=0;quota_number integer;direction_text text;loan_name text;rate numeric;sign_cash integer;
 remaining bigint;state_text text;next_due date;next_amount bigint;description_text text;
 loan public.loans_and_debts%ROWTYPE;q public.loan_contract_installments%ROWTYPE;prior public.loan_command_receipts%ROWTYPE;
 uuid_pattern text:='^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$';
BEGIN
 IF jsonb_typeof(c) IS DISTINCT FROM 'object' OR octet_length(c::text)>200000 THEN RAISE EXCEPTION 'Préstamo inválido.'; END IF;
 IF (SELECT count(*) FROM jsonb_object_keys(c))<>9 OR NOT(c ?& ARRAY['protocolVersion','sourceSchemaVersion','workspaceId','deviceId','opId','baseVersion','createdAt','type','payload'])
 OR c->'protocolVersion' IS DISTINCT FROM '1'::jsonb OR c->'sourceSchemaVersion' IS DISTINCT FROM '32'::jsonb OR jsonb_typeof(c->'type') IS DISTINCT FROM 'string' OR c->>'type' NOT IN('originate_loan','originate_generated_loan','pay_loan_quota','pay_loan_multi','pay_loan_early','pay_loan_extended')
 OR jsonb_typeof(c->'baseVersion') IS DISTINCT FROM 'string' OR c->>'baseVersion' !~ '^(0|[1-9][0-9]{0,18})$' OR (c->>'baseVersion')::numeric>=9223372036854775807 THEN RAISE EXCEPTION 'Préstamo inválido.'; END IF;
 FOREACH k IN ARRAY ARRAY['workspaceId','deviceId','opId'] LOOP
  IF jsonb_typeof(c->k) IS DISTINCT FROM 'string' OR (c->>k) COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'UUID inválido.'; END IF;
 END LOOP;
 v:=c->>'createdAt';
 IF jsonb_typeof(c->'createdAt') IS DISTINCT FROM 'string' OR v !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}Z$' OR left(v,4)='0000' OR to_char(v::timestamptz AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')<>v THEN RAISE EXCEPTION 'Fecha inválida.'; END IF;
 w:=(c->>'workspaceId')::uuid;d:=(c->>'deviceId')::uuid;op:=(c->>'opId')::uuid;expected:=(c->>'baseVersion')::bigint;typ:=c->>'type';p:=c->'payload';
 IF jsonb_typeof(p) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Préstamo inválido.'; END IF;
 IF NOT(p ?& ARRAY['loanId','entryId','cashAccountId','cashLineId','principalLineId','economicDate','principalCents']) THEN RAISE EXCEPTION 'Préstamo inválido.'; END IF;
 FOREACH k IN ARRAY ARRAY['loanId','entryId','cashAccountId','cashLineId'] LOOP
  IF jsonb_typeof(p->k) IS DISTINCT FROM 'string' OR (p->>k) COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'UUID inválido.'; END IF;
 END LOOP;
 lid:=(p->>'loanId')::uuid;eid:=(p->>'entryId')::uuid;cash:=(p->>'cashAccountId')::uuid;cl:=(p->>'cashLineId')::uuid;
 v:=p->>'economicDate';
 IF jsonb_typeof(p->'economicDate') IS DISTINCT FROM 'string' OR v !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' OR left(v,4)='0000' OR to_char(v::date,'YYYY-MM-DD')<>v THEN RAISE EXCEPTION 'Fecha inválida.'; END IF;
 dt:=v::date;
 IF jsonb_typeof(p->'principalCents') IS DISTINCT FROM 'string' OR p->>'principalCents' !~ '^(0|[1-9][0-9]{0,18})$' OR (p->>'principalCents')::numeric>9223372036854775807 THEN RAISE EXCEPTION 'Centavos inválidos.'; END IF;
 principal:=(p->>'principalCents')::bigint;
 IF principal>0 THEN
  IF jsonb_typeof(p->'principalLineId') IS DISTINCT FROM 'string' OR (p->>'principalLineId') COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'UUID inválido.'; END IF;
  pl:=(p->>'principalLineId')::uuid;
 ELSIF p->'principalLineId' IS DISTINCT FROM 'null'::jsonb THEN RAISE EXCEPTION 'Partida de capital incompatible.'; END IF;
 early:=typ='pay_loan_early';
 extended:=typ='pay_loan_extended';
 multi:=typ IN('pay_loan_multi','pay_loan_early','pay_loan_extended');
 IF extended THEN
  IF NOT(p ?& ARRAY['expectedExtra','extraReason']) OR jsonb_typeof(p->'expectedExtra') IS DISTINCT FROM 'object' OR jsonb_typeof(p->'extraReason') IS DISTINCT FROM 'string'
   OR char_length(p->>'extraReason') NOT BETWEEN 1 AND 1000 OR p->>'extraReason'<>btrim(p->>'extraReason') OR (p->>'extraReason') COLLATE "C" ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Confirmación de cargos extraordinarios inválida.'; END IF;
  extra:=p->'expectedExtra';extra_reason:=p->>'extraReason';
  IF (SELECT count(*) FROM jsonb_object_keys(extra))<>4 OR NOT(extra ?& ARRAY['interestCents','feeCents','taxCents','penaltyCents']) THEN RAISE EXCEPTION 'Confirmación de cargos extraordinarios inválida.'; END IF;
  FOREACH k IN ARRAY ARRAY['interestCents','feeCents','taxCents','penaltyCents'] LOOP
   IF jsonb_typeof(extra->k) IS DISTINCT FROM 'string' OR extra->>k !~ '^(0|[1-9][0-9]{0,18})$' OR (extra->>k)::numeric>9223372036854775807 THEN RAISE EXCEPTION 'Confirmación de cargos extraordinarios inválida.'; END IF;
   extras:=array_append(extras,(extra->>k)::bigint);
  END LOOP;
  IF extras[1]::numeric+extras[2]+extras[3]+extras[4]<=0 THEN RAISE EXCEPTION 'Confirma al menos un cargo extraordinario.'; END IF;
  p:=p-'expectedExtra'-'extraReason';
 END IF;
 IF early THEN
  IF NOT(p ?& ARRAY['expectedWaivedInterestCents','waiverReason']) OR jsonb_typeof(p->'expectedWaivedInterestCents') IS DISTINCT FROM 'string' OR p->>'expectedWaivedInterestCents' !~ '^[1-9][0-9]{0,18}$' OR (p->>'expectedWaivedInterestCents')::numeric>9223372036854775807
   OR jsonb_typeof(p->'waiverReason') IS DISTINCT FROM 'string' OR char_length(p->>'waiverReason') NOT BETWEEN 1 AND 1000 OR p->>'waiverReason'<>btrim(p->>'waiverReason') OR (p->>'waiverReason') COLLATE "C" ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Confirmación de intereses futuros inválida.'; END IF;
  waiver_expected:=(p->>'expectedWaivedInterestCents')::bigint;waiver_reason:=p->>'waiverReason';
  p:=p-'expectedWaivedInterestCents'-'waiverReason';
 END IF;
 IF multi THEN typ:='pay_loan_quota'; END IF;
 IF typ='originate_generated_loan' THEN
  IF actor IS NULL OR NOT public.is_workspace_member(w,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Préstamo no autorizado.' USING ERRCODE='42501'; END IF;
  IF expected<>0 OR principal<=0 OR (SELECT count(*) FROM jsonb_object_keys(p))<>12 OR NOT(p ?& ARRAY['accountId','name','direction','annualRatePercent','generation'])
  OR jsonb_typeof(p->'annualRatePercent') IS DISTINCT FROM 'string' OR p->>'annualRatePercent' !~ '^(0|[1-9][0-9]{0,2})(\.[0-9]{1,6})?$'
  OR jsonb_typeof(p->'generation') IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Amortización inválida.'; END IF;
  gen:=p->'generation';
  IF (SELECT count(*) FROM jsonb_object_keys(gen))<>4 OR NOT(gen ?& ARRAY['method','termMonths','firstDueDate','monthlyPaymentCents'])
  OR jsonb_typeof(gen->'method') IS DISTINCT FROM 'string' OR gen->>'method' NOT IN('fixed_annuity','simple','manual')
  OR jsonb_typeof(gen->'termMonths') IS DISTINCT FROM 'number' OR (gen->>'termMonths')::numeric NOT BETWEEN 1 AND 600 OR trunc((gen->>'termMonths')::numeric)<>(gen->>'termMonths')::numeric
  OR jsonb_typeof(gen->'monthlyPaymentCents') IS DISTINCT FROM 'string' OR gen->>'monthlyPaymentCents' !~ '^(0|[1-9][0-9]{0,18})$' OR (gen->>'monthlyPaymentCents')::numeric>9223372036854775807 THEN RAISE EXCEPTION 'Amortización inválida.'; END IF;
  v:=gen->>'firstDueDate';
  IF jsonb_typeof(gen->'firstDueDate') IS DISTINCT FROM 'string' OR v !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' OR left(v,4)='0000' OR to_char(v::date,'YYYY-MM-DD')<>v OR v::date<dt THEN RAISE EXCEPTION 'Fecha inválida.'; END IF;
  gen:=jsonb_set(gen,'{termMonths}',to_jsonb((gen->>'termMonths')::numeric::integer));
  c:=jsonb_set(c,'{payload,generation}',gen);
  p:=(p-'generation')||jsonb_build_object('terms',public.calculate_generated_loan_terms(principal,((p->>'annualRatePercent')::numeric*1000000)::bigint,(gen->>'termMonths')::integer,v::date,gen->>'method',(gen->>'monthlyPaymentCents')::bigint));
  typ:='originate_loan';
 END IF;
 IF typ='originate_loan' THEN
  IF expected<>0 OR principal<=0 OR (SELECT count(*) FROM jsonb_object_keys(p))<>12 OR NOT(p ?& ARRAY['accountId','name','direction','annualRatePercent','terms'])
  OR jsonb_typeof(p->'accountId') IS DISTINCT FROM 'string' OR (p->>'accountId') COLLATE "C" !~ uuid_pattern OR jsonb_typeof(p->'name') IS DISTINCT FROM 'string' OR char_length(p->>'name') NOT BETWEEN 1 AND 160 OR p->>'name'<>btrim(p->>'name') OR (p->>'name') COLLATE "C" ~ '[[:cntrl:]]'
  OR jsonb_typeof(p->'direction') IS DISTINCT FROM 'string' OR p->>'direction' NOT IN('taken','given') OR jsonb_typeof(p->'annualRatePercent') IS DISTINCT FROM 'string' OR p->>'annualRatePercent' !~ '^(0|[1-9][0-9]{0,2})(\.[0-9]{1,6})?$'
  OR jsonb_typeof(p->'terms') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Alta de préstamo inválida.'; END IF;
  IF jsonb_array_length(p->'terms') NOT BETWEEN 1 AND 600 THEN RAISE EXCEPTION 'Plazo inválido.'; END IF;
  acc:=(p->>'accountId')::uuid;loan_name:=p->>'name';direction_text:=p->>'direction';rate:=(p->>'annualRatePercent')::numeric;
  interest:=0;fee:=0;tax:=0;penalty:=0;
  FOR t IN SELECT value FROM jsonb_array_elements(p->'terms') LOOP
   IF jsonb_typeof(t) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Cuota contractual inválida.'; END IF;
   IF (SELECT count(*) FROM jsonb_object_keys(t))<>6 OR NOT(t ?& ARRAY['dueDate','principalCents','interestCents','feeCents','taxCents','penaltyCents']) THEN RAISE EXCEPTION 'Cuota contractual inválida.'; END IF;
   v:=t->>'dueDate';
   IF jsonb_typeof(t->'dueDate') IS DISTINCT FROM 'string' OR v !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' OR left(v,4)='0000' OR to_char(v::date,'YYYY-MM-DD')<>v THEN RAISE EXCEPTION 'Fecha inválida.'; END IF;
   due:=v::date;
   IF due<dt OR (previous_due IS NOT NULL AND due<=previous_due) THEN RAISE EXCEPTION 'Vencimientos contractuales fuera de orden.'; END IF;
   previous_due:=due;parts:=ARRAY[]::bigint[];
   FOREACH k IN ARRAY ARRAY['principalCents','interestCents','feeCents','taxCents','penaltyCents'] LOOP
    IF jsonb_typeof(t->k) IS DISTINCT FROM 'string' OR t->>k !~ '^(0|[1-9][0-9]{0,18})$' OR (t->>k)::numeric>9223372036854775807 THEN RAISE EXCEPTION 'Centavos inválidos.'; END IF;
    parts:=array_append(parts,(t->>k)::bigint);
   END LOOP;
   SELECT sum(x) INTO total FROM unnest(parts) x;
   IF total NOT BETWEEN (CASE WHEN gen IS NULL THEN 1 ELSE 0 END) AND 9223372036854775807 THEN RAISE EXCEPTION 'Total contractual inválido.'; END IF;
   sum_principal:=sum_principal+parts[1];n:=n+1;
   IF n=1 THEN next_due:=due;first_total:=total::bigint; END IF;
  END LOOP;
  IF sum_principal<>principal THEN RAISE EXCEPTION 'Capital contractual no coincide.'; END IF;
 ELSE
  IF expected=0 OR (SELECT count(*) FROM jsonb_object_keys(p))<>(CASE WHEN multi THEN 12 ELSE 13 END) OR NOT(p ?& ARRAY['interestCents','feeCents','taxCents','penaltyCents','nonPrincipalLineId']) THEN RAISE EXCEPTION 'Pago de préstamo inválido.'; END IF;
  IF NOT multi THEN
   IF jsonb_typeof(p->'quotaNumber') IS DISTINCT FROM 'number' OR (p->>'quotaNumber')::numeric NOT BETWEEN 1 AND 600 OR trunc((p->>'quotaNumber')::numeric)<>(p->>'quotaNumber')::numeric THEN RAISE EXCEPTION 'Pago de préstamo inválido.'; END IF;
   quota_number:=(p->>'quotaNumber')::numeric::integer;
  END IF;
  amounts:=ARRAY[]::bigint[];
  FOREACH k IN ARRAY ARRAY['interestCents','feeCents','taxCents','penaltyCents'] LOOP
   IF jsonb_typeof(p->k) IS DISTINCT FROM 'string' OR p->>k !~ '^(0|[1-9][0-9]{0,18})$' OR (p->>k)::numeric>9223372036854775807 THEN RAISE EXCEPTION 'Centavos inválidos.'; END IF;
   amounts:=array_append(amounts,(p->>k)::bigint);
  END LOOP;
  interest:=amounts[1];fee:=amounts[2];tax:=amounts[3];penalty:=amounts[4];
  SELECT sum(x) INTO nonprincipal FROM unnest(amounts) x;
  IF principal::numeric+nonprincipal NOT BETWEEN 1 AND 9223372036854775807 THEN RAISE EXCEPTION 'Total de pago inválido.'; END IF;
  IF nonprincipal>0 THEN
   IF jsonb_typeof(p->'nonPrincipalLineId') IS DISTINCT FROM 'string' OR (p->>'nonPrincipalLineId') COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'UUID inválido.'; END IF;
   nl:=(p->>'nonPrincipalLineId')::uuid;
  ELSIF p->'nonPrincipalLineId' IS DISTINCT FROM 'null'::jsonb THEN RAISE EXCEPTION 'Partida de cargos incompatible.'; END IF;
  IF NOT multi THEN c:=jsonb_set(c,'{payload,quotaNumber}',to_jsonb(quota_number)); END IF;
 END IF;
 IF actor IS NULL OR NOT public.is_workspace_member(w,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Préstamo no autorizado.' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.workspaces WHERE id=w AND currency='MXN' FOR UPDATE;
 IF NOT FOUND OR NOT public.is_workspace_member(w,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Préstamo no autorizado.' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.user_devices WHERE id=d AND user_id=actor AND revoked_at IS NULL FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Préstamo no autorizado.' USING ERRCODE='42501'; END IF;
 fp:=encode(sha256(convert_to(jsonb_build_object('actor',actor,'command',jsonb_set(jsonb_set(c,'{protocolVersion}','1'),'{sourceSchemaVersion}','32'))::text,'UTF8')),'hex');
 SELECT * INTO prior FROM public.loan_command_receipts WHERE workspace_id=w AND op_id=op;
 IF FOUND THEN
  IF prior.actor_user_id<>actor OR prior.device_id<>d OR prior.fingerprint<>fp THEN RAISE EXCEPTION 'Conflicto de operación.' USING ERRCODE='23505'; END IF;
  RETURN jsonb_build_object('ok',true,'idempotent',true,'opId',op,'entryId',prior.entry_id,'loanId',prior.loan_id,'loanVersion',prior.loan_version::text,'remainingPrincipalCents',prior.remaining_principal_cents::text,'status',prior.loan_status)||CASE WHEN early THEN jsonb_build_object('waivedInterestCents',(SELECT sum(waived_cents)::text FROM public.loan_interest_waivers WHERE workspace_id=w AND op_id=op)) ELSE '{}'::jsonb END||CASE WHEN extended THEN jsonb_build_object('extra',(SELECT jsonb_build_object('interestCents',interest_cents::text,'feeCents',fee_cents::text,'taxCents',tax_cents::text,'penaltyCents',penalty_cents::text) FROM public.loan_payment_extra_components WHERE workspace_id=w AND op_id=op)) ELSE '{}'::jsonb END;
 END IF;
 IF dt>(clock_timestamp() AT TIME ZONE (SELECT timezone FROM public.workspaces WHERE id=w))::date THEN RAISE EXCEPTION 'Fecha futura no admitida.'; END IF;
 IF EXISTS(SELECT 1 FROM public.sync_operations WHERE workspace_id=w AND op_id=op) OR EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=w AND (op_id=op OR id=eid)) THEN RAISE EXCEPTION 'Conflicto de operación.' USING ERRCODE='23505'; END IF;
 PERFORM 1 FROM public.accounts WHERE workspace_id=w AND id=cash AND currency='MXN' AND kind IN('efectivo','debito','banco','ahorro') AND NOT is_archived FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Cuenta de liquidación incompatible.'; END IF;
 IF typ='originate_loan' THEN
  IF EXISTS(SELECT 1 FROM public.accounts WHERE workspace_id=w AND id=acc) OR EXISTS(SELECT 1 FROM public.loans_and_debts WHERE workspace_id=w AND id=lid) THEN RAISE EXCEPTION 'Conflicto de identidad de préstamo.' USING ERRCODE='23505'; END IF;
  INSERT INTO public.accounts(id,workspace_id,name,kind,currency,color_tone,is_hidden_from_liquid,created_at,updated_at)
  VALUES(acc,w,loan_name,CASE WHEN direction_text='taken' THEN 'prestamo' ELSE 'cuenta_por_cobrar' END,'MXN',CASE WHEN direction_text='taken' THEN 'amber' ELSE 'teal' END,direction_text='given',(c->>'createdAt')::timestamptz,(c->>'createdAt')::timestamptz);
  INSERT INTO public.loans_and_debts(id,workspace_id,account_id,name,direction,principal_cents,initial_principal_cents,annual_rate_percent,term_months,next_due_date,monthly_payment_cents,status,start_date,disbursement_entry_id,generation_parameters)
  VALUES(lid,w,acc,loan_name,direction_text,principal,principal,rate,n,next_due,first_total,'active',dt,eid,gen);
  n:=0;
  FOR t IN SELECT value FROM jsonb_array_elements(p->'terms') LOOP
   n:=n+1;
   INSERT INTO public.loan_contract_installments(workspace_id,loan_id,number,due_date,principal_cents,interest_cents,fee_cents,tax_cents,penalty_cents)
   VALUES(w,lid,n,(t->>'dueDate')::date,(t->>'principalCents')::bigint,(t->>'interestCents')::bigint,(t->>'feeCents')::bigint,(t->>'taxCents')::bigint,(t->>'penaltyCents')::bigint);
  END LOOP;
  remaining:=principal;revised:=1;state_text:='active';total:=principal;nonprincipal:=0;
  sign_cash:=CASE WHEN direction_text='taken' THEN 1 ELSE -1 END;
  description_text:=CASE WHEN direction_text='taken' THEN 'Préstamo recibido: ' ELSE 'Préstamo otorgado: ' END||loan_name;
 ELSE
  SELECT * INTO loan FROM public.loans_and_debts WHERE workspace_id=w AND id=lid FOR UPDATE;
  IF NOT FOUND OR (loan.status<>'active' AND NOT(extended AND loan.status='paid' AND principal=0)) OR loan.disbursement_entry_id IS NULL OR loan.start_date IS NULL THEN RAISE EXCEPTION 'Préstamo contractual activo requerido.'; END IF;
  IF loan.version<>expected THEN RAISE EXCEPTION 'Versión de préstamo desactualizada.' USING ERRCODE='40001'; END IF;
  IF EXISTS(SELECT 1 FROM public.loan_schedule_revision_receipts r WHERE r.workspace_id=w AND r.loan_id=lid AND r.effective_date>=dt AND NOT EXISTS(SELECT 1 FROM public.loan_schedule_void_receipts u WHERE u.workspace_id=w AND u.revision_op_id=r.op_id)) THEN RAISE EXCEPTION 'Pago retroactivo requiere corregir revisión contractual.'; END IF;
  IF dt<loan.start_date OR EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=w AND loan_id=lid AND economic_date>dt AND reversed_entry_id IS NULL AND status IN('posted','reconciled')) THEN RAISE EXCEPTION 'Fecha de pago incompatible con historial.'; END IF;
  acc:=loan.account_id;direction_text:=loan.direction;
  PERFORM 1 FROM public.accounts WHERE workspace_id=w AND id=acc AND currency='MXN' AND NOT is_archived AND kind=CASE WHEN direction_text='taken' THEN 'prestamo' ELSE 'cuenta_por_cobrar' END FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Cuenta de préstamo incompatible.'; END IF;
  SELECT * INTO q FROM public.loan_contract_installments WHERE workspace_id=w AND loan_id=lid AND (paid_principal_cents,paid_interest_cents,paid_fee_cents,paid_tax_cents,paid_penalty_cents) IS DISTINCT FROM (principal_cents,interest_cents-waived_interest_cents,fee_cents,tax_cents,penalty_cents) ORDER BY number LIMIT 1 FOR UPDATE;
  IF NOT FOUND THEN
   IF NOT(extended AND loan.status='paid' AND principal=0 AND loan.principal_cents=0) THEN RAISE EXCEPTION 'Primera cuota pendiente requerida.'; END IF;
   SELECT * INTO STRICT q FROM public.loan_contract_installments WHERE workspace_id=w AND loan_id=lid ORDER BY number DESC LIMIT 1 FOR UPDATE;
  ELSIF loan.status='paid' OR (NOT multi AND q.number<>quota_number) THEN RAISE EXCEPTION 'Primera cuota pendiente requerida.'; END IF;
  IF multi THEN quota_number:=q.number; END IF;
  IF principal>loan.principal_cents OR (NOT multi AND (principal>q.principal_cents-q.paid_principal_cents OR interest>q.interest_cents-q.paid_interest_cents-q.waived_interest_cents OR fee>q.fee_cents-q.paid_fee_cents OR tax>q.tax_cents-q.paid_tax_cents OR penalty>q.penalty_cents-q.paid_penalty_cents)) THEN RAISE EXCEPTION 'Pago excede componente contractual.'; END IF;
  -- Generated early payoff waivers have a separate contract, not an ordinary allocation.
  IF early THEN
   IF loan.generation_parameters IS NULL OR principal<=0 OR principal<>loan.principal_cents OR fee<>0 OR tax<>0 OR penalty<>0
    OR EXISTS(SELECT 1 FROM public.loan_contract_installments WHERE workspace_id=w AND loan_id=lid AND waived_interest_cents<>0) THEN RAISE EXCEPTION 'Liquidación anticipada generada incompatible.'; END IF;
   SELECT COALESCE(sum(interest_cents-paid_interest_cents),0) INTO waiver_total FROM public.loan_contract_installments WHERE workspace_id=w AND loan_id=lid AND due_date>dt;
   IF waiver_total<>waiver_expected THEN RAISE EXCEPTION 'Intereses futuros no coinciden con confirmación.'; END IF;
  END IF;
  IF NOT early AND loan.generation_parameters IS NOT NULL AND principal=loan.principal_cents AND principal>0
   AND EXISTS(SELECT 1 FROM public.loan_contract_installments WHERE workspace_id=w AND loan_id=lid AND due_date>dt AND interest_cents>paid_interest_cents+waived_interest_cents) THEN RAISE EXCEPTION 'Liquidación anticipada generada requiere ajuste de intereses futuros.'; END IF;
  IF (SELECT COALESCE(sum(principal_cents-paid_principal_cents),0) FROM public.loan_contract_installments WHERE workspace_id=w AND loan_id=lid)<>loan.principal_cents OR
  (SELECT COALESCE(sum(signed_cents),0) FROM public.journal_lines WHERE workspace_id=w AND account_id=acc)<>(CASE WHEN direction_text='taken' THEN -loan.principal_cents ELSE loan.principal_cents END) THEN RAISE EXCEPTION 'Capital de préstamo inconsistente.'; END IF;
  IF nonprincipal>0 THEN
   SELECT id INTO system_acc FROM public.accounts WHERE workspace_id=w AND bootstrap_role=CASE WHEN direction_text='taken' THEN 'gasto' ELSE 'ingreso' END AND kind=CASE WHEN direction_text='taken' THEN 'gasto' ELSE 'ingreso' END AND currency='MXN' AND NOT is_archived FOR UPDATE;
   IF NOT FOUND THEN RAISE EXCEPTION 'Cuenta de resultados ausente.'; END IF;
  END IF;
  rp:=principal;ri:=interest;rf:=fee;rt:=tax;rm:=penalty;
  FOR q IN SELECT * FROM public.loan_contract_installments WHERE workspace_id=w AND loan_id=lid AND (multi OR number=quota_number) ORDER BY number FOR UPDATE LOOP
   ap:=least(rp,q.principal_cents-q.paid_principal_cents);
   ai:=CASE WHEN early AND q.due_date>dt THEN 0 WHEN NOT multi OR q.number=quota_number OR ap>0 OR q.due_date<=dt THEN least(ri,q.interest_cents-q.paid_interest_cents-q.waived_interest_cents) ELSE 0 END;
   af:=least(rf,q.fee_cents-q.paid_fee_cents);at:=least(rt,q.tax_cents-q.paid_tax_cents);am:=least(rm,q.penalty_cents-q.paid_penalty_cents);
   rp:=rp-ap;ri:=ri-ai;rf:=rf-af;rt:=rt-at;rm:=rm-am;
   IF ap::numeric+ai+af+at+am>0 THEN
    UPDATE public.loan_contract_installments SET paid_principal_cents=paid_principal_cents+ap,paid_interest_cents=paid_interest_cents+ai,paid_fee_cents=paid_fee_cents+af,paid_tax_cents=paid_tax_cents+at,paid_penalty_cents=paid_penalty_cents+am WHERE workspace_id=w AND loan_id=lid AND number=q.number;
    allocations:=allocations||jsonb_build_array(jsonb_build_object('number',q.number,'principal',ap::text,'interest',ai::text,'fee',af::text,'tax',at::text,'penalty',am::text));
   END IF;
  END LOOP;
  IF extended THEN
   IF rp<>0 OR ARRAY[ri,rf,rt,rm] IS DISTINCT FROM extras THEN RAISE EXCEPTION 'Cargos extraordinarios no coinciden con confirmación.'; END IF;
  ELSIF rp<>0 OR ri<>0 OR rf<>0 OR rt<>0 OR rm<>0 THEN RAISE EXCEPTION 'Pago excede componentes elegibles.'; END IF;
  IF early THEN
   FOR q IN SELECT * FROM public.loan_contract_installments WHERE workspace_id=w AND loan_id=lid AND due_date>dt AND interest_cents>paid_interest_cents ORDER BY number FOR UPDATE LOOP
    waivers:=waivers||jsonb_build_array(jsonb_build_object('number',q.number,'waived',(q.interest_cents-q.paid_interest_cents)::text));
    UPDATE public.loan_contract_installments SET waived_interest_cents=interest_cents-paid_interest_cents WHERE workspace_id=w AND loan_id=lid AND number=q.number;
   END LOOP;
  END IF;
  SELECT due_date,(principal_cents::numeric+interest_cents-waived_interest_cents+fee_cents+tax_cents+penalty_cents)::bigint INTO next_due,next_amount FROM public.loan_contract_installments WHERE workspace_id=w AND loan_id=lid AND (paid_principal_cents,paid_interest_cents,paid_fee_cents,paid_tax_cents,paid_penalty_cents) IS DISTINCT FROM (principal_cents,interest_cents-waived_interest_cents,fee_cents,tax_cents,penalty_cents) ORDER BY number LIMIT 1;
  state_text:=CASE WHEN FOUND THEN 'active' ELSE 'paid' END;remaining:=loan.principal_cents-principal;revised:=expected+1;total:=principal::numeric+nonprincipal;
  UPDATE public.loans_and_debts SET principal_cents=remaining,version=revised,status=state_text,next_due_date=COALESCE(next_due,loan.next_due_date),monthly_payment_cents=COALESCE(next_amount,0) WHERE workspace_id=w AND id=lid;
  sign_cash:=CASE WHEN direction_text='taken' THEN -1 ELSE 1 END;
  description_text:=CASE WHEN direction_text='taken' THEN 'Abono a ' ELSE 'Cobro de ' END||loan.name;
 END IF;
 IF (SELECT count(*) FROM unnest(ARRAY[w,d,op,lid,eid,cash,acc,cl,pl,nl,system_acc]) x WHERE x IS NOT NULL)<>(SELECT count(DISTINCT x) FROM unnest(ARRAY[w,d,op,lid,eid,cash,acc,cl,pl,nl,system_acc]) x) THEN RAISE EXCEPTION 'Identidades de préstamo incompatibles.'; END IF;
 INSERT INTO public.sync_operations(workspace_id,op_id,actor_user_id,command_type,base_version,status,result_entry_id,command_fingerprint) VALUES(w,op,actor,c->>'type',expected,'applied',eid,fp);
 INSERT INTO public.loan_command_receipts(workspace_id,op_id,loan_id,entry_id,actor_user_id,device_id,fingerprint,action,loan_version,remaining_principal_cents,loan_status,quota_number,principal_cents,interest_cents,fee_cents,tax_cents,penalty_cents)
 VALUES(w,op,lid,eid,actor,d,fp,typ,revised,remaining,state_text,quota_number,principal,interest,fee,tax,penalty);
 INSERT INTO public.loan_payment_allocations(workspace_id,op_id,loan_id,quota_number,principal_cents,interest_cents,fee_cents,tax_cents,penalty_cents)
 SELECT w,op,lid,(value->>'number')::integer,(value->>'principal')::bigint,(value->>'interest')::bigint,(value->>'fee')::bigint,(value->>'tax')::bigint,(value->>'penalty')::bigint FROM jsonb_array_elements(allocations);
 IF extended THEN
  INSERT INTO public.loan_payment_extra_components(workspace_id,op_id,loan_id,interest_cents,fee_cents,tax_cents,penalty_cents,reason)
  VALUES(w,op,lid,extras[1],extras[2],extras[3],extras[4],extra_reason);
 END IF;
 INSERT INTO public.loan_interest_waivers(workspace_id,op_id,loan_id,quota_number,waived_cents,effective_date,reason)
 SELECT w,op,lid,(value->>'number')::integer,(value->>'waived')::bigint,dt,waiver_reason FROM jsonb_array_elements(waivers);
 INSERT INTO public.journal_entries(id,workspace_id,op_id,actor_user_id,operation_type,economic_date,status,description,tags,loan_id,created_at)
 VALUES(eid,w,op,actor,CASE WHEN typ='originate_loan' THEN 'loan_disbursement' WHEN direction_text='taken' THEN 'loan_payment' ELSE 'loan_collection' END,dt,'posted',description_text,ARRAY['prestamo'],lid,(c->>'createdAt')::timestamptz);
 INSERT INTO public.journal_lines(id,workspace_id,entry_id,account_id,signed_cents,currency) VALUES(cl,w,eid,cash,(sign_cash*total)::bigint,'MXN');
 IF principal>0 THEN INSERT INTO public.journal_lines(id,workspace_id,entry_id,account_id,signed_cents,currency) VALUES(pl,w,eid,acc,-sign_cash*principal,'MXN'); END IF;
 IF nonprincipal>0 THEN INSERT INTO public.journal_lines(id,workspace_id,entry_id,account_id,signed_cents,currency) VALUES(nl,w,eid,system_acc,(-sign_cash*nonprincipal)::bigint,'MXN'); END IF;
 INSERT INTO public.change_feed(workspace_id,entity_table,entity_id,action,actor_user_id) VALUES(w,'journal_entries',eid,'insert',actor);
 INSERT INTO public.audit_events(workspace_id,actor_user_id,event_type,metadata) VALUES(w,actor,c->>'type',jsonb_build_object('loan_id',lid,'entry_id',eid,'op_id',op,'device_id',d,'principal_cents',principal::text,'interest_cents',interest::text,'fee_cents',fee::text,'tax_cents',tax::text,'penalty_cents',penalty::text));
 RETURN jsonb_build_object('ok',true,'idempotent',false,'opId',op,'entryId',eid,'loanId',lid,'loanVersion',revised::text,'remainingPrincipalCents',remaining::text,'status',state_text)||CASE WHEN early THEN jsonb_build_object('waivedInterestCents',waiver_expected::text) ELSE '{}'::jsonb END||CASE WHEN extended THEN jsonb_build_object('extra',extra) ELSE '{}'::jsonb END;
END $$;
REVOKE ALL ON FUNCTION public.apply_contract_loan(jsonb) FROM PUBLIC,anon,authenticated;



CREATE OR REPLACE FUNCTION public.apply_loan_payment_reversal(c jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid:=auth.uid();w uuid;d uuid;op uuid;lid uuid;eid uuid;rid uuid;p jsonb;item jsonb;k text;v text;fp text;
 expected bigint;revised bigint;remaining bigint;state_text text;extra public.loan_payment_extra_components%ROWTYPE;next_due date;next_amount bigint;oi uuid;ri uuid;orig_ids uuid[]:=ARRAY[]::uuid[];rev_ids uuid[]:=ARRAY[]::uuid[];
 loan public.loans_and_debts%ROWTYPE;q public.loan_contract_installments%ROWTYPE;original public.journal_entries%ROWTYPE;paid public.loan_command_receipts%ROWTYPE;prior public.loan_payment_reversal_receipts%ROWTYPE;
 uuid_pattern text:='^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$';
BEGIN
 IF jsonb_typeof(c) IS DISTINCT FROM 'object' OR octet_length(c::text)>20000 THEN RAISE EXCEPTION 'Reversión de préstamo inválida.'; END IF;
 IF (SELECT count(*) FROM jsonb_object_keys(c))<>9 OR NOT(c ?& ARRAY['protocolVersion','sourceSchemaVersion','workspaceId','deviceId','opId','baseVersion','createdAt','type','payload'])
 OR c->'protocolVersion' IS DISTINCT FROM '1'::jsonb OR c->'sourceSchemaVersion' IS DISTINCT FROM '32'::jsonb OR c->'type' IS DISTINCT FROM '"reverse_loan_payment"'::jsonb
 OR jsonb_typeof(c->'baseVersion') IS DISTINCT FROM 'string' OR c->>'baseVersion' !~ '^[1-9][0-9]{0,18}$' OR (c->>'baseVersion')::numeric>=9223372036854775807 THEN RAISE EXCEPTION 'Reversión de préstamo inválida.'; END IF;
 FOREACH k IN ARRAY ARRAY['workspaceId','deviceId','opId'] LOOP
  IF jsonb_typeof(c->k) IS DISTINCT FROM 'string' OR (c->>k) COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'UUID inválido.'; END IF;
 END LOOP;
 v:=c->>'createdAt';
 IF jsonb_typeof(c->'createdAt') IS DISTINCT FROM 'string' OR v !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}Z$' OR left(v,4)='0000' OR to_char(v::timestamptz AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')<>v THEN RAISE EXCEPTION 'Fecha inválida.'; END IF;
 w:=(c->>'workspaceId')::uuid;d:=(c->>'deviceId')::uuid;op:=(c->>'opId')::uuid;expected:=(c->>'baseVersion')::bigint;p:=c->'payload';
 IF jsonb_typeof(p) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Reversión de préstamo inválida.'; END IF;
 IF (SELECT count(*) FROM jsonb_object_keys(p))<>5 OR NOT(p ?& ARRAY['loanId','originalEntryId','reversalEntryId','reason','lines'])
 OR jsonb_typeof(p->'reason') IS DISTINCT FROM 'string' OR char_length(p->>'reason') NOT BETWEEN 1 AND 1000 OR p->>'reason'<>btrim(p->>'reason') OR (p->>'reason') COLLATE "C" ~ '[[:cntrl:]]'
 OR jsonb_typeof(p->'lines') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Reversión de préstamo inválida.'; END IF;
 FOREACH k IN ARRAY ARRAY['loanId','originalEntryId','reversalEntryId'] LOOP
  IF jsonb_typeof(p->k) IS DISTINCT FROM 'string' OR (p->>k) COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'UUID inválido.'; END IF;
 END LOOP;
 lid:=(p->>'loanId')::uuid;eid:=(p->>'originalEntryId')::uuid;rid:=(p->>'reversalEntryId')::uuid;
 IF (SELECT count(DISTINCT x) FROM unnest(ARRAY[w,d,op,lid,eid,rid]) x)<>6 OR jsonb_array_length(p->'lines') NOT BETWEEN 2 AND 3 THEN RAISE EXCEPTION 'Identidad de reversión incompatible.'; END IF;
 FOR item IN SELECT value FROM jsonb_array_elements(p->'lines') LOOP
  IF jsonb_typeof(item) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Partidas inválidas.'; END IF;
  IF (SELECT count(*) FROM jsonb_object_keys(item))<>2 OR jsonb_typeof(item->'originalLineId') IS DISTINCT FROM 'string' OR jsonb_typeof(item->'reversalLineId') IS DISTINCT FROM 'string' OR (item->>'originalLineId') COLLATE "C" !~ uuid_pattern OR (item->>'reversalLineId') COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'Partidas inválidas.'; END IF;
  oi:=(item->>'originalLineId')::uuid;ri:=(item->>'reversalLineId')::uuid;
  IF oi=ri OR oi IN(w,d,op,lid,eid,rid) OR ri IN(w,d,op,lid,eid,rid) OR oi=ANY(orig_ids) OR oi=ANY(rev_ids) OR ri=ANY(orig_ids) OR ri=ANY(rev_ids) THEN RAISE EXCEPTION 'Partidas duplicadas.'; END IF;
  orig_ids:=array_append(orig_ids,oi);rev_ids:=array_append(rev_ids,ri);
 END LOOP;
 IF actor IS NULL OR NOT public.is_workspace_member(w,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Préstamo no autorizado.' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.workspaces WHERE id=w AND currency='MXN' FOR UPDATE;
 IF NOT FOUND OR NOT public.is_workspace_member(w,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Préstamo no autorizado.' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.user_devices WHERE id=d AND user_id=actor AND revoked_at IS NULL FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Préstamo no autorizado.' USING ERRCODE='42501'; END IF;
 fp:=encode(sha256(convert_to(jsonb_build_object('actor',actor,'command',jsonb_set(jsonb_set(c,'{protocolVersion}','1'),'{sourceSchemaVersion}','32'))::text,'UTF8')),'hex');
 SELECT * INTO prior FROM public.loan_payment_reversal_receipts WHERE workspace_id=w AND op_id=op;
 IF FOUND THEN
  IF prior.actor_user_id<>actor OR prior.device_id<>d OR prior.fingerprint<>fp THEN RAISE EXCEPTION 'Conflicto de operación.' USING ERRCODE='23505'; END IF;
  RETURN jsonb_build_object('ok',true,'idempotent',true,'opId',op,'entryId',prior.reversal_entry_id,'loanId',prior.loan_id,'loanVersion',prior.loan_version::text,'remainingPrincipalCents',prior.remaining_principal_cents::text,'status',prior.resulting_status);
 END IF;
 IF EXISTS(SELECT 1 FROM public.sync_operations WHERE workspace_id=w AND op_id=op) OR EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=w AND (op_id=op OR id=rid)) OR EXISTS(SELECT 1 FROM public.journal_lines WHERE workspace_id=w AND id=ANY(rev_ids)) THEN RAISE EXCEPTION 'Conflicto de operación.' USING ERRCODE='23505'; END IF;
 SELECT * INTO loan FROM public.loans_and_debts WHERE workspace_id=w AND id=lid FOR UPDATE;
 IF NOT FOUND OR loan.status NOT IN('active','paid') OR loan.disbursement_entry_id IS NULL THEN RAISE EXCEPTION 'Préstamo contractual requerido.'; END IF;
 IF loan.version<>expected THEN RAISE EXCEPTION 'Versión de préstamo desactualizada.' USING ERRCODE='40001'; END IF;
 SELECT r.* INTO paid FROM public.loan_command_receipts r JOIN public.journal_entries e ON e.workspace_id=r.workspace_id AND e.id=r.entry_id
 WHERE r.workspace_id=w AND r.loan_id=lid AND r.action='pay_loan_quota' AND e.status IN('posted','reconciled') ORDER BY r.loan_version DESC LIMIT 1;
 IF NOT FOUND OR paid.entry_id<>eid THEN RAISE EXCEPTION 'Corrige primero el último pago vigente.'; END IF;
 IF EXISTS(SELECT 1 FROM public.loan_schedule_revision_receipts r WHERE r.workspace_id=w AND r.loan_id=lid AND paid.loan_version<r.loan_version AND NOT EXISTS(SELECT 1 FROM public.loan_schedule_void_receipts u WHERE u.workspace_id=w AND u.revision_op_id=r.op_id)) THEN RAISE EXCEPTION 'Corrige primero la revisión contractual vigente.'; END IF;
 SELECT * INTO original FROM public.journal_entries WHERE workspace_id=w AND id=eid FOR UPDATE;
 IF NOT FOUND OR original.status<>'posted' OR original.loan_id IS DISTINCT FROM lid OR original.reversed_entry_id IS NOT NULL OR original.replaces_entry_id IS NOT NULL OR original.operation_type NOT IN('loan_payment','loan_collection') THEN RAISE EXCEPTION 'Pago contabilizado no conciliado requerido.'; END IF;
 IF EXISTS(SELECT 1 FROM public.loan_payment_reversal_receipts WHERE workspace_id=w AND original_entry_id=eid)
 OR (SELECT count(*) FROM public.journal_lines WHERE workspace_id=w AND entry_id=eid)<>cardinality(orig_ids)
 OR EXISTS(SELECT 1 FROM public.journal_lines WHERE workspace_id=w AND entry_id=eid AND (NOT(id=ANY(orig_ids)) OR currency<>'MXN' OR original_currency IS NOT NULL OR original_amount_cents IS NOT NULL OR exchange_rate IS NOT NULL))
 THEN RAISE EXCEPTION 'Partidas originales incompatibles.'; END IF;
 SELECT * INTO extra FROM public.loan_payment_extra_components WHERE workspace_id=w AND op_id=paid.op_id;
 IF (SELECT ARRAY[COALESCE(sum(principal_cents),0),COALESCE(sum(interest_cents),0)+COALESCE(extra.interest_cents,0),COALESCE(sum(fee_cents),0)+COALESCE(extra.fee_cents,0),COALESCE(sum(tax_cents),0)+COALESCE(extra.tax_cents,0),COALESCE(sum(penalty_cents),0)+COALESCE(extra.penalty_cents,0)] FROM public.loan_payment_allocations WHERE workspace_id=w AND op_id=paid.op_id) IS DISTINCT FROM ARRAY[paid.principal_cents::numeric,paid.interest_cents::numeric,paid.fee_cents::numeric,paid.tax_cents::numeric,paid.penalty_cents::numeric]
 OR EXISTS(SELECT 1 FROM public.loan_payment_allocations x JOIN public.loan_contract_installments s ON s.workspace_id=x.workspace_id AND s.loan_id=x.loan_id AND s.number=x.quota_number WHERE x.workspace_id=w AND x.op_id=paid.op_id AND (s.paid_principal_cents<x.principal_cents OR s.paid_interest_cents<x.interest_cents OR s.paid_fee_cents<x.fee_cents OR s.paid_tax_cents<x.tax_cents OR s.paid_penalty_cents<x.penalty_cents))
 OR EXISTS(SELECT 1 FROM public.loan_interest_waivers x JOIN public.loan_contract_installments s ON s.workspace_id=x.workspace_id AND s.loan_id=x.loan_id AND s.number=x.quota_number WHERE x.workspace_id=w AND x.op_id=paid.op_id AND s.waived_interest_cents<>x.waived_cents)
 OR (SELECT COALESCE(sum(principal_cents-paid_principal_cents),0) FROM public.loan_contract_installments WHERE workspace_id=w AND loan_id=lid)<>loan.principal_cents
 OR (SELECT COALESCE(sum(signed_cents),0) FROM public.journal_lines WHERE workspace_id=w AND account_id=loan.account_id)<>(CASE WHEN loan.direction='taken' THEN -loan.principal_cents ELSE loan.principal_cents END)
 THEN RAISE EXCEPTION 'Capital o componentes inconsistentes.'; END IF;
 revised:=expected+1;remaining:=loan.principal_cents+paid.principal_cents;
 state_text:=CASE WHEN loan.status='active' OR EXISTS(SELECT 1 FROM public.loan_payment_allocations WHERE workspace_id=w AND op_id=paid.op_id) OR EXISTS(SELECT 1 FROM public.loan_interest_waivers WHERE workspace_id=w AND op_id=paid.op_id) THEN 'active' ELSE 'paid' END;
 INSERT INTO public.sync_operations(workspace_id,op_id,actor_user_id,command_type,base_version,status,result_entry_id,command_fingerprint) VALUES(w,op,actor,'reverse_loan_payment',expected,'applied',rid,fp);
 INSERT INTO public.loan_payment_reversal_receipts(workspace_id,op_id,loan_id,original_entry_id,reversal_entry_id,actor_user_id,device_id,fingerprint,loan_version,remaining_principal_cents,reason,resulting_status)
 VALUES(w,op,lid,eid,rid,actor,d,fp,revised,remaining,p->>'reason',state_text);
 INSERT INTO public.journal_entries(id,workspace_id,op_id,actor_user_id,operation_type,economic_date,status,description,tags,notes,loan_id,reversed_entry_id,created_at)
 VALUES(rid,w,op,actor,original.operation_type,original.economic_date,'posted','Reversa: '||original.description,original.tags||ARRAY['reversa'],p->>'reason',lid,eid,(c->>'createdAt')::timestamptz);
 INSERT INTO public.journal_lines(id,workspace_id,entry_id,account_id,signed_cents,currency)
 SELECT rev_ids[array_position(orig_ids,l.id)],w,rid,l.account_id,-l.signed_cents,l.currency FROM public.journal_lines l WHERE l.workspace_id=w AND l.entry_id=eid;
 UPDATE public.journal_entries SET status='reversed' WHERE workspace_id=w AND id=eid;
 UPDATE public.loan_contract_installments s SET paid_principal_cents=s.paid_principal_cents-x.principal_cents,paid_interest_cents=s.paid_interest_cents-x.interest_cents,paid_fee_cents=s.paid_fee_cents-x.fee_cents,paid_tax_cents=s.paid_tax_cents-x.tax_cents,paid_penalty_cents=s.paid_penalty_cents-x.penalty_cents
 FROM public.loan_payment_allocations x WHERE x.workspace_id=w AND x.op_id=paid.op_id AND s.workspace_id=x.workspace_id AND s.loan_id=x.loan_id AND s.number=x.quota_number;
 UPDATE public.loan_contract_installments s SET waived_interest_cents=s.waived_interest_cents-x.waived_cents
 FROM public.loan_interest_waivers x WHERE x.workspace_id=w AND x.op_id=paid.op_id AND s.workspace_id=x.workspace_id AND s.loan_id=x.loan_id AND s.number=x.quota_number;
 SELECT due_date,(principal_cents::numeric+interest_cents-waived_interest_cents+fee_cents+tax_cents+penalty_cents)::bigint INTO next_due,next_amount FROM public.loan_contract_installments WHERE workspace_id=w AND loan_id=lid AND (paid_principal_cents,paid_interest_cents,paid_fee_cents,paid_tax_cents,paid_penalty_cents) IS DISTINCT FROM (principal_cents,interest_cents-waived_interest_cents,fee_cents,tax_cents,penalty_cents) ORDER BY number LIMIT 1;
 IF state_text IS DISTINCT FROM (CASE WHEN FOUND THEN 'active' ELSE 'paid' END) OR (state_text='paid' AND remaining<>0) THEN RAISE EXCEPTION 'Estado restaurado de préstamo inconsistente.'; END IF;
 UPDATE public.loans_and_debts SET principal_cents=remaining,version=revised,status=state_text,next_due_date=COALESCE(next_due,loan.next_due_date),monthly_payment_cents=COALESCE(next_amount,0) WHERE workspace_id=w AND id=lid;
 INSERT INTO public.change_feed(workspace_id,entity_table,entity_id,action,actor_user_id) VALUES(w,'journal_entries',rid,'insert',actor),(w,'journal_entries',eid,'update',actor);
 INSERT INTO public.audit_events(workspace_id,actor_user_id,event_type,metadata) VALUES(w,actor,'loan_payment_reversed',jsonb_build_object('loan_id',lid,'entry_id',eid,'reversal_entry_id',rid,'op_id',op,'device_id',d,'reason',p->>'reason'));
 RETURN jsonb_build_object('ok',true,'idempotent',false,'opId',op,'entryId',rid,'loanId',lid,'loanVersion',revised::text,'remainingPrincipalCents',remaining::text,'status',state_text);
END $$;
REVOKE ALL ON FUNCTION public.apply_loan_payment_reversal(jsonb) FROM PUBLIC,anon,authenticated;
