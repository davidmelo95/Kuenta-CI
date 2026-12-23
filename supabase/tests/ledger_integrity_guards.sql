-- NUBE-01-C: independent owners, exact retries, per-currency balance,
-- inverse postings and attribution. Disposable fixture; never real data.
BEGIN;
INSERT INTO auth.users(id,email) VALUES
 ('aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa','owner_a@kuenta.test'),
 ('bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb','owner_b@kuenta.test');
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa',true);
DO $$
DECLARE
 ws uuid;
 bank uuid;
 expense_acc uuid;
 usd_bank uuid;
 op uuid:=gen_random_uuid();
 first_id uuid;
 reverse_id uuid;
 lines jsonb;
 inverse_lines jsonb;
 reply jsonb;
 cnt bigint;
BEGIN
 ws:=public.create_workspace_with_owner('Familia sintética','familiar','MXN','America/Mexico_City');
 INSERT INTO public.workspace_members(workspace_id,user_id,role,status)
 VALUES(ws,'bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb','owner','active');
 INSERT INTO public.accounts(workspace_id,name,kind,currency) VALUES(ws,'Banco','debito','MXN') RETURNING id INTO bank;
 INSERT INTO public.accounts(workspace_id,name,kind,currency) VALUES(ws,'Banco USD','banco','USD') RETURNING id INTO usd_bank;
 SELECT id INTO STRICT expense_acc FROM public.accounts WHERE workspace_id=ws AND kind='gasto';
 lines:=jsonb_build_array(jsonb_build_object('account_id',expense_acc,'signed_cents','120000','currency','MXN'),
                          jsonb_build_object('account_id',bank,'signed_cents','-120000','currency','MXN'));
 reply:=public.apply_ledger_command(ws,op,'expense',CURRENT_DATE,'Compra sintética',lines);
 first_id:=(reply->>'entry_id')::uuid;
 IF reply->>'idempotent' IS DISTINCT FROM 'false' OR first_id IS NULL THEN RAISE EXCEPTION 'First posting did not commit'; END IF;
 reply:=public.apply_ledger_command(ws,op,'expense',CURRENT_DATE,'Compra sintética',lines);
 IF reply->>'idempotent' IS DISTINCT FROM 'true' OR (reply->>'entry_id')::uuid IS DISTINCT FROM first_id THEN RAISE EXCEPTION 'Retry mismatch'; END IF;
 BEGIN
  PERFORM public.apply_ledger_command(ws,op,'expense',CURRENT_DATE,'Otro concepto',lines);
  RAISE EXCEPTION 'Different command reused op_id';
 EXCEPTION WHEN unique_violation THEN
  IF SQLERRM NOT LIKE 'Conflicto de op_id:%' THEN RAISE; END IF;
 END;
 PERFORM set_config('request.jwt.claim.sub','bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb',true);
 IF NOT public.is_workspace_member(ws,ARRAY['owner']) THEN RAISE EXCEPTION 'Second owner not authorized'; END IF;
 BEGIN
  PERFORM public.apply_ledger_command(ws,op,'expense',CURRENT_DATE,'Compra sintética',lines);
  RAISE EXCEPTION 'Different actor reused op_id';
 EXCEPTION WHEN unique_violation THEN
  IF SQLERRM NOT LIKE 'Conflicto de op_id:%' THEN RAISE; END IF;
 END;
 BEGIN
  PERFORM public.apply_ledger_command(ws,gen_random_uuid(),'transfer',CURRENT_DATE,'Monedas mezcladas',
   jsonb_build_array(jsonb_build_object('account_id',expense_acc,'signed_cents','100','currency','MXN'),
                     jsonb_build_object('account_id',usd_bank,'signed_cents','-100','currency','USD')));
  RAISE EXCEPTION 'Accepted cross-currency imbalance';
 EXCEPTION WHEN raise_exception THEN
  IF SQLERRM NOT LIKE 'Asiento desequilibrado por moneda;%' THEN RAISE; END IF;
 END;
 BEGIN
  PERFORM public.apply_ledger_command(ws,gen_random_uuid(),'refund',CURRENT_DATE,'Reversión incorrecta',
   jsonb_build_array(jsonb_build_object('account_id',expense_acc,'signed_cents','-100','currency','MXN'),
                     jsonb_build_object('account_id',bank,'signed_cents','100','currency','MXN')),NULL,NULL,first_id);
  RAISE EXCEPTION 'Accepted wrong reversal';
 EXCEPTION WHEN raise_exception THEN
  IF SQLERRM NOT LIKE 'La reversión debe reproducir exactamente%' THEN RAISE; END IF;
 END;
 SELECT count(*) INTO cnt FROM public.journal_entries WHERE workspace_id=ws;
 IF cnt<>1 OR NOT EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=ws AND id=first_id AND status='posted' AND actor_user_id='aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa') THEN RAISE EXCEPTION 'Rejected requests changed ledger or actor'; END IF;
 IF (SELECT count(*) FROM public.sync_operations WHERE workspace_id=ws)<>1 THEN RAISE EXCEPTION 'Rejected requests changed operation history'; END IF;
 inverse_lines:=jsonb_build_array(jsonb_build_object('account_id',bank,'signed_cents','120000','currency','MXN'),
                          jsonb_build_object('account_id',expense_acc,'signed_cents','-120000','currency','MXN'));
 reply:=public.apply_ledger_command(ws,gen_random_uuid(),'refund',CURRENT_DATE,'Reversión correcta',inverse_lines,NULL,NULL,first_id);
 reverse_id:=(reply->>'entry_id')::uuid;
 IF NOT EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=ws AND id=reverse_id AND reversed_entry_id=first_id AND actor_user_id='bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb') THEN RAISE EXCEPTION 'Second owner attribution missing'; END IF;
 IF (SELECT count(*) FROM public.journal_entries WHERE workspace_id=ws)<>2 OR EXISTS(SELECT account_id,currency FROM public.journal_lines WHERE workspace_id=ws GROUP BY account_id,currency HAVING sum(signed_cents)<>0) THEN RAISE EXCEPTION 'Reversal did not restore exact account balances'; END IF;
 IF (SELECT count(*) FROM public.audit_events WHERE workspace_id=ws AND ((event_type='ledger_entry_created' AND actor_user_id='aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa') OR (event_type='ledger_entry_reversed' AND actor_user_id='bbbbbbbb-2222-4222-8222-bbbbbbbbbbbb')))<>2 THEN RAISE EXCEPTION 'Actor audit missing'; END IF;
 -- RLS must prevent even a coowner forging or deleting audit events.
 BEGIN
  INSERT INTO public.audit_events(workspace_id,actor_user_id,event_type) VALUES(ws,'aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa','forged');
  RAISE EXCEPTION 'Coowner forged audit';
 EXCEPTION WHEN insufficient_privilege THEN NULL;
 END;
 DELETE FROM public.audit_events WHERE workspace_id=ws;
 GET DIAGNOSTICS cnt=ROW_COUNT;
 IF cnt<>0 THEN RAISE EXCEPTION 'Coowner deleted audit'; END IF;
 RAISE NOTICE 'PASS NUBE-01-C: equal owners, actor history, exact replay, collision rejection, currency separation, exact reversal and immutable audit';
END $$;
ROLLBACK;
