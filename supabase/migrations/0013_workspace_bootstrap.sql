-- NUBE-02-B1a: pristine local workspace seed, no client grant or import adapter.
ALTER TABLE public.workspaces ADD COLUMN owner_display_name text;
ALTER TABLE public.accounts ADD COLUMN bootstrap_role text CHECK(bootstrap_role IS NULL OR bootstrap_role IN('patrimonio','ingreso','gasto','financiamiento_externo','cuenta_por_cobrar','efectivo','debito'));
ALTER TABLE public.accounts ADD CONSTRAINT unique_bootstrap_role UNIQUE(workspace_id,bootstrap_role);
CREATE OR REPLACE FUNCTION public.guard_account_identity() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog,pg_temp AS $$
BEGIN
 IF (NEW.workspace_id,NEW.id,NEW.kind,NEW.currency,NEW.created_at,NEW.bootstrap_role) IS DISTINCT FROM
 (OLD.workspace_id,OLD.id,OLD.kind,OLD.currency,OLD.created_at,OLD.bootstrap_role) THEN RAISE EXCEPTION 'Identidad contable de cuenta inmutable.'; END IF;
 RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION public.guard_account_identity() FROM PUBLIC,anon,authenticated;
CREATE TABLE public.workspace_bootstrap_receipts (
 workspace_id uuid PRIMARY KEY REFERENCES public.workspaces(id),
 op_id uuid NOT NULL,
 actor_user_id uuid NOT NULL REFERENCES auth.users(id),
 device_id uuid NOT NULL REFERENCES public.user_devices(id),
 fingerprint text NOT NULL CHECK(fingerprint ~ '^[0-9a-f]{64}$'),
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 FOREIGN KEY(workspace_id,op_id) REFERENCES public.sync_operations(workspace_id,op_id)
);
ALTER TABLE public.workspace_bootstrap_receipts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.workspace_bootstrap_receipts FROM PUBLIC,anon,authenticated;
CREATE TRIGGER immutable_bootstrap_receipt BEFORE UPDATE OR DELETE ON public.workspace_bootstrap_receipts FOR EACH ROW EXECUTE FUNCTION public.prevent_allocation_history_change();

CREATE FUNCTION public.apply_workspace_bootstrap(c jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE
 actor uuid:=auth.uid(); w uuid; d uuid; op uuid; p jsonb; row jsonb; k text; v text;
 ids uuid[]:=ARRAY[]::uuid[]; roles text[]:=ARRAY['patrimonio','ingreso','gasto','financiamiento_externo','cuenta_por_cobrar','efectivo','debito'];
 account_id uuid; stamp timestamptz; fp text; prior public.workspace_bootstrap_receipts%ROWTYPE;
 uuid_pattern text:='^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$';
BEGIN
 IF actor IS NULL THEN RAISE EXCEPTION 'Alta no autorizada.' USING ERRCODE='42501'; END IF;
 IF jsonb_typeof(c) IS DISTINCT FROM 'object' OR octet_length(c::text)>20000 THEN RAISE EXCEPTION 'Alta inválida.'; END IF;
 IF (SELECT count(*) FROM jsonb_object_keys(c))<>9 OR NOT(c ?& ARRAY['protocolVersion','sourceSchemaVersion','workspaceId','deviceId','opId','baseVersion','createdAt','type','payload'])
 OR c->'protocolVersion' IS DISTINCT FROM '1'::jsonb OR c->'sourceSchemaVersion' IS DISTINCT FROM '32'::jsonb OR c->'baseVersion' IS DISTINCT FROM '"0"'::jsonb OR c->'type' IS DISTINCT FROM '"create_workspace"'::jsonb THEN RAISE EXCEPTION 'Alta inválida.'; END IF;
 FOREACH k IN ARRAY ARRAY['workspaceId','deviceId','opId'] LOOP
  IF jsonb_typeof(c->k) IS DISTINCT FROM 'string' OR (c->>k) COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'UUID inválido.'; END IF;
 END LOOP;
 v:=c->>'createdAt';
 IF jsonb_typeof(c->'createdAt') IS DISTINCT FROM 'string' OR v !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}Z$' OR left(v,4)='0000'
 OR to_char(v::timestamptz AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')<>v THEN RAISE EXCEPTION 'Fecha inválida.'; END IF;
 w:=(c->>'workspaceId')::uuid; d:=(c->>'deviceId')::uuid; op:=(c->>'opId')::uuid; p:=c->'payload';
 IF jsonb_typeof(p) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Alta inválida.'; END IF;
 IF (SELECT count(*) FROM jsonb_object_keys(p))<>6 OR NOT(p ?& ARRAY['name','ownerName','kind','currency','timezone','accounts'])
 OR p->'kind' NOT IN('"personal"'::jsonb,'"familiar"'::jsonb) OR p->'currency' IS DISTINCT FROM '"MXN"'::jsonb OR p->'timezone' IS DISTINCT FROM '"America/Mexico_City"'::jsonb THEN RAISE EXCEPTION 'Alta inválida.'; END IF;
 FOREACH k IN ARRAY ARRAY['name','ownerName'] LOOP
  v:=p->>k;
  IF jsonb_typeof(p->k) IS DISTINCT FROM 'string' OR char_length(v) NOT BETWEEN 1 AND 160 OR v<>btrim(v) OR v COLLATE "C" ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Nombre inválido.'; END IF;
 END LOOP;
 IF jsonb_typeof(p->'accounts') IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Cuentas iniciales inválidas.'; END IF;
 IF (SELECT count(*) FROM jsonb_object_keys(p->'accounts'))<>7 OR NOT((p->'accounts') ?& roles) THEN RAISE EXCEPTION 'Cuentas iniciales inválidas.'; END IF;
 FOREACH k IN ARRAY roles LOOP
  row:=p->'accounts'->k;
  IF jsonb_typeof(row) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Cuenta inicial inválida.'; END IF;
  IF (SELECT count(*) FROM jsonb_object_keys(row))<>2 OR jsonb_typeof(row->'id') IS DISTINCT FROM 'string' OR (row->>'id') COLLATE "C" !~ uuid_pattern OR jsonb_typeof(row->'createdAt') IS DISTINCT FROM 'string' THEN RAISE EXCEPTION 'Cuenta inicial inválida.'; END IF;
  account_id:=(row->>'id')::uuid; v:=row->>'createdAt';
  IF account_id=w OR account_id=ANY(ids) THEN RAISE EXCEPTION 'Identidades de cuentas iniciales incompatibles.'; END IF;
  IF v !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}Z$' OR left(v,4)='0000'
   OR to_char(v::timestamptz AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')<>v THEN RAISE EXCEPTION 'Fecha inválida.'; END IF;
  ids:=array_append(ids,account_id);
 END LOOP;
 -- Serialize absent workspace identity as well as retries. Existing workspace
 -- lock precedes device lock, matching the refund command order.
 PERFORM pg_advisory_xact_lock(hashtextextended(w::text,724190));
 PERFORM 1 FROM public.workspaces WHERE id=w FOR UPDATE;
 PERFORM 1 FROM public.user_devices WHERE id=d AND user_id=actor AND revoked_at IS NULL FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Alta no autorizada.' USING ERRCODE='42501'; END IF;
 fp:=encode(sha256(convert_to(jsonb_build_object('actor',actor,'command',jsonb_set(jsonb_set(c,'{protocolVersion}','1'::jsonb),'{sourceSchemaVersion}','32'::jsonb))::text,'UTF8')),'hex');
 SELECT * INTO prior FROM public.workspace_bootstrap_receipts WHERE workspace_id=w;
 IF FOUND THEN
  IF prior.actor_user_id<>actor OR NOT public.is_workspace_member(w,ARRAY['owner','editor','viewer']) THEN RAISE EXCEPTION 'Alta no autorizada.' USING ERRCODE='42501'; END IF;
  IF prior.op_id<>op OR prior.device_id<>d OR prior.fingerprint<>fp THEN RAISE EXCEPTION 'Conflicto de alta.' USING ERRCODE='23505'; END IF;
  RETURN jsonb_build_object('ok',true,'idempotent',true,'workspaceId',w,'opId',op);
 END IF;
 IF EXISTS(SELECT 1 FROM public.workspaces WHERE id=w) THEN RAISE EXCEPTION 'Alta no autorizada.' USING ERRCODE='42501'; END IF;
 INSERT INTO public.workspaces(id,owner_user_id,owner_display_name,name,kind,currency,timezone,created_at)
 VALUES(w,actor,p->>'ownerName',p->>'name',p->>'kind','MXN','America/Mexico_City',(c->>'createdAt')::timestamptz);
 INSERT INTO public.workspace_members(workspace_id,user_id,role,status) VALUES(w,actor,'owner','active');
 FOREACH k IN ARRAY roles LOOP
  row:=p->'accounts'->k; account_id:=(row->>'id')::uuid; stamp:=(row->>'createdAt')::timestamptz;
  INSERT INTO public.accounts(id,workspace_id,bootstrap_role,name,kind,currency,color_tone,is_hidden_from_liquid,created_at,updated_at)
  VALUES(account_id,w,k,CASE k WHEN 'patrimonio' THEN 'Patrimonio Inicial' WHEN 'ingreso' THEN 'Ingresos' WHEN 'gasto' THEN 'Gastos' WHEN 'financiamiento_externo' THEN 'Financiamiento Externo' WHEN 'cuenta_por_cobrar' THEN 'Cuentas por Cobrar' WHEN 'efectivo' THEN 'Efectivo' ELSE 'Cuenta Principal' END,
  k,'MXN',CASE k WHEN 'efectivo' THEN 'sage' WHEN 'debito' THEN 'teal' ELSE NULL END,k='cuenta_por_cobrar',stamp,stamp);
 END LOOP;
 INSERT INTO public.sync_operations(workspace_id,op_id,actor_user_id,command_type,base_version,status,command_fingerprint)
 VALUES(w,op,actor,'create_workspace',0,'applied',fp);
 INSERT INTO public.change_feed(workspace_id,entity_table,entity_id,action,actor_user_id) VALUES(w,'workspaces',w,'insert',actor);
 INSERT INTO public.audit_events(workspace_id,actor_user_id,event_type,metadata) VALUES(w,actor,'workspace_created',jsonb_build_object('workspace_id',w,'op_id',op,'device_id',d));
 INSERT INTO public.workspace_bootstrap_receipts(workspace_id,op_id,actor_user_id,device_id,fingerprint) VALUES(w,op,actor,d,fp);
 RETURN jsonb_build_object('ok',true,'idempotent',false,'workspaceId',w,'opId',op);
END $$;
REVOKE ALL ON FUNCTION public.apply_workspace_bootstrap(jsonb) FROM PUBLIC,anon,authenticated;
