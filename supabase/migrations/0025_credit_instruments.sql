-- NUBE-02-C2a: additional instruments are metadata, never ledger accounts.
CREATE TABLE public.credit_instruments (
 workspace_id uuid NOT NULL,account_id uuid NOT NULL,id uuid NOT NULL,
 name text NOT NULL CHECK(char_length(name) BETWEEN 1 AND 100),
 last4 text CHECK(last4 IS NULL OR last4 ~ '^[0-9]{4}$'),
 active_from date NOT NULL,archived_from date,
 version bigint NOT NULL DEFAULT 1 CHECK(version>0),
 PRIMARY KEY(workspace_id,account_id,id),
 CHECK(id<>account_id),CHECK(archived_from IS NULL OR archived_from>=active_from),
 FOREIGN KEY(workspace_id,account_id) REFERENCES public.accounts(workspace_id,id)
);
CREATE TABLE public.credit_instrument_receipts (
 workspace_id uuid NOT NULL,op_id uuid NOT NULL,account_id uuid NOT NULL,instrument_id uuid NOT NULL,
 actor_user_id uuid NOT NULL REFERENCES auth.users(id),device_id uuid NOT NULL REFERENCES public.user_devices(id),
 fingerprint text NOT NULL CHECK(fingerprint ~ '^[0-9a-f]{64}$'),
 result_version bigint NOT NULL CHECK(result_version>0),result_archived_from date,
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(workspace_id,op_id),
 FOREIGN KEY(workspace_id,op_id) REFERENCES public.sync_operations(workspace_id,op_id),
 FOREIGN KEY(workspace_id,account_id,instrument_id) REFERENCES public.credit_instruments(workspace_id,account_id,id)
);
ALTER TABLE public.credit_instruments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.credit_instrument_receipts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.credit_instruments,public.credit_instrument_receipts FROM PUBLIC,anon,authenticated;
CREATE TRIGGER immutable_credit_instrument_receipt BEFORE UPDATE OR DELETE ON public.credit_instrument_receipts FOR EACH ROW EXECUTE FUNCTION public.prevent_allocation_history_change();

CREATE FUNCTION public.guard_credit_instrument_identity() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'No se elimina identidad de tarjeta adicional.'; END IF;
 IF TG_OP='UPDATE' THEN
  IF (NEW.workspace_id,NEW.account_id,NEW.id,NEW.last4,NEW.active_from) IS DISTINCT FROM (OLD.workspace_id,OLD.account_id,OLD.id,OLD.last4,OLD.active_from) OR OLD.archived_from IS NOT NULL THEN RAISE EXCEPTION 'Identidad de tarjeta inmutable o retirada.'; END IF;
  IF NEW.version<>OLD.version+1 THEN RAISE EXCEPTION 'Versión de tarjeta incompatible.'; END IF;
 ELSE
  PERFORM 1 FROM public.workspaces WHERE id=NEW.workspace_id FOR UPDATE;
  IF NOT EXISTS(SELECT 1 FROM public.accounts WHERE workspace_id=NEW.workspace_id AND id=NEW.account_id AND kind='tarjeta_credito' AND NOT is_archived)
  OR EXISTS(SELECT 1 FROM public.accounts WHERE workspace_id=NEW.workspace_id AND id=NEW.id) THEN RAISE EXCEPTION 'Línea o identidad de tarjeta incompatible.'; END IF;
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER trg_credit_instrument_identity BEFORE INSERT OR UPDATE OR DELETE ON public.credit_instruments FOR EACH ROW EXECUTE FUNCTION public.guard_credit_instrument_identity();
REVOKE ALL ON FUNCTION public.guard_credit_instrument_identity() FROM PUBLIC,anon,authenticated;

CREATE FUNCTION public.guard_account_instrument_collision() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
BEGIN
 PERFORM 1 FROM public.workspaces WHERE id=NEW.workspace_id FOR UPDATE;
 IF EXISTS(SELECT 1 FROM public.credit_instruments WHERE workspace_id=NEW.workspace_id AND id=NEW.id) THEN RAISE EXCEPTION 'Identidad reservada a tarjeta adicional.'; END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER trg_account_instrument_collision BEFORE INSERT ON public.accounts FOR EACH ROW EXECUTE FUNCTION public.guard_account_instrument_collision();
REVOKE ALL ON FUNCTION public.guard_account_instrument_collision() FROM PUBLIC,anon,authenticated;

CREATE FUNCTION public.apply_credit_instrument_mutation(c jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid:=auth.uid();w uuid;d uuid;op uuid;acc uuid;iid uuid;p jsonb;k text;v text;typ text;fp text;
 expected bigint;today date;effective date;prior public.credit_instrument_receipts%ROWTYPE;instrument public.credit_instruments%ROWTYPE;before_state jsonb;
 uuid_pattern text:='^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$';
BEGIN
 IF jsonb_typeof(c) IS DISTINCT FROM 'object' OR octet_length(c::text)>10000 THEN RAISE EXCEPTION 'Tarjeta inválida.'; END IF;
 IF (SELECT count(*) FROM jsonb_object_keys(c))<>9 OR NOT(c ?& ARRAY['protocolVersion','sourceSchemaVersion','workspaceId','deviceId','opId','baseVersion','createdAt','type','payload'])
 OR c->'protocolVersion' IS DISTINCT FROM '1'::jsonb OR c->'sourceSchemaVersion' IS DISTINCT FROM '32'::jsonb OR c->'type' IS DISTINCT FROM '"mutate_credit_instrument"'::jsonb
 OR jsonb_typeof(c->'baseVersion') IS DISTINCT FROM 'string' OR c->>'baseVersion' !~ '^(0|[1-9][0-9]{0,18})$' OR (c->>'baseVersion')::numeric>9223372036854775807 THEN RAISE EXCEPTION 'Tarjeta inválida.'; END IF;
 FOREACH k IN ARRAY ARRAY['workspaceId','deviceId','opId'] LOOP
  IF jsonb_typeof(c->k) IS DISTINCT FROM 'string' OR (c->>k) COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'UUID inválido.'; END IF;
 END LOOP;
 v:=c->>'createdAt';
 IF jsonb_typeof(c->'createdAt') IS DISTINCT FROM 'string' OR v !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}Z$' OR left(v,4)='0000' OR to_char(v::timestamptz AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')<>v THEN RAISE EXCEPTION 'Fecha inválida.'; END IF;
 w:=(c->>'workspaceId')::uuid;d:=(c->>'deviceId')::uuid;op:=(c->>'opId')::uuid;expected:=(c->>'baseVersion')::bigint;p:=c->'payload';
 IF jsonb_typeof(p) IS DISTINCT FROM 'object' OR NOT(p ?& ARRAY['accountId','instrumentId','kind','reason']) OR jsonb_typeof(p->'kind') IS DISTINCT FROM 'string' OR p->>'kind' NOT IN('add','rename','retire') THEN RAISE EXCEPTION 'Tarjeta inválida.'; END IF;
 typ:=p->>'kind';
 FOREACH k IN ARRAY ARRAY['accountId','instrumentId'] LOOP
  IF jsonb_typeof(p->k) IS DISTINCT FROM 'string' OR (p->>k) COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'UUID inválido.'; END IF;
 END LOOP;
 acc:=(p->>'accountId')::uuid;iid:=(p->>'instrumentId')::uuid;
 IF iid=acc OR (typ='add') IS DISTINCT FROM (expected=0) THEN RAISE EXCEPTION 'Tarjeta inválida.'; END IF;
 IF typ='add' THEN
  IF (SELECT count(*) FROM jsonb_object_keys(p))<>7 OR NOT(p ?& ARRAY['name','last4','activeFrom']) OR (p->'last4'<>'null'::jsonb AND (jsonb_typeof(p->'last4') IS DISTINCT FROM 'string' OR p->>'last4' !~ '^[0-9]{4}$')) THEN RAISE EXCEPTION 'Tarjeta inválida.'; END IF;
 ELSIF typ='rename' THEN
  IF (SELECT count(*) FROM jsonb_object_keys(p))<>5 OR NOT(p?'name') THEN RAISE EXCEPTION 'Tarjeta inválida.'; END IF;
 ELSE
  IF (SELECT count(*) FROM jsonb_object_keys(p))<>5 OR NOT(p?'archivedFrom') THEN RAISE EXCEPTION 'Tarjeta inválida.'; END IF;
 END IF;
 FOREACH k IN ARRAY ARRAY['name','reason'] LOOP
  IF (k='name' AND typ='retire') OR (k='reason' AND p->k='null'::jsonb) THEN CONTINUE; END IF;
  v:=p->>k;
  IF jsonb_typeof(p->k) IS DISTINCT FROM 'string' OR char_length(v) NOT BETWEEN 1 AND (CASE WHEN k='name' THEN 100 ELSE 500 END) OR v<>btrim(v) OR v COLLATE "C" ~ '[[:cntrl:]]' OR v ~ '[0-9]([ -]*[0-9]){11,}' THEN RAISE EXCEPTION 'Texto de tarjeta inválido.'; END IF;
 END LOOP;
 IF typ IN('add','retire') THEN
  k:=CASE WHEN typ='add' THEN 'activeFrom' ELSE 'archivedFrom' END;v:=p->>k;
  IF jsonb_typeof(p->k) IS DISTINCT FROM 'string' OR v !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' OR left(v,4)='0000' OR to_char(v::date,'YYYY-MM-DD')<>v THEN RAISE EXCEPTION 'Fecha inválida.'; END IF;
  effective:=v::date;
 END IF;
 IF actor IS NULL OR NOT public.is_workspace_member(w,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Tarjeta no autorizada.' USING ERRCODE='42501'; END IF;
 SELECT (clock_timestamp() AT TIME ZONE timezone)::date INTO today FROM public.workspaces WHERE id=w FOR UPDATE;
 IF NOT FOUND OR NOT public.is_workspace_member(w,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Tarjeta no autorizada.' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.user_devices WHERE id=d AND user_id=actor AND revoked_at IS NULL FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Tarjeta no autorizada.' USING ERRCODE='42501'; END IF;
 fp:=encode(sha256(convert_to(jsonb_build_object('actor',actor,'command',jsonb_set(jsonb_set(c,'{protocolVersion}','1'::jsonb),'{sourceSchemaVersion}','32'::jsonb))::text,'UTF8')),'hex');
 SELECT * INTO prior FROM public.credit_instrument_receipts WHERE workspace_id=w AND op_id=op;
 IF FOUND THEN
  IF prior.actor_user_id<>actor OR prior.device_id<>d OR prior.fingerprint<>fp THEN RAISE EXCEPTION 'Conflicto de operación.' USING ERRCODE='23505'; END IF;
  RETURN jsonb_build_object('ok',true,'idempotent',true,'opId',op,'accountId',prior.account_id,'instrumentId',prior.instrument_id,'version',prior.result_version::text,'archivedFrom',prior.result_archived_from);
 END IF;
 IF EXISTS(SELECT 1 FROM public.sync_operations WHERE workspace_id=w AND op_id=op) OR EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=w AND op_id=op) THEN RAISE EXCEPTION 'Conflicto de operación.' USING ERRCODE='23505'; END IF;
 PERFORM 1 FROM public.accounts WHERE workspace_id=w AND id=acc AND kind='tarjeta_credito' AND NOT is_archived FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Línea de crédito activa requerida.'; END IF;
 SELECT * INTO instrument FROM public.credit_instruments WHERE workspace_id=w AND account_id=acc AND id=iid FOR UPDATE;
 IF typ='add' THEN
  IF FOUND THEN RAISE EXCEPTION 'Identidad de tarjeta existente.' USING ERRCODE='23505'; END IF;
  IF effective>today THEN RAISE EXCEPTION 'Alta futura no permitida.'; END IF;
  INSERT INTO public.credit_instruments(workspace_id,account_id,id,name,last4,active_from) VALUES(w,acc,iid,p->>'name',p->>'last4',effective) RETURNING * INTO instrument;
 ELSE
  IF NOT FOUND OR instrument.archived_from IS NOT NULL THEN RAISE EXCEPTION 'Tarjeta inexistente o retirada.'; END IF;
  IF instrument.version<>expected THEN RAISE EXCEPTION 'Versión de tarjeta desactualizada.' USING ERRCODE='40001'; END IF;
  before_state:=to_jsonb(instrument);
  IF typ='rename' THEN
   IF instrument.name IS DISTINCT FROM p->>'name' THEN UPDATE public.credit_instruments SET name=p->>'name',version=version+1 WHERE workspace_id=w AND account_id=acc AND id=iid RETURNING * INTO instrument; END IF;
  ELSE
   IF effective<>today OR effective<instrument.active_from THEN RAISE EXCEPTION 'Retiro requiere fecha actual del espacio.'; END IF;
   UPDATE public.credit_instruments SET archived_from=effective,version=version+1 WHERE workspace_id=w AND account_id=acc AND id=iid RETURNING * INTO instrument;
  END IF;
 END IF;
 INSERT INTO public.sync_operations(workspace_id,op_id,actor_user_id,command_type,base_version,status,command_fingerprint) VALUES(w,op,actor,'mutate_credit_instrument',expected,'applied',fp);
 INSERT INTO public.change_feed(workspace_id,entity_table,entity_id,action,actor_user_id) VALUES(w,'accounts',acc,'update',actor);
 INSERT INTO public.audit_events(workspace_id,actor_user_id,event_type,metadata) VALUES(w,actor,'credit_instrument_mutated',jsonb_build_object('account_id',acc,'instrument_id',iid,'kind',typ,'op_id',op,'device_id',d,'reason',p->>'reason','before',before_state,'after',to_jsonb(instrument)));
 INSERT INTO public.credit_instrument_receipts(workspace_id,op_id,account_id,instrument_id,actor_user_id,device_id,fingerprint,result_version,result_archived_from) VALUES(w,op,acc,iid,actor,d,fp,instrument.version,instrument.archived_from);
 RETURN jsonb_build_object('ok',true,'idempotent',false,'opId',op,'accountId',acc,'instrumentId',iid,'version',instrument.version::text,'archivedFrom',instrument.archived_from);
END $$;
REVOKE ALL ON FUNCTION public.apply_credit_instrument_mutation(jsonb) FROM PUBLIC,anon,authenticated;
