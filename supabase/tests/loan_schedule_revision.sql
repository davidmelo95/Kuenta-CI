BEGIN;
INSERT INTO auth.users(id,email) VALUES('eeeeeeee-1111-4111-8111-eeeeeeeeeeee','loan-a@kuenta.test'),('ffffffff-2222-4222-8222-ffffffffffff','loan-b@kuenta.test');
INSERT INTO public.user_devices(id,user_id,device_label,platform) VALUES('10000000-0000-4000-8000-000000000002','eeeeeeee-1111-4111-8111-eeeeeeeeeeee','A','web');
SELECT set_config('request.jwt.claim.sub','eeeeeeee-1111-4111-8111-eeeeeeeeeeee',true);
SELECT public.apply_workspace_bootstrap($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","opId":"10000000-0000-4000-8000-000000000003","baseVersion":"0","createdAt":"2026-12-22T12:00:00.000Z","type":"create_workspace","payload":{"name":"Familia","ownerName":"Titular de prueba","kind":"familiar","currency":"MXN","timezone":"America/Mexico_City","accounts":{"patrimonio":{"id":"10000000-0000-4000-8000-000000000010","createdAt":"2026-12-22T12:00:00.000Z"},"ingreso":{"id":"10000000-0000-4000-8000-000000000011","createdAt":"2026-12-22T12:00:00.000Z"},"gasto":{"id":"10000000-0000-4000-8000-000000000012","createdAt":"2026-12-22T12:00:00.000Z"},"financiamiento_externo":{"id":"10000000-0000-4000-8000-000000000013","createdAt":"2026-12-22T12:00:00.000Z"},"cuenta_por_cobrar":{"id":"10000000-0000-4000-8000-000000000014","createdAt":"2026-12-22T12:00:00.000Z"},"efectivo":{"id":"10000000-0000-4000-8000-000000000015","createdAt":"2026-12-22T12:00:00.000Z"},"debito":{"id":"10000000-0000-4000-8000-000000000016","createdAt":"2026-12-22T12:00:00.000Z"}}}}$f$::jsonb);
CREATE TEMP TABLE loan_ctx(o jsonb,p jsonb);
INSERT INTO loan_ctx VALUES($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","createdAt":"2026-12-26T12:00:00.000Z","opId":"10000000-0000-4000-8000-000000000801","baseVersion":"0","type":"originate_loan","payload":{"loanId":"10000000-0000-4000-8000-000000000802","entryId":"10000000-0000-4000-8000-000000000803","cashAccountId":"10000000-0000-4000-8000-000000000016","cashLineId":"10000000-0000-4000-8000-000000000804","principalLineId":"10000000-0000-4000-8000-000000000805","economicDate":"2024-01-01","principalCents":"10000","accountId":"10000000-0000-4000-8000-000000000806","name":"Préstamo de prueba","direction":"taken","annualRatePercent":"12.123456","terms":[{"dueDate":"2024-02-01","principalCents":"10000","interestCents":"500","feeCents":"100","taxCents":"16","penaltyCents":"50"}]}}$f$::jsonb,$f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","createdAt":"2026-12-26T12:00:00.000Z","opId":"10000000-0000-4000-8000-000000000811","baseVersion":"1","type":"pay_loan_quota","payload":{"loanId":"10000000-0000-4000-8000-000000000802","entryId":"10000000-0000-4000-8000-000000000812","cashAccountId":"10000000-0000-4000-8000-000000000016","cashLineId":"10000000-0000-4000-8000-000000000813","principalLineId":"10000000-0000-4000-8000-000000000814","economicDate":"2024-02-01","principalCents":"10000","quotaNumber":1,"interestCents":"200","feeCents":"100","taxCents":"16","penaltyCents":"0","nonPrincipalLineId":"10000000-0000-4000-8000-000000000815"}}$f$::jsonb);
GRANT SELECT ON loan_ctx TO authenticated;
CREATE TEMP TABLE revision_ctx(o jsonb,c jsonb);
INSERT INTO revision_ctx VALUES($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","createdAt":"2026-12-26T12:00:00.000Z","opId":"10000000-0000-4000-8000-000000000801","baseVersion":"0","type":"originate_generated_loan","payload":{"loanId":"10000000-0000-4000-8000-000000000802","entryId":"10000000-0000-4000-8000-000000000803","cashAccountId":"10000000-0000-4000-8000-000000000016","cashLineId":"10000000-0000-4000-8000-000000000804","principalLineId":"10000000-0000-4000-8000-000000000805","economicDate":"2024-01-01","principalCents":"100","accountId":"10000000-0000-4000-8000-000000000806","name":"Préstamo de prueba","direction":"taken","annualRatePercent":"0","generation":{"method":"manual","termMonths":5,"firstDueDate":"2024-01-31","monthlyPaymentCents":"100"}}}$f$::jsonb,$f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","opId":"10000000-0000-4000-8000-000000001031","baseVersion":"2","createdAt":"2026-12-26T12:00:00.000Z","type":"revise_loan_schedule","payload":{"loanId":"10000000-0000-4000-8000-000000000802","paymentEntryId":"10000000-0000-4000-8000-000000000812","effectiveDate":"2024-01-15","reason":"Confirmación del acreedor","terms":[{"number":1,"principalCents":"2300","interestCents":"90"},{"number":2,"principalCents":"3333","interestCents":"60"},{"number":3,"principalCents":"3367","interestCents":"30"}]}}$f$::jsonb);
GRANT SELECT ON revision_ctx TO authenticated;
CREATE FUNCTION pg_temp.loan_book(w uuid) RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
 SELECT jsonb_build_object('entries',(SELECT jsonb_agg(to_jsonb(e) ORDER BY id) FROM public.journal_entries e WHERE workspace_id=w),'lines',(SELECT jsonb_agg(to_jsonb(l) ORDER BY id) FROM public.journal_lines l WHERE workspace_id=w))
$$;
CREATE FUNCTION pg_temp.loan_schedule(w uuid,lid uuid) RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
 SELECT jsonb_agg(to_jsonb(s) ORDER BY number) FROM public.loan_contract_installments s WHERE workspace_id=w AND loan_id=lid
$$;
GRANT EXECUTE ON FUNCTION pg_temp.loan_book(uuid),pg_temp.loan_schedule(uuid,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.apply_contract_loan(jsonb),public.apply_loan_schedule_revision(jsonb),public.apply_loan_payment_reversal(jsonb) TO authenticated;
SET LOCAL ROLE authenticated;
DO $$ DECLARE o jsonb:=(SELECT revision_ctx.o FROM revision_ctx);c jsonb:=(SELECT revision_ctx.c FROM revision_ctx);p jsonb:=(SELECT loan_ctx.p FROM loan_ctx);w uuid:=(c->>'workspaceId')::uuid;lid uuid:=(c#>>'{payload,loanId}')::uuid;
 today_date date:=(clock_timestamp() AT TIME ZONE 'America/Mexico_City')::date;dt date;before_book jsonb;before_schedule jsonb;reply jsonb;v jsonb;rev jsonb;after_p jsonb;given_o jsonb;given_p jsonb;reneg jsonb;given_lid uuid; BEGIN
 dt:=today_date-1;
 o:=jsonb_set(o,'{payload}',(o->'payload')||jsonb_build_object('economicDate',dt-30,'principalCents','10000','annualRatePercent','12.123456','generation',jsonb_build_object('method','fixed_annuity','termMonths',3,'firstDueDate',dt+15,'monthlyPaymentCents','0')));
 p:=jsonb_set(p,'{payload}',(p->'payload')||jsonb_build_object('economicDate',dt,'principalCents','1000','interestCents','0','feeCents','0','taxCents','0','penaltyCents','0','nonPrincipalLineId',NULL));
 c:=jsonb_set(c,'{payload,effectiveDate}',to_jsonb(dt));
 PERFORM public.apply_contract_loan(o);PERFORM public.apply_contract_loan(p);
 before_book:=pg_temp.loan_book(w);before_schedule:=pg_temp.loan_schedule(w,lid);
 BEGIN
  PERFORM public.apply_loan_schedule_revision(jsonb_set(c,'{payload,terms,0,principalCents}','"2299"'));
  RAISE EXCEPTION 'Bad principal accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Capital futuro no coincide con saldo pendiente.' THEN RAISE; END IF; END;
 reply:=public.apply_loan_schedule_revision(c);
 IF reply->>'remainingPrincipalCents' IS DISTINCT FROM '9000' OR reply->>'loanVersion' IS DISTINCT FROM '3' OR pg_temp.loan_book(w) IS DISTINCT FROM before_book OR pg_temp.loan_schedule(w,lid)#>>'{0,paid_principal_cents}' IS DISTINCT FROM '1000' OR pg_temp.loan_schedule(w,lid)#>>'{0,interest_cents}' IS DISTINCT FROM '90' THEN RAISE EXCEPTION 'Fixed revision mismatch'; END IF;
 rev:=c||jsonb_build_object('type','reverse_loan_payment','opId',gen_random_uuid(),'baseVersion','3','payload',jsonb_build_object('loanId',lid,'originalEntryId',p#>>'{payload,entryId}','reversalEntryId',gen_random_uuid(),'reason','Error','lines',jsonb_build_array(jsonb_build_object('originalLineId',p#>>'{payload,cashLineId}','reversalLineId',gen_random_uuid()),jsonb_build_object('originalLineId',p#>>'{payload,principalLineId}','reversalLineId',gen_random_uuid()))));
 BEGIN
  PERFORM public.apply_loan_payment_reversal(rev);
  RAISE EXCEPTION 'Anchor reversal accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Corrige primero la revisión contractual vigente.' THEN RAISE; END IF; END;
 v:=c||jsonb_build_object('type','void_loan_schedule_revision','opId',gen_random_uuid(),'baseVersion','3','payload',jsonb_build_object('loanId',lid,'revisionOpId',c->>'opId','reason','Error de captura'));
 reply:=public.apply_loan_schedule_revision(v);
 IF reply->>'revisionActive' IS DISTINCT FROM 'false' OR reply->>'loanVersion' IS DISTINCT FROM '4' OR pg_temp.loan_schedule(w,lid) IS DISTINCT FROM before_schedule OR pg_temp.loan_book(w) IS DISTINCT FROM before_book THEN RAISE EXCEPTION 'Fixed restoration mismatch'; END IF;
 IF public.apply_loan_schedule_revision(c)->>'idempotent' IS DISTINCT FROM 'true' OR public.apply_loan_schedule_revision(v)->>'idempotent' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'Revision replay failed'; END IF;
 BEGIN
  PERFORM public.apply_loan_schedule_revision(jsonb_set(c,'{payload,reason}','"Otro"'));
  RAISE EXCEPTION 'Changed replay accepted';
 EXCEPTION WHEN unique_violation THEN NULL; END;
 -- Explicit contract, first installment fully paid on effective date; replace untouched future terms.
 given_lid:=gen_random_uuid();
 given_o:=o||jsonb_build_object('type','originate_loan','opId',gen_random_uuid(),'payload',((o->'payload')-'generation')||jsonb_build_object('loanId',given_lid,'entryId',gen_random_uuid(),'accountId',gen_random_uuid(),'cashLineId',gen_random_uuid(),'principalLineId',gen_random_uuid(),'direction','given','terms',jsonb_build_array(
 jsonb_build_object('dueDate',dt,'principalCents','4000','interestCents','100','feeCents','50','taxCents','0','penaltyCents','0'),
 jsonb_build_object('dueDate',dt+30,'principalCents','6000','interestCents','200','feeCents','0','taxCents','0','penaltyCents','0'))));
 given_p:=p||jsonb_build_object('opId',gen_random_uuid(),'payload',(p->'payload')||jsonb_build_object('loanId',given_lid,'entryId',gen_random_uuid(),'cashLineId',gen_random_uuid(),'principalLineId',gen_random_uuid(),'nonPrincipalLineId',gen_random_uuid(),'principalCents','4000','interestCents','100','feeCents','50'));
 PERFORM public.apply_contract_loan(given_o);PERFORM public.apply_contract_loan(given_p);
 before_book:=pg_temp.loan_book(w);before_schedule:=pg_temp.loan_schedule(w,given_lid);
 reneg:=c||jsonb_build_object('type','renegotiate_loan_schedule','opId',gen_random_uuid(),'payload',jsonb_build_object('loanId',given_lid,'paymentEntryId',given_p#>>'{payload,entryId}','effectiveDate',dt,'reason','Nuevo plazo confirmado','terms',jsonb_build_array(
 jsonb_build_object('dueDate',dt+40,'principalCents','3000','interestCents','150','feeCents','25','taxCents','4','penaltyCents','0'),
 jsonb_build_object('dueDate',dt+70,'principalCents','3000','interestCents','100','feeCents','25','taxCents','4','penaltyCents','0'))));
 reply:=public.apply_loan_schedule_revision(reneg);
 IF reply->>'remainingPrincipalCents' IS DISTINCT FROM '6000' OR jsonb_array_length(pg_temp.loan_schedule(w,given_lid))<>3 OR pg_temp.loan_schedule(w,given_lid)->0 IS DISTINCT FROM before_schedule->0 OR pg_temp.loan_book(w) IS DISTINCT FROM before_book THEN RAISE EXCEPTION 'Renegotiation mismatch'; END IF;
 v:=reneg||jsonb_build_object('type','void_loan_schedule_revision','opId',gen_random_uuid(),'baseVersion','3','payload',jsonb_build_object('loanId',given_lid,'revisionOpId',reneg->>'opId','reason','Error de captura'));
 after_p:=given_p||jsonb_build_object('opId',gen_random_uuid(),'baseVersion','3','payload',(given_p->'payload')||jsonb_build_object('entryId',gen_random_uuid(),'cashLineId',gen_random_uuid(),'principalLineId',gen_random_uuid(),'nonPrincipalLineId',gen_random_uuid(),'quotaNumber',2,'principalCents','3000','interestCents','150','feeCents','25','taxCents','4'));
 BEGIN
  PERFORM public.apply_contract_loan(after_p);
  RAISE EXCEPTION 'Retroactive payment accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Pago retroactivo requiere corregir revisión contractual.' THEN RAISE; END IF; END;
 BEGIN
  reply:=public.apply_contract_loan(jsonb_set(after_p,'{payload,economicDate}',to_jsonb(today_date)));
  IF reply->>'remainingPrincipalCents' IS DISTINCT FROM '3000' THEN RAISE EXCEPTION 'New contractual payment mismatch'; END IF;
  BEGIN
   PERFORM public.apply_loan_schedule_revision(jsonb_set(v,'{baseVersion}','"4"'));
   RAISE EXCEPTION 'Dependent void accepted';
  EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Existen cambios posteriores que requieren conciliación.' THEN RAISE; END IF; END;
  RAISE EXCEPTION 'rollback dependent scenario';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'rollback dependent scenario' THEN RAISE; END IF; END;
 reply:=public.apply_loan_schedule_revision(v);
 IF reply->>'loanVersion' IS DISTINCT FROM '4' OR pg_temp.loan_schedule(w,given_lid) IS DISTINCT FROM before_schedule OR pg_temp.loan_book(w) IS DISTINCT FROM before_book THEN RAISE EXCEPTION 'Replacement restoration mismatch'; END IF;
END $$;
RESET ROLE;
SET CONSTRAINTS ALL IMMEDIATE;
DO $$ DECLARE w uuid:='10000000-0000-4000-8000-000000000001'; BEGIN
 IF (SELECT count(*) FROM public.journal_entries WHERE workspace_id=w)<>4 OR (SELECT count(*) FROM public.journal_lines WHERE workspace_id=w)<>9
 OR (SELECT count(*) FROM public.loan_schedule_revision_receipts WHERE workspace_id=w)<>2 OR (SELECT count(*) FROM public.loan_schedule_void_receipts WHERE workspace_id=w)<>2
 OR (SELECT count(*) FROM public.loans_and_debts WHERE workspace_id=w AND version=4)<>2
 OR (SELECT sum(principal_cents) FROM public.loans_and_debts WHERE workspace_id=w)<>15000
 OR EXISTS(SELECT 1 FROM public.journal_lines WHERE workspace_id=w GROUP BY entry_id,currency HAVING sum(signed_cents)<>0) THEN RAISE EXCEPTION 'Revision ledger mismatch'; END IF;
END $$;
ROLLBACK;
\echo PASS NUBE-02-C3h/C3i: fixed future revision, first explicit renegotiation, restored schedules, anchor and dependency guards, unchanged ledger
