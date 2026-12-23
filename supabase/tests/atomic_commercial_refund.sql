BEGIN;
INSERT INTO auth.users(id,email) VALUES('aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa','a@kuenta.test'),('bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb','b@kuenta.test');
CREATE TEMP TABLE refund_ctx(ws uuid,bank uuid,expense_acc uuid,purchase uuid);
GRANT SELECT ON refund_ctx TO authenticated;
DO $$ BEGIN
 IF has_function_privilege('authenticated','public.apply_ledger_command(uuid,uuid,text,date,text,jsonb,uuid,text,uuid,bigint)','EXECUTE')
 OR has_function_privilege('authenticated','public.post_commercial_refund(uuid,uuid,uuid,uuid,text,date,jsonb)','EXECUTE') THEN RAISE EXCEPTION 'Unreviewed RPC exposed'; END IF;
END $$;
-- Privileged fixture creates a known original purchase; client cannot call core.
SELECT set_config('request.jwt.claim.sub','aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa',true);
DO $$
DECLARE w uuid; bank uuid; exp uuid; p uuid; result jsonb;
BEGIN
 w:=public.create_workspace_with_owner('Familia','familiar');
 INSERT INTO public.accounts(workspace_id,name,kind) VALUES(w,'Banco','debito') RETURNING id INTO bank;
 SELECT id INTO exp FROM public.accounts WHERE workspace_id=w AND kind='gasto';
 result:=public.apply_ledger_command(w,gen_random_uuid(),'expense','2026-12-01','Compra',
 jsonb_build_array(jsonb_build_object('account_id',exp,'signed_cents','120000','currency','MXN'),jsonb_build_object('account_id',bank,'signed_cents','-120000','currency','MXN')));
 p:=(result->>'entry_id')::uuid;
 PERFORM public.attach_expense_detail(w,p,'[{"id":"a","description":"A","quantity":"1","unit":"pza","grossCents":"70000","discountCents":"0","taxCents":"0","netCents":"70000"},{"id":"b","description":"B","quantity":"1","unit":"pza","grossCents":"50000","discountCents":"0","taxCents":"0","netCents":"50000"}]');
 INSERT INTO public.workspace_members(workspace_id,user_id,role) VALUES(w,'bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb','owner');
 INSERT INTO refund_ctx VALUES(w,bank,exp,p);
END $$;
GRANT EXECUTE ON FUNCTION public.post_commercial_refund(uuid,uuid,uuid,uuid,text,date,jsonb) TO authenticated;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb',true);
DO $$
DECLARE c refund_ctx%ROWTYPE; op uuid:=gen_random_uuid(); failed_op uuid:=gen_random_uuid(); reply jsonb; rid uuid; original_count bigint; feed_count bigint; audit_count bigint;
BEGIN
 SELECT * INTO c FROM refund_ctx;
 SELECT count(*) INTO original_count FROM public.journal_entries WHERE workspace_id=c.ws;
 SELECT count(*) INTO feed_count FROM public.change_feed WHERE workspace_id=c.ws;
 SELECT count(*) INTO audit_count FROM public.audit_events WHERE workspace_id=c.ws;
 BEGIN
  PERFORM public.post_commercial_refund(c.ws,failed_op,c.purchase,c.bank,'30000','2026-12-02','[{"itemId":"a","amountCents":"29999"}]');
  RAISE EXCEPTION 'Accepted incomplete refund';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Distribución no cuadra con devolución.' THEN RAISE; END IF; END;
 IF (SELECT count(*) FROM public.journal_entries WHERE workspace_id=c.ws)<>original_count OR
 (SELECT count(*) FROM public.change_feed WHERE workspace_id=c.ws)<>feed_count OR
 (SELECT count(*) FROM public.audit_events WHERE workspace_id=c.ws)<>audit_count OR
 EXISTS(SELECT 1 FROM public.sync_operations WHERE workspace_id=c.ws AND op_id=failed_op) THEN RAISE EXCEPTION 'Failed atomic command persisted'; END IF;
 reply:=public.post_commercial_refund(c.ws,op,c.purchase,c.bank,'30000','2026-12-02','[{"itemId":"a","amountCents":"30000"}]');
 rid:=(reply->>'entry_id')::uuid;
 IF reply->>'idempotent' IS DISTINCT FROM 'false' OR reply->>'amountCents' IS DISTINCT FROM '30000' THEN RAISE EXCEPTION 'First command failed'; END IF;
 reply:=public.post_commercial_refund(c.ws,op,c.purchase,c.bank,'30000','2026-12-02','[{"itemId":"a","amountCents":"30000"}]');
 IF reply->>'idempotent' IS DISTINCT FROM 'true' OR (reply->>'entry_id')::uuid IS DISTINCT FROM rid THEN RAISE EXCEPTION 'Exact retry failed'; END IF;
 BEGIN
  PERFORM public.post_commercial_refund(c.ws,op,c.purchase,c.bank,'30000','2026-12-02','[{"itemId":"b","amountCents":"30000"}]');
  RAISE EXCEPTION 'Different item payload reused op';
 EXCEPTION WHEN unique_violation THEN IF SQLERRM<>'Conflicto de op_id de devolución.' THEN RAISE; END IF; END;
 BEGIN
  PERFORM public.post_commercial_refund(c.ws,gen_random_uuid(),c.purchase,c.bank,'40001','2026-12-02','[{"itemId":"a","amountCents":"40001"}]');
  RAISE EXCEPTION 'Exceeded item cap';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Devolución excede artículo.' THEN RAISE; END IF; END;
 IF (SELECT count(*) FROM public.journal_entries WHERE workspace_id=c.ws)<>2 OR (SELECT count(*) FROM public.sync_operations WHERE workspace_id=c.ws)<>2 THEN RAISE EXCEPTION 'Retry/collision duplicated posting'; END IF;
 IF (SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id=c.ws AND account_id=c.expense_acc)<>90000 THEN RAISE EXCEPTION 'Incorrect net spend'; END IF;
 PERFORM set_config('request.jwt.claim.sub','aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa',true);
 BEGIN
  PERFORM public.post_commercial_refund(c.ws,op,c.purchase,c.bank,'30000','2026-12-02','[{"itemId":"a","amountCents":"30000"}]');
  RAISE EXCEPTION 'Actor collision accepted';
 EXCEPTION WHEN unique_violation THEN IF SQLERRM<>'Conflicto de op_id de devolución.' THEN RAISE; END IF; END;
 BEGIN
  PERFORM public.apply_ledger_command(c.ws,gen_random_uuid(),'refund','2026-12-02','Bypass','[]');
  RAISE EXCEPTION 'Direct core route permitted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
DO $$ DECLARE c refund_ctx%ROWTYPE; BEGIN
 SELECT * INTO c FROM refund_ctx;
 IF (SELECT count(*) FROM public.atomic_refund_commands WHERE workspace_id=c.ws)<>1
 OR (SELECT count(*) FROM public.commercial_refund_links WHERE workspace_id=c.ws)<>1
 OR (SELECT count(*) FROM public.commercial_refund_items WHERE workspace_id=c.ws)<>1
 OR NOT EXISTS(SELECT 1 FROM public.atomic_refund_commands a JOIN public.commercial_refund_links l ON l.workspace_id=a.workspace_id AND l.refund_entry_id=a.refund_entry_id WHERE a.workspace_id=c.ws AND a.actor_user_id='bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb' AND l.purchase_entry_id=c.purchase AND l.actor_user_id=a.actor_user_id AND l.amount_cents=30000) THEN RAISE EXCEPTION 'Atomic evidence or actor missing'; END IF;
END $$;
ROLLBACK;
DO $$ BEGIN
 IF has_function_privilege('authenticated','public.post_commercial_refund(uuid,uuid,uuid,uuid,text,date,jsonb)','EXECUTE') THEN RAISE EXCEPTION 'Temporary grant persisted'; END IF;
END $$;
\echo PASS NUBE-01-K: atomic refund rollback, exact retry, payload and actor collision, item cap and closed core
