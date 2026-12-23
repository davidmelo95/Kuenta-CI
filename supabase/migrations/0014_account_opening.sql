-- NUBE-02-B1b: narrow ordinary account creation; no client grant.
CREATE TABLE public.account_creation_receipts (
 workspace_id uuid NOT NULL,
 op_id uuid NOT NULL,
 account_id uuid NOT NULL,
 opening_entry_id uuid,
 actor_user_id uuid NOT NULL REFERENCES auth.users(id),
 device_id uuid NOT NULL REFERENCES public.user_devices(id),
 fingerprint text NOT NULL CHECK(fingerprint ~ '^[0-9a-f]{64}$'),
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(workspace_id,op_id),
 UNIQUE(workspace_id,account_id),
 FOREIGN KEY(workspace_id,op_id) REFERENCES public.sync_operations(workspace_id,op_id),
 FOREIGN KEY(workspace_id,account_id) REFERENCES public.accounts(workspace_id,id),
 FOREIGN KEY(workspace_id,opening_entry_id) REFERENCES public.journal_entries(workspace_id,id)
);
ALTER TABLE public.account_creation_receipts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.account_creation_receipts FROM PUBLIC,anon,authenticated;
CREATE TRIGGER immutable_account_receipt BEFORE UPDATE OR DELETE ON public.account_creation_receipts FOR EACH ROW EXECUTE FUNCTION public.prevent_allocation_history_change();
CREATE FUNCTION public.apply_account_opening(c jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid:=auth.uid(); w uuid; d uuid; op uuid; acc uuid; p jsonb; o jsonb; k text; v text; kind text; fp text;
 prior public.account_creation_receipts%ROWTYPE; equity uuid; eid uuid; eop uuid; al uuid; el uuid; amt bigint; signed bigint; dt date;
 uuid_pattern text:='^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$';
 stamp_pattern text:='^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}Z$';
BEGIN
 IF jsonb_typeof(c) IS DISTINCT FROM 'object' OR octet_length(c::text)>20000 THEN RAISE EXCEPTION 'Alta inválida.'; END IF;
 IF (SELECT count(*) FROM jsonb_object_keys(c))<>9 OR NOT(c ?& ARRAY['protocolVersion','sourceSchemaVersion','workspaceId','deviceId','opId','baseVersion','createdAt','type','payload'])
 OR c->'protocolVersion' IS DISTINCT FROM '1'::jsonb OR c->'sourceSchemaVersion' IS DISTINCT FROM '32'::jsonb OR c->'baseVersion' IS DISTINCT FROM '"0"'::jsonb OR c->'type' IS DISTINCT FROM '"add_account"'::jsonb THEN RAISE EXCEPTION 'Alta inválida.'; END IF;
 FOREACH k IN ARRAY ARRAY['workspaceId','deviceId','opId'] LOOP
  IF jsonb_typeof(c->k) IS DISTINCT FROM 'string' OR (c->>k) COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'UUID inválido.'; END IF;
 END LOOP;
 v:=c->>'createdAt';
 IF jsonb_typeof(c->'createdAt') IS DISTINCT FROM 'string' OR v !~ stamp_pattern OR left(v,4)='0000' OR to_char(v::timestamptz AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')<>v THEN RAISE EXCEPTION 'Fecha inválida.'; END IF;
 w:=(c->>'workspaceId')::uuid; d:=(c->>'deviceId')::uuid; op:=(c->>'opId')::uuid; p:=c->'payload';
 IF jsonb_typeof(p) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Alta inválida.'; END IF;
 IF NOT(p ?& ARRAY['accountId','name','kind','currency','createdAt','opening']) OR EXISTS(SELECT 1 FROM jsonb_object_keys(p) s WHERE s NOT IN('accountId','name','kind','currency','createdAt','opening','last4'))
 OR jsonb_typeof(p->'accountId') IS DISTINCT FROM 'string' OR (p->>'accountId') COLLATE "C" !~ uuid_pattern OR p->'currency' IS DISTINCT FROM '"MXN"'::jsonb THEN RAISE EXCEPTION 'Alta inválida.'; END IF;
 acc:=(p->>'accountId')::uuid; kind:=p->>'kind'; v:=p->>'name';
 IF acc=w OR jsonb_typeof(p->'kind') IS DISTINCT FROM 'string' OR kind NOT IN('efectivo','debito','banco','ahorro','inversion','cuenta_por_cobrar','tarjeta_credito','prestamo')
 OR jsonb_typeof(p->'name') IS DISTINCT FROM 'string' OR char_length(v) NOT BETWEEN 1 AND 160 OR v<>btrim(v) OR v COLLATE "C" ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Cuenta inválida.'; END IF;
 IF p?'last4' AND (jsonb_typeof(p->'last4') IS DISTINCT FROM 'string' OR p->>'last4' !~ '^[0-9]{4}$' OR kind NOT IN('debito','banco','tarjeta_credito')) THEN RAISE EXCEPTION 'Últimos cuatro inválidos.'; END IF;
 v:=p->>'createdAt';
 IF jsonb_typeof(p->'createdAt') IS DISTINCT FROM 'string' OR v !~ stamp_pattern OR left(v,4)='0000' OR to_char(v::timestamptz AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')<>v THEN RAISE EXCEPTION 'Fecha inválida.'; END IF;
 o:=p->'opening';
 IF o IS DISTINCT FROM 'null'::jsonb THEN
  IF jsonb_typeof(o) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Apertura inválida.'; END IF;
  IF (SELECT count(*) FROM jsonb_object_keys(o))<>7 OR NOT(o ?& ARRAY['id','opId','accountLineId','equityLineId','economicDate','createdAt','amountCents']) THEN RAISE EXCEPTION 'Apertura inválida.'; END IF;
  FOREACH k IN ARRAY ARRAY['id','opId','accountLineId','equityLineId'] LOOP
   IF jsonb_typeof(o->k) IS DISTINCT FROM 'string' OR (o->>k) COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'UUID inválido.'; END IF;
  END LOOP;
  eid:=(o->>'id')::uuid; eop:=(o->>'opId')::uuid; al:=(o->>'accountLineId')::uuid; el:=(o->>'equityLineId')::uuid;
  IF eid=acc OR eop=op OR al=el THEN RAISE EXCEPTION 'Identidades de apertura incompatibles.'; END IF;
  v:=o->>'amountCents';
  IF jsonb_typeof(o->'amountCents') IS DISTINCT FROM 'string' OR v !~ '^[1-9][0-9]{0,18}$' OR v::numeric>9223372036854775807 THEN RAISE EXCEPTION 'Saldo inválido.'; END IF;
  amt:=v::bigint;
  v:=o->>'createdAt';
  IF jsonb_typeof(o->'createdAt') IS DISTINCT FROM 'string' OR v !~ stamp_pattern OR left(v,4)='0000' OR to_char(v::timestamptz AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')<>v THEN RAISE EXCEPTION 'Fecha inválida.'; END IF;
  v:=o->>'economicDate';
  IF jsonb_typeof(o->'economicDate') IS DISTINCT FROM 'string' OR v !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' OR left(v,4)='0000' OR to_char(v::date,'YYYY-MM-DD')<>v THEN RAISE EXCEPTION 'Fecha inválida.'; END IF;
  dt:=v::date;
 END IF;
 IF actor IS NULL OR NOT public.is_workspace_member(w,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Alta no autorizada.' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.workspaces WHERE id=w AND currency='MXN' FOR UPDATE;
 IF NOT FOUND OR NOT public.is_workspace_member(w,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Alta no autorizada.' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.user_devices WHERE id=d AND user_id=actor AND revoked_at IS NULL FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Alta no autorizada.' USING ERRCODE='42501'; END IF;
 fp:=encode(sha256(convert_to(jsonb_build_object('actor',actor,'command',jsonb_set(jsonb_set(c,'{protocolVersion}','1'::jsonb),'{sourceSchemaVersion}','32'::jsonb))::text,'UTF8')),'hex');
 SELECT * INTO prior FROM public.account_creation_receipts WHERE workspace_id=w AND op_id=op;
 IF FOUND THEN
  IF prior.actor_user_id<>actor OR prior.device_id<>d OR prior.fingerprint<>fp THEN RAISE EXCEPTION 'Conflicto de operación.' USING ERRCODE='23505'; END IF;
  RETURN jsonb_build_object('ok',true,'idempotent',true,'opId',op,'accountId',prior.account_id,'openingEntryId',prior.opening_entry_id);
 END IF;
 IF EXISTS(SELECT 1 FROM public.sync_operations WHERE workspace_id=w AND op_id IN(op,eop)) OR EXISTS(SELECT 1 FROM public.accounts WHERE workspace_id=w AND id=acc)
 OR EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=w AND (id=eid OR op_id IN(op,eop))) OR EXISTS(SELECT 1 FROM public.journal_lines WHERE id IN(al,el)) THEN RAISE EXCEPTION 'Conflicto de operación.' USING ERRCODE='23505'; END IF;
 IF eid IS NOT NULL THEN
  SELECT a.id INTO equity FROM public.accounts a WHERE a.workspace_id=w AND a.bootstrap_role='patrimonio' AND a.kind='patrimonio' AND a.currency='MXN' AND NOT a.is_archived FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Patrimonio inicial no disponible.'; END IF;
  IF dt>(clock_timestamp() AT TIME ZONE (SELECT timezone FROM public.workspaces WHERE id=w))::date THEN RAISE EXCEPTION 'Fecha de apertura futura.'; END IF;
 END IF;
 INSERT INTO public.accounts(id,workspace_id,name,kind,currency,last4,color_tone,is_hidden_from_liquid,created_at,updated_at)
 VALUES(acc,w,p->>'name',kind,'MXN',p->>'last4',CASE kind WHEN 'tarjeta_credito' THEN 'plum' WHEN 'ahorro' THEN 'teal' ELSE 'navy' END,kind IN('ahorro','inversion','cuenta_por_cobrar'),(p->>'createdAt')::timestamptz,(p->>'createdAt')::timestamptz);
 IF eid IS NOT NULL THEN
  signed:=CASE WHEN kind IN('tarjeta_credito','prestamo') THEN -amt ELSE amt END;
  INSERT INTO public.journal_entries(id,workspace_id,op_id,actor_user_id,operation_type,economic_date,status,description,tags,created_at)
  VALUES(eid,w,eop,actor,'opening_balance',dt,'reconciled','Saldo inicial '||(p->>'name'),ARRAY['saldo-inicial'],(o->>'createdAt')::timestamptz);
  INSERT INTO public.journal_lines(id,workspace_id,entry_id,account_id,signed_cents,currency)
  VALUES(al,w,eid,acc,signed,'MXN'),(el,w,eid,equity,-signed,'MXN');
  INSERT INTO public.sync_operations(workspace_id,op_id,actor_user_id,command_type,base_version,status,result_entry_id,command_fingerprint)
  VALUES(w,eop,actor,'opening_balance',0,'applied',eid,fp);
  INSERT INTO public.change_feed(workspace_id,entity_table,entity_id,action,actor_user_id) VALUES(w,'journal_entries',eid,'insert',actor);
 END IF;
 INSERT INTO public.sync_operations(workspace_id,op_id,actor_user_id,command_type,base_version,status,result_entry_id,command_fingerprint)
 VALUES(w,op,actor,'add_account',0,'applied',eid,fp);
 INSERT INTO public.audit_events(workspace_id,actor_user_id,event_type,metadata)
 VALUES(w,actor,'account_created',jsonb_build_object('account_id',acc,'op_id',op,'opening_entry_id',eid,'device_id',d));
 INSERT INTO public.account_creation_receipts(workspace_id,op_id,account_id,opening_entry_id,actor_user_id,device_id,fingerprint) VALUES(w,op,acc,eid,actor,d,fp);
 RETURN jsonb_build_object('ok',true,'idempotent',false,'opId',op,'accountId',acc,'openingEntryId',eid);
END $$;
REVOKE ALL ON FUNCTION public.apply_account_opening(jsonb) FROM PUBLIC,anon,authenticated;
