BEGIN;
INSERT INTO auth.users(id,email) VALUES('eeeeeeee-1111-4111-8111-eeeeeeeeeeee','checkpoint@kuenta.test');
INSERT INTO public.user_devices(id,user_id,device_label,platform) VALUES('10000000-0000-4000-8000-000000000002','eeeeeeee-1111-4111-8111-eeeeeeeeeeee','A','web');
SELECT set_config('request.jwt.claim.sub','eeeeeeee-1111-4111-8111-eeeeeeeeeeee',true);
SELECT public.apply_workspace_bootstrap($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","opId":"10000000-0000-4000-8000-000000000003","baseVersion":"0","createdAt":"2026-12-22T12:00:00.000Z","type":"create_workspace","payload":{"name":"Familia","ownerName":"David","kind":"familiar","currency":"MXN","timezone":"America/Mexico_City","accounts":{"patrimonio":{"id":"10000000-0000-4000-8000-000000000010","createdAt":"2026-12-22T12:00:00.000Z"},"ingreso":{"id":"10000000-0000-4000-8000-000000000011","createdAt":"2026-12-22T12:00:00.000Z"},"gasto":{"id":"10000000-0000-4000-8000-000000000012","createdAt":"2026-12-22T12:00:00.000Z"},"financiamiento_externo":{"id":"10000000-0000-4000-8000-000000000013","createdAt":"2026-12-22T12:00:00.000Z"},"cuenta_por_cobrar":{"id":"10000000-0000-4000-8000-000000000014","createdAt":"2026-12-22T12:00:00.000Z"},"efectivo":{"id":"10000000-0000-4000-8000-000000000015","createdAt":"2026-12-22T12:00:00.000Z"},"debito":{"id":"10000000-0000-4000-8000-000000000016","createdAt":"2026-12-22T12:00:00.000Z"}}}}$f$::jsonb);
CREATE TEMP TABLE checkpoint_ctx(w uuid,d uuid,cash uuid,bank uuid,original jsonb,checkpoint_id uuid);
INSERT INTO checkpoint_ctx(w,d,cash,bank) VALUES('10000000-0000-4000-8000-000000000001','10000000-0000-4000-8000-000000000002','10000000-0000-4000-8000-000000000015','10000000-0000-4000-8000-000000000016');
GRANT SELECT,UPDATE ON checkpoint_ctx TO authenticated;
GRANT EXECUTE ON FUNCTION public.apply_ordinary_ledger(jsonb),public.apply_ledger_adjustment(jsonb),public.apply_ledger_correction(jsonb),public.apply_cloud_refund(jsonb) TO authenticated;
SET LOCAL ROLE authenticated;
DO $$
DECLARE x checkpoint_ctx%ROWTYPE; c jsonb; o jsonb; rev jsonb; repl jsonb; adjust jsonb; corr jsonb; purchase jsonb; refund jsonb; changed jsonb;
BEGIN
 SELECT * INTO x FROM checkpoint_ctx;
 o:=jsonb_build_object('protocolVersion',1,'sourceSchemaVersion',32,'workspaceId',x.w,'deviceId',x.d,'opId',gen_random_uuid(),'baseVersion','0','createdAt','2026-12-01T12:00:00.000Z','type','income','payload',jsonb_build_object('entryId',gen_random_uuid(),'debitLineId',gen_random_uuid(),'creditLineId',gen_random_uuid(),'feeLineId',NULL,'currency','MXN','amountCents','100000','feeCents','0','economicDate','2026-12-01','description','Ingreso','merchant',NULL,'notes',NULL,'tags','[]'::jsonb,'categoryId',NULL,'fromAccountId',NULL,'toAccountId',x.cash));
 PERFORM public.apply_ordinary_ledger(o);
 purchase:=jsonb_set(jsonb_set(jsonb_set(jsonb_set(o,'{opId}',to_jsonb(gen_random_uuid())),'{payload,entryId}',to_jsonb(gen_random_uuid())),'{payload,debitLineId}',to_jsonb(gen_random_uuid())),'{payload,creditLineId}',to_jsonb(gen_random_uuid()));
 purchase:=purchase||jsonb_build_object('type','expense','payload',purchase->'payload'||jsonb_build_object('fromAccountId',x.bank,'toAccountId',NULL,'amountCents','20000','description','Compra bancaria'));
 PERFORM public.apply_ordinary_ledger(purchase);
 adjust:=o||jsonb_build_object('type','cash_adjustment','opId',gen_random_uuid(),'payload',jsonb_build_object('entryId',gen_random_uuid(),'cashAccountId',x.cash,'cashLineId',gen_random_uuid(),'counterLineId',gen_random_uuid(),'economicDate','2026-12-02','currency','MXN','expectedCents','100000','countedCents','95000','notes',NULL));
 PERFORM public.apply_ledger_adjustment(adjust);
 UPDATE checkpoint_ctx SET original=o,checkpoint_id=(adjust->'payload'->>'entryId')::uuid;
 IF public.apply_ordinary_ledger(o)->>'idempotent' IS DISTINCT FROM 'true' OR public.apply_ledger_adjustment(adjust)->>'idempotent' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'Valid historical retry blocked'; END IF;
 c:=jsonb_set(jsonb_set(jsonb_set(jsonb_set(o,'{opId}',to_jsonb(gen_random_uuid())),'{payload,entryId}',to_jsonb(gen_random_uuid())),'{payload,debitLineId}',to_jsonb(gen_random_uuid())),'{payload,creditLineId}',to_jsonb(gen_random_uuid()));
 BEGIN
  PERFORM public.apply_ordinary_ledger(c);
  RAISE EXCEPTION 'Retroactive income accepted';
 EXCEPTION WHEN serialization_failure THEN IF SQLERRM<>'Movimiento requiere revisar arqueos existentes.' THEN RAISE; END IF; END;
 BEGIN
  PERFORM public.apply_ordinary_ledger(jsonb_set(c,'{payload,economicDate}','"2026-12-02"'));
  RAISE EXCEPTION 'Same-day cash income accepted';
 EXCEPTION WHEN serialization_failure THEN IF SQLERRM<>'Movimiento requiere revisar arqueos existentes.' THEN RAISE; END IF; END;
 rev:=o||jsonb_build_object('type','reverse_entry','baseVersion','1','opId',gen_random_uuid(),'payload',jsonb_build_object('entryId',gen_random_uuid(),'originalEntryId',o->'payload'->>'entryId','reason','Corrección','lines',jsonb_build_array(jsonb_build_object('originalLineId',o->'payload'->>'debitLineId','reversalLineId',gen_random_uuid()),jsonb_build_object('originalLineId',o->'payload'->>'creditLineId','reversalLineId',gen_random_uuid()))));
 BEGIN
  PERFORM public.apply_ledger_adjustment(rev);
  RAISE EXCEPTION 'Retroactive reversal accepted';
 EXCEPTION WHEN serialization_failure THEN IF SQLERRM<>'Movimiento requiere revisar arqueos existentes.' THEN RAISE; END IF; END;
 repl:=jsonb_set(c,'{payload,amountCents}','"110000"');
 corr:=o||jsonb_build_object('type','correct_entry','baseVersion','1','opId',gen_random_uuid(),'payload',jsonb_build_object('reversal',rev,'replacement',repl));
 BEGIN
  PERFORM public.apply_ledger_correction(corr);
  RAISE EXCEPTION 'Retroactive correction accepted';
 EXCEPTION WHEN serialization_failure THEN IF SQLERRM<>'Movimiento requiere revisar arqueos existentes.' THEN RAISE; END IF; END;
 refund:=o||jsonb_build_object('type','refund','baseVersion','1','opId',gen_random_uuid(),'payload',jsonb_build_object('purchaseEntryId',purchase->'payload'->>'entryId','destinationAccountId',x.cash,'refundEntryId',gen_random_uuid(),'debitLineId',gen_random_uuid(),'creditLineId',gen_random_uuid(),'currency','MXN','amountCents','5000','economicDate','2026-12-02','items','[]'::jsonb));
 BEGIN
  PERFORM public.apply_cloud_refund(refund);
  RAISE EXCEPTION 'Retroactive cash refund accepted';
 EXCEPTION WHEN serialization_failure THEN IF SQLERRM<>'Movimiento requiere revisar arqueos existentes.' THEN RAISE; END IF; END;
 -- Non-cash historical entries and cash after the checkpoint are still allowed.
 changed:=jsonb_set(c,'{payload,toAccountId}',to_jsonb(x.bank));
 PERFORM public.apply_ordinary_ledger(changed);
 changed:=jsonb_set(jsonb_set(jsonb_set(jsonb_set(c,'{opId}',to_jsonb(gen_random_uuid())),'{payload,entryId}',to_jsonb(gen_random_uuid())),'{payload,debitLineId}',to_jsonb(gen_random_uuid())),'{payload,creditLineId}',to_jsonb(gen_random_uuid()));
 changed:=jsonb_set(jsonb_set(changed,'{payload,economicDate}','"2026-12-03"'),'{payload,amountCents}','"10000"');
 PERFORM public.apply_ordinary_ledger(changed);
END $$;
RESET ROLE;
DO $$ DECLARE x checkpoint_ctx%ROWTYPE; BEGIN
 SELECT * INTO x FROM checkpoint_ctx;
 IF (SELECT count(*) FROM public.journal_entries WHERE workspace_id=x.w)<>5
 OR (SELECT count(*) FROM public.sync_operations WHERE workspace_id=x.w)<>6
 OR (SELECT count(*) FROM public.ordinary_ledger_receipts WHERE workspace_id=x.w)<>4
 OR (SELECT count(*) FROM public.ledger_adjustment_receipts WHERE workspace_id=x.w)<>1
 OR EXISTS(SELECT 1 FROM public.ledger_correction_receipts WHERE workspace_id=x.w)
 OR EXISTS(SELECT 1 FROM public.cloud_command_receipts WHERE workspace_id=x.w)
 OR (SELECT sum(l.signed_cents) FROM public.journal_lines l JOIN public.journal_entries e ON e.workspace_id=l.workspace_id AND e.id=l.entry_id WHERE l.workspace_id=x.w AND l.account_id=x.cash AND e.economic_date<='2026-12-02')<>95000
 OR (SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id=x.w AND account_id=x.cash)<>105000
 OR NOT EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=x.w AND id=(x.original->'payload'->>'entryId')::uuid AND status='posted')
 OR EXISTS(SELECT 1 FROM public.journal_lines WHERE workspace_id=x.w GROUP BY entry_id,currency HAVING sum(signed_cents)<>0) THEN RAISE EXCEPTION 'Checkpoint rollback or balance mismatch'; END IF;
 BEGIN
  UPDATE public.journal_lines SET signed_cents=1 WHERE workspace_id=x.w AND entry_id=x.checkpoint_id;
  RAISE EXCEPTION 'Mutable booked line';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Las partidas contables no se modifican ni eliminan.' THEN RAISE; END IF; END;
 BEGIN
  UPDATE public.journal_entries SET economic_date='2026-12-04' WHERE workspace_id=x.w AND id=x.checkpoint_id;
  RAISE EXCEPTION 'Mutable checkpoint date';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Identidad y fecha contable inmutables.' THEN RAISE; END IF; END;
 BEGIN
  UPDATE public.journal_entries SET status='reversed' WHERE workspace_id=x.w AND id=x.checkpoint_id;
  RAISE EXCEPTION 'Checkpoint reversed without contract';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Reversión de arqueo requiere contrato específico.' THEN RAISE; END IF; END;
END $$;
ROLLBACK;
\echo PASS NUBE-02-B4c: retroactive cash income, reversal, correction, refund and direct rewrite blocked; valid retries and later cash preserved
