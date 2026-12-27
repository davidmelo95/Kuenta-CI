BEGIN;
INSERT INTO auth.users(id,email) VALUES('eeeeeeee-1111-4111-8111-eeeeeeeeeeee','loan-a@kuenta.test'),('ffffffff-2222-4222-8222-ffffffffffff','loan-b@kuenta.test');
INSERT INTO public.user_devices(id,user_id,device_label,platform) VALUES('10000000-0000-4000-8000-000000000002','eeeeeeee-1111-4111-8111-eeeeeeeeeeee','A','web');
SELECT set_config('request.jwt.claim.sub','eeeeeeee-1111-4111-8111-eeeeeeeeeeee',true);
SELECT public.apply_workspace_bootstrap($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","opId":"10000000-0000-4000-8000-000000000003","baseVersion":"0","createdAt":"2026-12-22T12:00:00.000Z","type":"create_workspace","payload":{"name":"Familia","ownerName":"Titular de prueba","kind":"familiar","currency":"MXN","timezone":"America/Mexico_City","accounts":{"patrimonio":{"id":"10000000-0000-4000-8000-000000000010","createdAt":"2026-12-22T12:00:00.000Z"},"ingreso":{"id":"10000000-0000-4000-8000-000000000011","createdAt":"2026-12-22T12:00:00.000Z"},"gasto":{"id":"10000000-0000-4000-8000-000000000012","createdAt":"2026-12-22T12:00:00.000Z"},"financiamiento_externo":{"id":"10000000-0000-4000-8000-000000000013","createdAt":"2026-12-22T12:00:00.000Z"},"cuenta_por_cobrar":{"id":"10000000-0000-4000-8000-000000000014","createdAt":"2026-12-22T12:00:00.000Z"},"efectivo":{"id":"10000000-0000-4000-8000-000000000015","createdAt":"2026-12-22T12:00:00.000Z"},"debito":{"id":"10000000-0000-4000-8000-000000000016","createdAt":"2026-12-22T12:00:00.000Z"}}}}$f$::jsonb);
CREATE TEMP TABLE loan_ctx(o jsonb,p jsonb);
INSERT INTO loan_ctx VALUES($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","createdAt":"2026-12-26T12:00:00.000Z","opId":"10000000-0000-4000-8000-000000000801","baseVersion":"0","type":"originate_loan","payload":{"loanId":"10000000-0000-4000-8000-000000000802","entryId":"10000000-0000-4000-8000-000000000803","cashAccountId":"10000000-0000-4000-8000-000000000016","cashLineId":"10000000-0000-4000-8000-000000000804","principalLineId":"10000000-0000-4000-8000-000000000805","economicDate":"2024-01-01","principalCents":"10000","accountId":"10000000-0000-4000-8000-000000000806","name":"Préstamo de prueba","direction":"taken","annualRatePercent":"12.123456","terms":[{"dueDate":"2024-02-01","principalCents":"10000","interestCents":"500","feeCents":"100","taxCents":"16","penaltyCents":"50"}]}}$f$::jsonb,$f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","createdAt":"2026-12-26T12:00:00.000Z","opId":"10000000-0000-4000-8000-000000000811","baseVersion":"1","type":"pay_loan_quota","payload":{"loanId":"10000000-0000-4000-8000-000000000802","entryId":"10000000-0000-4000-8000-000000000812","cashAccountId":"10000000-0000-4000-8000-000000000016","cashLineId":"10000000-0000-4000-8000-000000000813","principalLineId":"10000000-0000-4000-8000-000000000814","economicDate":"2024-02-01","principalCents":"10000","quotaNumber":1,"interestCents":"200","feeCents":"100","taxCents":"16","penaltyCents":"0","nonPrincipalLineId":"10000000-0000-4000-8000-000000000815"}}$f$::jsonb);
GRANT SELECT ON loan_ctx TO authenticated;
CREATE TEMP TABLE generated_ctx(c jsonb);
INSERT INTO generated_ctx VALUES($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","createdAt":"2026-12-26T12:00:00.000Z","opId":"10000000-0000-4000-8000-000000000801","baseVersion":"0","type":"originate_generated_loan","payload":{"loanId":"10000000-0000-4000-8000-000000000802","entryId":"10000000-0000-4000-8000-000000000803","cashAccountId":"10000000-0000-4000-8000-000000000016","cashLineId":"10000000-0000-4000-8000-000000000804","principalLineId":"10000000-0000-4000-8000-000000000805","economicDate":"2024-01-01","principalCents":"100","accountId":"10000000-0000-4000-8000-000000000806","name":"Préstamo de prueba","direction":"taken","annualRatePercent":"0","generation":{"method":"manual","termMonths":5,"firstDueDate":"2024-01-31","monthlyPaymentCents":"100"}}}$f$::jsonb);
GRANT SELECT ON generated_ctx TO authenticated;
-- The same fixture is loaded by the TS parity suite.
\set parity `cat supabase/tests/fixtures/generated_loan_parity.json`
CREATE TEMP TABLE parity_cases(c jsonb);
INSERT INTO parity_cases VALUES(:'parity'::jsonb);
DO $$ DECLARE x jsonb;g jsonb;got jsonb; BEGIN
 FOR x IN SELECT value FROM jsonb_array_elements((SELECT c FROM parity_cases)) LOOP
  g:=x->'generation';
  got:=public.calculate_generated_loan_terms((x->>'principalCents')::bigint,((x->>'annualRatePercent')::numeric*1000000)::bigint,(g->>'termMonths')::integer,(g->>'firstDueDate')::date,g->>'method',(g->>'monthlyPaymentCents')::bigint);
  IF got IS DISTINCT FROM x->'terms' THEN RAISE EXCEPTION 'Generated amortization parity mismatch: %',x-'terms'; END IF;
 END LOOP;
END $$;
GRANT EXECUTE ON FUNCTION public.apply_contract_loan(jsonb) TO authenticated;
SET LOCAL ROLE authenticated;
DO $$ DECLARE c jsonb:=(SELECT generated_ctx.c FROM generated_ctx);p jsonb:=(SELECT loan_ctx.p FROM loan_ctx);reply jsonb; BEGIN
 reply:=public.apply_contract_loan(c);
 IF reply->>'remainingPrincipalCents' IS DISTINCT FROM '100' THEN RAISE EXCEPTION 'Generated origination mismatch'; END IF;
 IF public.apply_contract_loan(c)->>'idempotent' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'Generated replay failed'; END IF;
 BEGIN
  PERFORM public.apply_contract_loan(jsonb_set(c,'{payload,generation,method}','"fixed_annuity"'));
  RAISE EXCEPTION 'Changed generator accepted';
 EXCEPTION WHEN unique_violation THEN NULL; END;
 p:=p||jsonb_build_object('payload',p->'payload'||jsonb_build_object('principalCents','100','interestCents','0','feeCents','0','taxCents','0','penaltyCents','0','nonPrincipalLineId',NULL));
 reply:=public.apply_contract_loan(p);
 IF reply->>'remainingPrincipalCents' IS DISTINCT FROM '0' OR reply->>'status' IS DISTINCT FROM 'paid' THEN RAISE EXCEPTION 'Zero trailing rows prevented payoff'; END IF;
END $$;
RESET ROLE;
SET CONSTRAINTS ALL IMMEDIATE;
DO $$ DECLARE w uuid:='10000000-0000-4000-8000-000000000001'; BEGIN
 IF (SELECT generation_parameters FROM public.loans_and_debts WHERE workspace_id=w AND id='10000000-0000-4000-8000-000000000802') IS DISTINCT FROM (SELECT c#>'{payload,generation}' FROM generated_ctx)
 OR (SELECT array_agg(principal_cents ORDER BY number) FROM public.loan_contract_installments WHERE workspace_id=w) IS DISTINCT FROM ARRAY[100,0,0,0,0]::bigint[]
 OR (SELECT count(*) FROM public.journal_entries WHERE workspace_id=w)<>2 OR (SELECT count(*) FROM public.journal_lines WHERE workspace_id=w)<>4
 OR EXISTS(SELECT 1 FROM public.journal_lines WHERE workspace_id=w GROUP BY account_id HAVING sum(signed_cents)<>0)
 OR NOT EXISTS(SELECT 1 FROM public.sync_operations WHERE workspace_id=w AND command_type='originate_generated_loan') THEN RAISE EXCEPTION 'Generated loan ledger mismatch'; END IF;
END $$;
ROLLBACK;
\echo PASS NUBE-02-C3d: exact generated amortization, nine shared parity vectors, date anchoring, zero quotas, replay and payoff
