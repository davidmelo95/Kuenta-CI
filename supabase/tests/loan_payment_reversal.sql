BEGIN;
INSERT INTO auth.users(id,email) VALUES('eeeeeeee-1111-4111-8111-eeeeeeeeeeee','loan-a@kuenta.test'),('ffffffff-2222-4222-8222-ffffffffffff','loan-b@kuenta.test');
INSERT INTO public.user_devices(id,user_id,device_label,platform) VALUES('10000000-0000-4000-8000-000000000002','eeeeeeee-1111-4111-8111-eeeeeeeeeeee','A','web');
SELECT set_config('request.jwt.claim.sub','eeeeeeee-1111-4111-8111-eeeeeeeeeeee',true);
SELECT public.apply_workspace_bootstrap($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","opId":"10000000-0000-4000-8000-000000000003","baseVersion":"0","createdAt":"2026-12-22T12:00:00.000Z","type":"create_workspace","payload":{"name":"Familia","ownerName":"Titular de prueba","kind":"familiar","currency":"MXN","timezone":"America/Mexico_City","accounts":{"patrimonio":{"id":"10000000-0000-4000-8000-000000000010","createdAt":"2026-12-22T12:00:00.000Z"},"ingreso":{"id":"10000000-0000-4000-8000-000000000011","createdAt":"2026-12-22T12:00:00.000Z"},"gasto":{"id":"10000000-0000-4000-8000-000000000012","createdAt":"2026-12-22T12:00:00.000Z"},"financiamiento_externo":{"id":"10000000-0000-4000-8000-000000000013","createdAt":"2026-12-22T12:00:00.000Z"},"cuenta_por_cobrar":{"id":"10000000-0000-4000-8000-000000000014","createdAt":"2026-12-22T12:00:00.000Z"},"efectivo":{"id":"10000000-0000-4000-8000-000000000015","createdAt":"2026-12-22T12:00:00.000Z"},"debito":{"id":"10000000-0000-4000-8000-000000000016","createdAt":"2026-12-22T12:00:00.000Z"}}}}$f$::jsonb);
CREATE TEMP TABLE loan_ctx(o jsonb,p jsonb);
INSERT INTO loan_ctx VALUES($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","createdAt":"2026-12-26T12:00:00.000Z","opId":"10000000-0000-4000-8000-000000000801","baseVersion":"0","type":"originate_loan","payload":{"loanId":"10000000-0000-4000-8000-000000000802","entryId":"10000000-0000-4000-8000-000000000803","cashAccountId":"10000000-0000-4000-8000-000000000016","cashLineId":"10000000-0000-4000-8000-000000000804","principalLineId":"10000000-0000-4000-8000-000000000805","economicDate":"2024-01-01","principalCents":"10000","accountId":"10000000-0000-4000-8000-000000000806","name":"Préstamo de prueba","direction":"taken","annualRatePercent":"12.123456","terms":[{"dueDate":"2024-02-01","principalCents":"10000","interestCents":"500","feeCents":"100","taxCents":"16","penaltyCents":"50"}]}}$f$::jsonb,$f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","createdAt":"2026-12-26T12:00:00.000Z","opId":"10000000-0000-4000-8000-000000000811","baseVersion":"1","type":"pay_loan_quota","payload":{"loanId":"10000000-0000-4000-8000-000000000802","entryId":"10000000-0000-4000-8000-000000000812","cashAccountId":"10000000-0000-4000-8000-000000000016","cashLineId":"10000000-0000-4000-8000-000000000813","principalLineId":"10000000-0000-4000-8000-000000000814","economicDate":"2024-02-01","principalCents":"10000","quotaNumber":1,"interestCents":"200","feeCents":"100","taxCents":"16","penaltyCents":"0","nonPrincipalLineId":"10000000-0000-4000-8000-000000000815"}}$f$::jsonb);
GRANT SELECT ON loan_ctx TO authenticated;
CREATE TEMP TABLE reverse_ctx(c jsonb);
INSERT INTO reverse_ctx VALUES($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","createdAt":"2026-12-26T12:00:00.000Z","opId":"10000000-0000-4000-8000-000000000851","baseVersion":"2","type":"reverse_loan_payment","payload":{"loanId":"10000000-0000-4000-8000-000000000802","originalEntryId":"10000000-0000-4000-8000-000000000812","reversalEntryId":"10000000-0000-4000-8000-000000000852","reason":"Error de captura","lines":[{"originalLineId":"10000000-0000-4000-8000-000000000813","reversalLineId":"10000000-0000-4000-8000-000000000853"},{"originalLineId":"10000000-0000-4000-8000-000000000814","reversalLineId":"10000000-0000-4000-8000-000000000854"},{"originalLineId":"10000000-0000-4000-8000-000000000815","reversalLineId":"10000000-0000-4000-8000-000000000855"}]}}$f$::jsonb);
GRANT SELECT ON reverse_ctx TO authenticated;
GRANT EXECUTE ON FUNCTION public.apply_contract_loan(jsonb),public.apply_loan_payment_reversal(jsonb) TO authenticated;
SET LOCAL ROLE authenticated;
DO $$ DECLARE o jsonb:=(SELECT loan_ctx.o FROM loan_ctx);p jsonb:=(SELECT loan_ctx.p FROM loan_ctx);c jsonb:=(SELECT reverse_ctx.c FROM reverse_ctx);last_p jsonb;last_rev jsonb;reply jsonb;replacement jsonb; BEGIN
 PERFORM public.apply_contract_loan(o);
 PERFORM public.apply_contract_loan(p);
 last_p:=p||jsonb_build_object('opId','10000000-0000-4000-8000-000000000821','baseVersion','2','payload',p->'payload'||jsonb_build_object('entryId','10000000-0000-4000-8000-000000000822','cashLineId','10000000-0000-4000-8000-000000000823','principalLineId',NULL,'principalCents','0','interestCents','300','feeCents','0','taxCents','0','penaltyCents','50','nonPrincipalLineId','10000000-0000-4000-8000-000000000824'));
 PERFORM public.apply_contract_loan(last_p);
 BEGIN
  PERFORM public.apply_loan_payment_reversal(jsonb_set(c,'{baseVersion}','"3"'));
  RAISE EXCEPTION 'Earlier reversal accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Corrige primero el último pago vigente.' THEN RAISE; END IF; END;
 last_rev:=c||jsonb_build_object('opId','10000000-0000-4000-8000-000000000861','baseVersion','3','payload',c->'payload'||jsonb_build_object('originalEntryId','10000000-0000-4000-8000-000000000822','reversalEntryId','10000000-0000-4000-8000-000000000862','lines',jsonb_build_array(jsonb_build_object('originalLineId','10000000-0000-4000-8000-000000000823','reversalLineId','10000000-0000-4000-8000-000000000863'),jsonb_build_object('originalLineId','10000000-0000-4000-8000-000000000824','reversalLineId','10000000-0000-4000-8000-000000000864'))));
 reply:=public.apply_loan_payment_reversal(last_rev);
 IF reply->>'remainingPrincipalCents' IS DISTINCT FROM '0' OR reply->>'loanVersion' IS DISTINCT FROM '4' OR reply->>'status' IS DISTINCT FROM 'active' THEN RAISE EXCEPTION 'Charge-only restoration mismatch'; END IF;
 c:=jsonb_set(c,'{baseVersion}','"4"');
 BEGIN
  PERFORM public.apply_loan_payment_reversal(jsonb_set(c,'{payload,lines,0,originalLineId}',to_jsonb(gen_random_uuid())));
  RAISE EXCEPTION 'Wrong original line accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Partidas originales incompatibles.' THEN RAISE; END IF; END;
 reply:=public.apply_loan_payment_reversal(c);
 IF reply->>'remainingPrincipalCents' IS DISTINCT FROM '10000' OR reply->>'loanVersion' IS DISTINCT FROM '5' THEN RAISE EXCEPTION 'Principal restoration mismatch'; END IF;
 replacement:=p||jsonb_build_object('opId','10000000-0000-4000-8000-000000000871','baseVersion','5','payload',p->'payload'||jsonb_build_object('entryId','10000000-0000-4000-8000-000000000872','cashLineId','10000000-0000-4000-8000-000000000873','principalLineId','10000000-0000-4000-8000-000000000874','nonPrincipalLineId','10000000-0000-4000-8000-000000000875','interestCents','500','penaltyCents','50'));
 reply:=public.apply_contract_loan(replacement);
 IF reply->>'status' IS DISTINCT FROM 'paid' OR reply->>'loanVersion' IS DISTINCT FROM '6' THEN RAISE EXCEPTION 'Replacement payment mismatch'; END IF;
 IF public.apply_loan_payment_reversal(c)->>'idempotent' IS DISTINCT FROM 'true' OR public.apply_loan_payment_reversal(c)->>'remainingPrincipalCents' IS DISTINCT FROM '10000' THEN RAISE EXCEPTION 'Historical undo changed'; END IF;
 BEGIN
  PERFORM public.apply_loan_payment_reversal(jsonb_set(c,'{payload,reason}','"Otro"'));
  RAISE EXCEPTION 'Changed retry accepted';
 EXCEPTION WHEN unique_violation THEN NULL; END;
 PERFORM set_config('request.jwt.claim.sub','ffffffff-2222-4222-8222-ffffffffffff',true);
 BEGIN
  PERFORM public.apply_loan_payment_reversal(c);
  RAISE EXCEPTION 'Foreign actor accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
SET CONSTRAINTS ALL IMMEDIATE;
DO $$ DECLARE w uuid:='10000000-0000-4000-8000-000000000001'; BEGIN
 IF (SELECT count(*) FROM public.journal_entries WHERE workspace_id=w)<>6 OR (SELECT count(*) FROM public.journal_lines WHERE workspace_id=w)<>15
 OR (SELECT count(*) FROM public.loan_payment_reversal_receipts WHERE workspace_id=w)<>2
 OR (SELECT count(*) FROM public.journal_entries WHERE workspace_id=w AND status='reversed')<>2
 OR (SELECT count(*) FROM public.loans_and_debts WHERE workspace_id=w AND principal_cents=0 AND status='paid' AND version=6)<>1
 OR (SELECT count(*) FROM public.loan_contract_installments WHERE workspace_id=w AND paid_principal_cents=10000 AND paid_interest_cents=500 AND paid_fee_cents=100 AND paid_tax_cents=16 AND paid_penalty_cents=50)<>1
 OR (SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id=w AND account_id='10000000-0000-4000-8000-000000000806')<>0
 OR (SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id=w AND account_id='10000000-0000-4000-8000-000000000012')<>666
 OR (SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id=w AND account_id='10000000-0000-4000-8000-000000000016')<>-666
 OR EXISTS(SELECT 1 FROM public.journal_lines WHERE workspace_id=w GROUP BY entry_id,currency HAVING sum(signed_cents)<>0) THEN RAISE EXCEPTION 'Loan reversal ledger mismatch'; END IF;
END $$;
ROLLBACK;
\echo PASS NUBE-02-C3c: exact reversal, charges-only reopening, principal restoration, replacement and historical receipts
