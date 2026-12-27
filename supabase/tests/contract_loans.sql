BEGIN;
INSERT INTO auth.users(id,email) VALUES('eeeeeeee-1111-4111-8111-eeeeeeeeeeee','loan-a@kuenta.test'),('ffffffff-2222-4222-8222-ffffffffffff','loan-b@kuenta.test');
INSERT INTO public.user_devices(id,user_id,device_label,platform) VALUES('10000000-0000-4000-8000-000000000002','eeeeeeee-1111-4111-8111-eeeeeeeeeeee','A','web');
SELECT set_config('request.jwt.claim.sub','eeeeeeee-1111-4111-8111-eeeeeeeeeeee',true);
SELECT public.apply_workspace_bootstrap($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","opId":"10000000-0000-4000-8000-000000000003","baseVersion":"0","createdAt":"2026-12-22T12:00:00.000Z","type":"create_workspace","payload":{"name":"Familia","ownerName":"Titular de prueba","kind":"familiar","currency":"MXN","timezone":"America/Mexico_City","accounts":{"patrimonio":{"id":"10000000-0000-4000-8000-000000000010","createdAt":"2026-12-22T12:00:00.000Z"},"ingreso":{"id":"10000000-0000-4000-8000-000000000011","createdAt":"2026-12-22T12:00:00.000Z"},"gasto":{"id":"10000000-0000-4000-8000-000000000012","createdAt":"2026-12-22T12:00:00.000Z"},"financiamiento_externo":{"id":"10000000-0000-4000-8000-000000000013","createdAt":"2026-12-22T12:00:00.000Z"},"cuenta_por_cobrar":{"id":"10000000-0000-4000-8000-000000000014","createdAt":"2026-12-22T12:00:00.000Z"},"efectivo":{"id":"10000000-0000-4000-8000-000000000015","createdAt":"2026-12-22T12:00:00.000Z"},"debito":{"id":"10000000-0000-4000-8000-000000000016","createdAt":"2026-12-22T12:00:00.000Z"}}}}$f$::jsonb);
CREATE TEMP TABLE loan_ctx(o jsonb,p jsonb);
INSERT INTO loan_ctx VALUES($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","createdAt":"2026-12-26T12:00:00.000Z","opId":"10000000-0000-4000-8000-000000000801","baseVersion":"0","type":"originate_loan","payload":{"loanId":"10000000-0000-4000-8000-000000000802","entryId":"10000000-0000-4000-8000-000000000803","cashAccountId":"10000000-0000-4000-8000-000000000016","cashLineId":"10000000-0000-4000-8000-000000000804","principalLineId":"10000000-0000-4000-8000-000000000805","economicDate":"2024-01-01","principalCents":"10000","accountId":"10000000-0000-4000-8000-000000000806","name":"Préstamo de prueba","direction":"taken","annualRatePercent":"12.123456","terms":[{"dueDate":"2024-02-01","principalCents":"10000","interestCents":"500","feeCents":"100","taxCents":"16","penaltyCents":"50"}]}}$f$::jsonb,$f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","createdAt":"2026-12-26T12:00:00.000Z","opId":"10000000-0000-4000-8000-000000000811","baseVersion":"1","type":"pay_loan_quota","payload":{"loanId":"10000000-0000-4000-8000-000000000802","entryId":"10000000-0000-4000-8000-000000000812","cashAccountId":"10000000-0000-4000-8000-000000000016","cashLineId":"10000000-0000-4000-8000-000000000813","principalLineId":"10000000-0000-4000-8000-000000000814","economicDate":"2024-02-01","principalCents":"10000","quotaNumber":1,"interestCents":"200","feeCents":"100","taxCents":"16","penaltyCents":"0","nonPrincipalLineId":"10000000-0000-4000-8000-000000000815"}}$f$::jsonb);
GRANT SELECT ON loan_ctx TO authenticated;
GRANT EXECUTE ON FUNCTION public.apply_contract_loan(jsonb) TO authenticated;
SET LOCAL ROLE authenticated;
DO $$ DECLARE o jsonb:=(SELECT loan_ctx.o FROM loan_ctx);p jsonb:=(SELECT loan_ctx.p FROM loan_ctx);reply jsonb;last_p jsonb;given_o jsonb;given_p jsonb; BEGIN
 BEGIN
  PERFORM public.apply_contract_loan(jsonb_set(o,'{payload,terms,0,principalCents}','"9999"'));
  RAISE EXCEPTION 'Invalid principal accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Capital contractual no coincide.' THEN RAISE; END IF; END;
 reply:=public.apply_contract_loan(o);
 IF reply->>'remainingPrincipalCents' IS DISTINCT FROM '10000' OR reply->>'status' IS DISTINCT FROM 'active' THEN RAISE EXCEPTION 'Origination mismatch'; END IF;
 IF public.apply_contract_loan(o)->>'idempotent' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'Origination retry failed'; END IF;
 BEGIN
  PERFORM public.apply_contract_loan(jsonb_set(p,'{payload,feeCents}','"101"'));
  RAISE EXCEPTION 'Excess fee accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Pago excede componente contractual.' THEN RAISE; END IF; END;
 reply:=public.apply_contract_loan(p);
 IF reply->>'remainingPrincipalCents' IS DISTINCT FROM '0' OR reply->>'status' IS DISTINCT FROM 'active' OR reply->>'loanVersion' IS DISTINCT FROM '2' THEN RAISE EXCEPTION 'Loan closed with outstanding charges'; END IF;
 last_p:=p||jsonb_build_object('opId','10000000-0000-4000-8000-000000000821','baseVersion','2','payload',p->'payload'||jsonb_build_object('entryId','10000000-0000-4000-8000-000000000822','cashLineId','10000000-0000-4000-8000-000000000823','principalLineId',NULL,'principalCents','0','interestCents','300','feeCents','0','taxCents','0','penaltyCents','50','nonPrincipalLineId','10000000-0000-4000-8000-000000000824'));
 reply:=public.apply_contract_loan(last_p);
 IF reply->>'status' IS DISTINCT FROM 'paid' OR reply->>'loanVersion' IS DISTINCT FROM '3' THEN RAISE EXCEPTION 'Final charges not settled'; END IF;
 IF public.apply_contract_loan(p)->>'status' IS DISTINCT FROM 'active' OR public.apply_contract_loan(p)->>'idempotent' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'Historical receipt changed'; END IF;
 BEGIN
  PERFORM public.apply_contract_loan(jsonb_set(p,'{payload,interestCents}','"201"'));
  RAISE EXCEPTION 'Changed retry accepted';
 EXCEPTION WHEN unique_violation THEN NULL; END;
 given_o:=o||jsonb_build_object('opId','10000000-0000-4000-8000-000000000831','payload',o->'payload'||jsonb_build_object('loanId','10000000-0000-4000-8000-000000000832','entryId','10000000-0000-4000-8000-000000000833','cashLineId','10000000-0000-4000-8000-000000000834','principalLineId','10000000-0000-4000-8000-000000000835','accountId','10000000-0000-4000-8000-000000000836','direction','given'));
 PERFORM public.apply_contract_loan(given_o);
 given_p:=p||jsonb_build_object('opId','10000000-0000-4000-8000-000000000841','payload',p->'payload'||jsonb_build_object('loanId','10000000-0000-4000-8000-000000000832','entryId','10000000-0000-4000-8000-000000000842','cashLineId','10000000-0000-4000-8000-000000000843','principalLineId','10000000-0000-4000-8000-000000000844','nonPrincipalLineId','10000000-0000-4000-8000-000000000845','interestCents','500','penaltyCents','50'));
 reply:=public.apply_contract_loan(given_p);
 IF reply->>'status' IS DISTINCT FROM 'paid' THEN RAISE EXCEPTION 'Given loan not collected'; END IF;
 PERFORM set_config('request.jwt.claim.sub','ffffffff-2222-4222-8222-ffffffffffff',true);
 BEGIN
  PERFORM public.apply_contract_loan(o);
  RAISE EXCEPTION 'Foreign actor accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
SET CONSTRAINTS ALL IMMEDIATE;
DO $$ DECLARE w uuid:='10000000-0000-4000-8000-000000000001'; BEGIN
 IF (SELECT count(*) FROM public.journal_entries WHERE workspace_id=w)<>5 OR (SELECT count(*) FROM public.journal_lines WHERE workspace_id=w)<>12
 OR (SELECT count(*) FROM public.loan_command_receipts WHERE workspace_id=w)<>5
 OR (SELECT count(*) FROM public.loans_and_debts WHERE workspace_id=w AND status='paid' AND principal_cents=0)<>2
 OR (SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id=w AND account_id='10000000-0000-4000-8000-000000000806')<>0
 OR (SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id=w AND account_id='10000000-0000-4000-8000-000000000836')<>0
 OR (SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id=w AND account_id='10000000-0000-4000-8000-000000000012')<>666
 OR (SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id=w AND account_id='10000000-0000-4000-8000-000000000011')<>-666
 OR (SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id=w AND account_id='10000000-0000-4000-8000-000000000016')<>0
 OR EXISTS(SELECT 1 FROM public.journal_lines WHERE workspace_id=w GROUP BY entry_id,currency HAVING sum(signed_cents)<>0) THEN RAISE EXCEPTION 'Loan ledger mismatch'; END IF;
 BEGIN
  UPDATE public.journal_entries SET status='reversed' WHERE workspace_id=w AND id='10000000-0000-4000-8000-000000000803';
  RAISE EXCEPTION 'Direct loan reversal accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Cambio de préstamo requiere contrato especializado.' THEN RAISE; END IF; END;
END $$;
ROLLBACK;
\echo PASS NUBE-02-C3a/C3b: both directions, exact contractual components, principal zero with unpaid charges, receipts and closed corrections
