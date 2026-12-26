BEGIN;
INSERT INTO auth.users(id,email) VALUES('eeeeeeee-1111-4111-8111-eeeeeeeeeeee','msi-a@kuenta.test'),('ffffffff-2222-4222-8222-ffffffffffff','msi-b@kuenta.test');
INSERT INTO public.user_devices(id,user_id,device_label,platform) VALUES('10000000-0000-4000-8000-000000000002','eeeeeeee-1111-4111-8111-eeeeeeeeeeee','A','web');
SELECT set_config('request.jwt.claim.sub','eeeeeeee-1111-4111-8111-eeeeeeeeeeee',true);
SELECT public.apply_workspace_bootstrap($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","opId":"10000000-0000-4000-8000-000000000003","baseVersion":"0","createdAt":"2026-12-22T12:00:00.000Z","type":"create_workspace","payload":{"name":"Familia","ownerName":"Titular de prueba","kind":"familiar","currency":"MXN","timezone":"America/Mexico_City","accounts":{"patrimonio":{"id":"10000000-0000-4000-8000-000000000010","createdAt":"2026-12-22T12:00:00.000Z"},"ingreso":{"id":"10000000-0000-4000-8000-000000000011","createdAt":"2026-12-22T12:00:00.000Z"},"gasto":{"id":"10000000-0000-4000-8000-000000000012","createdAt":"2026-12-22T12:00:00.000Z"},"financiamiento_externo":{"id":"10000000-0000-4000-8000-000000000013","createdAt":"2026-12-22T12:00:00.000Z"},"cuenta_por_cobrar":{"id":"10000000-0000-4000-8000-000000000014","createdAt":"2026-12-22T12:00:00.000Z"},"efectivo":{"id":"10000000-0000-4000-8000-000000000015","createdAt":"2026-12-22T12:00:00.000Z"},"debito":{"id":"10000000-0000-4000-8000-000000000016","createdAt":"2026-12-22T12:00:00.000Z"}}}}$f$::jsonb);
INSERT INTO public.accounts(workspace_id,id,name,kind,credit_limit_cents,last4) VALUES('10000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000602','Oro','tarjeta_credito',3500000,'6920');
SELECT public.apply_credit_instrument_mutation($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","opId":"10000000-0000-4000-8000-000000000601","baseVersion":"0","createdAt":"2026-12-01T12:00:00.000Z","type":"mutate_credit_instrument","payload":{"accountId":"10000000-0000-4000-8000-000000000602","instrumentId":"10000000-0000-4000-8000-000000000603","reason":null,"kind":"add","name":"Adicional familiar","last4":"4582","activeFrom":"2024-01-01"}}$f$::jsonb);
CREATE TEMP TABLE msi_ctx(c jsonb);
INSERT INTO msi_ctx VALUES($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","opId":"10000000-0000-4000-8000-000000000620","baseVersion":"0","createdAt":"2026-12-01T12:00:00.000Z","type":"create_msi_purchase","payload":{"planId":"10000000-0000-4000-8000-000000000621","description":"Compra de prueba","months":3,"purchase":{"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","opId":"10000000-0000-4000-8000-000000000610","baseVersion":"0","createdAt":"2026-12-01T12:00:00.000Z","type":"expense","payload":{"entryId":"10000000-0000-4000-8000-000000000611","debitLineId":"10000000-0000-4000-8000-000000000612","creditLineId":"10000000-0000-4000-8000-000000000613","feeLineId":null,"currency":"MXN","amountCents":"10000","feeCents":"0","economicDate":"2024-01-31","description":"Compra de prueba (3 MSI)","merchant":null,"notes":null,"tags":["msi"],"categoryId":null,"fromAccountId":"10000000-0000-4000-8000-000000000602","toAccountId":null,"creditInstrumentId":"10000000-0000-4000-8000-000000000603"}}}}$f$::jsonb);
GRANT SELECT ON msi_ctx TO authenticated;
SELECT public.apply_msi_purchase((SELECT c FROM msi_ctx));
CREATE TEMP TABLE pay_ctx(c jsonb);
INSERT INTO pay_ctx VALUES($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","opId":"10000000-0000-4000-8000-000000000634","baseVersion":"1","createdAt":"2026-12-01T12:00:00.000Z","type":"pay_msi_installment","payload":{"planId":"10000000-0000-4000-8000-000000000621","installmentNumber":1,"payment":{"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","opId":"10000000-0000-4000-8000-000000000630","baseVersion":"0","createdAt":"2026-12-01T12:00:00.000Z","type":"card_payment","payload":{"entryId":"10000000-0000-4000-8000-000000000631","debitLineId":"10000000-0000-4000-8000-000000000632","creditLineId":"10000000-0000-4000-8000-000000000633","feeLineId":null,"currency":"MXN","amountCents":"3333","feeCents":"0","economicDate":"2024-02-01","description":"Pago cuota 1/3 · Compra de prueba","merchant":null,"notes":null,"tags":[],"categoryId":null,"fromAccountId":"10000000-0000-4000-8000-000000000016","toAccountId":"10000000-0000-4000-8000-000000000602"}}}}$f$::jsonb);
GRANT SELECT ON pay_ctx TO authenticated;
GRANT EXECUTE ON FUNCTION public.apply_msi_installment_payment(jsonb),public.apply_ledger_adjustment(jsonb) TO authenticated;
SET LOCAL ROLE authenticated;
DO $$ DECLARE c jsonb:=(SELECT pay_ctx.c FROM pay_ctx); next_c jsonb; reply jsonb; rev jsonb; BEGIN
 BEGIN
  PERFORM public.apply_msi_installment_payment(jsonb_set(c,'{payload,installmentNumber}','2'));
  RAISE EXCEPTION 'Skipped installment accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Registra primero la cuota pendiente anterior.' THEN RAISE; END IF; END;
 BEGIN
  PERFORM public.apply_msi_installment_payment(jsonb_set(c,'{payload,payment,payload,amountCents}','"3334"'));
  RAISE EXCEPTION 'Wrong amount accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Importe o tarjeta de pago MSI incompatible.' THEN RAISE; END IF; END;
 BEGIN
  PERFORM public.apply_msi_installment_payment(jsonb_set(c,'{payload,payment,payload,economicDate}','"2024-01-30"'));
  RAISE EXCEPTION 'Prepurchase payment accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Fecha o identidad de pago MSI incompatible.' THEN RAISE; END IF; END;
 reply:=public.apply_msi_installment_payment(c);
 IF reply->>'idempotent' IS DISTINCT FROM 'false' OR reply->>'planVersion' IS DISTINCT FROM '2' OR reply->>'remainingCents' IS DISTINCT FROM '6667' THEN RAISE EXCEPTION 'Payment receipt mismatch'; END IF;
 next_c:=jsonb_set(jsonb_set(jsonb_set(jsonb_set(jsonb_set(c,'{opId}',to_jsonb(gen_random_uuid())),'{payload,payment,opId}',to_jsonb(gen_random_uuid())),'{payload,payment,payload,entryId}',to_jsonb(gen_random_uuid())),'{payload,payment,payload,debitLineId}',to_jsonb(gen_random_uuid())),'{payload,payment,payload,creditLineId}',to_jsonb(gen_random_uuid()));
 BEGIN
  PERFORM public.apply_msi_installment_payment(next_c);
  RAISE EXCEPTION 'Stale plan accepted';
 EXCEPTION WHEN serialization_failure THEN NULL; END;
 next_c:=jsonb_set(next_c,'{baseVersion}','"2"');
 BEGIN
  PERFORM public.apply_msi_installment_payment(next_c);
  RAISE EXCEPTION 'Duplicate installment accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Cuota MSI no disponible.' THEN RAISE; END IF; END;
 next_c:=jsonb_set(jsonb_set(jsonb_set(next_c,'{payload,installmentNumber}','2'),'{payload,payment,payload,description}','"Pago cuota 2/3 · Compra de prueba"'),'{payload,payment,payload,economicDate}','"2024-03-01"');
 reply:=public.apply_msi_installment_payment(next_c);
 IF reply->>'planVersion' IS DISTINCT FROM '3' OR reply->>'remainingCents' IS DISTINCT FROM '3334' THEN RAISE EXCEPTION 'Second payment receipt mismatch'; END IF;
 reply:=public.apply_msi_installment_payment(c);
 IF reply->>'idempotent' IS DISTINCT FROM 'true' OR reply->>'planVersion' IS DISTINCT FROM '2' OR reply->>'remainingCents' IS DISTINCT FROM '6667' THEN RAISE EXCEPTION 'Historical receipt changed'; END IF;
 BEGIN
  PERFORM public.apply_msi_installment_payment(jsonb_set(c,'{payload,payment,payload,description}','"Otro"'));
  RAISE EXCEPTION 'Changed retry accepted';
 EXCEPTION WHEN unique_violation THEN NULL; END;
 rev:=c||jsonb_build_object('type','reverse_entry','baseVersion','1','opId',gen_random_uuid(),'payload',jsonb_build_object('entryId',gen_random_uuid(),'originalEntryId',c#>>'{payload,payment,payload,entryId}','reason','Prueba','lines',jsonb_build_array(jsonb_build_object('originalLineId',c#>>'{payload,payment,payload,debitLineId}','reversalLineId',gen_random_uuid()),jsonb_build_object('originalLineId',c#>>'{payload,payment,payload,creditLineId}','reversalLineId',gen_random_uuid()))));
 BEGIN
  PERFORM public.apply_ledger_adjustment(rev);
  RAISE EXCEPTION 'Ordinary reversal accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Reversión requiere contrato auxiliar o asiento vigente.' THEN RAISE; END IF; END;
 PERFORM set_config('request.jwt.claim.sub','ffffffff-2222-4222-8222-ffffffffffff',true);
 BEGIN
  PERFORM public.apply_msi_installment_payment(c);
  RAISE EXCEPTION 'Foreign actor accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
DO $$ DECLARE w uuid:='10000000-0000-4000-8000-000000000001'; BEGIN
 IF (SELECT count(*) FROM public.journal_entries WHERE workspace_id=w)<>3 OR (SELECT count(*) FROM public.journal_lines WHERE workspace_id=w)<>6
 OR (SELECT count(*) FROM public.sync_operations WHERE workspace_id=w)<>8
 OR (SELECT count(*) FROM public.msi_installment_payment_receipts WHERE workspace_id=w)<>2
 OR (SELECT count(*) FROM public.journal_entries WHERE workspace_id=w AND operation_type='card_payment' AND installment_plan_id='10000000-0000-4000-8000-000000000621' AND credit_instrument_id IS NULL)<>2
 OR (SELECT version FROM public.installment_plans WHERE workspace_id=w AND id='10000000-0000-4000-8000-000000000621')<>3
 OR (SELECT array_agg(status ORDER BY installment_number) FROM public.installment_schedule WHERE workspace_id=w) IS DISTINCT FROM ARRAY['pagada','pagada','futura']::text[]
 OR (SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id=w AND account_id='10000000-0000-4000-8000-000000000602')<>-3334
 OR (SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id=w AND account_id='10000000-0000-4000-8000-000000000016')<>-6666
 OR (SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id=w AND account_id='10000000-0000-4000-8000-000000000012')<>10000
 OR EXISTS(SELECT 1 FROM public.journal_lines WHERE workspace_id=w GROUP BY entry_id,currency HAVING sum(signed_cents)<>0) THEN RAISE EXCEPTION 'MSI payment ledger mismatch'; END IF;
END $$;
ROLLBACK;
\echo PASS NUBE-02-C2d: exact quota payments, rollback, CAS, duplicate prevention, receipt history and no new expense
