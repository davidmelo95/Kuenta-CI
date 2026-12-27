BEGIN;
INSERT INTO auth.users(id,email) VALUES('eeeeeeee-1111-4111-8111-eeeeeeeeeeee','loan-a@kuenta.test'),('ffffffff-2222-4222-8222-ffffffffffff','loan-b@kuenta.test');
INSERT INTO public.user_devices(id,user_id,device_label,platform) VALUES('10000000-0000-4000-8000-000000000002','eeeeeeee-1111-4111-8111-eeeeeeeeeeee','A','web');
SELECT set_config('request.jwt.claim.sub','eeeeeeee-1111-4111-8111-eeeeeeeeeeee',true);
SELECT public.apply_workspace_bootstrap($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","opId":"10000000-0000-4000-8000-000000000003","baseVersion":"0","createdAt":"2026-12-22T12:00:00.000Z","type":"create_workspace","payload":{"name":"Familia","ownerName":"Titular de prueba","kind":"familiar","currency":"MXN","timezone":"America/Mexico_City","accounts":{"patrimonio":{"id":"10000000-0000-4000-8000-000000000010","createdAt":"2026-12-22T12:00:00.000Z"},"ingreso":{"id":"10000000-0000-4000-8000-000000000011","createdAt":"2026-12-22T12:00:00.000Z"},"gasto":{"id":"10000000-0000-4000-8000-000000000012","createdAt":"2026-12-22T12:00:00.000Z"},"financiamiento_externo":{"id":"10000000-0000-4000-8000-000000000013","createdAt":"2026-12-22T12:00:00.000Z"},"cuenta_por_cobrar":{"id":"10000000-0000-4000-8000-000000000014","createdAt":"2026-12-22T12:00:00.000Z"},"efectivo":{"id":"10000000-0000-4000-8000-000000000015","createdAt":"2026-12-22T12:00:00.000Z"},"debito":{"id":"10000000-0000-4000-8000-000000000016","createdAt":"2026-12-22T12:00:00.000Z"}}}}$f$::jsonb);
CREATE TEMP TABLE loan_ctx(o jsonb,p jsonb);
INSERT INTO loan_ctx VALUES($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","createdAt":"2026-12-26T12:00:00.000Z","opId":"10000000-0000-4000-8000-000000000801","baseVersion":"0","type":"originate_loan","payload":{"loanId":"10000000-0000-4000-8000-000000000802","entryId":"10000000-0000-4000-8000-000000000803","cashAccountId":"10000000-0000-4000-8000-000000000016","cashLineId":"10000000-0000-4000-8000-000000000804","principalLineId":"10000000-0000-4000-8000-000000000805","economicDate":"2024-01-01","principalCents":"10000","accountId":"10000000-0000-4000-8000-000000000806","name":"Préstamo de prueba","direction":"taken","annualRatePercent":"12.123456","terms":[{"dueDate":"2024-02-01","principalCents":"10000","interestCents":"500","feeCents":"100","taxCents":"16","penaltyCents":"50"}]}}$f$::jsonb,$f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","createdAt":"2026-12-26T12:00:00.000Z","opId":"10000000-0000-4000-8000-000000000811","baseVersion":"1","type":"pay_loan_quota","payload":{"loanId":"10000000-0000-4000-8000-000000000802","entryId":"10000000-0000-4000-8000-000000000812","cashAccountId":"10000000-0000-4000-8000-000000000016","cashLineId":"10000000-0000-4000-8000-000000000813","principalLineId":"10000000-0000-4000-8000-000000000814","economicDate":"2024-02-01","principalCents":"10000","quotaNumber":1,"interestCents":"200","feeCents":"100","taxCents":"16","penaltyCents":"0","nonPrincipalLineId":"10000000-0000-4000-8000-000000000815"}}$f$::jsonb);
GRANT SELECT ON loan_ctx TO authenticated;
CREATE TEMP TABLE multi_ctx(c jsonb);
INSERT INTO multi_ctx VALUES($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","createdAt":"2026-12-26T12:00:00.000Z","opId":"10000000-0000-4000-8000-000000000811","baseVersion":"1","type":"pay_loan_multi","payload":{"loanId":"10000000-0000-4000-8000-000000000802","entryId":"10000000-0000-4000-8000-000000000812","cashAccountId":"10000000-0000-4000-8000-000000000016","cashLineId":"10000000-0000-4000-8000-000000000813","principalLineId":"10000000-0000-4000-8000-000000000814","economicDate":"2024-02-01","principalCents":"4500","interestCents":"400","feeCents":"120","taxCents":"20","penaltyCents":"10","nonPrincipalLineId":"10000000-0000-4000-8000-000000000815"}}$f$::jsonb);
GRANT SELECT ON multi_ctx TO authenticated;
CREATE FUNCTION pg_temp.loan_components(w uuid,lid uuid) RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
 SELECT jsonb_agg(jsonb_build_array(paid_principal_cents,paid_interest_cents,paid_fee_cents,paid_tax_cents,paid_penalty_cents) ORDER BY number) FROM public.loan_contract_installments WHERE workspace_id=w AND loan_id=lid
$$;
GRANT EXECUTE ON FUNCTION pg_temp.loan_components(uuid,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.apply_contract_loan(jsonb),public.apply_loan_payment_reversal(jsonb) TO authenticated;
SET LOCAL ROLE authenticated;
DO $$ DECLARE o jsonb:=(SELECT loan_ctx.o FROM loan_ctx);c jsonb:=(SELECT multi_ctx.c FROM multi_ctx);reply jsonb;p2 jsonb;rev jsonb;rev2 jsonb;replacement jsonb;w uuid:=(c->>'workspaceId')::uuid;lid uuid:=(c#>>'{payload,loanId}')::uuid; BEGIN
 o:=jsonb_set(o,'{payload,terms}',$t$[{"dueDate":"2024-02-01","principalCents":"3000","interestCents":"300","feeCents":"50","taxCents":"8","penaltyCents":"0"},{"dueDate":"2024-03-01","principalCents":"3000","interestCents":"200","feeCents":"100","taxCents":"16","penaltyCents":"10"},{"dueDate":"2024-04-01","principalCents":"4000","interestCents":"100","feeCents":"0","taxCents":"0","penaltyCents":"0"}]$t$::jsonb);
 PERFORM public.apply_contract_loan(o);
 BEGIN
  PERFORM public.apply_contract_loan(c||jsonb_build_object('payload',c->'payload'||jsonb_build_object('principalCents','0','principalLineId',NULL)));
  RAISE EXCEPTION 'Unearned interest accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Pago excede componentes elegibles.' THEN RAISE; END IF; END;
 IF pg_temp.loan_components(w,lid) IS DISTINCT FROM '[[0,0,0,0,0],[0,0,0,0,0],[0,0,0,0,0]]'::jsonb THEN RAISE EXCEPTION 'Rejected multi payment changed state'; END IF;
 BEGIN
  PERFORM public.apply_contract_loan(jsonb_set(c,'{payload,feeCents}','"151"'));
  RAISE EXCEPTION 'Excess fee accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Pago excede componentes elegibles.' THEN RAISE; END IF; END;
 reply:=public.apply_contract_loan(c);
 IF reply->>'remainingPrincipalCents' IS DISTINCT FROM '5500' OR pg_temp.loan_components(w,lid) IS DISTINCT FROM '[[3000,300,50,8,0],[1500,100,70,12,10],[0,0,0,0,0]]'::jsonb THEN RAISE EXCEPTION 'Multi allocation mismatch'; END IF;
 IF public.apply_contract_loan(c)->>'idempotent' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'Multi replay failed'; END IF;
 p2:=c||jsonb_build_object('opId','10000000-0000-4000-8000-000000000881','baseVersion','2','payload',c->'payload'||jsonb_build_object('entryId','10000000-0000-4000-8000-000000000882','cashLineId','10000000-0000-4000-8000-000000000883','principalLineId','10000000-0000-4000-8000-000000000884','nonPrincipalLineId','10000000-0000-4000-8000-000000000885','economicDate','2024-04-01','principalCents','5500','interestCents','200','feeCents','30','taxCents','4','penaltyCents','0'));
 reply:=public.apply_contract_loan(p2);
 IF reply->>'status' IS DISTINCT FROM 'paid' THEN RAISE EXCEPTION 'Multi payoff mismatch'; END IF;
 rev:=c||jsonb_build_object('type','reverse_loan_payment','opId','10000000-0000-4000-8000-000000000891','baseVersion','3','payload',jsonb_build_object('loanId',lid,'originalEntryId',c#>>'{payload,entryId}','reversalEntryId','10000000-0000-4000-8000-000000000892','reason','Error','lines',jsonb_build_array(jsonb_build_object('originalLineId',c#>>'{payload,cashLineId}','reversalLineId','10000000-0000-4000-8000-000000000893'),jsonb_build_object('originalLineId',c#>>'{payload,principalLineId}','reversalLineId','10000000-0000-4000-8000-000000000894'),jsonb_build_object('originalLineId',c#>>'{payload,nonPrincipalLineId}','reversalLineId','10000000-0000-4000-8000-000000000895'))));
 BEGIN
  PERFORM public.apply_loan_payment_reversal(rev);
  RAISE EXCEPTION 'Earlier multi reversal accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Corrige primero el último pago vigente.' THEN RAISE; END IF; END;
 rev2:=rev||jsonb_build_object('opId','10000000-0000-4000-8000-000000000901','payload',rev->'payload'||jsonb_build_object('originalEntryId',p2#>>'{payload,entryId}','reversalEntryId','10000000-0000-4000-8000-000000000902','lines',jsonb_build_array(jsonb_build_object('originalLineId',p2#>>'{payload,cashLineId}','reversalLineId','10000000-0000-4000-8000-000000000903'),jsonb_build_object('originalLineId',p2#>>'{payload,principalLineId}','reversalLineId','10000000-0000-4000-8000-000000000904'),jsonb_build_object('originalLineId',p2#>>'{payload,nonPrincipalLineId}','reversalLineId','10000000-0000-4000-8000-000000000905'))));
 PERFORM public.apply_loan_payment_reversal(rev2);
 IF pg_temp.loan_components(w,lid) IS DISTINCT FROM '[[3000,300,50,8,0],[1500,100,70,12,10],[0,0,0,0,0]]'::jsonb THEN RAISE EXCEPTION 'Multi restoration mismatch'; END IF;
 PERFORM public.apply_loan_payment_reversal(jsonb_set(rev,'{baseVersion}','"4"'));
 IF pg_temp.loan_components(w,lid) IS DISTINCT FROM '[[0,0,0,0,0],[0,0,0,0,0],[0,0,0,0,0]]'::jsonb THEN RAISE EXCEPTION 'Full restoration mismatch'; END IF;
 -- New valid payment can precede the reversed April payment, but not a live later payment.
 replacement:=c||jsonb_build_object('opId','10000000-0000-4000-8000-000000000911','baseVersion','5','payload',c->'payload'||jsonb_build_object('entryId','10000000-0000-4000-8000-000000000912','cashLineId','10000000-0000-4000-8000-000000000913','principalLineId','10000000-0000-4000-8000-000000000914','nonPrincipalLineId','10000000-0000-4000-8000-000000000915','economicDate','2024-03-15','principalCents','10000','interestCents','600','feeCents','150','taxCents','24','penaltyCents','10'));
 reply:=public.apply_contract_loan(replacement);
 IF reply->>'status' IS DISTINCT FROM 'paid' OR reply->>'loanVersion' IS DISTINCT FROM '6' THEN RAISE EXCEPTION 'Replacement multi payoff mismatch'; END IF;
 IF public.apply_loan_payment_reversal(rev2)->>'idempotent' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'Historical multi undo changed'; END IF;
 BEGIN
  PERFORM public.apply_contract_loan(jsonb_set(c,'{payload,interestCents}','"401"'));
  RAISE EXCEPTION 'Changed replay accepted';
 EXCEPTION WHEN unique_violation THEN NULL; END;
END $$;
RESET ROLE;
SET CONSTRAINTS ALL IMMEDIATE;
DO $$ DECLARE w uuid:='10000000-0000-4000-8000-000000000001'; BEGIN
 IF (SELECT count(*) FROM public.journal_entries WHERE workspace_id=w)<>6 OR (SELECT count(*) FROM public.journal_lines WHERE workspace_id=w)<>17
 OR (SELECT count(*) FROM public.loan_payment_allocations WHERE workspace_id=w)<>7
 OR (SELECT count(*) FROM public.loan_payment_reversal_receipts WHERE workspace_id=w)<>2
 OR (SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id=w AND account_id='10000000-0000-4000-8000-000000000806')<>0
 OR (SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id=w AND account_id='10000000-0000-4000-8000-000000000012')<>784
 OR (SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id=w AND account_id='10000000-0000-4000-8000-000000000016')<>-784
 OR EXISTS(SELECT 1 FROM public.loan_contract_installments WHERE workspace_id=w AND (paid_principal_cents,paid_interest_cents,paid_fee_cents,paid_tax_cents,paid_penalty_cents) IS DISTINCT FROM (principal_cents,interest_cents,fee_cents,tax_cents,penalty_cents))
 OR EXISTS(SELECT 1 FROM public.journal_lines WHERE workspace_id=w GROUP BY entry_id,currency HAVING sum(signed_cents)<>0) THEN RAISE EXCEPTION 'Multi loan ledger mismatch'; END IF;
END $$;
ROLLBACK;
\echo PASS NUBE-02-C3e: exact multi-quota FIFO, eligibility, one posting, immutable allocations, restoration and replacement
