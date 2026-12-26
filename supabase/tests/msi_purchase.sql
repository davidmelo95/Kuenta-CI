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
GRANT EXECUTE ON FUNCTION public.apply_msi_purchase(jsonb),public.apply_cloud_refund(jsonb),public.apply_ledger_adjustment(jsonb) TO authenticated;
SET LOCAL ROLE authenticated;
DO $$ DECLARE c jsonb:=(SELECT msi_ctx.c FROM msi_ctx); result jsonb; bad jsonb; refund jsonb; rev jsonb; BEGIN
 bad:=jsonb_set(c,'{payload,purchase,payload,amountCents}','"2"');
 BEGIN
  PERFORM public.apply_msi_purchase(bad);
  RAISE EXCEPTION 'Invalid schedule accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Calendario MSI incompatible.' THEN RAISE; END IF; END;
 result:=public.apply_msi_purchase(c);
 IF result->>'idempotent' IS DISTINCT FROM 'false' OR result->>'planId' IS DISTINCT FROM c->'payload'->>'planId' THEN RAISE EXCEPTION 'Receipt mismatch'; END IF;
 IF public.apply_msi_purchase(c)->>'idempotent' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'Replay failed'; END IF;
 BEGIN
  PERFORM public.apply_msi_purchase(jsonb_set(c,'{payload,purchase,payload,amountCents}','"10001"'));
  RAISE EXCEPTION 'Changed retry accepted';
 EXCEPTION WHEN unique_violation THEN NULL; END;
 refund:=c||jsonb_build_object('type','refund','baseVersion','1','opId',gen_random_uuid(),'payload',jsonb_build_object('purchaseEntryId',c#>>'{payload,purchase,payload,entryId}','destinationAccountId','10000000-0000-4000-8000-000000000602','refundEntryId',gen_random_uuid(),'debitLineId',gen_random_uuid(),'creditLineId',gen_random_uuid(),'currency','MXN','amountCents','1000','economicDate','2024-02-01','items','[]'::jsonb));
 BEGIN
  PERFORM public.apply_cloud_refund(refund);
  RAISE EXCEPTION 'Ordinary MSI refund accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM='Ordinary MSI refund accepted' THEN RAISE; END IF; END;
 rev:=c||jsonb_build_object('type','reverse_entry','baseVersion','1','opId',gen_random_uuid(),'payload',jsonb_build_object('entryId',gen_random_uuid(),'originalEntryId',c#>>'{payload,purchase,payload,entryId}','reason','Prueba','lines',jsonb_build_array(jsonb_build_object('originalLineId',c#>>'{payload,purchase,payload,debitLineId}','reversalLineId',gen_random_uuid()),jsonb_build_object('originalLineId',c#>>'{payload,purchase,payload,creditLineId}','reversalLineId',gen_random_uuid()))));
 BEGIN
  PERFORM public.apply_ledger_adjustment(rev);
  RAISE EXCEPTION 'Ordinary MSI reversal accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Reversión requiere contrato auxiliar o asiento vigente.' THEN RAISE; END IF; END;
 PERFORM set_config('request.jwt.claim.sub','ffffffff-2222-4222-8222-ffffffffffff',true);
 BEGIN
  PERFORM public.apply_msi_purchase(c);
  RAISE EXCEPTION 'Foreign actor accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
DO $$ DECLARE w uuid:='10000000-0000-4000-8000-000000000001'; BEGIN
 IF (SELECT count(*) FROM public.journal_entries WHERE workspace_id=w)<>1 OR (SELECT count(*) FROM public.journal_lines WHERE workspace_id=w)<>2
 OR (SELECT count(*) FROM public.installment_plans WHERE workspace_id=w)<>1 OR (SELECT count(*) FROM public.msi_purchase_receipts WHERE workspace_id=w)<>1
 OR (SELECT count(*) FROM public.sync_operations WHERE workspace_id=w)<>4
 OR (SELECT array_agg(amount_cents ORDER BY installment_number) FROM public.installment_schedule WHERE workspace_id=w) IS DISTINCT FROM ARRAY[3333,3333,3334]::bigint[]
 OR (SELECT array_agg(due_date ORDER BY installment_number) FROM public.installment_schedule WHERE workspace_id=w) IS DISTINCT FROM ARRAY['2024-01-31','2024-02-29','2024-03-31']::date[]
 OR (SELECT array_agg(status ORDER BY installment_number) FROM public.installment_schedule WHERE workspace_id=w) IS DISTINCT FROM ARRAY['facturada','futura','futura']::text[]
 OR (SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id=w AND account_id='10000000-0000-4000-8000-000000000602')<>-10000
 OR (SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id=w AND account_id='10000000-0000-4000-8000-000000000012')<>10000
 OR NOT EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=w AND installment_plan_id='10000000-0000-4000-8000-000000000621' AND credit_instrument_id='10000000-0000-4000-8000-000000000603' AND status='posted') THEN RAISE EXCEPTION 'MSI ledger mismatch'; END IF;
 BEGIN
  UPDATE public.journal_entries SET status='reversed' WHERE workspace_id=w;
  RAISE EXCEPTION 'Legacy status change accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'MSI requiere contrato especializado.' THEN RAISE; END IF; END;
END $$;
ROLLBACK;
\echo PASS NUBE-02-C2c: atomic MSI origination, exact cents, leap month, one debt, provenance and blocked ordinary reversal/refund
