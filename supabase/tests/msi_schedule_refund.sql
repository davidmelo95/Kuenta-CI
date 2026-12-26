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
GRANT EXECUTE ON FUNCTION public.apply_msi_installment_payment(jsonb),public.apply_msi_schedule_refund(jsonb),public.apply_msi_credit_refund_reversal(jsonb),public.apply_msi_settlement(jsonb) TO authenticated;
SET LOCAL ROLE authenticated;
DO $$ DECLARE c jsonb:=(SELECT adjust_ctx.c FROM adjust_ctx);p jsonb:=(SELECT pay_ctx.c FROM pay_ctx);s jsonb:=(SELECT settle_ctx.c FROM settle_ctx);reply jsonb;rev jsonb;child jsonb;before_book jsonb;before_calendar jsonb; BEGIN
 PERFORM public.apply_msi_installment_payment(p);
 before_book:=pg_temp.settlement_book((c->>'workspaceId')::uuid);
 before_calendar:=pg_temp.msi_calendar_snapshot((c->>'workspaceId')::uuid);
 BEGIN
  PERFORM public.apply_msi_schedule_refund(jsonb_set(c,'{payload,changes,1,amountCents}','"2000"'));
  RAISE EXCEPTION 'Excess reduction accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Reducción excede abono o no reduce principal.' THEN RAISE; END IF; END;
 IF pg_temp.settlement_book((c->>'workspaceId')::uuid) IS DISTINCT FROM before_book OR pg_temp.msi_calendar_snapshot((c->>'workspaceId')::uuid) IS DISTINCT FROM before_calendar THEN RAISE EXCEPTION 'Failed adjustment changed state'; END IF;
 reply:=public.apply_msi_schedule_refund(c);
 IF reply->>'reductionCents' IS DISTINCT FROM '3667' OR reply->>'remainingCents' IS DISTINCT FROM '3000' OR reply->>'planVersion' IS DISTINCT FROM '3' THEN RAISE EXCEPTION 'Reduction receipt mismatch'; END IF;
 IF public.apply_msi_schedule_refund(c)->>'idempotent' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'Retry failed'; END IF;
 child:=c#>'{payload,credit}';
 child:=child||jsonb_build_object('type','reverse_msi_credit_refund','baseVersion','2','opId',gen_random_uuid(),'payload',jsonb_build_object('entryId',gen_random_uuid(),'originalEntryId',child#>>'{payload,refundEntryId}','reason','Error de captura','lines',jsonb_build_array(jsonb_build_object('originalLineId',child#>>'{payload,debitLineId}','reversalLineId',gen_random_uuid()),jsonb_build_object('originalLineId',child#>>'{payload,creditLineId}','reversalLineId',gen_random_uuid()))));
 BEGIN
  PERFORM public.apply_msi_credit_refund_reversal(child);
  RAISE EXCEPTION 'Standalone reversal accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Devolución ajustada requiere restauración del calendario.' THEN RAISE; END IF; END;
 rev:=c||jsonb_build_object('type','reverse_msi_schedule_refund','opId',gen_random_uuid(),'baseVersion','3','payload',jsonb_build_object('planId',c#>>'{payload,planId}','adjustmentOpId',c->>'opId','credit',child));
 -- Wrong original line fails after outer evidence is written; the whole transaction rolls back.
 BEGIN
  PERFORM public.apply_msi_schedule_refund(jsonb_set(rev,'{payload,credit,payload,lines,0,originalLineId}',to_jsonb(gen_random_uuid())));
  RAISE EXCEPTION 'Wrong line accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Partidas originales incompatibles.' THEN RAISE; END IF; END;
 reply:=public.apply_msi_schedule_refund(rev);
 IF reply->>'remainingCents' IS DISTINCT FROM '6667' OR reply->>'planVersion' IS DISTINCT FROM '4' OR reply->>'purchaseRevision' IS DISTINCT FROM '3' THEN RAISE EXCEPTION 'Undo receipt mismatch'; END IF;
 IF public.apply_msi_schedule_refund(rev)->>'idempotent' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'Undo replay failed'; END IF;
 BEGIN
  PERFORM public.apply_msi_schedule_refund(jsonb_set(c,'{payload,reason}','"Otro"'));
  RAISE EXCEPTION 'Changed replay accepted';
 EXCEPTION WHEN unique_violation THEN NULL; END;
END $$;
RESET ROLE;
SET CONSTRAINTS ALL IMMEDIATE;
DO $$ DECLARE w uuid:='10000000-0000-4000-8000-000000000001'; BEGIN
 IF (SELECT count(*) FROM public.journal_entries WHERE workspace_id=w)<>4 OR (SELECT count(*) FROM public.journal_lines WHERE workspace_id=w)<>8
 OR (SELECT count(*) FROM public.msi_schedule_refund_receipts WHERE workspace_id=w)<>1 OR (SELECT count(*) FROM public.msi_schedule_refund_undo WHERE workspace_id=w)<>1
 OR (SELECT array_agg(amount_cents ORDER BY installment_number) FROM public.installment_schedule WHERE workspace_id=w) IS DISTINCT FROM ARRAY[3333,3333,3334]::bigint[]
 OR (SELECT array_agg(status ORDER BY installment_number) FROM public.installment_schedule WHERE workspace_id=w) IS DISTINCT FROM ARRAY['pagada','futura','futura']::text[]
 OR (SELECT version FROM public.installment_plans WHERE workspace_id=w AND id='10000000-0000-4000-8000-000000000621')<>4
 OR (SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id=w AND account_id='10000000-0000-4000-8000-000000000602')<>-6667
 OR (SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id=w AND account_id='10000000-0000-4000-8000-000000000012')<>10000
 OR public.msi_active_reduction(w,'10000000-0000-4000-8000-000000000621')<>0
 OR EXISTS(SELECT 1 FROM public.journal_lines WHERE workspace_id=w GROUP BY entry_id,currency HAVING sum(signed_cents)<>0) THEN RAISE EXCEPTION 'Adjustment ledger mismatch'; END IF;
END $$;
ROLLBACK;
\echo PASS NUBE-02-C2h4/C2h5: commercial credit, independent reduction, cancellation and atomic restoration
