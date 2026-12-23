BEGIN;
INSERT INTO auth.users(id,email) VALUES('eeeeeeee-1111-4111-8111-eeeeeeeeeeee','ledger-a@kuenta.test'),('ffffffff-2222-4222-8222-ffffffffffff','ledger-b@kuenta.test');
INSERT INTO public.user_devices(id,user_id,device_label,platform) VALUES('10000000-0000-4000-8000-000000000002','eeeeeeee-1111-4111-8111-eeeeeeeeeeee','A','web');
SELECT set_config('request.jwt.claim.sub','eeeeeeee-1111-4111-8111-eeeeeeeeeeee',true);
SELECT public.apply_workspace_bootstrap($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","opId":"10000000-0000-4000-8000-000000000003","baseVersion":"0","createdAt":"2026-12-22T12:00:00.000Z","type":"create_workspace","payload":{"name":"Familia","ownerName":"David","kind":"familiar","currency":"MXN","timezone":"America/Mexico_City","accounts":{"patrimonio":{"id":"10000000-0000-4000-8000-000000000010","createdAt":"2026-12-22T12:00:00.000Z"},"ingreso":{"id":"10000000-0000-4000-8000-000000000011","createdAt":"2026-12-22T12:00:00.000Z"},"gasto":{"id":"10000000-0000-4000-8000-000000000012","createdAt":"2026-12-22T12:00:00.000Z"},"financiamiento_externo":{"id":"10000000-0000-4000-8000-000000000013","createdAt":"2026-12-22T12:00:00.000Z"},"cuenta_por_cobrar":{"id":"10000000-0000-4000-8000-000000000014","createdAt":"2026-12-22T12:00:00.000Z"},"efectivo":{"id":"10000000-0000-4000-8000-000000000015","createdAt":"2026-12-22T12:00:00.000Z"},"debito":{"id":"10000000-0000-4000-8000-000000000016","createdAt":"2026-12-22T12:00:00.000Z"}}}}$f$::jsonb);
CREATE TEMP TABLE ord_ctx(w uuid,d uuid,bank uuid,cash uuid,card uuid,category uuid);
GRANT SELECT ON ord_ctx TO authenticated;
DO $$ DECLARE w uuid:='10000000-0000-4000-8000-000000000001'; ca uuid; cat uuid; BEGIN
 INSERT INTO public.accounts(workspace_id,name,kind) VALUES(w,'Tarjeta','tarjeta_credito') RETURNING id INTO ca;
 INSERT INTO public.categories(workspace_id,name,flow) VALUES(w,'Súper','expense') RETURNING id INTO cat;
 INSERT INTO ord_ctx VALUES(w,'10000000-0000-4000-8000-000000000002','10000000-0000-4000-8000-000000000016','10000000-0000-4000-8000-000000000015',ca,cat);
END $$;
GRANT EXECUTE ON FUNCTION public.apply_ordinary_ledger(jsonb) TO authenticated;
SET LOCAL ROLE authenticated;
DO $$ DECLARE x ord_ctx%ROWTYPE; c jsonb; cmd jsonb; res jsonb; i int; t text; src uuid; dst uuid; amount text; fee text; feeid uuid; cat uuid; BEGIN
 SELECT * INTO x FROM ord_ctx;
 FOR i IN 1..4 LOOP
  t:=(ARRAY['income','expense','transfer','card_payment'])[i];
  src:=CASE i WHEN 1 THEN NULL WHEN 2 THEN x.card ELSE x.bank END;
  dst:=CASE i WHEN 1 THEN x.bank WHEN 2 THEN NULL WHEN 3 THEN x.cash ELSE x.card END;
  amount:=(ARRAY['1000000','120000','200000','120000'])[i];
  fee:=CASE i WHEN 3 THEN '1000' ELSE '0' END;feeid:=CASE i WHEN 3 THEN gen_random_uuid() ELSE NULL END;cat:=CASE i WHEN 2 THEN x.category ELSE NULL END;
  c:=jsonb_build_object('protocolVersion',1,'sourceSchemaVersion',32,'workspaceId',x.w,'deviceId',x.d,'opId',gen_random_uuid(),'baseVersion','0','createdAt','2026-12-01T12:00:00.000Z','type',t,'payload',jsonb_build_object('entryId',gen_random_uuid(),'debitLineId',gen_random_uuid(),'creditLineId',gen_random_uuid(),'feeLineId',feeid,'currency','MXN','amountCents',amount,'feeCents',fee,'economicDate','2026-12-01','description','Prueba','merchant',NULL,'notes',NULL,'tags','["prueba"]'::jsonb,'categoryId',cat,'fromAccountId',src,'toAccountId',dst));
  res:=public.apply_ordinary_ledger(c);
  IF res->>'entryId' IS DISTINCT FROM c->'payload'->>'entryId' OR res->>'idempotent' IS DISTINCT FROM 'false' THEN RAISE EXCEPTION 'Wrong receipt'; END IF;
  IF public.apply_ordinary_ledger(c)->>'idempotent' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'Replay failed'; END IF;
 END LOOP;
 BEGIN
  PERFORM public.apply_ordinary_ledger(jsonb_set(c,'{payload,description}','"Otro"'));
  RAISE EXCEPTION 'Changed retry accepted';
 EXCEPTION WHEN unique_violation THEN NULL; END;
 cmd:=jsonb_set(jsonb_set(c,'{opId}',to_jsonb(gen_random_uuid())),'{payload,toAccountId}',to_jsonb(x.bank));
 BEGIN
  PERFORM public.apply_ordinary_ledger(cmd);
  RAISE EXCEPTION 'Same account accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Cuentas incompatibles.' THEN RAISE; END IF; END;
 PERFORM set_config('request.jwt.claim.sub','ffffffff-2222-4222-8222-ffffffffffff',true);
 BEGIN
  PERFORM public.apply_ordinary_ledger(c);
  RAISE EXCEPTION 'Foreign actor accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
DO $$ DECLARE x ord_ctx%ROWTYPE; BEGIN
 SELECT * INTO x FROM ord_ctx;
 IF (SELECT count(*) FROM public.journal_entries WHERE workspace_id=x.w)<>4 OR (SELECT count(*) FROM public.journal_lines WHERE workspace_id=x.w)<>9
 OR (SELECT count(*) FROM public.ordinary_ledger_receipts WHERE workspace_id=x.w)<>4
 OR (SELECT sum(l.signed_cents) FROM public.journal_lines l JOIN public.accounts a ON a.workspace_id=l.workspace_id AND a.id=l.account_id WHERE l.workspace_id=x.w AND a.kind='gasto')<>121000
 OR (SELECT sum(l.signed_cents) FROM public.journal_lines l WHERE l.workspace_id=x.w AND l.account_id=x.card)<>0
 OR (SELECT sum(l.signed_cents) FROM public.journal_lines l WHERE l.workspace_id=x.w AND l.account_id=x.bank)<>679000
 OR (SELECT sum(l.signed_cents) FROM public.journal_lines l WHERE l.workspace_id=x.w AND l.account_id=x.cash)<>200000
 OR EXISTS(SELECT 1 FROM public.journal_lines WHERE workspace_id=x.w GROUP BY entry_id,currency HAVING sum(signed_cents)<>0) THEN RAISE EXCEPTION 'Ordinary ledger mismatch'; END IF;
END $$;
ROLLBACK;
\echo PASS NUBE-02-B3: income, credit purchase, transfer fee, card payment, exact balances, receipt and isolation
