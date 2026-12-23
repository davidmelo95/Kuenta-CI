BEGIN;
INSERT INTO auth.users(id,email) VALUES('eeeeeeee-1111-4111-8111-eeeeeeeeeeee','wire-a@kuenta.test'),('ffffffff-2222-4222-8222-ffffffffffff','wire-b@kuenta.test');
CREATE TEMP TABLE wire_ctx(ws uuid,bank uuid,expense uuid,purchase uuid,device uuid,other_device uuid,c jsonb);
GRANT SELECT ON wire_ctx TO authenticated;
SELECT set_config('request.jwt.claim.sub','eeeeeeee-1111-4111-8111-eeeeeeeeeeee',true);
DO $$
DECLARE w uuid; b uuid; e uuid; p uuid; d uuid; other uuid; cmd jsonb;
BEGIN
 w:=public.create_workspace_with_owner('Wire fixture','familiar');
 INSERT INTO public.workspace_members(workspace_id,user_id,role) VALUES(w,'ffffffff-2222-4222-8222-ffffffffffff','owner');
 INSERT INTO public.user_devices(user_id,device_label,platform) VALUES(auth.uid(),'A','web') RETURNING id INTO d;
 INSERT INTO public.user_devices(user_id,device_label,platform) VALUES('ffffffff-2222-4222-8222-ffffffffffff','B','web') RETURNING id INTO other;
 INSERT INTO public.accounts(workspace_id,name,kind) VALUES(w,'Banco','debito') RETURNING id INTO b;
 SELECT id INTO e FROM public.accounts WHERE workspace_id=w AND kind='gasto';
 p:=(public.apply_ledger_command(w,gen_random_uuid(),'expense','2026-01-01','Compra',jsonb_build_array(jsonb_build_object('account_id',e,'signed_cents','120000'),jsonb_build_object('account_id',b,'signed_cents','-120000')))->>'entry_id')::uuid;
 PERFORM public.attach_expense_detail(w,p,'[{"id":"a","description":"A","quantity":"1","unit":"pza","grossCents":"120000","discountCents":"0","taxCents":"0","netCents":"120000"}]');
 cmd:=jsonb_build_object('protocolVersion',1,'sourceSchemaVersion',32,'workspaceId',w,'deviceId',d,'opId',gen_random_uuid(),'baseVersion','2','createdAt','2026-01-02T12:00:00.000Z','type','refund',
 'payload',jsonb_build_object('purchaseEntryId',p,'destinationAccountId',b,'refundEntryId',gen_random_uuid(),'debitLineId',gen_random_uuid(),'creditLineId',gen_random_uuid(),'currency','MXN','amountCents','30000','economicDate','2026-01-02','items','[{"itemId":"a","amountCents":"30000"}]'::jsonb));
 INSERT INTO wire_ctx VALUES(w,b,e,p,d,other,cmd);
END $$;
DO $$ DECLARE c jsonb:=(SELECT wire_ctx.c FROM wire_ctx); bad jsonb; BEGIN
 PERFORM public.validate_refund_envelope(c);
 FOREACH bad IN ARRAY ARRAY[c||'{"actorUserId":"fake"}',c||'{"protocolVersion":2}',c||'{"baseVersion":1}',
 jsonb_set(c,'{payload,amountCents}','30000'),jsonb_set(c,'{payload,economicDate}','"2026-02-29"'),
 jsonb_set(c,'{payload,items}','[{"itemId":"a","amountCents":"29999"}]')] LOOP
  BEGIN
   PERFORM public.validate_refund_envelope(bad);
   RAISE EXCEPTION 'Invalid envelope accepted';
  EXCEPTION WHEN OTHERS THEN IF SQLERRM='Invalid envelope accepted' THEN RAISE; END IF; END;
 END LOOP;
END $$;
GRANT EXECUTE ON FUNCTION public.apply_cloud_refund(jsonb) TO authenticated;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','eeeeeeee-1111-4111-8111-eeeeeeeeeeee',true);
DO $$
DECLARE x wire_ctx%ROWTYPE; reply jsonb; stale jsonb;
BEGIN
 SELECT * INTO x FROM wire_ctx;
 BEGIN
  PERFORM public.apply_cloud_refund(jsonb_set(x.c,'{deviceId}',to_jsonb(x.other_device)));
  RAISE EXCEPTION 'Foreign device accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN
  PERFORM public.apply_cloud_refund(jsonb_set(x.c,'{baseVersion}','"1"'));
  RAISE EXCEPTION 'Stale version accepted';
 EXCEPTION WHEN serialization_failure THEN NULL; END;
 reply:=public.apply_cloud_refund(x.c);
 IF reply->>'idempotent' IS DISTINCT FROM 'false' OR reply->>'entryId' IS DISTINCT FROM x.c->'payload'->>'refundEntryId' OR reply->>'purchaseRevision' IS DISTINCT FROM '3' THEN RAISE EXCEPTION 'Receipt mismatch'; END IF;
 reply:=public.apply_cloud_refund(x.c);
 IF reply->>'idempotent' IS DISTINCT FROM 'true' OR reply->>'purchaseRevision' IS DISTINCT FROM '3' THEN RAISE EXCEPTION 'Retry mismatch'; END IF;
 BEGIN
  PERFORM public.apply_cloud_refund(jsonb_set(x.c,'{createdAt}','"2026-01-02T12:01:00.000Z"'));
  RAISE EXCEPTION 'Modified envelope accepted';
 EXCEPTION WHEN unique_violation THEN NULL; END;
 stale:=jsonb_set(jsonb_set(jsonb_set(jsonb_set(x.c,'{opId}',to_jsonb(gen_random_uuid())),'{payload,refundEntryId}',to_jsonb(gen_random_uuid())),'{payload,debitLineId}',to_jsonb(gen_random_uuid())),'{payload,creditLineId}',to_jsonb(gen_random_uuid()));
 BEGIN
  PERFORM public.apply_cloud_refund(stale);
  RAISE EXCEPTION 'New command with stale purchase accepted';
 EXCEPTION WHEN serialization_failure THEN NULL; END;
END $$;
RESET ROLE;
DO $$ DECLARE x wire_ctx%ROWTYPE; BEGIN
 SELECT * INTO x FROM wire_ctx;
 IF (SELECT count(*) FROM public.journal_entries WHERE workspace_id=x.ws)<>2 OR (SELECT count(*) FROM public.sync_operations WHERE workspace_id=x.ws)<>2
 OR (SELECT count(*) FROM public.cloud_command_receipts WHERE workspace_id=x.ws)<>1
 OR (SELECT sum(signed_cents) FROM public.journal_lines WHERE workspace_id=x.ws AND account_id=x.expense)<>90000
 OR NOT EXISTS(SELECT 1 FROM public.journal_lines WHERE id=(x.c->'payload'->>'debitLineId')::uuid AND account_id=x.bank AND signed_cents=30000)
 OR NOT EXISTS(SELECT 1 FROM public.journal_lines WHERE id=(x.c->'payload'->>'creditLineId')::uuid AND account_id=x.expense AND signed_cents=-30000)
 THEN RAISE EXCEPTION 'Origin IDs, ledger or receipt mismatch'; END IF;
 UPDATE public.user_devices SET revoked_at=now() WHERE id=x.device;
END $$;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','eeeeeeee-1111-4111-8111-eeeeeeeeeeee',true);
DO $$ BEGIN
 BEGIN
  PERFORM public.apply_cloud_refund((SELECT c FROM wire_ctx));
  RAISE EXCEPTION 'Revoked device replay accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
ROLLBACK;
\echo PASS NUBE-02-A2: strict envelope, device ownership/revocation, purchase CAS, original UUIDs, exact receipt and replay
