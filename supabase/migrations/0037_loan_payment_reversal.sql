-- C3c: reverse the most recent effective contractual payment, never the disbursement.
CREATE TABLE public.loan_payment_reversal_receipts (
 workspace_id uuid NOT NULL,op_id uuid NOT NULL,loan_id uuid NOT NULL,original_entry_id uuid NOT NULL,reversal_entry_id uuid NOT NULL,
 actor_user_id uuid NOT NULL REFERENCES auth.users(id),device_id uuid NOT NULL REFERENCES public.user_devices(id),
 fingerprint text NOT NULL CHECK(fingerprint ~ '^[0-9a-f]{64}$'),loan_version bigint NOT NULL CHECK(loan_version>2),
 remaining_principal_cents bigint NOT NULL CHECK(remaining_principal_cents>=0),
 reason text NOT NULL CHECK(char_length(reason) BETWEEN 1 AND 1000),
 PRIMARY KEY(workspace_id,op_id),UNIQUE(workspace_id,original_entry_id),UNIQUE(workspace_id,reversal_entry_id),UNIQUE(workspace_id,loan_id,loan_version),
 FOREIGN KEY(workspace_id,op_id) REFERENCES public.sync_operations(workspace_id,op_id),
 FOREIGN KEY(workspace_id,loan_id) REFERENCES public.loans_and_debts(workspace_id,id),
 FOREIGN KEY(workspace_id,original_entry_id) REFERENCES public.loan_command_receipts(workspace_id,entry_id),
 FOREIGN KEY(workspace_id,reversal_entry_id) REFERENCES public.journal_entries(workspace_id,id) DEFERRABLE INITIALLY DEFERRED
);
ALTER TABLE public.loan_payment_reversal_receipts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.loan_payment_reversal_receipts FROM PUBLIC,anon,authenticated;
CREATE TRIGGER immutable_loan_payment_reversal BEFORE UPDATE OR DELETE ON public.loan_payment_reversal_receipts FOR EACH ROW EXECUTE FUNCTION public.prevent_allocation_history_change();

CREATE OR REPLACE FUNCTION public.guard_loan_ledger() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
BEGIN
 IF TG_OP='INSERT' THEN
  IF NEW.reversed_entry_id IS NOT NULL AND EXISTS(
   SELECT 1 FROM public.loan_payment_reversal_receipts r JOIN public.loans_and_debts l ON l.workspace_id=r.workspace_id AND l.id=r.loan_id
   JOIN public.journal_entries e ON e.workspace_id=r.workspace_id AND e.id=r.original_entry_id
   WHERE r.workspace_id=NEW.workspace_id AND r.op_id=NEW.op_id AND r.reversal_entry_id=NEW.id AND r.original_entry_id=NEW.reversed_entry_id
   AND r.actor_user_id=NEW.actor_user_id AND r.loan_id=NEW.loan_id AND r.loan_version=l.version+1 AND e.loan_id=r.loan_id
   AND e.status='posted' AND e.operation_type IN('loan_payment','loan_collection') AND NEW.operation_type=e.operation_type AND NEW.economic_date=e.economic_date
   AND NEW.status='posted' AND NEW.replaces_entry_id IS NULL AND NEW.installment_plan_id IS NULL AND NEW.shared_expense_id IS NULL
  ) THEN RETURN NEW; END IF;
  IF NEW.loan_id IS NOT NULL OR NEW.operation_type IN('loan_disbursement','loan_payment','loan_collection') THEN
   IF NOT EXISTS(SELECT 1 FROM public.loan_command_receipts r JOIN public.loans_and_debts l ON l.workspace_id=r.workspace_id AND l.id=r.loan_id
    WHERE r.workspace_id=NEW.workspace_id AND r.op_id=NEW.op_id AND r.entry_id=NEW.id AND r.loan_id=NEW.loan_id AND r.actor_user_id=NEW.actor_user_id
    AND NEW.status='posted' AND NEW.reversed_entry_id IS NULL AND NEW.replaces_entry_id IS NULL AND NEW.installment_plan_id IS NULL AND NEW.shared_expense_id IS NULL
    AND NEW.operation_type=CASE WHEN r.action='originate_loan' THEN 'loan_disbursement' WHEN l.direction='taken' THEN 'loan_payment' ELSE 'loan_collection' END) THEN RAISE EXCEPTION 'Asiento de préstamo requiere contrato especializado.'; END IF;
  END IF;
  IF NEW.reversed_entry_id IS NOT NULL AND EXISTS(SELECT 1 FROM public.journal_entries e WHERE e.workspace_id=NEW.workspace_id AND e.id=NEW.reversed_entry_id AND e.loan_id IS NOT NULL) THEN RAISE EXCEPTION 'Reversión de préstamo requiere contrato especializado.'; END IF;
 ELSE
  IF OLD.loan_id IS NOT NULL AND OLD.loan_id=NEW.loan_id AND OLD.status='posted' AND NEW.status='reversed' AND EXISTS(
   SELECT 1 FROM public.loan_payment_reversal_receipts r JOIN public.loans_and_debts l ON l.workspace_id=r.workspace_id AND l.id=r.loan_id
   JOIN public.journal_entries e ON e.workspace_id=r.workspace_id AND e.id=r.reversal_entry_id
   WHERE r.workspace_id=OLD.workspace_id AND r.original_entry_id=OLD.id AND r.loan_id=OLD.loan_id AND r.loan_version=l.version+1
   AND e.reversed_entry_id=OLD.id AND e.loan_id=OLD.loan_id AND e.status='posted'
  ) THEN RETURN NEW; END IF;
  IF (OLD.loan_id IS NOT NULL OR NEW.loan_id IS NOT NULL) AND (NEW.loan_id,NEW.status) IS DISTINCT FROM (OLD.loan_id,OLD.status) THEN RAISE EXCEPTION 'Cambio de préstamo requiere contrato especializado.'; END IF;
 END IF;
 RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION public.guard_loan_account_lines() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
BEGIN
 IF EXISTS(SELECT 1 FROM public.loans_and_debts l WHERE l.workspace_id=NEW.workspace_id AND l.account_id=NEW.account_id)
 AND NOT EXISTS(SELECT 1 FROM public.loan_command_receipts r JOIN public.loans_and_debts l ON l.workspace_id=r.workspace_id AND l.id=r.loan_id WHERE r.workspace_id=NEW.workspace_id AND r.entry_id=NEW.entry_id AND l.account_id=NEW.account_id) AND NOT EXISTS(SELECT 1 FROM public.loan_payment_reversal_receipts r JOIN public.loans_and_debts l ON l.workspace_id=r.workspace_id AND l.id=r.loan_id WHERE r.workspace_id=NEW.workspace_id AND r.reversal_entry_id=NEW.entry_id AND l.account_id=NEW.account_id AND r.loan_version=l.version+1) THEN RAISE EXCEPTION 'Cuenta exclusiva de préstamo.'; END IF;
 RETURN NEW;
END $$;


CREATE FUNCTION public.apply_loan_payment_reversal(c jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid:=auth.uid();w uuid;d uuid;op uuid;lid uuid;eid uuid;rid uuid;p jsonb;item jsonb;k text;v text;fp text;
 expected bigint;revised bigint;remaining bigint;next_due date;next_amount bigint;oi uuid;ri uuid;orig_ids uuid[]:=ARRAY[]::uuid[];rev_ids uuid[]:=ARRAY[]::uuid[];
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
  RETURN jsonb_build_object('ok',true,'idempotent',true,'opId',op,'entryId',prior.reversal_entry_id,'loanId',prior.loan_id,'loanVersion',prior.loan_version::text,'remainingPrincipalCents',prior.remaining_principal_cents::text,'status','active');
 END IF;
 IF EXISTS(SELECT 1 FROM public.sync_operations WHERE workspace_id=w AND op_id=op) OR EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=w AND (op_id=op OR id=rid)) OR EXISTS(SELECT 1 FROM public.journal_lines WHERE workspace_id=w AND id=ANY(rev_ids)) THEN RAISE EXCEPTION 'Conflicto de operación.' USING ERRCODE='23505'; END IF;
 SELECT * INTO loan FROM public.loans_and_debts WHERE workspace_id=w AND id=lid FOR UPDATE;
 IF NOT FOUND OR loan.status NOT IN('active','paid') OR loan.disbursement_entry_id IS NULL THEN RAISE EXCEPTION 'Préstamo contractual requerido.'; END IF;
 IF loan.version<>expected THEN RAISE EXCEPTION 'Versión de préstamo desactualizada.' USING ERRCODE='40001'; END IF;
 SELECT r.* INTO paid FROM public.loan_command_receipts r JOIN public.journal_entries e ON e.workspace_id=r.workspace_id AND e.id=r.entry_id
 WHERE r.workspace_id=w AND r.loan_id=lid AND r.action='pay_loan_quota' AND e.status IN('posted','reconciled') ORDER BY r.loan_version DESC LIMIT 1;
 IF NOT FOUND OR paid.entry_id<>eid THEN RAISE EXCEPTION 'Corrige primero el último pago vigente.'; END IF;
 SELECT * INTO original FROM public.journal_entries WHERE workspace_id=w AND id=eid FOR UPDATE;
 IF NOT FOUND OR original.status<>'posted' OR original.loan_id IS DISTINCT FROM lid OR original.reversed_entry_id IS NOT NULL OR original.replaces_entry_id IS NOT NULL OR original.operation_type NOT IN('loan_payment','loan_collection') THEN RAISE EXCEPTION 'Pago contabilizado no conciliado requerido.'; END IF;
 IF EXISTS(SELECT 1 FROM public.loan_payment_reversal_receipts WHERE workspace_id=w AND original_entry_id=eid)
 OR (SELECT count(*) FROM public.journal_lines WHERE workspace_id=w AND entry_id=eid)<>cardinality(orig_ids)
 OR EXISTS(SELECT 1 FROM public.journal_lines WHERE workspace_id=w AND entry_id=eid AND (NOT(id=ANY(orig_ids)) OR currency<>'MXN' OR original_currency IS NOT NULL OR original_amount_cents IS NOT NULL OR exchange_rate IS NOT NULL))
 THEN RAISE EXCEPTION 'Partidas originales incompatibles.'; END IF;
 SELECT * INTO q FROM public.loan_contract_installments WHERE workspace_id=w AND loan_id=lid AND number=paid.quota_number FOR UPDATE;
 IF NOT FOUND OR q.paid_principal_cents<paid.principal_cents OR q.paid_interest_cents<paid.interest_cents OR q.paid_fee_cents<paid.fee_cents OR q.paid_tax_cents<paid.tax_cents OR q.paid_penalty_cents<paid.penalty_cents
 OR (SELECT COALESCE(sum(principal_cents-paid_principal_cents),0) FROM public.loan_contract_installments WHERE workspace_id=w AND loan_id=lid)<>loan.principal_cents
 OR (SELECT COALESCE(sum(signed_cents),0) FROM public.journal_lines WHERE workspace_id=w AND account_id=loan.account_id)<>(CASE WHEN loan.direction='taken' THEN -loan.principal_cents ELSE loan.principal_cents END)
 THEN RAISE EXCEPTION 'Capital o componentes inconsistentes.'; END IF;
 revised:=expected+1;remaining:=loan.principal_cents+paid.principal_cents;
 INSERT INTO public.sync_operations(workspace_id,op_id,actor_user_id,command_type,base_version,status,result_entry_id,command_fingerprint) VALUES(w,op,actor,'reverse_loan_payment',expected,'applied',rid,fp);
 INSERT INTO public.loan_payment_reversal_receipts(workspace_id,op_id,loan_id,original_entry_id,reversal_entry_id,actor_user_id,device_id,fingerprint,loan_version,remaining_principal_cents,reason)
 VALUES(w,op,lid,eid,rid,actor,d,fp,revised,remaining,p->>'reason');
 INSERT INTO public.journal_entries(id,workspace_id,op_id,actor_user_id,operation_type,economic_date,status,description,tags,notes,loan_id,reversed_entry_id,created_at)
 VALUES(rid,w,op,actor,original.operation_type,original.economic_date,'posted','Reversa: '||original.description,original.tags||ARRAY['reversa'],p->>'reason',lid,eid,(c->>'createdAt')::timestamptz);
 INSERT INTO public.journal_lines(id,workspace_id,entry_id,account_id,signed_cents,currency)
 SELECT rev_ids[array_position(orig_ids,l.id)],w,rid,l.account_id,-l.signed_cents,l.currency FROM public.journal_lines l WHERE l.workspace_id=w AND l.entry_id=eid;
 UPDATE public.journal_entries SET status='reversed' WHERE workspace_id=w AND id=eid;
 UPDATE public.loan_contract_installments SET paid_principal_cents=paid_principal_cents-paid.principal_cents,paid_interest_cents=paid_interest_cents-paid.interest_cents,paid_fee_cents=paid_fee_cents-paid.fee_cents,paid_tax_cents=paid_tax_cents-paid.tax_cents,paid_penalty_cents=paid_penalty_cents-paid.penalty_cents WHERE workspace_id=w AND loan_id=lid AND number=paid.quota_number;
 SELECT due_date,(principal_cents::numeric+interest_cents+fee_cents+tax_cents+penalty_cents)::bigint INTO STRICT next_due,next_amount FROM public.loan_contract_installments WHERE workspace_id=w AND loan_id=lid AND (paid_principal_cents,paid_interest_cents,paid_fee_cents,paid_tax_cents,paid_penalty_cents) IS DISTINCT FROM (principal_cents,interest_cents,fee_cents,tax_cents,penalty_cents) ORDER BY number LIMIT 1;
 UPDATE public.loans_and_debts SET principal_cents=remaining,version=revised,status='active',next_due_date=next_due,monthly_payment_cents=next_amount WHERE workspace_id=w AND id=lid;
 INSERT INTO public.change_feed(workspace_id,entity_table,entity_id,action,actor_user_id) VALUES(w,'journal_entries',rid,'insert',actor),(w,'journal_entries',eid,'update',actor);
 INSERT INTO public.audit_events(workspace_id,actor_user_id,event_type,metadata) VALUES(w,actor,'loan_payment_reversed',jsonb_build_object('loan_id',lid,'entry_id',eid,'reversal_entry_id',rid,'op_id',op,'device_id',d,'reason',p->>'reason'));
 RETURN jsonb_build_object('ok',true,'idempotent',false,'opId',op,'entryId',rid,'loanId',lid,'loanVersion',revised::text,'remainingPrincipalCents',remaining::text,'status','active');
END $$;
REVOKE ALL ON FUNCTION public.apply_loan_payment_reversal(jsonb) FROM PUBLIC,anon,authenticated;
