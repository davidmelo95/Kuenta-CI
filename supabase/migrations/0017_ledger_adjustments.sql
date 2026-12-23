-- NUBE-02-B4a: cash count with compare-to-book and narrow exact reversal.
-- No direct grants. Only ordinary staged receipts qualify for reversal.
CREATE TABLE public.ledger_adjustment_receipts (
 workspace_id uuid NOT NULL,op_id uuid NOT NULL,entry_id uuid NOT NULL,
 actor_user_id uuid NOT NULL REFERENCES auth.users(id),device_id uuid NOT NULL REFERENCES public.user_devices(id),
 fingerprint text NOT NULL CHECK(fingerprint ~ '^[0-9a-f]{64}$'),
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(workspace_id,op_id),UNIQUE(workspace_id,entry_id),
 FOREIGN KEY(workspace_id,op_id) REFERENCES public.sync_operations(workspace_id,op_id),
 FOREIGN KEY(workspace_id,entry_id) REFERENCES public.journal_entries(workspace_id,id)
);
ALTER TABLE public.ledger_adjustment_receipts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.ledger_adjustment_receipts FROM PUBLIC,anon,authenticated;
CREATE TRIGGER immutable_adjustment_receipt BEFORE UPDATE OR DELETE ON public.ledger_adjustment_receipts FOR EACH ROW EXECUTE FUNCTION public.prevent_allocation_history_change();
CREATE FUNCTION public.apply_ledger_adjustment(c jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid:=auth.uid(); w uuid; d uuid; op uuid; p jsonb; k text; v text; typ text; eid uuid; original_id uuid; cash_id uuid; cash_line uuid; counter_line uuid; counter_id uuid;
 expected bigint; expected_cash numeric; counted numeric; actual numeric; delta numeric; dt date; fp text;
 orig public.journal_entries%ROWTYPE; prior public.ledger_adjustment_receipts%ROWTYPE; item jsonb;
 original_ids uuid[]:=ARRAY[]::uuid[]; reversed_ids uuid[]:=ARRAY[]::uuid[]; oi uuid; ri uuid; n integer;
 uuid_pattern text:='^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$';
BEGIN
 IF jsonb_typeof(c) IS DISTINCT FROM 'object' OR octet_length(c::text)>20000 THEN RAISE EXCEPTION 'Ajuste inválido.'; END IF;
 IF (SELECT count(*) FROM jsonb_object_keys(c))<>9 OR NOT(c ?& ARRAY['protocolVersion','sourceSchemaVersion','workspaceId','deviceId','opId','baseVersion','createdAt','type','payload'])
 OR c->'protocolVersion' IS DISTINCT FROM '1'::jsonb OR c->'sourceSchemaVersion' IS DISTINCT FROM '32'::jsonb OR jsonb_typeof(c->'type') IS DISTINCT FROM 'string' OR c->>'type' NOT IN('cash_adjustment','reverse_entry') THEN RAISE EXCEPTION 'Ajuste inválido.'; END IF;
 FOREACH k IN ARRAY ARRAY['workspaceId','deviceId','opId'] LOOP
  IF jsonb_typeof(c->k) IS DISTINCT FROM 'string' OR (c->>k) COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'UUID inválido.'; END IF;
 END LOOP;
 v:=c->>'createdAt';
 IF jsonb_typeof(c->'createdAt') IS DISTINCT FROM 'string' OR v !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}Z$' OR left(v,4)='0000' OR to_char(v::timestamptz AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')<>v THEN RAISE EXCEPTION 'Fecha inválida.'; END IF;
 w:=(c->>'workspaceId')::uuid;d:=(c->>'deviceId')::uuid;op:=(c->>'opId')::uuid;typ:=c->>'type';p:=c->'payload';
 IF jsonb_typeof(p) IS DISTINCT FROM 'object' OR jsonb_typeof(p->'entryId') IS DISTINCT FROM 'string' OR (p->>'entryId') COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'Ajuste inválido.'; END IF;
 eid:=(p->>'entryId')::uuid;
 IF typ='cash_adjustment' THEN
  IF c->'baseVersion' IS DISTINCT FROM '"0"'::jsonb OR (SELECT count(*) FROM jsonb_object_keys(p))<>9 OR NOT(p ?& ARRAY['entryId','cashAccountId','cashLineId','counterLineId','economicDate','currency','expectedCents','countedCents','notes']) OR p->'currency' IS DISTINCT FROM '"MXN"'::jsonb THEN RAISE EXCEPTION 'Arqueo inválido.'; END IF;
  FOREACH k IN ARRAY ARRAY['cashAccountId','cashLineId','counterLineId'] LOOP
   IF jsonb_typeof(p->k) IS DISTINCT FROM 'string' OR (p->>k) COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'UUID inválido.'; END IF;
  END LOOP;
  cash_id:=(p->>'cashAccountId')::uuid;cash_line:=(p->>'cashLineId')::uuid;counter_line:=(p->>'counterLineId')::uuid;
  IF eid IN(cash_line,counter_line) OR cash_line=counter_line THEN RAISE EXCEPTION 'Identidades incompatibles.'; END IF;
  FOREACH k IN ARRAY ARRAY['expectedCents','countedCents'] LOOP
   IF jsonb_typeof(p->k) IS DISTINCT FROM 'string' OR p->>k !~ '^(0|-?[1-9][0-9]{0,18})$' OR abs((p->>k)::numeric)>9223372036854775807 THEN RAISE EXCEPTION 'Centavos inválidos.'; END IF;
  END LOOP;
  expected_cash:=(p->>'expectedCents')::numeric;counted:=(p->>'countedCents')::numeric;delta:=counted-expected_cash;expected:=0;
  IF counted<0 OR delta=0 OR abs(delta)>9223372036854775807 THEN RAISE EXCEPTION 'Diferencia de arqueo inválida.'; END IF;
  v:=p->>'economicDate';
  IF jsonb_typeof(p->'economicDate') IS DISTINCT FROM 'string' OR v !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' OR left(v,4)='0000' OR to_char(v::date,'YYYY-MM-DD')<>v THEN RAISE EXCEPTION 'Fecha inválida.'; END IF;
  dt:=v::date;
  IF p->'notes'<>'null'::jsonb AND (jsonb_typeof(p->'notes') IS DISTINCT FROM 'string' OR char_length(p->>'notes') NOT BETWEEN 1 AND 1000 OR p->>'notes'<>btrim(p->>'notes') OR (p->>'notes') COLLATE "C" ~ '[[:cntrl:]]') THEN RAISE EXCEPTION 'Nota inválida.'; END IF;
 ELSE
  IF (SELECT count(*) FROM jsonb_object_keys(p))<>4 OR NOT(p ?& ARRAY['entryId','originalEntryId','reason','lines']) OR jsonb_typeof(c->'baseVersion') IS DISTINCT FROM 'string' OR c->>'baseVersion' !~ '^[1-9][0-9]{0,18}$' OR (c->>'baseVersion')::numeric>9223372036854775807 THEN RAISE EXCEPTION 'Reversión inválida.'; END IF;
  expected:=(c->>'baseVersion')::bigint;
  IF jsonb_typeof(p->'originalEntryId') IS DISTINCT FROM 'string' OR (p->>'originalEntryId') COLLATE "C" !~ uuid_pattern OR jsonb_typeof(p->'reason') IS DISTINCT FROM 'string' OR char_length(p->>'reason') NOT BETWEEN 1 AND 1000 OR p->>'reason'<>btrim(p->>'reason') OR (p->>'reason') COLLATE "C" ~ '[[:cntrl:]]' OR jsonb_typeof(p->'lines') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Reversión inválida.'; END IF;
  original_id:=(p->>'originalEntryId')::uuid;
  IF original_id=eid OR jsonb_array_length(p->'lines') NOT BETWEEN 2 AND 3 THEN RAISE EXCEPTION 'Reversión inválida.'; END IF;
  FOR item IN SELECT value FROM jsonb_array_elements(p->'lines') LOOP
   IF jsonb_typeof(item) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Partidas inválidas.'; END IF;
   IF (SELECT count(*) FROM jsonb_object_keys(item))<>2 OR jsonb_typeof(item->'originalLineId') IS DISTINCT FROM 'string' OR jsonb_typeof(item->'reversalLineId') IS DISTINCT FROM 'string' OR (item->>'originalLineId') COLLATE "C" !~ uuid_pattern OR (item->>'reversalLineId') COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'Partidas inválidas.'; END IF;
   oi:=(item->>'originalLineId')::uuid;ri:=(item->>'reversalLineId')::uuid;
   IF oi=ri OR ri=eid OR oi=ANY(original_ids) OR oi=ANY(reversed_ids) OR ri=ANY(original_ids) OR ri=ANY(reversed_ids) THEN RAISE EXCEPTION 'Partidas duplicadas.'; END IF;
   original_ids:=array_append(original_ids,oi);reversed_ids:=array_append(reversed_ids,ri);
  END LOOP;
 END IF;
 IF actor IS NULL OR NOT public.is_workspace_member(w,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Ajuste no autorizado.' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.workspaces WHERE id=w AND currency='MXN' FOR UPDATE;
 IF NOT FOUND OR NOT public.is_workspace_member(w,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Ajuste no autorizado.' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.user_devices WHERE id=d AND user_id=actor AND revoked_at IS NULL FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Ajuste no autorizado.' USING ERRCODE='42501'; END IF;
 fp:=encode(sha256(convert_to(jsonb_build_object('actor',actor,'command',jsonb_set(jsonb_set(c,'{protocolVersion}','1'::jsonb),'{sourceSchemaVersion}','32'::jsonb))::text,'UTF8')),'hex');
 SELECT * INTO prior FROM public.ledger_adjustment_receipts WHERE workspace_id=w AND op_id=op;
 IF FOUND THEN
  IF prior.actor_user_id<>actor OR prior.device_id<>d OR prior.fingerprint<>fp THEN RAISE EXCEPTION 'Conflicto de operación.' USING ERRCODE='23505'; END IF;
  RETURN jsonb_build_object('ok',true,'idempotent',true,'opId',op,'entryId',prior.entry_id);
 END IF;
 IF EXISTS(SELECT 1 FROM public.sync_operations WHERE workspace_id=w AND op_id=op) OR EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=w AND (id=eid OR op_id=op)) OR EXISTS(SELECT 1 FROM public.journal_lines WHERE id IN(cash_line,counter_line) OR id=ANY(reversed_ids)) THEN RAISE EXCEPTION 'Conflicto de operación.' USING ERRCODE='23505'; END IF;
 IF typ='cash_adjustment' THEN
  IF dt>(clock_timestamp() AT TIME ZONE (SELECT timezone FROM public.workspaces WHERE id=w))::date THEN RAISE EXCEPTION 'Fecha futura no admitida.'; END IF;
  PERFORM 1 FROM public.accounts WHERE workspace_id=w AND id=cash_id AND kind='efectivo' AND currency='MXN' AND NOT is_archived FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Cuenta de efectivo incompatible.'; END IF;
  SELECT COALESCE(sum(l.signed_cents),0) INTO actual FROM public.journal_lines l JOIN public.journal_entries e ON e.workspace_id=l.workspace_id AND e.id=l.entry_id
  WHERE l.workspace_id=w AND l.account_id=cash_id AND l.currency='MXN' AND e.status IN('posted','reconciled','reversed') AND e.economic_date<=dt;
  IF actual<>expected_cash THEN RAISE EXCEPTION 'Saldo de arqueo desactualizado.' USING ERRCODE='40001'; END IF;
  SELECT id INTO counter_id FROM public.accounts WHERE workspace_id=w AND bootstrap_role=CASE WHEN delta<0 THEN 'gasto' ELSE 'ingreso' END AND currency='MXN' AND NOT is_archived FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Cuenta contable interna ausente.'; END IF;
  INSERT INTO public.journal_entries(id,workspace_id,op_id,actor_user_id,operation_type,economic_date,status,description,notes,tags,created_at)
  VALUES(eid,w,op,actor,'cash_adjustment',dt,'reconciled',CASE WHEN delta<0 THEN 'Ajuste por arqueo de efectivo (diferencia de caja faltante)' ELSE 'Ajuste por arqueo de efectivo (diferencia de caja sobrante)' END,p->>'notes',ARRAY['arqueo'],(c->>'createdAt')::timestamptz);
  INSERT INTO public.journal_lines(id,workspace_id,entry_id,account_id,signed_cents,currency) VALUES(cash_line,w,eid,cash_id,delta::bigint,'MXN'),(counter_line,w,eid,counter_id,(-delta)::bigint,'MXN');
 ELSE
  SELECT e.* INTO orig FROM public.journal_entries e JOIN public.ordinary_ledger_receipts a ON a.workspace_id=e.workspace_id AND a.entry_id=e.id
  WHERE e.workspace_id=w AND e.id=original_id FOR UPDATE OF e;
  IF NOT FOUND OR orig.status<>'posted' OR orig.reversed_entry_id IS NOT NULL OR orig.replaces_entry_id IS NOT NULL OR orig.installment_plan_id IS NOT NULL OR orig.loan_id IS NOT NULL OR orig.shared_expense_id IS NOT NULL OR orig.installment_number IS NOT NULL OR orig.shared_participant_id IS NOT NULL
  OR EXISTS(SELECT 1 FROM public.expense_detail_headers WHERE workspace_id=w AND entry_id=original_id)
  OR EXISTS(SELECT 1 FROM public.purchase_attribution_revisions WHERE workspace_id=w AND entry_id=original_id)
  OR EXISTS(SELECT 1 FROM public.commercial_refund_links WHERE workspace_id=w AND purchase_entry_id=original_id)
  OR EXISTS(SELECT 1 FROM public.installment_plans WHERE workspace_id=w AND entry_id=original_id)
  OR EXISTS(SELECT 1 FROM public.shared_expenses WHERE workspace_id=w AND entry_id=original_id) THEN RAISE EXCEPTION 'Reversión requiere contrato auxiliar o asiento vigente.'; END IF;
  IF orig.refund_revision<>expected THEN RAISE EXCEPTION 'Revisión de asiento desactualizada.' USING ERRCODE='40001'; END IF;
  SELECT count(*) INTO n FROM public.journal_lines WHERE workspace_id=w AND entry_id=original_id;
  IF n<>cardinality(original_ids) OR EXISTS(SELECT 1 FROM public.journal_lines WHERE workspace_id=w AND entry_id=original_id AND (NOT(id=ANY(original_ids)) OR currency<>'MXN' OR signed_cents=-9223372036854775808::numeric OR original_currency IS NOT NULL OR exchange_rate IS NOT NULL OR original_amount_cents IS NOT NULL)) OR EXISTS(SELECT 1 FROM public.journal_lines WHERE workspace_id=w AND entry_id=original_id GROUP BY currency HAVING sum(signed_cents)<>0) THEN RAISE EXCEPTION 'Partidas originales incompatibles.'; END IF;
  INSERT INTO public.journal_entries(id,workspace_id,op_id,actor_user_id,operation_type,economic_date,status,description,merchant,category_id,tags,notes,reversed_entry_id,created_at)
  VALUES(eid,w,op,actor,orig.operation_type,orig.economic_date,'posted','Reversa: '||orig.description,orig.merchant,orig.category_id,orig.tags||ARRAY['reversa'],p->>'reason',original_id,(c->>'createdAt')::timestamptz);
  INSERT INTO public.journal_lines(id,workspace_id,entry_id,account_id,signed_cents,currency)
  SELECT reversed_ids[array_position(original_ids,l.id)],w,eid,l.account_id,-l.signed_cents,l.currency FROM public.journal_lines l WHERE l.workspace_id=w AND l.entry_id=original_id;
  UPDATE public.journal_entries SET status='reversed',refund_revision=refund_revision+1 WHERE workspace_id=w AND id=original_id;
  INSERT INTO public.change_feed(workspace_id,entity_table,entity_id,action,actor_user_id) VALUES(w,'journal_entries',original_id,'update',actor);
 END IF;
 INSERT INTO public.sync_operations(workspace_id,op_id,actor_user_id,command_type,base_version,status,result_entry_id,command_fingerprint) VALUES(w,op,actor,typ,expected,'applied',eid,fp);
 INSERT INTO public.change_feed(workspace_id,entity_table,entity_id,action,actor_user_id) VALUES(w,'journal_entries',eid,'insert',actor);
 INSERT INTO public.audit_events(workspace_id,actor_user_id,event_type,metadata) VALUES(w,actor,typ,jsonb_build_object('entry_id',eid,'original_entry_id',original_id,'op_id',op,'device_id',d,'expected_cash',expected_cash::text,'counted_cash',counted::text));
 INSERT INTO public.ledger_adjustment_receipts(workspace_id,op_id,entry_id,actor_user_id,device_id,fingerprint) VALUES(w,op,eid,actor,d,fp);
 RETURN jsonb_build_object('ok',true,'idempotent',false,'opId',op,'entryId',eid);
END $$;
REVOKE ALL ON FUNCTION public.apply_ledger_adjustment(jsonb) FROM PUBLIC,anon,authenticated;
