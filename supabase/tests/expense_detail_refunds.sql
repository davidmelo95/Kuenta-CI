BEGIN;
INSERT INTO auth.users(id,email) VALUES('aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa','a@kuenta.test'),('bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb','b@kuenta.test');
DO $$ BEGIN
 IF has_function_privilege('authenticated','public.attach_expense_detail(uuid,uuid,jsonb)','EXECUTE') OR has_function_privilege('authenticated','public.link_commercial_refund(uuid,uuid,uuid,jsonb)','EXECUTE') THEN RAISE EXCEPTION 'Staged RPC exposed'; END IF;
END $$;
GRANT EXECUTE ON FUNCTION public.attach_expense_detail(uuid,uuid,jsonb),public.link_commercial_refund(uuid,uuid,uuid,jsonb) TO authenticated;
GRANT SELECT ON public.expense_detail_headers,public.expense_detail_items,public.commercial_refund_links,public.commercial_refund_items TO authenticated;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa',true);
DO $$
DECLARE w uuid; bank uuid; exp uuid; p uuid; r uuid; r2 uuid; result jsonb; lines jsonb; reverse_lines jsonb;
BEGIN
 w:=public.create_workspace_with_owner('Familia','familiar');
 INSERT INTO public.accounts(workspace_id,name,kind) VALUES(w,'Banco','debito') RETURNING id INTO bank;
 SELECT id INTO exp FROM public.accounts WHERE workspace_id=w AND kind='gasto';
 lines:=jsonb_build_array(jsonb_build_object('account_id',exp,'signed_cents','120000','currency','MXN'),jsonb_build_object('account_id',bank,'signed_cents','-120000','currency','MXN'));
 reverse_lines:=jsonb_build_array(jsonb_build_object('account_id',exp,'signed_cents','-120000','currency','MXN'),jsonb_build_object('account_id',bank,'signed_cents','120000','currency','MXN'));
 result:=public.apply_ledger_command(w,gen_random_uuid(),'expense','2027-01-10','Compra',lines);p:=(result->>'entry_id')::uuid;
 BEGIN
  PERFORM public.attach_expense_detail(w,p,'[{"id":"a","description":"A","quantity":"1","unit":"pza","grossCents":"1","discountCents":"0","taxCents":"0","netCents":"1"}]');
  RAISE EXCEPTION 'Accepted mismatched detail';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Desglose no cuadra con gasto.' THEN RAISE; END IF; END;
 IF EXISTS(SELECT 1 FROM public.expense_detail_headers WHERE entry_id=p) THEN RAISE EXCEPTION 'Failed detail persisted'; END IF;
 PERFORM public.attach_expense_detail(w,p,'[{"id":"a","description":"A","quantity":"1.25","unit":"kg","grossCents":"70000","discountCents":"5000","taxCents":"5000","netCents":"70000"},{"id":"b","description":"B","quantity":"2","unit":"pza","grossCents":"50000","discountCents":"0","taxCents":"0","netCents":"50000"}]');
 result:=public.apply_ledger_command(w,gen_random_uuid(),'refund','2027-01-11','Devolución',jsonb_build_array(jsonb_build_object('account_id',exp,'signed_cents','-30000','currency','MXN'),jsonb_build_object('account_id',bank,'signed_cents','30000','currency','MXN')));r:=(result->>'entry_id')::uuid;
 BEGIN
  PERFORM public.link_commercial_refund(w,p,r,'[{"itemId":"a","amountCents":"29999"}]');
  RAISE EXCEPTION 'Accepted mismatched refund detail';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Distribución no cuadra con devolución.' THEN RAISE; END IF; END;
 PERFORM public.link_commercial_refund(w,p,r,'[{"itemId":"a","amountCents":"30000"}]');
 BEGIN
  PERFORM public.link_commercial_refund(w,p,r,'[{"itemId":"a","amountCents":"30000"}]');
  RAISE EXCEPTION 'Duplicate refund link';
 EXCEPTION WHEN unique_violation THEN NULL; END;
 BEGIN
  PERFORM public.apply_ledger_command(w,gen_random_uuid(),'refund','2027-01-12','Reversión',reverse_lines,NULL,NULL,p);
  RAISE EXCEPTION 'Original reversed with live refund';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Revierta primero las devoluciones comerciales vigentes.' THEN RAISE; END IF; END;
 BEGIN
  result:=public.apply_ledger_command(w,gen_random_uuid(),'refund','2027-01-12','Exceso artículo',jsonb_build_array(jsonb_build_object('account_id',exp,'signed_cents','-40001','currency','MXN'),jsonb_build_object('account_id',bank,'signed_cents','40001','currency','MXN')));r2:=(result->>'entry_id')::uuid;
  PERFORM public.link_commercial_refund(w,p,r2,'[{"itemId":"a","amountCents":"40001"}]');
  RAISE EXCEPTION 'Accepted excessive item refund';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Devolución excede artículo.' THEN RAISE; END IF; END;
 IF (SELECT count(*) FROM public.journal_entries WHERE workspace_id=w)<>2 OR (SELECT count(*) FROM public.commercial_refund_links WHERE workspace_id=w)<>1 OR (SELECT sum(net_cents) FROM public.expense_detail_items WHERE workspace_id=w)<>120000 THEN RAISE EXCEPTION 'Ledger or evidence mismatch'; END IF;
 IF (SELECT sum(l.signed_cents) FROM public.journal_lines l WHERE l.workspace_id=w AND l.account_id=exp)<>90000 THEN RAISE EXCEPTION 'Net spend incorrect'; END IF;
 IF EXISTS(SELECT 1 FROM public.commercial_refund_links WHERE actor_user_id<>auth.uid()) THEN RAISE EXCEPTION 'Actor mismatch'; END IF;
 PERFORM set_config('request.jwt.claim.sub','bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb',true);
 IF EXISTS(SELECT 1 FROM public.expense_detail_items) OR EXISTS(SELECT 1 FROM public.commercial_refund_links) THEN RAISE EXCEPTION 'Outsider reads detail'; END IF;
END $$;
RESET ROLE;
ROLLBACK;
DO $$ BEGIN IF has_function_privilege('authenticated','public.link_commercial_refund(uuid,uuid,uuid,jsonb)','EXECUTE') THEN RAISE EXCEPTION 'Temporary grant persisted'; END IF; END $$;
\echo PASS NUBE-01-J: item totals, commercial refund evidence, cumulative caps, reversal guard and no duplicate postings
