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
CREATE TEMP TABLE settle_ctx(c jsonb);
INSERT INTO settle_ctx VALUES($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","opId":"10000000-0000-4000-8000-000000000665","baseVersion":"2","createdAt":"2026-12-01T12:00:00.000Z","type":"settle_msi","payload":{"planId":"10000000-0000-4000-8000-000000000621","reason":"Aplicación bancaria confirmada","payment":{"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","opId":"10000000-0000-4000-8000-000000000661","baseVersion":"0","createdAt":"2026-12-01T12:00:00.000Z","type":"card_payment","payload":{"entryId":"10000000-0000-4000-8000-000000000662","debitLineId":"10000000-0000-4000-8000-000000000663","creditLineId":"10000000-0000-4000-8000-000000000664","feeLineId":null,"currency":"MXN","amountCents":"6667","feeCents":"0","economicDate":"2024-02-10","description":"Liquidación confirmada","merchant":null,"notes":null,"tags":[],"categoryId":null,"fromAccountId":"10000000-0000-4000-8000-000000000016","toAccountId":"10000000-0000-4000-8000-000000000602"}}}}$f$::jsonb);
GRANT SELECT ON settle_ctx TO authenticated;
CREATE FUNCTION pg_temp.settlement_book(w uuid) RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
 SELECT jsonb_build_object('entries',(SELECT jsonb_agg(to_jsonb(e)-'installment_plan_id' ORDER BY id) FROM public.journal_entries e WHERE workspace_id=w),'lines',(SELECT jsonb_agg(to_jsonb(l) ORDER BY id) FROM public.journal_lines l WHERE workspace_id=w))
$$;
GRANT EXECUTE ON FUNCTION pg_temp.settlement_book(uuid) TO authenticated;
CREATE TEMP TABLE refund_ctx(c jsonb);
INSERT INTO refund_ctx VALUES($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","opId":"10000000-0000-4000-8000-000000000691","baseVersion":"1","createdAt":"2026-12-01T12:00:00.000Z","type":"msi_credit_refund","payload":{"purchaseEntryId":"10000000-0000-4000-8000-000000000611","destinationAccountId":"10000000-0000-4000-8000-000000000602","refundEntryId":"10000000-0000-4000-8000-000000000692","debitLineId":"10000000-0000-4000-8000-000000000693","creditLineId":"10000000-0000-4000-8000-000000000694","currency":"MXN","amountCents":"2000","economicDate":"2024-02-05","items":[]}}$f$::jsonb);
GRANT SELECT ON refund_ctx TO authenticated;
CREATE FUNCTION pg_temp.msi_calendar_snapshot(w uuid) RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
 SELECT jsonb_build_object('plans',(SELECT jsonb_agg(to_jsonb(p) ORDER BY id) FROM public.installment_plans p WHERE workspace_id=w),'schedule',(SELECT jsonb_agg(to_jsonb(s) ORDER BY installment_number) FROM public.installment_schedule s WHERE workspace_id=w))
$$;
GRANT EXECUTE ON FUNCTION pg_temp.msi_calendar_snapshot(uuid) TO authenticated;
CREATE TEMP TABLE adjust_ctx(c jsonb);
INSERT INTO adjust_ctx VALUES($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","opId":"10000000-0000-4000-8000-000000000701","baseVersion":"2","createdAt":"2026-12-01T12:00:00.000Z","type":"msi_schedule_refund","payload":{"planId":"10000000-0000-4000-8000-000000000621","credit":{"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","opId":"10000000-0000-4000-8000-000000000691","baseVersion":"1","createdAt":"2026-12-01T12:00:00.000Z","type":"msi_credit_refund","payload":{"purchaseEntryId":"10000000-0000-4000-8000-000000000611","destinationAccountId":"10000000-0000-4000-8000-000000000602","refundEntryId":"10000000-0000-4000-8000-000000000692","debitLineId":"10000000-0000-4000-8000-000000000693","creditLineId":"10000000-0000-4000-8000-000000000694","currency":"MXN","amountCents":"4000","economicDate":"2024-02-05","items":[]}},"reason":"Confirmación bancaria","changes":[{"number":2,"dueDate":"2024-02-29","amountCents":"0"},{"number":3,"dueDate":"2024-03-31","amountCents":"3000"}]}}$f$::jsonb);
GRANT SELECT ON adjust_ctx TO authenticated;
GRANT EXECUTE ON FUNCTION public.apply_msi_installment_payment(jsonb),public.apply_msi_schedule_refund(jsonb),public.apply_msi_settlement(jsonb),public.apply_msi_settlement_undo(jsonb),public.apply_msi_calendar_revision(jsonb),public.apply_msi_payment_change(jsonb) TO authenticated;
SET LOCAL ROLE authenticated;
DO $$ DECLARE c jsonb:=(SELECT adjust_ctx.c FROM adjust_ctx);p jsonb:=(SELECT pay_ctx.c FROM pay_ctx);s jsonb:=(SELECT settle_ctx.c FROM settle_ctx);next_p jsonb;adjusted jsonb;settle_c jsonb;rev jsonb;reply jsonb;before_book jsonb;before_calendar jsonb;cal jsonb; BEGIN
 PERFORM public.apply_msi_installment_payment(p);
 before_book:=pg_temp.settlement_book((c->>'workspaceId')::uuid);
 before_calendar:=pg_temp.msi_calendar_snapshot((c->>'workspaceId')::uuid);
 next_p:=jsonb_set(jsonb_set(jsonb_set(jsonb_set(jsonb_set(jsonb_set(jsonb_set(jsonb_set(p,'{opId}',to_jsonb(gen_random_uuid())),'{baseVersion}','"2"'),'{payload,installmentNumber}','2'),'{payload,payment,opId}',to_jsonb(gen_random_uuid())),'{payload,payment,payload,entryId}',to_jsonb(gen_random_uuid())),'{payload,payment,payload,debitLineId}',to_jsonb(gen_random_uuid())),'{payload,payment,payload,creditLineId}',to_jsonb(gen_random_uuid())),'{payload,payment,payload,economicDate}','"2024-01-31"');
 BEGIN
  PERFORM public.apply_msi_installment_payment(next_p);
  RAISE EXCEPTION 'Backdated second payment accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Orden de pagos MSI incompatible.' THEN RAISE; END IF; END;
 IF pg_temp.settlement_book((c->>'workspaceId')::uuid) IS DISTINCT FROM before_book OR pg_temp.msi_calendar_snapshot((c->>'workspaceId')::uuid) IS DISTINCT FROM before_calendar THEN RAISE EXCEPTION 'Backdated payment changed state'; END IF;
 -- Credit exceeds reduction by 333; settlement must not exceed actual debt.
 BEGIN
  PERFORM public.apply_msi_schedule_refund(c);
  settle_c:=jsonb_set(jsonb_set(s,'{baseVersion}','"3"'),'{payload,payment,payload,amountCents}','"3000"');
  BEGIN
   PERFORM public.apply_msi_settlement(settle_c);
   RAISE EXCEPTION 'Settlement exceeded debt after active reduction';
  EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Liquidación excede deuda contable previa.' THEN RAISE; END IF; END;
  RAISE EXCEPTION 'test rollback surplus credit';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'test rollback surplus credit' THEN RAISE; END IF; END;
 IF pg_temp.settlement_book((c->>'workspaceId')::uuid) IS DISTINCT FROM before_book OR pg_temp.msi_calendar_snapshot((c->>'workspaceId')::uuid) IS DISTINCT FROM before_calendar THEN RAISE EXCEPTION 'Surplus credit rollback changed state'; END IF;
 -- Exact reduction: cancel quota 2, reduce quota 3 to 2667.
 adjusted:=jsonb_set(c,'{payload,changes,1,amountCents}','"2667"');
 reply:=public.apply_msi_schedule_refund(adjusted);
 IF reply->>'remainingCents' IS DISTINCT FROM '2667' OR reply->>'reductionCents' IS DISTINCT FROM '4000' THEN RAISE EXCEPTION 'Adjusted receipt mismatch'; END IF;
 next_p:=jsonb_set(jsonb_set(jsonb_set(next_p,'{baseVersion}','"3"'),'{payload,payment,payload,economicDate}','"2024-02-10"'),'{payload,payment,payload,amountCents}','"2667"');
 BEGIN
  PERFORM public.apply_msi_installment_payment(next_p);
  RAISE EXCEPTION 'Cancelled quota paid';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Cuota MSI no disponible.' THEN RAISE; END IF; END;
 -- Native settlement of surviving quota and exact reversal; restore cancelled status untouched.
 settle_c:=jsonb_set(jsonb_set(s,'{baseVersion}','"3"'),'{payload,payment,payload,amountCents}','"2667"');
 reply:=public.apply_msi_settlement(settle_c);
 IF reply->>'remainingCents' IS DISTINCT FROM '0' OR reply->>'quotaCount' IS DISTINCT FROM '1' THEN RAISE EXCEPTION 'Reduced settlement mismatch'; END IF;
 rev:=c||jsonb_build_object('type','reverse_msi_settlement','opId',gen_random_uuid(),'baseVersion','4','payload',jsonb_build_object('planId',c#>>'{payload,planId}','entryId',settle_c#>>'{payload,payment,payload,entryId}','settlementOpId',settle_c->>'opId','reason','Prueba','reversalEntryId',gen_random_uuid(),'lines',jsonb_build_array(jsonb_build_object('originalLineId',settle_c#>>'{payload,payment,payload,debitLineId}','reversalLineId',gen_random_uuid()),jsonb_build_object('originalLineId',settle_c#>>'{payload,payment,payload,creditLineId}','reversalLineId',gen_random_uuid()))));
 reply:=public.apply_msi_settlement_undo(rev);
 IF reply->>'remainingCents' IS DISTINCT FROM '2667' OR reply->>'planVersion' IS DISTINCT FROM '5' THEN RAISE EXCEPTION 'Reduced settlement restoration mismatch'; END IF;
 cal:=c||jsonb_build_object('opId',gen_random_uuid(),'baseVersion','5','type','revise_msi_calendar','payload',jsonb_build_object('planId',c#>>'{payload,planId}','reason','Fecha confirmada','effectiveDate','2024-02-12','changes',jsonb_build_array(jsonb_build_object('number',3,'dueDate','2024-04-05','amountCents','2667'))));
 before_book:=pg_temp.settlement_book((c->>'workspaceId')::uuid);
 reply:=public.apply_msi_calendar_revision(cal);
 IF reply->>'remainingCents' IS DISTINCT FROM '2667' OR pg_temp.settlement_book((c->>'workspaceId')::uuid) IS DISTINCT FROM before_book THEN RAISE EXCEPTION 'Reduced calendar changed principal or ledger'; END IF;
 next_p:=jsonb_set(jsonb_set(jsonb_set(next_p,'{baseVersion}','"6"'),'{payload,installmentNumber}','3'),'{payload,payment,payload,economicDate}','"2024-02-13"');
 reply:=public.apply_msi_installment_payment(next_p);
 IF reply->>'remainingCents' IS DISTINCT FROM '0' OR reply->>'planVersion' IS DISTINCT FROM '7' THEN RAISE EXCEPTION 'Reduced quota payment mismatch'; END IF;
 rev:=c||jsonb_build_object('type','reverse_msi_schedule_refund','opId',gen_random_uuid(),'baseVersion','7','payload',jsonb_build_object('planId',c#>>'{payload,planId}','adjustmentOpId',c->>'opId','credit',c#>'{payload,credit}'||jsonb_build_object('type','reverse_msi_credit_refund','opId',gen_random_uuid(),'baseVersion','2','payload',jsonb_build_object('entryId',gen_random_uuid(),'originalEntryId',c#>>'{payload,credit,payload,refundEntryId}','reason','Prueba','lines','[]'::jsonb))));
 BEGIN
  PERFORM public.apply_msi_schedule_refund(rev);
  RAISE EXCEPTION 'Dependent refund reversal accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Corrección requiere resolver cambios posteriores del plan.' THEN RAISE; END IF; END;
END $$;
RESET ROLE;
SET CONSTRAINTS ALL IMMEDIATE;
DO $$ DECLARE w uuid:='10000000-0000-4000-8000-000000000001';pid uuid:='10000000-0000-4000-8000-000000000621'; BEGIN
 IF (SELECT count(*) FROM public.journal_entries WHERE workspace_id=w)<>6 OR (SELECT count(*) FROM public.journal_lines WHERE workspace_id=w)<>12
 OR (SELECT array_agg(status ORDER BY installment_number) FROM public.installment_schedule WHERE workspace_id=w) IS DISTINCT FROM ARRAY['pagada','cancelada','pagada']::text[]
 OR (SELECT array_agg(amount_cents ORDER BY installment_number) FROM public.installment_schedule WHERE workspace_id=w) IS DISTINCT FROM ARRAY[3333,0,2667]::bigint[]
 OR (SELECT version FROM public.installment_plans WHERE workspace_id=w AND id=pid)<>7
 OR public.msi_active_reduction(w,pid)<>4000
 OR (SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id=w AND account_id='10000000-0000-4000-8000-000000000602')<>0
 OR (SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id=w AND account_id='10000000-0000-4000-8000-000000000016')<>-6000
 OR (SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id=w AND account_id='10000000-0000-4000-8000-000000000012')<>6000
 OR EXISTS(SELECT 1 FROM public.journal_lines WHERE workspace_id=w GROUP BY entry_id,currency HAVING sum(signed_cents)<>0) THEN RAISE EXCEPTION 'Integrated MSI ledger mismatch'; END IF;
END $$;
ROLLBACK;
\echo PASS NUBE-02-C2i: live reduction, cancelled quota, settlement/undo, revised calendar, chronology, exact net ledger
