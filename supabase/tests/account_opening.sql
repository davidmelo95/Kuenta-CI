BEGIN;
INSERT INTO auth.users(id,email) VALUES('eeeeeeee-1111-4111-8111-eeeeeeeeeeee','account-a@kuenta.test'),('ffffffff-2222-4222-8222-ffffffffffff','account-b@kuenta.test');
INSERT INTO public.user_devices(id,user_id,device_label,platform) VALUES('10000000-0000-4000-8000-000000000002','eeeeeeee-1111-4111-8111-eeeeeeeeeeee','A','web');
SELECT set_config('request.jwt.claim.sub','eeeeeeee-1111-4111-8111-eeeeeeeeeeee',true);
SELECT public.apply_workspace_bootstrap($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","opId":"10000000-0000-4000-8000-000000000003","baseVersion":"0","createdAt":"2026-12-22T12:00:00.000Z","type":"create_workspace","payload":{"name":"Familia","ownerName":"David","kind":"familiar","currency":"MXN","timezone":"America/Mexico_City","accounts":{"patrimonio":{"id":"10000000-0000-4000-8000-000000000010","createdAt":"2026-12-22T12:00:00.000Z"},"ingreso":{"id":"10000000-0000-4000-8000-000000000011","createdAt":"2026-12-22T12:00:00.000Z"},"gasto":{"id":"10000000-0000-4000-8000-000000000012","createdAt":"2026-12-22T12:00:00.000Z"},"financiamiento_externo":{"id":"10000000-0000-4000-8000-000000000013","createdAt":"2026-12-22T12:00:00.000Z"},"cuenta_por_cobrar":{"id":"10000000-0000-4000-8000-000000000014","createdAt":"2026-12-22T12:00:00.000Z"},"efectivo":{"id":"10000000-0000-4000-8000-000000000015","createdAt":"2026-12-22T12:00:00.000Z"},"debito":{"id":"10000000-0000-4000-8000-000000000016","createdAt":"2026-12-22T12:00:00.000Z"}}}}$f$::jsonb);
CREATE TEMP TABLE ac_ctx(c jsonb);
INSERT INTO ac_ctx VALUES($f${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","opId":"10000000-0000-4000-8000-000000000021","baseVersion":"0","createdAt":"2026-12-01T12:00:00.000Z","type":"add_account","payload":{"accountId":"10000000-0000-4000-8000-000000000022","name":"Banco","kind":"debito","currency":"MXN","createdAt":"2026-12-01T12:00:00.000Z","last4":"1234","opening":{"id":"10000000-0000-4000-8000-000000000023","opId":"10000000-0000-4000-8000-000000000024","accountLineId":"10000000-0000-4000-8000-000000000025","equityLineId":"10000000-0000-4000-8000-000000000026","economicDate":"2026-12-01","createdAt":"2026-12-01T12:00:00.000Z","amountCents":"1000000"}}}$f$::jsonb);
GRANT SELECT ON ac_ctx TO authenticated;
GRANT EXECUTE ON FUNCTION public.apply_account_opening(jsonb) TO authenticated;
SET LOCAL ROLE authenticated;
DO $$ DECLARE c jsonb:=(SELECT ac_ctx.c FROM ac_ctx); reply jsonb; other jsonb; BEGIN
 reply:=public.apply_account_opening(c);
 IF reply->>'idempotent' IS DISTINCT FROM 'false' OR reply->>'openingEntryId' IS DISTINCT FROM c->'payload'->'opening'->>'id' THEN RAISE EXCEPTION 'Wrong receipt'; END IF;
 IF public.apply_account_opening(c)->>'idempotent' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'Replay failed'; END IF;
 BEGIN
  PERFORM public.apply_account_opening(jsonb_set(c,'{payload,opening,amountCents}','"999999"'));
  RAISE EXCEPTION 'Changed replay accepted';
 EXCEPTION WHEN unique_violation THEN NULL; END;
 other:=jsonb_set(jsonb_set(c,'{opId}',to_jsonb(gen_random_uuid())),'{payload,accountId}',to_jsonb(gen_random_uuid()));
 BEGIN
  PERFORM public.apply_account_opening(other);
  RAISE EXCEPTION 'Reused opening accepted';
 EXCEPTION WHEN unique_violation THEN NULL; END;
 other:=jsonb_set(jsonb_set(jsonb_set(other,'{payload,kind}','"tarjeta_credito"'),'{payload,opening,id}',to_jsonb(gen_random_uuid())),'{payload,opening,opId}',to_jsonb(gen_random_uuid()));
 other:=jsonb_set(jsonb_set(jsonb_set(other,'{payload,opening,accountLineId}',to_jsonb(gen_random_uuid())),'{payload,opening,equityLineId}',to_jsonb(gen_random_uuid())),'{payload,opening,amountCents}','"300000"');
 PERFORM public.apply_account_opening(other);
 other:=jsonb_set(jsonb_set(jsonb_set(other,'{opId}',to_jsonb(gen_random_uuid())),'{payload,accountId}',to_jsonb(gen_random_uuid())),'{payload,opening}','null');
 PERFORM public.apply_account_opening(other);
 PERFORM set_config('request.jwt.claim.sub','ffffffff-2222-4222-8222-ffffffffffff',true);
 BEGIN
  PERFORM public.apply_account_opening(c);
  RAISE EXCEPTION 'Foreign user accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
DO $$ DECLARE w uuid:='10000000-0000-4000-8000-000000000001'; BEGIN
 IF (SELECT count(*) FROM public.accounts WHERE workspace_id=w)<>10 OR (SELECT count(*) FROM public.account_creation_receipts WHERE workspace_id=w)<>3
 OR (SELECT count(*) FROM public.journal_entries WHERE workspace_id=w)<>2 OR (SELECT count(*) FROM public.sync_operations WHERE workspace_id=w)<>6
 OR EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=w AND operation_type<>'opening_balance')
 OR (SELECT sum(l.signed_cents) FROM public.journal_lines l JOIN public.accounts a ON a.workspace_id=l.workspace_id AND a.id=l.account_id WHERE l.workspace_id=w AND a.kind='patrimonio')<>-700000
 OR (SELECT signed_cents FROM public.journal_lines WHERE id='10000000-0000-4000-8000-000000000025')<>1000000
 OR (SELECT sum(l.signed_cents) FROM public.journal_lines l JOIN public.accounts a ON a.workspace_id=l.workspace_id AND a.id=l.account_id WHERE l.workspace_id=w AND a.kind='tarjeta_credito')<>-300000
 OR EXISTS(SELECT 1 FROM public.journal_lines WHERE workspace_id=w GROUP BY entry_id,currency HAVING sum(signed_cents)<>0)
 THEN RAISE EXCEPTION 'Opening ledger/receipt mismatch'; END IF;
END $$;
ROLLBACK;
\echo PASS NUBE-02-B1b: asset, liability, zero opening, original IDs, replay, collision and balanced equity
