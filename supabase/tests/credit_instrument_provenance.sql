BEGIN;
INSERT INTO auth.users(id,email) VALUES('eeeeeeee-1111-4111-8111-eeeeeeeeeeee','instrument-a@kuenta.test'),('ffffffff-2222-4222-8222-ffffffffffff','instrument-b@kuenta.test');
INSERT INTO public.user_devices(id,user_id,device_label,platform) VALUES('10000000-0000-4000-8000-000000000002','eeeeeeee-1111-4111-8111-eeeeeeeeeeee','A','web');
SELECT set_config('request.jwt.claim.sub','eeeeeeee-1111-4111-8111-eeeeeeeeeeee',true);
SELECT public.apply_workspace_bootstrap($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","opId":"10000000-0000-4000-8000-000000000003","baseVersion":"0","createdAt":"2026-12-22T12:00:00.000Z","type":"create_workspace","payload":{"name":"Familia","ownerName":"David","kind":"familiar","currency":"MXN","timezone":"America/Mexico_City","accounts":{"patrimonio":{"id":"10000000-0000-4000-8000-000000000010","createdAt":"2026-12-22T12:00:00.000Z"},"ingreso":{"id":"10000000-0000-4000-8000-000000000011","createdAt":"2026-12-22T12:00:00.000Z"},"gasto":{"id":"10000000-0000-4000-8000-000000000012","createdAt":"2026-12-22T12:00:00.000Z"},"financiamiento_externo":{"id":"10000000-0000-4000-8000-000000000013","createdAt":"2026-12-22T12:00:00.000Z"},"cuenta_por_cobrar":{"id":"10000000-0000-4000-8000-000000000014","createdAt":"2026-12-22T12:00:00.000Z"},"efectivo":{"id":"10000000-0000-4000-8000-000000000015","createdAt":"2026-12-22T12:00:00.000Z"},"debito":{"id":"10000000-0000-4000-8000-000000000016","createdAt":"2026-12-22T12:00:00.000Z"}}}}$f$::jsonb);
INSERT INTO public.accounts(workspace_id,id,name,kind,credit_limit_cents,last4) VALUES('10000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000602','Oro','tarjeta_credito',3500000,'6920');
INSERT INTO public.workspace_members(workspace_id,user_id,role) VALUES('10000000-0000-4000-8000-000000000001','ffffffff-2222-4222-8222-ffffffffffff','viewer');
CREATE TEMP TABLE instrument_ctx(c jsonb, today date);
INSERT INTO instrument_ctx VALUES($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","opId":"10000000-0000-4000-8000-000000000601","baseVersion":"0","createdAt":"2026-12-01T12:00:00.000Z","type":"mutate_credit_instrument","payload":{"accountId":"10000000-0000-4000-8000-000000000602","instrumentId":"10000000-0000-4000-8000-000000000603","reason":null,"kind":"add","name":"Adicional familiar","last4":"4582","activeFrom":"2026-12-01"}}$f$::jsonb,(clock_timestamp() AT TIME ZONE 'America/Mexico_City')::date);
GRANT SELECT ON instrument_ctx TO authenticated;
GRANT EXECUTE ON FUNCTION public.apply_credit_instrument_mutation(jsonb),public.apply_ordinary_ledger(jsonb),public.apply_cloud_refund(jsonb),public.apply_refund_reversal(jsonb),public.apply_ledger_adjustment(jsonb) TO authenticated;
SET LOCAL ROLE authenticated;
DO $$ DECLARE c jsonb;today date;p jsonb:=$f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","opId":"10000000-0000-4000-8000-000000000610","baseVersion":"0","createdAt":"2026-12-01T12:00:00.000Z","type":"expense","payload":{"entryId":"10000000-0000-4000-8000-000000000611","debitLineId":"10000000-0000-4000-8000-000000000612","creditLineId":"10000000-0000-4000-8000-000000000613","feeLineId":null,"currency":"MXN","amountCents":"120000","feeCents":"0","economicDate":"2026-12-01","description":"Compra adicional","merchant":null,"notes":null,"tags":[],"categoryId":null,"fromAccountId":"10000000-0000-4000-8000-000000000602","toAccountId":null,"creditInstrumentId":"10000000-0000-4000-8000-000000000603"}}$f$::jsonb;next_p jsonb;ret jsonb;refund jsonb;rev jsonb;other jsonb;
BEGIN
 SELECT x.c,x.today INTO c,today FROM instrument_ctx x;
 PERFORM public.apply_credit_instrument_mutation(c);
 BEGIN
  PERFORM public.apply_ordinary_ledger(jsonb_set(p,'{payload,creditInstrumentId}',to_jsonb(gen_random_uuid())));
  RAISE EXCEPTION 'Unknown instrument accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Tarjeta adicional inexistente o retirada.' THEN RAISE; END IF; END;
 PERFORM public.apply_ordinary_ledger(p);
 -- A second purchase on the same line can be reversed directly.
 other:=jsonb_set(jsonb_set(jsonb_set(jsonb_set(p,'{opId}',to_jsonb(gen_random_uuid())),'{payload,entryId}',to_jsonb(gen_random_uuid())),'{payload,debitLineId}',to_jsonb(gen_random_uuid())),'{payload,creditLineId}',to_jsonb(gen_random_uuid()));
 PERFORM public.apply_ordinary_ledger(other);
 ret:=c||jsonb_build_object('opId',gen_random_uuid(),'baseVersion','1','payload',jsonb_build_object('accountId',c->'payload'->>'accountId','instrumentId',c->'payload'->>'instrumentId','kind','retire','reason',NULL,'archivedFrom',today));
 PERFORM public.apply_credit_instrument_mutation(ret);
 IF public.apply_ordinary_ledger(p)->>'idempotent' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'Retired instrument replay failed'; END IF;
 next_p:=jsonb_set(jsonb_set(jsonb_set(jsonb_set(p,'{opId}',to_jsonb(gen_random_uuid())),'{payload,entryId}',to_jsonb(gen_random_uuid())),'{payload,debitLineId}',to_jsonb(gen_random_uuid())),'{payload,creditLineId}',to_jsonb(gen_random_uuid()));
 BEGIN
  PERFORM public.apply_ordinary_ledger(next_p);
  RAISE EXCEPTION 'Backdated retired instrument accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Tarjeta adicional inexistente o retirada.' THEN RAISE; END IF; END;
 refund:=p||jsonb_build_object('type','refund','baseVersion','1','opId',gen_random_uuid(),'payload',jsonb_build_object('purchaseEntryId',p->'payload'->>'entryId','destinationAccountId',p->'payload'->>'fromAccountId','refundEntryId',gen_random_uuid(),'debitLineId',gen_random_uuid(),'creditLineId',gen_random_uuid(),'currency','MXN','amountCents','30000','economicDate','2026-12-02','items','[]'::jsonb));
 PERFORM public.apply_cloud_refund(refund);
 rev:=refund||jsonb_build_object('type','reverse_refund','baseVersion','2','opId',gen_random_uuid(),'payload',jsonb_build_object('entryId',gen_random_uuid(),'originalEntryId',refund->'payload'->>'refundEntryId','reason','Abono cancelado','lines',jsonb_build_array(jsonb_build_object('originalLineId',refund->'payload'->>'debitLineId','reversalLineId',gen_random_uuid()),jsonb_build_object('originalLineId',refund->'payload'->>'creditLineId','reversalLineId',gen_random_uuid()))));
 PERFORM public.apply_refund_reversal(rev);
 rev:=other||jsonb_build_object('type','reverse_entry','baseVersion','1','opId',gen_random_uuid(),'payload',jsonb_build_object('entryId',gen_random_uuid(),'originalEntryId',other->'payload'->>'entryId','reason','Compra cancelada','lines',jsonb_build_array(jsonb_build_object('originalLineId',other->'payload'->>'debitLineId','reversalLineId',gen_random_uuid()),jsonb_build_object('originalLineId',other->'payload'->>'creditLineId','reversalLineId',gen_random_uuid()))));
 PERFORM public.apply_ledger_adjustment(rev);
END $$;
RESET ROLE;
DO $$ DECLARE w uuid:='10000000-0000-4000-8000-000000000001'; BEGIN
 IF (SELECT count(*) FROM public.journal_entries WHERE workspace_id=w)<>5
 OR (SELECT count(*) FROM public.journal_entries WHERE workspace_id=w AND credit_line_account_id='10000000-0000-4000-8000-000000000602' AND credit_instrument_id='10000000-0000-4000-8000-000000000603')<>5
 OR (SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id=w AND account_id='10000000-0000-4000-8000-000000000602')<>-120000
 OR (SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id=w AND account_id='10000000-0000-4000-8000-000000000012')<>120000
 OR (SELECT count(*) FROM public.accounts WHERE workspace_id=w)<>8
 OR EXISTS(SELECT 1 FROM public.journal_lines WHERE workspace_id=w AND account_id='10000000-0000-4000-8000-000000000603')
 THEN RAISE EXCEPTION 'Instrument provenance or shared balance mismatch'; END IF;
 BEGIN
  UPDATE public.journal_entries SET credit_instrument_id=NULL,credit_line_account_id=NULL WHERE workspace_id=w AND id='10000000-0000-4000-8000-000000000611';
  RAISE EXCEPTION 'Provenance rewritten';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Procedencia de tarjeta inmutable.' THEN RAISE; END IF; END;
END $$;
ROLLBACK;
\echo PASS NUBE-02-C2b: shared debt, retired capture denied, historical refund and both reversals preserve provenance
