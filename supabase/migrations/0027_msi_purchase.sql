-- NUBE-02-C2c: initial, unpaid MSI purchase; no separate installment postings.
ALTER TABLE public.installment_plans ADD CONSTRAINT installment_unique_purchase UNIQUE(workspace_id,entry_id);
ALTER TABLE public.journal_entries ADD CONSTRAINT journal_installment_plan_same_space FOREIGN KEY(workspace_id,installment_plan_id) REFERENCES public.installment_plans(workspace_id,id);
CREATE TABLE public.msi_purchase_receipts (
 workspace_id uuid NOT NULL,op_id uuid NOT NULL,purchase_op_id uuid NOT NULL,entry_id uuid NOT NULL,plan_id uuid NOT NULL,
 actor_user_id uuid NOT NULL REFERENCES auth.users(id),device_id uuid NOT NULL REFERENCES public.user_devices(id),
 fingerprint text NOT NULL CHECK(fingerprint ~ '^[0-9a-f]{64}$'),created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(workspace_id,op_id),UNIQUE(workspace_id,plan_id),UNIQUE(workspace_id,entry_id),UNIQUE(workspace_id,purchase_op_id),
 CHECK(op_id<>purchase_op_id),
 FOREIGN KEY(workspace_id,op_id) REFERENCES public.sync_operations(workspace_id,op_id),
 FOREIGN KEY(workspace_id,purchase_op_id) REFERENCES public.sync_operations(workspace_id,op_id),
 FOREIGN KEY(workspace_id,entry_id) REFERENCES public.journal_entries(workspace_id,id),
 FOREIGN KEY(workspace_id,plan_id) REFERENCES public.installment_plans(workspace_id,id)
);
ALTER TABLE public.msi_purchase_receipts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.msi_purchase_receipts FROM PUBLIC,anon,authenticated;
CREATE TRIGGER immutable_msi_purchase_receipt BEFORE UPDATE OR DELETE ON public.msi_purchase_receipts FOR EACH ROW EXECUTE FUNCTION public.prevent_allocation_history_change();

-- Until specialized payment/revision/refund contracts exist, prevent legacy
-- entry points from reversing a plan purchase or altering its plan link.
CREATE FUNCTION public.guard_staged_msi_entry() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
BEGIN
 IF TG_OP='UPDATE' THEN
  IF OLD.installment_plan_id IS NOT NULL AND (NEW.installment_plan_id,NEW.installment_number,NEW.status) IS DISTINCT FROM (OLD.installment_plan_id,OLD.installment_number,OLD.status) THEN RAISE EXCEPTION 'MSI requiere contrato especializado.'; END IF;
 END IF;
 IF NEW.reversed_entry_id IS NOT NULL AND EXISTS(SELECT 1 FROM public.installment_plans WHERE workspace_id=NEW.workspace_id AND entry_id=NEW.reversed_entry_id) THEN RAISE EXCEPTION 'MSI requiere contrato especializado.'; END IF;
 IF NEW.installment_plan_id IS NOT NULL AND (NEW.operation_type<>'expense' OR NEW.installment_number IS NOT NULL OR NOT EXISTS(SELECT 1 FROM public.installment_plans p WHERE p.workspace_id=NEW.workspace_id AND p.id=NEW.installment_plan_id AND p.entry_id=NEW.id)) THEN RAISE EXCEPTION 'Vínculo MSI incompatible.'; END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER trg_staged_msi_entry BEFORE INSERT OR UPDATE ON public.journal_entries FOR EACH ROW EXECUTE FUNCTION public.guard_staged_msi_entry();
REVOKE ALL ON FUNCTION public.guard_staged_msi_entry() FROM PUBLIC,anon,authenticated;
CREATE FUNCTION public.guard_staged_msi_refund() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
BEGIN
 IF EXISTS(SELECT 1 FROM public.installment_plans WHERE workspace_id=NEW.workspace_id AND entry_id=NEW.purchase_entry_id) THEN RAISE EXCEPTION 'MSI requiere contrato especializado.'; END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER trg_staged_msi_refund BEFORE INSERT ON public.commercial_refund_links FOR EACH ROW EXECUTE FUNCTION public.guard_staged_msi_refund();
REVOKE ALL ON FUNCTION public.guard_staged_msi_refund() FROM PUBLIC,anon,authenticated;

CREATE FUNCTION public.apply_msi_purchase(c jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid:=auth.uid();w uuid;d uuid;op uuid;pop uuid;pid uuid;eid uuid;acc uuid;
 p jsonb;purchase jsonb;q jsonb;k text;v text;description_text text;fp text;n integer;i integer;total bigint;dt date;due date;
 reply jsonb;prior public.msi_purchase_receipts%ROWTYPE;
 uuid_pattern text:='^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$';
BEGIN
 IF jsonb_typeof(c) IS DISTINCT FROM 'object' OR octet_length(c::text)>50000 THEN RAISE EXCEPTION 'Compra MSI inválida.'; END IF;
 IF (SELECT count(*) FROM jsonb_object_keys(c))<>9 OR NOT(c ?& ARRAY['protocolVersion','sourceSchemaVersion','workspaceId','deviceId','opId','baseVersion','createdAt','type','payload'])
 OR c->'protocolVersion' IS DISTINCT FROM '1'::jsonb OR c->'sourceSchemaVersion' IS DISTINCT FROM '32'::jsonb OR c->'baseVersion' IS DISTINCT FROM '"0"'::jsonb OR c->'type' IS DISTINCT FROM '"create_msi_purchase"'::jsonb THEN RAISE EXCEPTION 'Compra MSI inválida.'; END IF;
 FOREACH k IN ARRAY ARRAY['workspaceId','deviceId','opId'] LOOP
  IF jsonb_typeof(c->k) IS DISTINCT FROM 'string' OR (c->>k) COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'UUID inválido.'; END IF;
 END LOOP;
 v:=c->>'createdAt';
 IF jsonb_typeof(c->'createdAt') IS DISTINCT FROM 'string' OR v !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}Z$' OR left(v,4)='0000' OR to_char(v::timestamptz AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')<>v THEN RAISE EXCEPTION 'Fecha inválida.'; END IF;
 w:=(c->>'workspaceId')::uuid;d:=(c->>'deviceId')::uuid;op:=(c->>'opId')::uuid;p:=c->'payload';
 IF jsonb_typeof(p) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Compra MSI inválida.'; END IF;
 IF (SELECT count(*) FROM jsonb_object_keys(p))<>4 OR NOT(p ?& ARRAY['planId','description','months','purchase'])
 OR jsonb_typeof(p->'planId') IS DISTINCT FROM 'string' OR (p->>'planId') COLLATE "C" !~ uuid_pattern
 OR jsonb_typeof(p->'months') IS DISTINCT FROM 'number' OR (p->>'months')::numeric NOT BETWEEN 2 AND 60 OR trunc((p->>'months')::numeric)<>(p->>'months')::numeric
 OR jsonb_typeof(p->'description') IS DISTINCT FROM 'string' OR char_length(p->>'description') NOT BETWEEN 1 AND 280 OR p->>'description'<>btrim(p->>'description') OR (p->>'description') COLLATE "C" ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Compra MSI inválida.'; END IF;
 pid:=(p->>'planId')::uuid;n:=(p->>'months')::numeric::integer;description_text:=p->>'description';purchase:=p->'purchase';
 IF jsonb_typeof(purchase) IS DISTINCT FROM 'object' OR purchase->'type' IS DISTINCT FROM '"expense"'::jsonb OR purchase->'workspaceId' IS DISTINCT FROM c->'workspaceId' OR purchase->'deviceId' IS DISTINCT FROM c->'deviceId' OR purchase->'protocolVersion' IS DISTINCT FROM c->'protocolVersion' OR purchase->'sourceSchemaVersion' IS DISTINCT FROM c->'sourceSchemaVersion' OR purchase->'baseVersion' IS DISTINCT FROM '"0"'::jsonb OR jsonb_typeof(purchase->'opId') IS DISTINCT FROM 'string' OR (purchase->>'opId') COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'Compra MSI incompatible.'; END IF;
 pop:=(purchase->>'opId')::uuid;q:=purchase->'payload';
 IF pop=op OR jsonb_typeof(q) IS DISTINCT FROM 'object' OR q->>'description' IS DISTINCT FROM description_text||' ('||n||' MSI)' OR q->'tags' IS DISTINCT FROM '["msi"]'::jsonb OR q->'notes' IS DISTINCT FROM 'null'::jsonb THEN RAISE EXCEPTION 'Compra MSI incompatible.'; END IF;
 IF actor IS NULL OR NOT public.is_workspace_member(w,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Compra MSI no autorizada.' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.workspaces WHERE id=w AND currency='MXN' FOR UPDATE;
 IF NOT FOUND OR NOT public.is_workspace_member(w,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Compra MSI no autorizada.' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.user_devices WHERE id=d AND user_id=actor AND revoked_at IS NULL FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Compra MSI no autorizada.' USING ERRCODE='42501'; END IF;
 fp:=encode(sha256(convert_to(jsonb_build_object('actor',actor,'command',jsonb_set(jsonb_set(jsonb_set(jsonb_set(jsonb_set(c,'{protocolVersion}','1'::jsonb),'{sourceSchemaVersion}','32'::jsonb),'{payload,months}',to_jsonb(n)),'{payload,purchase,protocolVersion}','1'::jsonb),'{payload,purchase,sourceSchemaVersion}','32'::jsonb))::text,'UTF8')),'hex');
 SELECT * INTO prior FROM public.msi_purchase_receipts WHERE workspace_id=w AND op_id=op;
 IF FOUND THEN
  IF prior.actor_user_id<>actor OR prior.device_id<>d OR prior.fingerprint<>fp THEN RAISE EXCEPTION 'Conflicto de operación.' USING ERRCODE='23505'; END IF;
  RETURN jsonb_build_object('ok',true,'idempotent',true,'opId',op,'entryId',prior.entry_id,'planId',prior.plan_id,'planVersion','1');
 END IF;
 IF EXISTS(SELECT 1 FROM public.sync_operations WHERE workspace_id=w AND op_id IN(op,pop)) OR EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=w AND op_id IN(op,pop)) OR EXISTS(SELECT 1 FROM public.installment_plans WHERE workspace_id=w AND id=pid) THEN RAISE EXCEPTION 'Conflicto de operación.' USING ERRCODE='23505'; END IF;
 -- The child validator enforces canonical amount, date, active instrument and balanced legs.
 reply:=public.apply_ordinary_ledger(purchase);
 IF reply->>'idempotent' IS DISTINCT FROM 'false' THEN RAISE EXCEPTION 'Compra previamente aplicada.'; END IF;
 eid:=(reply->>'entryId')::uuid;acc:=(q->>'fromAccountId')::uuid;total:=(q->>'amountCents')::bigint;dt:=(q->>'economicDate')::date;
 IF pid IN(w,eid,acc,(q->>'debitLineId')::uuid,(q->>'creditLineId')::uuid) OR total<n OR extract(year FROM dt)<100 OR extract(year FROM dt+make_interval(months=>n-1))>9999 THEN RAISE EXCEPTION 'Calendario MSI incompatible.'; END IF;
 PERFORM 1 FROM public.accounts WHERE workspace_id=w AND id=acc AND kind='tarjeta_credito' AND currency='MXN' AND NOT is_archived FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'MSI requiere tarjeta de crédito.'; END IF;
 INSERT INTO public.installment_plans(id,workspace_id,card_account_id,entry_id,description,total_cents,months,purchase_date)
 VALUES(pid,w,acc,eid,description_text,total,n,dt);
 FOR i IN 1..n LOOP
  due:=(dt+make_interval(months=>i-1))::date;
  INSERT INTO public.installment_schedule(workspace_id,plan_id,installment_number,due_date,amount_cents,status)
  VALUES(w,pid,i,due,total/n+CASE WHEN i>n-total%n THEN 1 ELSE 0 END,CASE WHEN i=1 THEN 'facturada' ELSE 'futura' END);
 END LOOP;
 UPDATE public.journal_entries SET installment_plan_id=pid WHERE workspace_id=w AND id=eid;
 INSERT INTO public.change_feed(workspace_id,entity_table,entity_id,action,actor_user_id) VALUES(w,'journal_entries',eid,'update',actor);
 INSERT INTO public.sync_operations(workspace_id,op_id,actor_user_id,command_type,base_version,status,result_entry_id,command_fingerprint) VALUES(w,op,actor,'create_msi_purchase',0,'applied',eid,fp);
 INSERT INTO public.audit_events(workspace_id,actor_user_id,event_type,metadata) VALUES(w,actor,'msi_purchase_created',jsonb_build_object('entry_id',eid,'plan_id',pid,'op_id',op,'device_id',d));
 INSERT INTO public.msi_purchase_receipts(workspace_id,op_id,purchase_op_id,entry_id,plan_id,actor_user_id,device_id,fingerprint) VALUES(w,op,pop,eid,pid,actor,d,fp);
 RETURN jsonb_build_object('ok',true,'idempotent',false,'opId',op,'entryId',eid,'planId',pid,'planVersion','1');
END $$;
REVOKE ALL ON FUNCTION public.apply_msi_purchase(jsonb) FROM PUBLIC,anon,authenticated;
