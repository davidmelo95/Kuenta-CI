-- C3d: generated amortization, using integer minor units and the local algorithm.
-- Zero-amount rows are allowed only via generated schedules; explicit terms remain positive.
ALTER TABLE public.loans_and_debts ADD COLUMN generation_parameters jsonb;
DO $$
DECLARE c record; n integer:=0;
BEGIN
 FOR c IN SELECT conname FROM pg_constraint WHERE conrelid='public.loan_contract_installments'::regclass AND contype='c'
 AND (SELECT array_agg(a.attname::text ORDER BY a.attname::text) FROM unnest(conkey) k(attnum) JOIN pg_attribute a ON a.attrelid=conrelid AND a.attnum=k.attnum)=ARRAY['fee_cents','interest_cents','penalty_cents','principal_cents','tax_cents'] LOOP
  EXECUTE format('ALTER TABLE public.loan_contract_installments DROP CONSTRAINT %I',c.conname);n:=n+1;
 END LOOP;
 IF n<>1 THEN RAISE EXCEPTION 'Unexpected loan total constraint inventory'; END IF;
END $$;
ALTER TABLE public.loan_contract_installments ADD CONSTRAINT loan_quota_total_range CHECK(principal_cents::numeric+interest_cents+fee_cents+tax_cents+penalty_cents BETWEEN 0 AND 9223372036854775807);

CREATE FUNCTION public.calculate_generated_loan_terms(cap bigint,rate_micro bigint,months integer,first_due date,method text,requested bigint)
RETURNS jsonb LANGUAGE plpgsql IMMUTABLE SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE result jsonb:='[]';i integer;j integer;rem numeric;first_interest numeric;interest numeric;capital numeric;
 low numeric;high numeric;mid numeric;target numeric;candidate numeric;amortizes boolean;due date;
BEGIN
 IF cap IS NULL OR cap<=0 OR rate_micro IS NULL OR rate_micro NOT BETWEEN 0 AND 999999999 OR months IS NULL OR months NOT BETWEEN 1 AND 600
 OR first_due IS NULL OR first_due<DATE '0100-01-01' OR first_due>DATE '9999-12-31'
 OR method IS NULL OR method NOT IN('simple','fixed_annuity','manual') OR requested IS NULL OR requested<0 THEN RAISE EXCEPTION 'Parámetros de amortización inválidos.'; END IF;
 first_interest:=div(cap::numeric*rate_micro+600000000,1200000000);
 IF method<>'simple' THEN
  IF rate_micro=0 THEN
   target:=CASE WHEN requested>0 THEN requested ELSE div(cap::numeric+months-1,months) END;
  ELSE
   low:=first_interest+1;high:=cap::numeric+first_interest*months+months;
   WHILE low<high LOOP
    mid:=div(low+high,2);rem:=cap;amortizes:=false;
    FOR j IN 1..months LOOP
     interest:=div(rem*rate_micro+600000000,1200000000);
     candidate:=mid-interest;
     IF candidate<=0 THEN EXIT; END IF;
     rem:=rem-candidate;
     IF rem<=0 THEN amortizes:=true;EXIT; END IF;
    END LOOP;
    IF amortizes THEN high:=mid; ELSE low:=mid+1; END IF;
   END LOOP;
   target:=CASE WHEN method='manual' AND requested>first_interest THEN requested WHEN requested>=low THEN requested ELSE low END;
  END IF;
 END IF;
 rem:=cap;
 FOR i IN 0..months-1 LOOP
  due:=(first_due+make_interval(months=>i))::date;
  IF due>DATE '9999-12-31' THEN RAISE EXCEPTION 'Vencimiento generado fuera de rango.'; END IF;
  IF method='simple' THEN
   capital:=div(cap,months)+CASE WHEN i=months-1 THEN mod(cap,months) ELSE 0 END;
   interest:=first_interest;
  ELSIF rem<=0 THEN capital:=0;interest:=0;
  ELSE
   interest:=div(rem*rate_micro+600000000,1200000000);
   candidate:=target-interest;
   IF i=months-1 THEN capital:=rem;
   ELSIF candidate<=0 THEN capital:=div(rem,months-i);
   ELSE capital:=least(candidate,rem); END IF;
  END IF;
  IF capital+interest>9223372036854775807 THEN RAISE EXCEPTION 'Cuota generada excede rango de centavos.'; END IF;
  rem:=rem-capital;
  result:=result||jsonb_build_array(jsonb_build_object('dueDate',to_char(due,'YYYY-MM-DD'),'principalCents',capital::text,'interestCents',interest::text,'feeCents','0','taxCents','0','penaltyCents','0'));
 END LOOP;
 IF rem<>0 THEN RAISE EXCEPTION 'Capital generado inconsistente.'; END IF;
 RETURN result;
END $$;
REVOKE ALL ON FUNCTION public.calculate_generated_loan_terms(bigint,bigint,integer,date,text,bigint) FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION public.apply_contract_loan(c jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid:=auth.uid();w uuid;d uuid;op uuid;lid uuid;eid uuid;cash uuid;acc uuid;cl uuid;pl uuid;nl uuid;system_acc uuid;
 typ text;v text;k text;p jsonb;t jsonb;fp text;gen jsonb;dt date;due date;previous_due date;expected bigint;revised bigint;
 amounts bigint[];parts bigint[];principal bigint;interest bigint;fee bigint;tax bigint;penalty bigint;nonprincipal numeric;total numeric;
 sum_principal numeric:=0;first_total bigint;n integer:=0;quota_number integer;direction_text text;loan_name text;rate numeric;sign_cash integer;
 remaining bigint;state_text text;next_due date;next_amount bigint;description_text text;
 loan public.loans_and_debts%ROWTYPE;q public.loan_contract_installments%ROWTYPE;prior public.loan_command_receipts%ROWTYPE;
 uuid_pattern text:='^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$';
BEGIN
 IF jsonb_typeof(c) IS DISTINCT FROM 'object' OR octet_length(c::text)>200000 THEN RAISE EXCEPTION 'Préstamo inválido.'; END IF;
 IF (SELECT count(*) FROM jsonb_object_keys(c))<>9 OR NOT(c ?& ARRAY['protocolVersion','sourceSchemaVersion','workspaceId','deviceId','opId','baseVersion','createdAt','type','payload'])
 OR c->'protocolVersion' IS DISTINCT FROM '1'::jsonb OR c->'sourceSchemaVersion' IS DISTINCT FROM '32'::jsonb OR jsonb_typeof(c->'type') IS DISTINCT FROM 'string' OR c->>'type' NOT IN('originate_loan','originate_generated_loan','pay_loan_quota')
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
  IF expected=0 OR (SELECT count(*) FROM jsonb_object_keys(p))<>13 OR NOT(p ?& ARRAY['quotaNumber','interestCents','feeCents','taxCents','penaltyCents','nonPrincipalLineId']) OR jsonb_typeof(p->'quotaNumber') IS DISTINCT FROM 'number' OR (p->>'quotaNumber')::numeric NOT BETWEEN 1 AND 600 OR trunc((p->>'quotaNumber')::numeric)<>(p->>'quotaNumber')::numeric THEN RAISE EXCEPTION 'Pago de préstamo inválido.'; END IF;
  quota_number:=(p->>'quotaNumber')::numeric::integer;amounts:=ARRAY[]::bigint[];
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
  c:=jsonb_set(c,'{payload,quotaNumber}',to_jsonb(quota_number));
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
  RETURN jsonb_build_object('ok',true,'idempotent',true,'opId',op,'entryId',prior.entry_id,'loanId',prior.loan_id,'loanVersion',prior.loan_version::text,'remainingPrincipalCents',prior.remaining_principal_cents::text,'status',prior.loan_status);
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
  IF NOT FOUND OR loan.status<>'active' OR loan.disbursement_entry_id IS NULL OR loan.start_date IS NULL THEN RAISE EXCEPTION 'Préstamo contractual activo requerido.'; END IF;
  IF loan.version<>expected THEN RAISE EXCEPTION 'Versión de préstamo desactualizada.' USING ERRCODE='40001'; END IF;
  IF dt<loan.start_date OR EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=w AND loan_id=lid AND economic_date>dt AND status IN('posted','reconciled')) THEN RAISE EXCEPTION 'Fecha de pago incompatible con historial.'; END IF;
  acc:=loan.account_id;direction_text:=loan.direction;
  PERFORM 1 FROM public.accounts WHERE workspace_id=w AND id=acc AND currency='MXN' AND NOT is_archived AND kind=CASE WHEN direction_text='taken' THEN 'prestamo' ELSE 'cuenta_por_cobrar' END FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Cuenta de préstamo incompatible.'; END IF;
  SELECT * INTO q FROM public.loan_contract_installments WHERE workspace_id=w AND loan_id=lid AND (paid_principal_cents,paid_interest_cents,paid_fee_cents,paid_tax_cents,paid_penalty_cents) IS DISTINCT FROM (principal_cents,interest_cents,fee_cents,tax_cents,penalty_cents) ORDER BY number LIMIT 1 FOR UPDATE;
  IF NOT FOUND OR q.number<>quota_number THEN RAISE EXCEPTION 'Primera cuota pendiente requerida.'; END IF;
  IF principal>loan.principal_cents OR principal>q.principal_cents-q.paid_principal_cents OR interest>q.interest_cents-q.paid_interest_cents OR fee>q.fee_cents-q.paid_fee_cents OR tax>q.tax_cents-q.paid_tax_cents OR penalty>q.penalty_cents-q.paid_penalty_cents THEN RAISE EXCEPTION 'Pago excede componente contractual.'; END IF;
  IF (SELECT COALESCE(sum(principal_cents-paid_principal_cents),0) FROM public.loan_contract_installments WHERE workspace_id=w AND loan_id=lid)<>loan.principal_cents OR
  (SELECT COALESCE(sum(signed_cents),0) FROM public.journal_lines WHERE workspace_id=w AND account_id=acc)<>(CASE WHEN direction_text='taken' THEN -loan.principal_cents ELSE loan.principal_cents END) THEN RAISE EXCEPTION 'Capital de préstamo inconsistente.'; END IF;
  IF nonprincipal>0 THEN
   SELECT id INTO system_acc FROM public.accounts WHERE workspace_id=w AND bootstrap_role=CASE WHEN direction_text='taken' THEN 'gasto' ELSE 'ingreso' END AND kind=CASE WHEN direction_text='taken' THEN 'gasto' ELSE 'ingreso' END AND currency='MXN' AND NOT is_archived FOR UPDATE;
   IF NOT FOUND THEN RAISE EXCEPTION 'Cuenta de resultados ausente.'; END IF;
  END IF;
  UPDATE public.loan_contract_installments SET paid_principal_cents=paid_principal_cents+principal,paid_interest_cents=paid_interest_cents+interest,paid_fee_cents=paid_fee_cents+fee,paid_tax_cents=paid_tax_cents+tax,paid_penalty_cents=paid_penalty_cents+penalty WHERE workspace_id=w AND loan_id=lid AND number=quota_number;
  SELECT due_date,(principal_cents::numeric+interest_cents+fee_cents+tax_cents+penalty_cents)::bigint INTO next_due,next_amount FROM public.loan_contract_installments WHERE workspace_id=w AND loan_id=lid AND (paid_principal_cents,paid_interest_cents,paid_fee_cents,paid_tax_cents,paid_penalty_cents) IS DISTINCT FROM (principal_cents,interest_cents,fee_cents,tax_cents,penalty_cents) ORDER BY number LIMIT 1;
  state_text:=CASE WHEN FOUND THEN 'active' ELSE 'paid' END;remaining:=loan.principal_cents-principal;revised:=expected+1;total:=principal::numeric+nonprincipal;
  UPDATE public.loans_and_debts SET principal_cents=remaining,version=revised,status=state_text,next_due_date=COALESCE(next_due,loan.next_due_date),monthly_payment_cents=COALESCE(next_amount,0) WHERE workspace_id=w AND id=lid;
  sign_cash:=CASE WHEN direction_text='taken' THEN -1 ELSE 1 END;
  description_text:=CASE WHEN direction_text='taken' THEN 'Abono a ' ELSE 'Cobro de ' END||loan.name;
 END IF;
 IF (SELECT count(*) FROM unnest(ARRAY[w,d,op,lid,eid,cash,acc,cl,pl,nl,system_acc]) x WHERE x IS NOT NULL)<>(SELECT count(DISTINCT x) FROM unnest(ARRAY[w,d,op,lid,eid,cash,acc,cl,pl,nl,system_acc]) x) THEN RAISE EXCEPTION 'Identidades de préstamo incompatibles.'; END IF;
 INSERT INTO public.sync_operations(workspace_id,op_id,actor_user_id,command_type,base_version,status,result_entry_id,command_fingerprint) VALUES(w,op,actor,c->>'type',expected,'applied',eid,fp);
 INSERT INTO public.loan_command_receipts(workspace_id,op_id,loan_id,entry_id,actor_user_id,device_id,fingerprint,action,loan_version,remaining_principal_cents,loan_status,quota_number,principal_cents,interest_cents,fee_cents,tax_cents,penalty_cents)
 VALUES(w,op,lid,eid,actor,d,fp,typ,revised,remaining,state_text,quota_number,principal,interest,fee,tax,penalty);
 INSERT INTO public.journal_entries(id,workspace_id,op_id,actor_user_id,operation_type,economic_date,status,description,tags,loan_id,created_at)
 VALUES(eid,w,op,actor,CASE WHEN typ='originate_loan' THEN 'loan_disbursement' WHEN direction_text='taken' THEN 'loan_payment' ELSE 'loan_collection' END,dt,'posted',description_text,ARRAY['prestamo'],lid,(c->>'createdAt')::timestamptz);
 INSERT INTO public.journal_lines(id,workspace_id,entry_id,account_id,signed_cents,currency) VALUES(cl,w,eid,cash,(sign_cash*total)::bigint,'MXN');
 IF principal>0 THEN INSERT INTO public.journal_lines(id,workspace_id,entry_id,account_id,signed_cents,currency) VALUES(pl,w,eid,acc,-sign_cash*principal,'MXN'); END IF;
 IF nonprincipal>0 THEN INSERT INTO public.journal_lines(id,workspace_id,entry_id,account_id,signed_cents,currency) VALUES(nl,w,eid,system_acc,(-sign_cash*nonprincipal)::bigint,'MXN'); END IF;
 INSERT INTO public.change_feed(workspace_id,entity_table,entity_id,action,actor_user_id) VALUES(w,'journal_entries',eid,'insert',actor);
 INSERT INTO public.audit_events(workspace_id,actor_user_id,event_type,metadata) VALUES(w,actor,c->>'type',jsonb_build_object('loan_id',lid,'entry_id',eid,'op_id',op,'device_id',d,'principal_cents',principal::text,'interest_cents',interest::text,'fee_cents',fee::text,'tax_cents',tax::text,'penalty_cents',penalty::text));
 RETURN jsonb_build_object('ok',true,'idempotent',false,'opId',op,'entryId',eid,'loanId',lid,'loanVersion',revised::text,'remainingPrincipalCents',remaining::text,'status',state_text);
END $$;
REVOKE ALL ON FUNCTION public.apply_contract_loan(jsonb) FROM PUBLIC,anon,authenticated;
