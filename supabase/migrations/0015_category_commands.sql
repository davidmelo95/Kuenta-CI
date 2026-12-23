-- NUBE-02-B2: additive hierarchy and archive/restore, no client grants.
ALTER TABLE public.categories ADD COLUMN parent_category_id uuid;
ALTER TABLE public.categories ADD CONSTRAINT category_parent_same_space FOREIGN KEY(workspace_id,parent_category_id) REFERENCES public.categories(workspace_id,id);
ALTER TABLE public.categories ADD CONSTRAINT category_parent_not_self CHECK(parent_category_id IS NULL OR parent_category_id<>id);
CREATE FUNCTION public.guard_category_identity() RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog,pg_temp AS $$
BEGIN
 IF TG_OP='DELETE' THEN RAISE EXCEPTION 'No se elimina historial de categorías.'; END IF;
 IF (NEW.workspace_id,NEW.id,NEW.flow,NEW.parent_category_id) IS DISTINCT FROM (OLD.workspace_id,OLD.id,OLD.flow,OLD.parent_category_id) THEN RAISE EXCEPTION 'Identidad y jerarquía inmutables.'; END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER trg_category_identity BEFORE UPDATE OR DELETE ON public.categories FOR EACH ROW EXECUTE FUNCTION public.guard_category_identity();
REVOKE ALL ON FUNCTION public.guard_category_identity() FROM PUBLIC,anon,authenticated;
CREATE TABLE public.category_command_receipts (
 workspace_id uuid NOT NULL,op_id uuid NOT NULL,category_id uuid NOT NULL,
 actor_user_id uuid NOT NULL REFERENCES auth.users(id),device_id uuid NOT NULL REFERENCES public.user_devices(id),
 fingerprint text NOT NULL CHECK(fingerprint ~ '^[0-9a-f]{64}$'),
 result_version bigint NOT NULL CHECK(result_version>0),result_archived boolean NOT NULL,
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(workspace_id,op_id),
 FOREIGN KEY(workspace_id,op_id) REFERENCES public.sync_operations(workspace_id,op_id),
 FOREIGN KEY(workspace_id,category_id) REFERENCES public.categories(workspace_id,id)
);
ALTER TABLE public.category_command_receipts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.category_command_receipts FROM PUBLIC,anon,authenticated;
CREATE TRIGGER immutable_category_receipt BEFORE UPDATE OR DELETE ON public.category_command_receipts FOR EACH ROW EXECUTE FUNCTION public.prevent_allocation_history_change();

CREATE FUNCTION public.apply_category_command(c jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid:=auth.uid(); w uuid; d uuid; op uuid; cid uuid; parent_id uuid; p jsonb; k text; v text; v_name text; v_flow text; v_type text; v_icon text; v_ant boolean; target_archived boolean;
 expected bigint; result_version bigint; result_archived boolean; fp text;
 prior public.category_command_receipts%ROWTYPE; current_category public.categories%ROWTYPE; parent_category public.categories%ROWTYPE;
 uuid_pattern text:='^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$';
 upper_letters text:='ABCDEFGHIJKLMNOPQRSTUVWXYZÁÉÍÓÚÜÑ'; lower_letters text:='abcdefghijklmnopqrstuvwxyzáéíóúüñ';
BEGIN
 IF jsonb_typeof(c) IS DISTINCT FROM 'object' OR octet_length(c::text)>20000 THEN RAISE EXCEPTION 'Comando de categoría inválido.'; END IF;
 IF (SELECT count(*) FROM jsonb_object_keys(c))<>9 OR NOT(c ?& ARRAY['protocolVersion','sourceSchemaVersion','workspaceId','deviceId','opId','baseVersion','createdAt','type','payload'])
 OR c->'protocolVersion' IS DISTINCT FROM '1'::jsonb OR c->'sourceSchemaVersion' IS DISTINCT FROM '32'::jsonb OR jsonb_typeof(c->'type') IS DISTINCT FROM 'string' OR c->>'type' NOT IN('create_category','set_category_archived') THEN RAISE EXCEPTION 'Comando de categoría inválido.'; END IF;
 FOREACH k IN ARRAY ARRAY['workspaceId','deviceId','opId'] LOOP
  IF jsonb_typeof(c->k) IS DISTINCT FROM 'string' OR (c->>k) COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'UUID inválido.'; END IF;
 END LOOP;
 v:=c->>'createdAt';
 IF jsonb_typeof(c->'createdAt') IS DISTINCT FROM 'string' OR v !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}Z$' OR left(v,4)='0000' OR to_char(v::timestamptz AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')<>v THEN RAISE EXCEPTION 'Fecha inválida.'; END IF;
 w:=(c->>'workspaceId')::uuid; d:=(c->>'deviceId')::uuid; op:=(c->>'opId')::uuid; v_type:=c->>'type'; p:=c->'payload';
 IF jsonb_typeof(p) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Categoría inválida.'; END IF;
 IF jsonb_typeof(p->'categoryId') IS DISTINCT FROM 'string' OR (p->>'categoryId') COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'Categoría inválida.'; END IF;
 cid:=(p->>'categoryId')::uuid;
 IF cid=w THEN RAISE EXCEPTION 'Categoría inválida.'; END IF;
 IF v_type='create_category' THEN
  IF c->'baseVersion' IS DISTINCT FROM '"0"'::jsonb OR (SELECT count(*) FROM jsonb_object_keys(p))<>6 OR NOT(p ?& ARRAY['categoryId','name','flow','parentCategoryId','icon','isAntExpense']) THEN RAISE EXCEPTION 'Categoría inválida.'; END IF;
  v_name:=p->>'name';v_flow:=p->>'flow';v_icon:=p->>'icon';
  IF jsonb_typeof(p->'name') IS DISTINCT FROM 'string' OR char_length(v_name) NOT BETWEEN 1 AND 80 OR v_name<>btrim(v_name) OR position('  ' in v_name)>0 OR v_name COLLATE "C" !~ '^[A-Za-zÁÉÍÓÚÜÑáéíóúüñ0-9 .,&+()/_-]+$'
  OR jsonb_typeof(p->'flow') IS DISTINCT FROM 'string' OR v_flow NOT IN('expense','income') OR jsonb_typeof(p->'icon') IS DISTINCT FROM 'string' OR char_length(v_icon) NOT BETWEEN 1 AND 64 OR v_icon COLLATE "C" !~ '^[a-z0-9][a-z0-9-]*$'
  OR jsonb_typeof(p->'isAntExpense') IS DISTINCT FROM 'boolean' THEN RAISE EXCEPTION 'Categoría inválida.'; END IF;
  v_ant:=(p->>'isAntExpense')::boolean;
  IF v_ant AND v_flow='income' THEN RAISE EXCEPTION 'Categoría inválida.'; END IF;
  IF p->'parentCategoryId' IS DISTINCT FROM 'null'::jsonb THEN
   IF jsonb_typeof(p->'parentCategoryId') IS DISTINCT FROM 'string' OR (p->>'parentCategoryId') COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'Categoría superior inválida.'; END IF;
   parent_id:=(p->>'parentCategoryId')::uuid;
   IF parent_id=cid THEN RAISE EXCEPTION 'Categoría superior inválida.'; END IF;
  END IF;
  expected:=0;
 ELSE
  IF (SELECT count(*) FROM jsonb_object_keys(p))<>2 OR jsonb_typeof(p->'isArchived') IS DISTINCT FROM 'boolean' OR jsonb_typeof(c->'baseVersion') IS DISTINCT FROM 'string' OR c->>'baseVersion' !~ '^[1-9][0-9]{0,18}$' OR (c->>'baseVersion')::numeric>9223372036854775807 THEN RAISE EXCEPTION 'Archivado inválido.'; END IF;
  expected:=(c->>'baseVersion')::bigint;target_archived:=(p->>'isArchived')::boolean;
 END IF;
 IF actor IS NULL OR NOT public.is_workspace_member(w,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Categoría no autorizada.' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.workspaces WHERE id=w FOR UPDATE;
 IF NOT FOUND OR NOT public.is_workspace_member(w,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Categoría no autorizada.' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.user_devices WHERE id=d AND user_id=actor AND revoked_at IS NULL FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Categoría no autorizada.' USING ERRCODE='42501'; END IF;
 fp:=encode(sha256(convert_to(jsonb_build_object('actor',actor,'command',jsonb_set(jsonb_set(c,'{protocolVersion}','1'::jsonb),'{sourceSchemaVersion}','32'::jsonb))::text,'UTF8')),'hex');
 SELECT * INTO prior FROM public.category_command_receipts WHERE workspace_id=w AND op_id=op;
 IF FOUND THEN
  IF prior.actor_user_id<>actor OR prior.device_id<>d OR prior.fingerprint<>fp THEN RAISE EXCEPTION 'Conflicto de operación.' USING ERRCODE='23505'; END IF;
  RETURN jsonb_build_object('ok',true,'idempotent',true,'opId',op,'categoryId',prior.category_id,'version',prior.result_version::text,'isArchived',prior.result_archived);
 END IF;
 IF EXISTS(SELECT 1 FROM public.sync_operations WHERE workspace_id=w AND op_id=op) OR EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=w AND op_id=op) THEN RAISE EXCEPTION 'Conflicto de operación.' USING ERRCODE='23505'; END IF;
 IF v_type='create_category' THEN
  IF EXISTS(SELECT 1 FROM public.categories WHERE workspace_id=w AND id=cid) THEN RAISE EXCEPTION 'Categoría existente.' USING ERRCODE='23505'; END IF;
  IF parent_id IS NOT NULL THEN
   SELECT * INTO parent_category FROM public.categories WHERE workspace_id=w AND id=parent_id AND flow=v_flow AND NOT is_archived;
   IF NOT FOUND THEN RAISE EXCEPTION 'Categoría superior inválida.'; END IF;
   IF EXISTS(WITH RECURSIVE ancestors AS (SELECT a.id,a.parent_category_id,a.is_archived FROM public.categories a WHERE a.workspace_id=w AND a.id=parent_id UNION SELECT a.id,a.parent_category_id,a.is_archived FROM public.categories a JOIN ancestors b ON a.id=b.parent_category_id WHERE a.workspace_id=w) SELECT 1 FROM ancestors WHERE is_archived) THEN RAISE EXCEPTION 'Categoría superior archivada.'; END IF;
  END IF;
  IF EXISTS(SELECT 1 FROM public.categories a WHERE a.workspace_id=w AND a.flow=v_flow AND a.parent_category_id IS NOT DISTINCT FROM parent_id AND translate(a.name,upper_letters,lower_letters)=translate(v_name,upper_letters,lower_letters)) THEN RAISE EXCEPTION 'Categoría duplicada.' USING ERRCODE='23505'; END IF;
  INSERT INTO public.categories(id,workspace_id,name,flow,parent_category_id,icon,is_ant_expense,is_archived,version) VALUES(cid,w,v_name,v_flow,parent_id,v_icon,v_ant,false,1);
  result_version:=1;result_archived:=false;
 ELSE
  SELECT * INTO current_category FROM public.categories WHERE workspace_id=w AND id=cid AND flow<>'system' FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Categoría no autorizada.' USING ERRCODE='42501'; END IF;
  IF current_category.version<>expected THEN RAISE EXCEPTION 'Conflicto de versión de categoría.' USING ERRCODE='40001'; END IF;
  IF target_archived AND EXISTS(WITH RECURSIVE descendants AS (SELECT a.id,a.is_archived FROM public.categories a WHERE a.workspace_id=w AND a.parent_category_id=cid UNION SELECT a.id,a.is_archived FROM public.categories a JOIN descendants b ON a.parent_category_id=b.id WHERE a.workspace_id=w) SELECT 1 FROM descendants WHERE NOT is_archived) THEN RAISE EXCEPTION 'Archiva primero las subcategorías activas.'; END IF;
  IF NOT target_archived AND EXISTS(WITH RECURSIVE ancestors AS (SELECT a.id,a.parent_category_id,a.is_archived FROM public.categories a WHERE a.workspace_id=w AND a.id=current_category.parent_category_id UNION SELECT a.id,a.parent_category_id,a.is_archived FROM public.categories a JOIN ancestors b ON a.id=b.parent_category_id WHERE a.workspace_id=w) SELECT 1 FROM ancestors WHERE is_archived) THEN RAISE EXCEPTION 'Restaura primero las categorías superiores.'; END IF;
  result_version:=current_category.version;result_archived:=target_archived;
  IF current_category.is_archived IS DISTINCT FROM target_archived THEN
   result_version:=result_version+1;
   UPDATE public.categories SET is_archived=target_archived,version=result_version WHERE workspace_id=w AND id=cid;
  END IF;
 END IF;
 INSERT INTO public.sync_operations(workspace_id,op_id,actor_user_id,command_type,base_version,status,command_fingerprint) VALUES(w,op,actor,v_type,expected,'applied',fp);
 INSERT INTO public.audit_events(workspace_id,actor_user_id,event_type,metadata) VALUES(w,actor,v_type,jsonb_build_object('category_id',cid,'op_id',op,'device_id',d,'version',result_version,'is_archived',result_archived));
 INSERT INTO public.category_command_receipts(workspace_id,op_id,category_id,actor_user_id,device_id,fingerprint,result_version,result_archived) VALUES(w,op,cid,actor,d,fp,result_version,result_archived);
 RETURN jsonb_build_object('ok',true,'idempotent',false,'opId',op,'categoryId',cid,'version',result_version::text,'isArchived',result_archived);
END $$;
REVOKE ALL ON FUNCTION public.apply_category_command(jsonb) FROM PUBLIC,anon,authenticated;
