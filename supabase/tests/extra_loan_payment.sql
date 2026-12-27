BEGIN;
INSERT INTO auth.users(id,email) VALUES('eeeeeeee-1111-4111-8111-eeeeeeeeeeee','loan-a@kuenta.test'),('ffffffff-2222-4222-8222-ffffffffffff','loan-b@kuenta.test');
INSERT INTO public.user_devices(id,user_id,device_label,platform) VALUES('10000000-0000-4000-8000-000000000002','eeeeeeee-1111-4111-8111-eeeeeeeeeeee','A','web');
SELECT set_config('request.jwt.claim.sub','eeeeeeee-1111-4111-8111-eeeeeeeeeeee',true);
SELECT public.apply_workspace_bootstrap($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","opId":"10000000-0000-4000-8000-000000000003","baseVersion":"0","createdAt":"2026-12-22T12:00:00.000Z","type":"create_workspace","payload":{"name":"Familia","ownerName":"Titular de prueba","kind":"familiar","currency":"MXN","timezone":"America/Mexico_City","accounts":{"patrimonio":{"id":"10000000-0000-4000-8000-000000000010","createdAt":"2026-12-22T12:00:00.000Z"},"ingreso":{"id":"10000000-0000-4000-8000-000000000011","createdAt":"2026-12-22T12:00:00.000Z"},"gasto":{"id":"10000000-0000-4000-8000-000000000012","createdAt":"2026-12-22T12:00:00.000Z"},"financiamiento_externo":{"id":"10000000-0000-4000-8000-000000000013","createdAt":"2026-12-22T12:00:00.000Z"},"cuenta_por_cobrar":{"id":"10000000-0000-4000-8000-000000000014","createdAt":"2026-12-22T12:00:00.000Z"},"efectivo":{"id":"10000000-0000-4000-8000-000000000015","createdAt":"2026-12-22T12:00:00.000Z"},"debito":{"id":"10000000-0000-4000-8000-000000000016","createdAt":"2026-12-22T12:00:00.000Z"}}}}$f$::jsonb);
CREATE TEMP TABLE loan_ctx(o jsonb,p jsonb);
INSERT INTO loan_ctx VALUES($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","createdAt":"2026-12-26T12:00:00.000Z","opId":"10000000-0000-4000-8000-000000000801","baseVersion":"0","type":"originate_loan","payload":{"loanId":"10000000-0000-4000-8000-000000000802","entryId":"10000000-0000-4000-8000-000000000803","cashAccountId":"10000000-0000-4000-8000-000000000016","cashLineId":"10000000-0000-4000-8000-000000000804","principalLineId":"10000000-0000-4000-8000-000000000805","economicDate":"2024-01-01","principalCents":"10000","accountId":"10000000-0000-4000-8000-000000000806","name":"Préstamo de prueba","direction":"taken","annualRatePercent":"12.123456","terms":[{"dueDate":"2024-02-01","principalCents":"10000","interestCents":"500","feeCents":"100","taxCents":"16","penaltyCents":"50"}]}}$f$::jsonb,$f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","createdAt":"2026-12-26T12:00:00.000Z","opId":"10000000-0000-4000-8000-000000000811","baseVersion":"1","type":"pay_loan_quota","payload":{"loanId":"10000000-0000-4000-8000-000000000802","entryId":"10000000-0000-4000-8000-000000000812","cashAccountId":"10000000-0000-4000-8000-000000000016","cashLineId":"10000000-0000-4000-8000-000000000813","principalLineId":"10000000-0000-4000-8000-000000000814","economicDate":"2024-02-01","principalCents":"10000","quotaNumber":1,"interestCents":"200","feeCents":"100","taxCents":"16","penaltyCents":"0","nonPrincipalLineId":"10000000-0000-4000-8000-000000000815"}}$f$::jsonb);
GRANT SELECT ON loan_ctx TO authenticated;
CREATE TEMP TABLE extra_ctx(c jsonb);
INSERT INTO extra_ctx VALUES($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","createdAt":"2026-12-26T12:00:00.000Z","opId":"10000000-0000-4000-8000-000000000811","baseVersion":"1","type":"pay_loan_extended","payload":{"loanId":"10000000-0000-4000-8000-000000000802","entryId":"10000000-0000-4000-8000-000000000812","cashAccountId":"10000000-0000-4000-8000-000000000016","cashLineId":"10000000-0000-4000-8000-000000000813","principalLineId":"10000000-0000-4000-8000-000000000814","economicDate":"2024-02-01","principalCents":"5000","interestCents":"600","feeCents":"120","taxCents":"16","penaltyCents":"60","nonPrincipalLineId":"10000000-0000-4000-8000-000000000815","expectedExtra":{"interestCents":"100","feeCents":"20","taxCents":"0","penaltyCents":"10"},"extraReason":"Cargos confirmados en recibo"}}$f$::jsonb);
GRANT SELECT ON extra_ctx TO authenticated;
CREATE FUNCTION pg_temp.extra_schedule(w uuid,lid uuid) RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
 SELECT jsonb_agg(jsonb_build_array(paid_principal_cents,paid_interest_cents,paid_fee_cents,paid_tax_cents,paid_penalty_cents) ORDER BY number) FROM public.loan_contract_installments WHERE workspace_id=w AND loan_id=lid
$$;
GRANT EXECUTE ON FUNCTION pg_temp.extra_schedule(uuid,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.apply_contract_loan(jsonb),public.apply_loan_payment_reversal(jsonb) TO authenticated;
SET LOCAL ROLE authenticated;
DO $$ DECLARE o jsonb:=(SELECT loan_ctx.o FROM loan_ctx);c jsonb:=(SELECT extra_ctx.c FROM extra_ctx);w uuid:=(c->>'workspaceId')::uuid;lid uuid:=(c#>>'{payload,loanId}')::uuid;reply jsonb;regular jsonb;post jsonb;rev jsonb;rev_post jsonb;rev_regular jsonb;replacement jsonb; BEGIN
 PERFORM public.apply_contract_loan(o);
 BEGIN
  PERFORM public.apply_contract_loan(jsonb_set(c,'{payload,expectedExtra,feeCents}','"19"'));
  RAISE EXCEPTION 'Wrong extra accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Cargos extraordinarios no coinciden con confirmación.' THEN RAISE; END IF; END;
 BEGIN
  PERFORM public.apply_contract_loan(c||jsonb_build_object('type','pay_loan_multi','payload',(c->'payload')-'expectedExtra'-'extraReason'));
  RAISE EXCEPTION 'Unconfirmed extra accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Pago excede componentes elegibles.' THEN RAISE; END IF; END;
 IF pg_temp.extra_schedule(w,lid) IS DISTINCT FROM '[[0,0,0,0,0]]'::jsonb THEN RAISE EXCEPTION 'Rejected extra changed quotas'; END IF;
 reply:=public.apply_contract_loan(c);
 IF reply->>'remainingPrincipalCents' IS DISTINCT FROM '5000' OR reply->'extra' IS DISTINCT FROM c#>'{payload,expectedExtra}' OR pg_temp.extra_schedule(w,lid) IS DISTINCT FROM '[[5000,500,100,16,50]]'::jsonb THEN RAISE EXCEPTION 'Extra allocation mismatch'; END IF;
 regular:=c||jsonb_build_object('type','pay_loan_multi','opId','10000000-0000-4000-8000-000000000971','baseVersion','2','payload',((c->'payload')-'expectedExtra'-'extraReason')||jsonb_build_object('entryId','10000000-0000-4000-8000-000000000972','cashLineId','10000000-0000-4000-8000-000000000973','principalLineId','10000000-0000-4000-8000-000000000974','nonPrincipalLineId',NULL,'principalCents','5000','interestCents','0','feeCents','0','taxCents','0','penaltyCents','0'));
 IF public.apply_contract_loan(regular)->>'status' IS DISTINCT FROM 'paid' THEN RAISE EXCEPTION 'Loan did not close'; END IF;
 post:=c||jsonb_build_object('opId','10000000-0000-4000-8000-000000000981','baseVersion','3','payload',c->'payload'||jsonb_build_object('entryId','10000000-0000-4000-8000-000000000982','cashLineId','10000000-0000-4000-8000-000000000983','principalLineId',NULL,'nonPrincipalLineId','10000000-0000-4000-8000-000000000984','economicDate','2024-03-01','principalCents','0','interestCents','100','feeCents','25','taxCents','10','penaltyCents','30','expectedExtra',jsonb_build_object('interestCents','100','feeCents','25','taxCents','10','penaltyCents','30')));
 reply:=public.apply_contract_loan(post);
 IF reply->>'status' IS DISTINCT FROM 'paid' OR reply->>'remainingPrincipalCents' IS DISTINCT FROM '0' OR pg_temp.extra_schedule(w,lid) IS DISTINCT FROM '[[10000,500,100,16,50]]'::jsonb THEN RAISE EXCEPTION 'Paid loan reopened by extra'; END IF;
 rev:=c||jsonb_build_object('type','reverse_loan_payment','opId','10000000-0000-4000-8000-000000000991','baseVersion','4','payload',jsonb_build_object('loanId',lid,'originalEntryId',c#>>'{payload,entryId}','reversalEntryId','10000000-0000-4000-8000-000000000992','reason','Error','lines',jsonb_build_array(jsonb_build_object('originalLineId',c#>>'{payload,cashLineId}','reversalLineId','10000000-0000-4000-8000-000000000993'),jsonb_build_object('originalLineId',c#>>'{payload,principalLineId}','reversalLineId','10000000-0000-4000-8000-000000000994'),jsonb_build_object('originalLineId',c#>>'{payload,nonPrincipalLineId}','reversalLineId','10000000-0000-4000-8000-000000000995'))));
 rev_post:=rev||jsonb_build_object('opId','10000000-0000-4000-8000-000000001001','payload',rev->'payload'||jsonb_build_object('originalEntryId',post#>>'{payload,entryId}','reversalEntryId','10000000-0000-4000-8000-000000001002','lines',jsonb_build_array(jsonb_build_object('originalLineId',post#>>'{payload,cashLineId}','reversalLineId','10000000-0000-4000-8000-000000001003'),jsonb_build_object('originalLineId',post#>>'{payload,nonPrincipalLineId}','reversalLineId','10000000-0000-4000-8000-000000001004'))));
 reply:=public.apply_loan_payment_reversal(rev_post);
 IF reply->>'status' IS DISTINCT FROM 'paid' OR reply->>'remainingPrincipalCents' IS DISTINCT FROM '0' THEN RAISE EXCEPTION 'Extra-only reversal reopened principal'; END IF;
 rev_regular:=rev||jsonb_build_object('opId','10000000-0000-4000-8000-000000001011','baseVersion','5','payload',rev->'payload'||jsonb_build_object('originalEntryId',regular#>>'{payload,entryId}','reversalEntryId','10000000-0000-4000-8000-000000001012','lines',jsonb_build_array(jsonb_build_object('originalLineId',regular#>>'{payload,cashLineId}','reversalLineId','10000000-0000-4000-8000-000000001013'),jsonb_build_object('originalLineId',regular#>>'{payload,principalLineId}','reversalLineId','10000000-0000-4000-8000-000000001014'))));
 PERFORM public.apply_loan_payment_reversal(rev_regular);
 reply:=public.apply_loan_payment_reversal(jsonb_set(rev,'{baseVersion}','"6"'));
 IF reply->>'remainingPrincipalCents' IS DISTINCT FROM '10000' OR pg_temp.extra_schedule(w,lid) IS DISTINCT FROM '[[0,0,0,0,0]]'::jsonb THEN RAISE EXCEPTION 'Mixed extra reversal mismatch'; END IF;
 replacement:=c||jsonb_build_object('opId','10000000-0000-4000-8000-000000001021','baseVersion','7','payload',c->'payload'||jsonb_build_object('entryId','10000000-0000-4000-8000-000000001022','cashLineId','10000000-0000-4000-8000-000000001023','principalLineId','10000000-0000-4000-8000-000000001024','nonPrincipalLineId','10000000-0000-4000-8000-000000001025','principalCents','10000'));
 reply:=public.apply_contract_loan(replacement);
 IF reply->>'status' IS DISTINCT FROM 'paid' OR reply->>'loanVersion' IS DISTINCT FROM '8' THEN RAISE EXCEPTION 'Replacement extra mismatch'; END IF;
 IF public.apply_loan_payment_reversal(rev_post)->>'status' IS DISTINCT FROM 'paid' OR public.apply_contract_loan(c)->'extra' IS DISTINCT FROM c#>'{payload,expectedExtra}' THEN RAISE EXCEPTION 'Historical extra receipt changed'; END IF;
 BEGIN
  PERFORM public.apply_contract_loan(jsonb_set(c,'{payload,extraReason}','"Otro"'));
  RAISE EXCEPTION 'Changed extra replay accepted';
 EXCEPTION WHEN unique_violation THEN NULL; END;
END $$;
RESET ROLE;
SET CONSTRAINTS ALL IMMEDIATE;
DO $$ DECLARE w uuid:='10000000-0000-4000-8000-000000000001'; BEGIN
 IF (SELECT count(*) FROM public.journal_entries WHERE workspace_id=w)<>8 OR (SELECT count(*) FROM public.journal_lines WHERE workspace_id=w)<>19
 OR (SELECT count(*) FROM public.loan_payment_allocations WHERE workspace_id=w)<>3
 OR (SELECT count(*) FROM public.loan_payment_extra_components WHERE workspace_id=w)<>3
 OR (SELECT count(*) FROM public.loan_payment_reversal_receipts WHERE workspace_id=w)<>3
 OR (SELECT count(*) FROM public.loan_payment_reversal_receipts WHERE workspace_id=w AND resulting_status='paid')<>1
 OR (SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id=w AND account_id='10000000-0000-4000-8000-000000000806')<>0
 OR (SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id=w AND account_id='10000000-0000-4000-8000-000000000012')<>796
 OR (SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id=w AND account_id='10000000-0000-4000-8000-000000000016')<>-796
 OR EXISTS(SELECT 1 FROM public.journal_lines WHERE workspace_id=w GROUP BY entry_id,currency HAVING sum(signed_cents)<>0) THEN RAISE EXCEPTION 'Extra loan ledger mismatch'; END IF;
END $$;
ROLLBACK;
\echo PASS NUBE-02-C3g: confirmed excess components, paid-loan charges, exact reversal and unchanged principal
