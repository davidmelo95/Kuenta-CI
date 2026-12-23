BEGIN;
INSERT INTO auth.users(id,email) VALUES('eeeeeeee-1111-4111-8111-eeeeeeeeeeee','history-a@kuenta.test'),('ffffffff-2222-4222-8222-ffffffffffff','history-b@kuenta.test');
INSERT INTO public.user_devices(id,user_id,device_label,platform) VALUES('10000000-0000-4000-8000-000000000002','eeeeeeee-1111-4111-8111-eeeeeeeeeeee','A','web');
SELECT set_config('request.jwt.claim.sub','eeeeeeee-1111-4111-8111-eeeeeeeeeeee',true);
SELECT public.apply_workspace_bootstrap($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","opId":"10000000-0000-4000-8000-000000000003","baseVersion":"0","createdAt":"2026-12-22T12:00:00.000Z","type":"create_workspace","payload":{"name":"Familia","ownerName":"David","kind":"familiar","currency":"MXN","timezone":"America/Mexico_City","accounts":{"patrimonio":{"id":"10000000-0000-4000-8000-000000000010","createdAt":"2026-12-22T12:00:00.000Z"},"ingreso":{"id":"10000000-0000-4000-8000-000000000011","createdAt":"2026-12-22T12:00:00.000Z"},"gasto":{"id":"10000000-0000-4000-8000-000000000012","createdAt":"2026-12-22T12:00:00.000Z"},"financiamiento_externo":{"id":"10000000-0000-4000-8000-000000000013","createdAt":"2026-12-22T12:00:00.000Z"},"cuenta_por_cobrar":{"id":"10000000-0000-4000-8000-000000000014","createdAt":"2026-12-22T12:00:00.000Z"},"efectivo":{"id":"10000000-0000-4000-8000-000000000015","createdAt":"2026-12-22T12:00:00.000Z"},"debito":{"id":"10000000-0000-4000-8000-000000000016","createdAt":"2026-12-22T12:00:00.000Z"}}}}$f$::jsonb);
SELECT public.apply_ordinary_ledger($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","baseVersion":"0","createdAt":"2026-12-01T12:00:00.000Z","opId":"10000000-0000-4000-8000-000000000200","type":"expense","payload":{"entryId":"10000000-0000-4000-8000-000000000201","debitLineId":"10000000-0000-4000-8000-000000000202","creditLineId":"10000000-0000-4000-8000-000000000203","feeLineId":null,"currency":"MXN","amountCents":"120000","feeCents":"0","economicDate":"2026-12-01","description":"Compra","merchant":"Ferretería","notes":null,"tags":[],"categoryId":null,"fromAccountId":"10000000-0000-4000-8000-000000000016","toAccountId":null}}$f$::jsonb);
CREATE TEMP TABLE hist_ctx(c jsonb);
INSERT INTO hist_ctx VALUES($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","opId":"10000000-0000-4000-8000-000000000501","baseVersion":"4","createdAt":"2026-12-03T12:00:00.000Z","type":"attach_historical_refund_detail","payload":{"purchaseEntryId":"10000000-0000-4000-8000-000000000201","items":[{"id":"material-a","description":"Material A","quantity":"2.5","unit":"kg","grossCents":"75000","discountCents":"10000","taxCents":"5000","netCents":"70000"},{"id":"material-b","description":"Material B","quantity":"1","unit":"pza","grossCents":"50000","discountCents":"0","taxCents":"0","netCents":"50000"}],"refunds":[{"refundEntryId":"10000000-0000-4000-8000-000000000502","items":[{"itemId":"material-a","amountCents":"30000"}]},{"refundEntryId":"10000000-0000-4000-8000-000000000503","items":[{"itemId":"material-a","amountCents":"40000"}]}]}}$f$::jsonb);
GRANT SELECT ON hist_ctx TO authenticated;
GRANT EXECUTE ON FUNCTION public.apply_cloud_refund(jsonb),public.apply_refund_reversal(jsonb),public.apply_historical_refund_detail(jsonb),public.read_itemized_refund_evidence(uuid,uuid) TO authenticated;
-- Test-only privileged reader: no production grants or objects.
CREATE FUNCTION pg_temp.historical_book_snapshot(w uuid,p uuid) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
 SELECT jsonb_build_object(
 'entries',(SELECT jsonb_agg(CASE WHEN e.id=p THEN to_jsonb(e)-'refund_revision' ELSE to_jsonb(e) END ORDER BY e.id) FROM public.journal_entries e WHERE e.workspace_id=w),
 'lines',(SELECT jsonb_agg(to_jsonb(l) ORDER BY l.id) FROM public.journal_lines l WHERE l.workspace_id=w),
 'links',(SELECT jsonb_agg(to_jsonb(l) ORDER BY l.refund_entry_id) FROM public.commercial_refund_links l WHERE l.workspace_id=w)
 )
$$;
GRANT EXECUTE ON FUNCTION pg_temp.historical_book_snapshot(uuid,uuid) TO authenticated;
SET LOCAL ROLE authenticated;
DO $$ DECLARE c jsonb:=(SELECT hist_ctx.c FROM hist_ctx); w uuid:='10000000-0000-4000-8000-000000000001';p uuid:='10000000-0000-4000-8000-000000000201';r jsonb;rev jsonb;r2 jsonb;ev jsonb;reply jsonb;before_book jsonb;extra jsonb;candidate jsonb; BEGIN
 r:=c||jsonb_build_object('type','refund','baseVersion','1','opId',gen_random_uuid(),'payload',jsonb_build_object('purchaseEntryId',p,'destinationAccountId','10000000-0000-4000-8000-000000000016','refundEntryId','10000000-0000-4000-8000-000000000502','debitLineId',gen_random_uuid(),'creditLineId',gen_random_uuid(),'currency','MXN','amountCents','30000','economicDate','2026-12-02','items','[]'::jsonb));
 PERFORM public.apply_cloud_refund(r);
 rev:=r||jsonb_build_object('type','reverse_refund','baseVersion','2','opId',gen_random_uuid(),'payload',jsonb_build_object('entryId',gen_random_uuid(),'originalEntryId',r->'payload'->>'refundEntryId','reason','Abono cancelado','lines',jsonb_build_array(jsonb_build_object('originalLineId',r->'payload'->>'debitLineId','reversalLineId',gen_random_uuid()),jsonb_build_object('originalLineId',r->'payload'->>'creditLineId','reversalLineId',gen_random_uuid()))));
 PERFORM public.apply_refund_reversal(rev);
 r2:=r||jsonb_build_object('baseVersion','3','opId',gen_random_uuid(),'payload',r->'payload'||jsonb_build_object('refundEntryId','10000000-0000-4000-8000-000000000503','debitLineId',gen_random_uuid(),'creditLineId',gen_random_uuid(),'amountCents','40000'));
 PERFORM public.apply_cloud_refund(r2);
 before_book:=pg_temp.historical_book_snapshot(w,p);
 -- Two live refunds individually fit the same item but jointly exceed it.
 -- Roll back the additional credit along with the rejected historical migration.
 BEGIN
  extra:=r2||jsonb_build_object('baseVersion','4','opId',gen_random_uuid(),'payload',r2->'payload'||jsonb_build_object('refundEntryId',gen_random_uuid(),'debitLineId',gen_random_uuid(),'creditLineId',gen_random_uuid(),'amountCents','40000'));
  PERFORM public.apply_cloud_refund(extra);
  candidate:=jsonb_set(jsonb_set(c,'{baseVersion}','"5"'),'{payload,refunds}',(c->'payload'->'refunds')||jsonb_build_array(jsonb_build_object('refundEntryId',extra->'payload'->>'refundEntryId','items','[{"itemId":"material-a","amountCents":"40000"}]'::jsonb)));
  PERFORM public.apply_historical_refund_detail(candidate);
  RAISE EXCEPTION 'Aggregate cap accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Devoluciones vigentes exceden artículo.' THEN RAISE; END IF; END;
 BEGIN
  PERFORM public.apply_historical_refund_detail(jsonb_set(c,'{payload,items,0,description}','" Material A"'));
  RAISE EXCEPTION 'Noncanonical description accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Artículo inválido.' THEN RAISE; END IF; END;
 BEGIN
  PERFORM public.apply_historical_refund_detail(jsonb_set(c,'{baseVersion}','"3"'));
  RAISE EXCEPTION 'Stale accepted';
 EXCEPTION WHEN serialization_failure THEN NULL; END;
 BEGIN
  PERFORM public.apply_historical_refund_detail(jsonb_set(c,'{payload,refunds}',jsonb_build_array(c->'payload'->'refunds'->0)));
  RAISE EXCEPTION 'Missing reversed history accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Distribuye todas las devoluciones históricas.' THEN RAISE; END IF; END;
 BEGIN
  PERFORM public.apply_historical_refund_detail(jsonb_set(c,'{payload,refunds,1,items,0,amountCents}','"39999"'));
  RAISE EXCEPTION 'Mismatched allocation accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Distribución no cuadra con devolución.' THEN RAISE; END IF; END;
 IF pg_temp.historical_book_snapshot(w,p) IS DISTINCT FROM before_book THEN RAISE EXCEPTION 'Failed migration changed original financial history'; END IF;
 reply:=public.apply_historical_refund_detail(c);
 IF pg_temp.historical_book_snapshot(w,p) IS DISTINCT FROM before_book THEN RAISE EXCEPTION 'Successful migration changed original financial history'; END IF;
 IF reply->>'idempotent' IS DISTINCT FROM 'false' OR reply->>'purchaseRevision' IS DISTINCT FROM '5' THEN RAISE EXCEPTION 'Receipt mismatch'; END IF;
 ev:=public.read_itemized_refund_evidence(w,p);
 IF ev->>'remainingCents' IS DISTINCT FROM '80000' OR ev#>>'{items,0,remainingCents}' IS DISTINCT FROM '30000' OR jsonb_array_length(ev->'refunds')<>2 THEN RAISE EXCEPTION 'Historical evidence mismatch'; END IF;
 r2:=r2||jsonb_build_object('baseVersion','5','opId',gen_random_uuid(),'payload',r2->'payload'||jsonb_build_object('refundEntryId',gen_random_uuid(),'debitLineId',gen_random_uuid(),'creditLineId',gen_random_uuid(),'amountCents','30000','items','[{"itemId":"material-a","amountCents":"30000"}]'::jsonb));
 PERFORM public.apply_cloud_refund(r2);
 reply:=public.apply_historical_refund_detail(c);
 IF reply->>'idempotent' IS DISTINCT FROM 'true' OR reply->>'purchaseRevision' IS DISTINCT FROM '5' THEN RAISE EXCEPTION 'Historical retry changed'; END IF;
 BEGIN
  PERFORM public.apply_historical_refund_detail(jsonb_set(c,'{payload,items,0,description}','"Otro"'));
  RAISE EXCEPTION 'Changed retry accepted';
 EXCEPTION WHEN unique_violation THEN NULL; END;
 PERFORM set_config('request.jwt.claim.sub','ffffffff-2222-4222-8222-ffffffffffff',true);
 BEGIN
  PERFORM public.apply_historical_refund_detail(c);
  RAISE EXCEPTION 'Foreign actor accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
DO $$ DECLARE w uuid:='10000000-0000-4000-8000-000000000001'; BEGIN
 IF (SELECT count(*) FROM public.journal_entries WHERE workspace_id=w)<>5
 OR (SELECT count(*) FROM public.journal_lines WHERE workspace_id=w)<>10
 OR (SELECT count(*) FROM public.sync_operations WHERE workspace_id=w)<>7
 OR (SELECT count(*) FROM public.historical_detail_receipts WHERE workspace_id=w)<>1
 OR (SELECT count(*) FROM public.commercial_refund_items WHERE workspace_id=w)<>3
 OR (SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id=w AND account_id='10000000-0000-4000-8000-000000000012')<>50000
 OR EXISTS(SELECT 1 FROM public.journal_lines WHERE workspace_id=w GROUP BY entry_id,currency HAVING sum(signed_cents)<>0) THEN RAISE EXCEPTION 'Historical migration ledger mismatch'; END IF;
END $$;
ROLLBACK;
\echo PASS NUBE-02-C1e: all historical credits including reversed, rollback, caps, receipt and no extra postings
