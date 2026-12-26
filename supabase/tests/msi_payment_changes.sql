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
CREATE TEMP TABLE change_ctx(c jsonb);
INSERT INTO change_ctx VALUES($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","opId":"10000000-0000-4000-8000-000000000641","baseVersion":"1","createdAt":"2026-12-01T12:00:00.000Z","type":"assign_msi_payment","payload":{"planId":"10000000-0000-4000-8000-000000000621","entryId":"10000000-0000-4000-8000-000000000631","installmentNumber":1,"reason":"Aplicación bancaria confirmada"}}$f$::jsonb);
GRANT SELECT ON change_ctx TO authenticated;
-- Test-only privileged reader of monetary rows, excluding only analytic linkage.
CREATE FUNCTION pg_temp.msi_book(w uuid) RETURNS jsonb LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
 SELECT jsonb_build_object('entries',(SELECT jsonb_agg(to_jsonb(e)-'installment_plan_id'-'installment_number' ORDER BY id) FROM public.journal_entries e WHERE workspace_id=w),'lines',(SELECT jsonb_agg(to_jsonb(l) ORDER BY id) FROM public.journal_lines l WHERE workspace_id=w))
$$;
GRANT EXECUTE ON FUNCTION pg_temp.msi_book(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.apply_ordinary_ledger(jsonb),public.apply_msi_payment_change(jsonb),public.apply_msi_installment_payment(jsonb) TO authenticated;
SET LOCAL ROLE authenticated;
DO $$ DECLARE c jsonb:=(SELECT change_ctx.c FROM change_ctx);p jsonb:=(SELECT pay_ctx.c FROM pay_ctx);undo jsonb;again jsonb;reply jsonb;before_book jsonb;second jsonb;rev jsonb;replacement jsonb; BEGIN
 PERFORM public.apply_ordinary_ledger(p->'payload'->'payment');
 before_book:=pg_temp.msi_book((c->>'workspaceId')::uuid);
 reply:=public.apply_msi_payment_change(c);
 IF reply->>'remainingCents' IS DISTINCT FROM '6667' OR reply->>'planVersion' IS DISTINCT FROM '2' OR pg_temp.msi_book((c->>'workspaceId')::uuid) IS DISTINCT FROM before_book THEN RAISE EXCEPTION 'Assignment changed money or receipt'; END IF;
 undo:=c||jsonb_build_object('type','unassign_msi_payment','opId',gen_random_uuid(),'baseVersion','2');
 reply:=public.apply_msi_payment_change(undo);
 IF reply->>'remainingCents' IS DISTINCT FROM '10000' OR reply->>'planVersion' IS DISTINCT FROM '3' OR pg_temp.msi_book((c->>'workspaceId')::uuid) IS DISTINCT FROM before_book THEN RAISE EXCEPTION 'Unassignment changed money or receipt'; END IF;
 again:=c||jsonb_build_object('opId',gen_random_uuid(),'baseVersion','3');
 PERFORM public.apply_msi_payment_change(again);
 reply:=public.apply_msi_payment_change(c);
 IF reply->>'idempotent' IS DISTINCT FROM 'true' OR reply->>'planVersion' IS DISTINCT FROM '2' THEN RAISE EXCEPTION 'Historical assignment receipt changed'; END IF;
 second:=jsonb_set(jsonb_set(jsonb_set(jsonb_set(jsonb_set(jsonb_set(jsonb_set(jsonb_set(p,'{opId}',to_jsonb(gen_random_uuid())),'{baseVersion}','"4"'),'{payload,installmentNumber}','2'),'{payload,payment,opId}',to_jsonb(gen_random_uuid())),'{payload,payment,payload,entryId}',to_jsonb(gen_random_uuid())),'{payload,payment,payload,debitLineId}',to_jsonb(gen_random_uuid())),'{payload,payment,payload,creditLineId}',to_jsonb(gen_random_uuid())),'{payload,payment,payload,economicDate}','"2024-03-01"');
 PERFORM public.apply_msi_installment_payment(second);
 BEGIN
  PERFORM public.apply_msi_payment_change(undo||jsonb_build_object('opId',gen_random_uuid(),'baseVersion','5'));
  RAISE EXCEPTION 'Dependent unassignment accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Revierte o desasigna primero las cuotas posteriores.' THEN RAISE; END IF; END;
 rev:=c||jsonb_build_object('opId',gen_random_uuid(),'baseVersion','5','type','reverse_msi_payment','payload',jsonb_build_object('planId',c#>>'{payload,planId}','entryId',second#>>'{payload,payment,payload,entryId}','installmentNumber',2,'reason','Pago duplicado','reversalEntryId',gen_random_uuid(),'lines',jsonb_build_array(jsonb_build_object('originalLineId',second#>>'{payload,payment,payload,debitLineId}','reversalLineId',gen_random_uuid()),jsonb_build_object('originalLineId',second#>>'{payload,payment,payload,creditLineId}','reversalLineId',gen_random_uuid()))));
 BEGIN
  PERFORM public.apply_msi_payment_change(jsonb_set(rev,'{payload,lines,0,originalLineId}',to_jsonb(gen_random_uuid())));
  RAISE EXCEPTION 'Forged line accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Partidas originales incompatibles.' THEN RAISE; END IF; END;
 reply:=public.apply_msi_payment_change(rev);
 IF reply->>'remainingCents' IS DISTINCT FROM '6667' OR reply->>'planVersion' IS DISTINCT FROM '6' THEN RAISE EXCEPTION 'Reversal receipt mismatch'; END IF;
 replacement:=jsonb_set(jsonb_set(jsonb_set(jsonb_set(jsonb_set(jsonb_set(second,'{opId}',to_jsonb(gen_random_uuid())),'{baseVersion}','"6"'),'{payload,payment,opId}',to_jsonb(gen_random_uuid())),'{payload,payment,payload,entryId}',to_jsonb(gen_random_uuid())),'{payload,payment,payload,debitLineId}',to_jsonb(gen_random_uuid())),'{payload,payment,payload,creditLineId}',to_jsonb(gen_random_uuid()));
 reply:=public.apply_msi_installment_payment(replacement);
 IF reply->>'remainingCents' IS DISTINCT FROM '3334' OR reply->>'planVersion' IS DISTINCT FROM '7' THEN RAISE EXCEPTION 'Restored quota not reusable'; END IF;
 reply:=public.apply_msi_payment_change(rev);
 IF reply->>'idempotent' IS DISTINCT FROM 'true' OR reply->>'planVersion' IS DISTINCT FROM '6' THEN RAISE EXCEPTION 'Historical reversal receipt changed'; END IF;
 BEGIN
  PERFORM public.apply_msi_payment_change(jsonb_set(rev,'{payload,reason}','"Otro"'));
  RAISE EXCEPTION 'Changed replay accepted';
 EXCEPTION WHEN unique_violation THEN NULL; END;
 PERFORM set_config('request.jwt.claim.sub','ffffffff-2222-4222-8222-ffffffffffff',true);
 BEGIN
  PERFORM public.apply_msi_payment_change(c);
  RAISE EXCEPTION 'Foreign actor accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
SET CONSTRAINTS ALL IMMEDIATE;
DO $$ DECLARE w uuid:='10000000-0000-4000-8000-000000000001'; BEGIN
 IF (SELECT count(*) FROM public.journal_entries WHERE workspace_id=w)<>5 OR (SELECT count(*) FROM public.journal_lines WHERE workspace_id=w)<>10
 OR (SELECT count(*) FROM public.msi_installment_payment_receipts WHERE workspace_id=w)<>2
 OR (SELECT count(*) FROM public.msi_payment_change_receipts WHERE workspace_id=w)<>4
 OR (SELECT count(*) FROM public.journal_entries WHERE workspace_id=w AND status='reversed' AND installment_number=2)<>1
 OR (SELECT version FROM public.installment_plans WHERE workspace_id=w AND id='10000000-0000-4000-8000-000000000621')<>7
 OR (SELECT array_agg(status ORDER BY installment_number) FROM public.installment_schedule WHERE workspace_id=w) IS DISTINCT FROM ARRAY['pagada','pagada','futura']::text[]
 OR (SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id=w AND account_id='10000000-0000-4000-8000-000000000602')<>-3334
 OR (SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id=w AND account_id='10000000-0000-4000-8000-000000000016')<>-6666
 OR (SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id=w AND account_id='10000000-0000-4000-8000-000000000012')<>10000
 OR EXISTS(SELECT 1 FROM public.journal_lines WHERE workspace_id=w GROUP BY entry_id,currency HAVING sum(signed_cents)<>0) THEN RAISE EXCEPTION 'MSI assignment/reversal ledger mismatch'; END IF;
 BEGIN
  UPDATE public.journal_entries SET installment_plan_id=NULL,installment_number=NULL WHERE workspace_id=w AND id='10000000-0000-4000-8000-000000000631';
  RAISE EXCEPTION 'Unauthorized direct detach accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'MSI requiere contrato especializado.' THEN RAISE; END IF; END;
END $$;
ROLLBACK;
\echo PASS NUBE-02-C2e/C2f: assign/unassign without money, dependent guards, exact reversal, reusable quota and historical receipts
