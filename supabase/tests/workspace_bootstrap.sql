BEGIN;
INSERT INTO auth.users(id,email) VALUES('eeeeeeee-1111-4111-8111-eeeeeeeeeeee','bootstrap-a@kuenta.test'),('ffffffff-2222-4222-8222-ffffffffffff','bootstrap-b@kuenta.test');
INSERT INTO public.user_devices(id,user_id,device_label,platform) VALUES('10000000-0000-4000-8000-000000000002','eeeeeeee-1111-4111-8111-eeeeeeeeeeee','A','web'),('10000000-0000-4000-8000-000000000004','ffffffff-2222-4222-8222-ffffffffffff','B','web');
CREATE TEMP TABLE bootstrap_ctx(c jsonb);
INSERT INTO bootstrap_ctx VALUES($fixture${"protocolVersion":1,"sourceSchemaVersion":32,"workspaceId":"10000000-0000-4000-8000-000000000001","deviceId":"10000000-0000-4000-8000-000000000002","opId":"10000000-0000-4000-8000-000000000003","baseVersion":"0","createdAt":"2026-12-22T12:00:00.000Z","type":"create_workspace","payload":{"name":"Familia","ownerName":"David","kind":"familiar","currency":"MXN","timezone":"America/Mexico_City","accounts":{"patrimonio":{"id":"10000000-0000-4000-8000-000000000010","createdAt":"2026-12-22T12:00:00.000Z"},"ingreso":{"id":"10000000-0000-4000-8000-000000000011","createdAt":"2026-12-22T12:00:00.000Z"},"gasto":{"id":"10000000-0000-4000-8000-000000000012","createdAt":"2026-12-22T12:00:00.000Z"},"financiamiento_externo":{"id":"10000000-0000-4000-8000-000000000013","createdAt":"2026-12-22T12:00:00.000Z"},"cuenta_por_cobrar":{"id":"10000000-0000-4000-8000-000000000014","createdAt":"2026-12-22T12:00:00.000Z"},"efectivo":{"id":"10000000-0000-4000-8000-000000000015","createdAt":"2026-12-22T12:00:00.000Z"},"debito":{"id":"10000000-0000-4000-8000-000000000016","createdAt":"2026-12-22T12:00:00.000Z"}}}}$fixture$::jsonb);
GRANT SELECT ON bootstrap_ctx TO authenticated;
GRANT EXECUTE ON FUNCTION public.apply_workspace_bootstrap(jsonb) TO authenticated;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','eeeeeeee-1111-4111-8111-eeeeeeeeeeee',true);
DO $$ DECLARE c jsonb:=(SELECT bootstrap_ctx.c FROM bootstrap_ctx); reply jsonb; BEGIN
 BEGIN
  PERFORM public.apply_workspace_bootstrap(jsonb_set(c,'{payload,accounts,debito}',c->'payload'->'accounts'->'efectivo'));
  RAISE EXCEPTION 'Duplicate accepted';
 EXCEPTION WHEN raise_exception THEN IF SQLERRM<>'Identidades de cuentas iniciales incompatibles.' THEN RAISE; END IF; END;
 reply:=public.apply_workspace_bootstrap(c);
 IF reply->>'idempotent' IS DISTINCT FROM 'false' OR reply->>'workspaceId' IS DISTINCT FROM c->>'workspaceId' THEN RAISE EXCEPTION 'Wrong bootstrap receipt'; END IF;
 reply:=public.apply_workspace_bootstrap(c);
 IF reply->>'idempotent' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'Retry failed'; END IF;
 BEGIN
  PERFORM public.apply_workspace_bootstrap(jsonb_set(c,'{payload,name}','"Otro"'));
  RAISE EXCEPTION 'Modified retry accepted';
 EXCEPTION WHEN unique_violation THEN NULL; END;
 PERFORM set_config('request.jwt.claim.sub','ffffffff-2222-4222-8222-ffffffffffff',true);
 BEGIN
  PERFORM public.apply_workspace_bootstrap(jsonb_set(c,'{deviceId}','"10000000-0000-4000-8000-000000000004"'));
  RAISE EXCEPTION 'Foreign workspace accepted';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
RESET ROLE;
DO $$ DECLARE c jsonb:=(SELECT bootstrap_ctx.c FROM bootstrap_ctx); w uuid; BEGIN
 w:=(c->>'workspaceId')::uuid;
 IF (SELECT count(*) FROM public.accounts WHERE workspace_id=w)<>7
 OR (SELECT count(*) FROM public.workspace_members WHERE workspace_id=w AND role='owner')<>1
 OR (SELECT count(*) FROM public.workspace_bootstrap_receipts WHERE workspace_id=w)<>1
 OR (SELECT count(*) FROM public.sync_operations WHERE workspace_id=w)<>1
 OR EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=w)
 OR EXISTS(SELECT 1 FROM jsonb_each(c->'payload'->'accounts') x WHERE NOT EXISTS(SELECT 1 FROM public.accounts a WHERE a.workspace_id=w AND a.bootstrap_role=x.key AND a.id=(x.value->>'id')::uuid))
 THEN RAISE EXCEPTION 'Bootstrap identity/ledger mismatch'; END IF;
END $$;
ROLLBACK;
\echo PASS NUBE-02-B1a: seven source account IDs, owner, receipt, exact retry, foreign rejection and zero postings
