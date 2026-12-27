BEGIN;
INSERT INTO auth.users(id,email) VALUES('eeeeeeee-1111-4111-8111-eeeeeeeeeeee','loan-a@kuenta.test'),('ffffffff-2222-4222-8222-ffffffffffff','loan-b@kuenta.test');
INSERT INTO public.user_devices(id,user_id,device_label,platform) VALUES('10000000-0000-4000-8000-000000000002','eeeeeeee-1111-4111-8111-eeeeeeeeeeee','A','web');
SELECT set_config('request.jwt.claim.sub','eeeeeeee-1111-4111-8111-eeeeeeeeeeee',true);
SELECT public.apply_workspace_bootstrap($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","opId":"10000000-0000-4000-8000-000000000003","baseVersion":"0","createdAt":"2026-12-22T12:00:00.000Z","type":"create_workspace","payload":{"name":"Familia","ownerName":"Titular de prueba","kind":"familiar","currency":"MXN","timezone":"America/Mexico_City","accounts":{"patrimonio":{"id":"10000000-0000-4000-8000-000000000010","createdAt":"2026-12-22T12:00:00.000Z"},"ingreso":{"id":"10000000-0000-4000-8000-000000000011","createdAt":"2026-12-22T12:00:00.000Z"},"gasto":{"id":"10000000-0000-4000-8000-000000000012","createdAt":"2026-12-22T12:00:00.000Z"},"financiamiento_externo":{"id":"10000000-0000-4000-8000-000000000013","createdAt":"2026-12-22T12:00:00.000Z"},"cuenta_por_cobrar":{"id":"10000000-0000-4000-8000-000000000014","createdAt":"2026-12-22T12:00:00.000Z"},"efectivo":{"id":"10000000-0000-4000-8000-000000000015","createdAt":"2026-12-22T12:00:00.000Z"},"debito":{"id":"10000000-0000-4000-8000-000000000016","createdAt":"2026-12-22T12:00:00.000Z"}}}}$f$::jsonb);
CREATE TEMP TABLE loan_ctx(o jsonb,p jsonb);
INSERT INTO loan_ctx VALUES($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","createdAt":"2026-12-26T12:00:00.000Z","opId":"10000000-0000-4000-8000-000000000801","baseVersion":"0","type":"originate_loan","payload":{"loanId":"10000000-0000-4000-8000-000000000802","entryId":"10000000-0000-4000-8000-000000000803","cashAccountId":"10000000-0000-4000-8000-000000000016","cashLineId":"10000000-0000-4000-8000-000000000804","principalLineId":"10000000-0000-4000-8000-000000000805","economicDate":"2024-01-01","principalCents":"10000","accountId":"10000000-0000-4000-8000-000000000806","name":"Préstamo de prueba","direction":"taken","annualRatePercent":"12.123456","terms":[{"dueDate":"2024-02-01","principalCents":"10000","interestCents":"500","feeCents":"100","taxCents":"16","penaltyCents":"50"}]}}$f$::jsonb,$f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","createdAt":"2026-12-26T12:00:00.000Z","opId":"10000000-0000-4000-8000-000000000811","baseVersion":"1","type":"pay_loan_quota","payload":{"loanId":"10000000-0000-4000-8000-000000000802","entryId":"10000000-0000-4000-8000-000000000812","cashAccountId":"10000000-0000-4000-8000-000000000016","cashLineId":"10000000-0000-4000-8000-000000000813","principalLineId":"10000000-0000-4000-8000-000000000814","economicDate":"2024-02-01","principalCents":"10000","quotaNumber":1,"interestCents":"200","feeCents":"100","taxCents":"16","penaltyCents":"0","nonPrincipalLineId":"10000000-0000-4000-8000-000000000815"}}$f$::jsonb);
GRANT SELECT ON loan_ctx TO authenticated;
CREATE TEMP TABLE early_ctx(o jsonb,c jsonb);
INSERT INTO early_ctx VALUES($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","createdAt":"2026-12-26T12:00:00.000Z","opId":"10000000-0000-4000-8000-000000000801","baseVersion":"0","type":"originate_generated_loan","payload":{"loanId":"10000000-0000-4000-8000-000000000802","entryId":"10000000-0000-4000-8000-000000000803","cashAccountId":"10000000-0000-4000-8000-000000000016","cashLineId":"10000000-0000-4000-8000-000000000804","principalLineId":"10000000-0000-4000-8000-000000000805","economicDate":"2024-01-01","principalCents":"10000","accountId":"10000000-0000-4000-8000-000000000806","name":"Préstamo de prueba","direction":"taken","annualRatePercent":"12.123456","generation":{"method":"fixed_annuity","termMonths":3,"firstDueDate":"2024-01-31","monthlyPaymentCents":"0"}}}$f$::jsonb,$f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","createdAt":"2026-12-26T12:00:00.000Z","opId":"10000000-0000-4000-8000-000000000811","baseVersion":"1","type":"pay_loan_early","payload":{"loanId":"10000000-0000-4000-8000-000000000802","entryId":"10000000-0000-4000-8000-000000000812","cashAccountId":"10000000-0000-4000-8000-000000000016","cashLineId":"10000000-0000-4000-8000-000000000813","principalLineId":"10000000-0000-4000-8000-000000000814","economicDate":"2024-02-01","principalCents":"10000","interestCents":"50","feeCents":"0","taxCents":"0","penaltyCents":"0","nonPrincipalLineId":"10000000-0000-4000-8000-000000000815","expectedWaivedInterestCents":"102","waiverReason":"Liquidación confirmada por acreedor"}}$f$::jsonb);
GRANT SELECT ON early_ctx TO authenticated;
CREATE FUNCTION pg_temp.loan_waiver_snapshot(w uuid,lid uuid) RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
 SELECT jsonb_agg(jsonb_build_array(paid_principal_cents,paid_interest_cents,waived_interest_cents) ORDER BY number) FROM public.loan_contract_installments WHERE workspace_id=w AND loan_id=lid
$$;
GRANT EXECUTE ON FUNCTION pg_temp.loan_waiver_snapshot(uuid,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.apply_contract_loan(jsonb),public.apply_loan_payment_reversal(jsonb) TO authenticated;
SET LOCAL ROLE authenticated;
DO $$ DECLARE o jsonb:=(SELECT early_ctx.o FROM early_ctx);c jsonb:=(SELECT early_ctx.c FROM early_ctx);w uuid:=(c->>'workspaceId')::uuid;lid uuid:=(c#>>'{payload,loanId}')::uuid;reply jsonb;last_p jsonb;rev jsonb;last_rev jsonb;replacement jsonb; BEGIN
 PERFORM public.apply_contract_loan(o);
 BEGIN
  PERFORM public.apply_contract_loan(jsonb_set(c,'{payload,expectedWaivedInterestCents}','"101"'));
  RAISE EXCEPTION 'Incorrect waiver accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Intereses futuros no coinciden con confirmación.' THEN RAISE; END IF; END;
 BEGIN
  PERFORM public.apply_contract_loan(c||jsonb_build_object('type','pay_loan_multi','payload',(c->'payload')-'expectedWaivedInterestCents'-'waiverReason'));
  RAISE EXCEPTION 'Unconfirmed waiver accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Liquidación anticipada generada requiere ajuste de intereses futuros.' THEN RAISE; END IF; END;
 BEGIN
  PERFORM public.apply_contract_loan(jsonb_set(c,'{payload,interestCents}','"102"'));
  RAISE EXCEPTION 'Future interest charged';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Pago excede componentes elegibles.' THEN RAISE; END IF; END;
 IF pg_temp.loan_waiver_snapshot(w,lid) IS DISTINCT FROM '[[0,0,0],[0,0,0],[0,0,0]]'::jsonb THEN RAISE EXCEPTION 'Failed early payoff changed schedule'; END IF;
 reply:=public.apply_contract_loan(c);
 IF reply->>'remainingPrincipalCents' IS DISTINCT FROM '0' OR reply->>'status' IS DISTINCT FROM 'active' OR reply->>'waivedInterestCents' IS DISTINCT FROM '102'
 OR pg_temp.loan_waiver_snapshot(w,lid) IS DISTINCT FROM '[[3300,50,0],[3333,0,68],[3367,0,34]]'::jsonb THEN RAISE EXCEPTION 'Early payoff mismatch'; END IF;
 last_p:=c||jsonb_build_object('type','pay_loan_multi','opId','10000000-0000-4000-8000-000000000931','baseVersion','2','payload',((c->'payload')-'expectedWaivedInterestCents'-'waiverReason')||jsonb_build_object('entryId','10000000-0000-4000-8000-000000000932','cashLineId','10000000-0000-4000-8000-000000000933','principalLineId',NULL,'principalCents','0','interestCents','51','nonPrincipalLineId','10000000-0000-4000-8000-000000000934','economicDate','2024-03-01'));
 BEGIN
  PERFORM public.apply_contract_loan(jsonb_set(last_p,'{payload,interestCents}','"52"'));
  RAISE EXCEPTION 'Waived interest paid';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Pago excede componentes elegibles.' THEN RAISE; END IF; END;
 reply:=public.apply_contract_loan(last_p);
 IF reply->>'status' IS DISTINCT FROM 'paid' THEN RAISE EXCEPTION 'Accrued remainder not paid'; END IF;
 rev:=c||jsonb_build_object('type','reverse_loan_payment','opId','10000000-0000-4000-8000-000000000941','baseVersion','3','payload',jsonb_build_object('loanId',lid,'originalEntryId',c#>>'{payload,entryId}','reversalEntryId','10000000-0000-4000-8000-000000000942','reason','Error','lines',jsonb_build_array(jsonb_build_object('originalLineId',c#>>'{payload,cashLineId}','reversalLineId','10000000-0000-4000-8000-000000000943'),jsonb_build_object('originalLineId',c#>>'{payload,principalLineId}','reversalLineId','10000000-0000-4000-8000-000000000944'),jsonb_build_object('originalLineId',c#>>'{payload,nonPrincipalLineId}','reversalLineId','10000000-0000-4000-8000-000000000945'))));
 BEGIN
  PERFORM public.apply_loan_payment_reversal(rev);
  RAISE EXCEPTION 'Dependent waiver reversal accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Corrige primero el último pago vigente.' THEN RAISE; END IF; END;
 last_rev:=rev||jsonb_build_object('opId','10000000-0000-4000-8000-000000000951','payload',rev->'payload'||jsonb_build_object('originalEntryId',last_p#>>'{payload,entryId}','reversalEntryId','10000000-0000-4000-8000-000000000952','lines',jsonb_build_array(jsonb_build_object('originalLineId',last_p#>>'{payload,cashLineId}','reversalLineId','10000000-0000-4000-8000-000000000953'),jsonb_build_object('originalLineId',last_p#>>'{payload,nonPrincipalLineId}','reversalLineId','10000000-0000-4000-8000-000000000954'))));
 PERFORM public.apply_loan_payment_reversal(last_rev);
 reply:=public.apply_loan_payment_reversal(jsonb_set(rev,'{baseVersion}','"4"'));
 IF reply->>'remainingPrincipalCents' IS DISTINCT FROM '10000' OR pg_temp.loan_waiver_snapshot(w,lid) IS DISTINCT FROM '[[0,0,0],[0,0,0],[0,0,0]]'::jsonb THEN RAISE EXCEPTION 'Waiver restoration mismatch'; END IF;
 replacement:=c||jsonb_build_object('opId','10000000-0000-4000-8000-000000000961','baseVersion','5','payload',c->'payload'||jsonb_build_object('entryId','10000000-0000-4000-8000-000000000962','cashLineId','10000000-0000-4000-8000-000000000963','principalLineId','10000000-0000-4000-8000-000000000964','nonPrincipalLineId','10000000-0000-4000-8000-000000000965','interestCents','101'));
 reply:=public.apply_contract_loan(replacement);
 IF reply->>'status' IS DISTINCT FROM 'paid' OR reply->>'waivedInterestCents' IS DISTINCT FROM '102' OR reply->>'loanVersion' IS DISTINCT FROM '6' THEN RAISE EXCEPTION 'Replacement early payoff mismatch'; END IF;
 reply:=public.apply_contract_loan(c);
 IF reply->>'idempotent' IS DISTINCT FROM 'true' OR reply->>'status' IS DISTINCT FROM 'active' OR reply->>'waivedInterestCents' IS DISTINCT FROM '102' THEN RAISE EXCEPTION 'Historical waiver receipt changed'; END IF;
 BEGIN
  PERFORM public.apply_contract_loan(jsonb_set(c,'{payload,waiverReason}','"Otro"'));
  RAISE EXCEPTION 'Changed replay accepted';
 EXCEPTION WHEN unique_violation THEN NULL; END;
END $$;
RESET ROLE;
SET CONSTRAINTS ALL IMMEDIATE;
DO $$ DECLARE w uuid:='10000000-0000-4000-8000-000000000001'; BEGIN
 IF (SELECT count(*) FROM public.journal_entries WHERE workspace_id=w)<>6 OR (SELECT count(*) FROM public.journal_lines WHERE workspace_id=w)<>15
 OR (SELECT count(*) FROM public.loan_interest_waivers WHERE workspace_id=w)<>4
 OR (SELECT sum(waived_cents) FROM public.loan_interest_waivers WHERE workspace_id=w)<>204
 OR (SELECT sum(waived_interest_cents) FROM public.loan_contract_installments WHERE workspace_id=w)<>102
 OR (SELECT sum(paid_interest_cents) FROM public.loan_contract_installments WHERE workspace_id=w)<>101
 OR (SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id=w AND account_id='10000000-0000-4000-8000-000000000806')<>0
 OR (SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id=w AND account_id='10000000-0000-4000-8000-000000000012')<>101
 OR (SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id=w AND account_id='10000000-0000-4000-8000-000000000016')<>-101
 OR EXISTS(SELECT 1 FROM public.journal_lines WHERE workspace_id=w GROUP BY entry_id,currency HAVING sum(signed_cents)<>0) THEN RAISE EXCEPTION 'Early payoff ledger mismatch'; END IF;
END $$;
ROLLBACK;
\echo PASS NUBE-02-C3f: future interest waiver, accrued interest, exact cash, restoration and historical receipt
