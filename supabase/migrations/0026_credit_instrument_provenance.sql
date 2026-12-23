-- NUBE-02-C2b: provenance identifies a plastic, not the authenticated actor.
ALTER TABLE public.journal_entries ADD COLUMN credit_line_account_id uuid, ADD COLUMN credit_instrument_id uuid;
ALTER TABLE public.journal_entries ADD CONSTRAINT journal_credit_instrument_pair CHECK((credit_line_account_id IS NULL)=(credit_instrument_id IS NULL));
ALTER TABLE public.journal_entries ADD CONSTRAINT journal_credit_instrument_fk FOREIGN KEY(workspace_id,credit_line_account_id,credit_instrument_id) REFERENCES public.credit_instruments(workspace_id,account_id,id);
CREATE FUNCTION public.guard_entry_credit_provenance() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE original public.journal_entries%ROWTYPE;
BEGIN
 IF TG_OP='UPDATE' THEN
  IF (NEW.credit_line_account_id,NEW.credit_instrument_id) IS DISTINCT FROM (OLD.credit_line_account_id,OLD.credit_instrument_id) THEN RAISE EXCEPTION 'Procedencia de tarjeta inmutable.'; END IF;
 END IF;
 IF NEW.reversed_entry_id IS NOT NULL THEN
  SELECT * INTO original FROM public.journal_entries WHERE workspace_id=NEW.workspace_id AND id=NEW.reversed_entry_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Asiento original ausente.'; END IF;
  IF TG_OP='INSERT' THEN
   IF NEW.credit_instrument_id IS NOT NULL AND (NEW.credit_line_account_id,NEW.credit_instrument_id) IS DISTINCT FROM (original.credit_line_account_id,original.credit_instrument_id) THEN RAISE EXCEPTION 'Procedencia de reversión incompatible.'; END IF;
   NEW.credit_line_account_id:=original.credit_line_account_id;NEW.credit_instrument_id:=original.credit_instrument_id;
  END IF;
 END IF;
 IF NEW.replaces_entry_id IS NOT NULL THEN
  SELECT * INTO original FROM public.journal_entries WHERE workspace_id=NEW.workspace_id AND id=NEW.replaces_entry_id;
  IF NOT FOUND OR (NEW.credit_line_account_id,NEW.credit_instrument_id) IS DISTINCT FROM (original.credit_line_account_id,original.credit_instrument_id) THEN RAISE EXCEPTION 'Corrección requiere conservar procedencia de tarjeta.'; END IF;
 END IF;
 IF NEW.credit_instrument_id IS NOT NULL AND NEW.operation_type NOT IN('expense','refund') THEN RAISE EXCEPTION 'Procedencia de tarjeta incompatible.'; END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER trg_entry_credit_provenance BEFORE INSERT OR UPDATE ON public.journal_entries FOR EACH ROW EXECUTE FUNCTION public.guard_entry_credit_provenance();
REVOKE ALL ON FUNCTION public.guard_entry_credit_provenance() FROM PUBLIC,anon,authenticated;
CREATE FUNCTION public.guard_refund_credit_provenance() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE purchase public.journal_entries%ROWTYPE; refund public.journal_entries%ROWTYPE;
BEGIN
 SELECT * INTO purchase FROM public.journal_entries WHERE workspace_id=NEW.workspace_id AND id=NEW.purchase_entry_id;
 SELECT * INTO refund FROM public.journal_entries WHERE workspace_id=NEW.workspace_id AND id=NEW.refund_entry_id;
 IF (purchase.credit_line_account_id,purchase.credit_instrument_id) IS DISTINCT FROM (refund.credit_line_account_id,refund.credit_instrument_id) THEN RAISE EXCEPTION 'Devolución requiere conservar procedencia de tarjeta.'; END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER trg_refund_credit_provenance BEFORE INSERT ON public.commercial_refund_links FOR EACH ROW EXECUTE FUNCTION public.guard_refund_credit_provenance();
REVOKE ALL ON FUNCTION public.guard_refund_credit_provenance() FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION public.apply_ordinary_ledger(c jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid:=auth.uid(); w uuid; d uuid; op uuid; p jsonb; k text; v text; v_type text;
 eid uuid; debit_line uuid; credit_line uuid; fee_line uuid; source_id uuid; target_id uuid; cat uuid; fee_account uuid;
 instrument_id uuid; capture_day date; debit_account uuid; credit_account uuid; n bigint; fee bigint; dt date; fp text;
 source_acc public.accounts%ROWTYPE; target_acc public.accounts%ROWTYPE; prior public.ordinary_ledger_receipts%ROWTYPE;
 funding text[]:=ARRAY['efectivo','debito','banco','ahorro','inversion'];
 uuid_pattern text:='^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$';
BEGIN
 IF jsonb_typeof(c) IS DISTINCT FROM 'object' OR octet_length(c::text)>20000 THEN RAISE EXCEPTION 'Movimiento inválido.'; END IF;
 IF (SELECT count(*) FROM jsonb_object_keys(c))<>9 OR NOT(c ?& ARRAY['protocolVersion','sourceSchemaVersion','workspaceId','deviceId','opId','baseVersion','createdAt','type','payload'])
 OR c->'protocolVersion' IS DISTINCT FROM '1'::jsonb OR c->'sourceSchemaVersion' IS DISTINCT FROM '32'::jsonb OR c->'baseVersion' IS DISTINCT FROM '"0"'::jsonb
 OR jsonb_typeof(c->'type') IS DISTINCT FROM 'string' OR c->>'type' NOT IN('income','expense','transfer','card_payment') THEN RAISE EXCEPTION 'Movimiento inválido.'; END IF;
 FOREACH k IN ARRAY ARRAY['workspaceId','deviceId','opId'] LOOP
  IF jsonb_typeof(c->k) IS DISTINCT FROM 'string' OR (c->>k) COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'UUID inválido.'; END IF;
 END LOOP;
 v:=c->>'createdAt';
 IF jsonb_typeof(c->'createdAt') IS DISTINCT FROM 'string' OR v !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}Z$' OR left(v,4)='0000' OR to_char(v::timestamptz AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')<>v THEN RAISE EXCEPTION 'Fecha inválida.'; END IF;
 w:=(c->>'workspaceId')::uuid;d:=(c->>'deviceId')::uuid;op:=(c->>'opId')::uuid;v_type:=c->>'type';p:=c->'payload';
 IF jsonb_typeof(p) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Movimiento inválido.'; END IF;
 IF (SELECT count(*) FROM jsonb_object_keys(p))<>(CASE WHEN p?'creditInstrumentId' THEN 16 ELSE 15 END) OR NOT(p ?& ARRAY['entryId','debitLineId','creditLineId','feeLineId','currency','amountCents','feeCents','economicDate','description','merchant','notes','tags','categoryId','fromAccountId','toAccountId'])
 OR p->'currency' IS DISTINCT FROM '"MXN"'::jsonb THEN RAISE EXCEPTION 'Movimiento inválido.'; END IF;
 FOREACH k IN ARRAY ARRAY['entryId','debitLineId','creditLineId','feeLineId','categoryId','fromAccountId','toAccountId'] LOOP
  IF k IN('feeLineId','categoryId','fromAccountId','toAccountId') AND p->k='null'::jsonb THEN CONTINUE; END IF;
  IF jsonb_typeof(p->k) IS DISTINCT FROM 'string' OR (p->>k) COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'UUID inválido.'; END IF;
 END LOOP;
 eid:=(p->>'entryId')::uuid;debit_line:=(p->>'debitLineId')::uuid;credit_line:=(p->>'creditLineId')::uuid;fee_line:=(p->>'feeLineId')::uuid;cat:=(p->>'categoryId')::uuid;source_id:=(p->>'fromAccountId')::uuid;target_id:=(p->>'toAccountId')::uuid;
 IF eid=w OR eid IN(debit_line,credit_line,fee_line) OR debit_line=credit_line OR fee_line IN(debit_line,credit_line) THEN RAISE EXCEPTION 'Identidades incompatibles.'; END IF;
 FOREACH k IN ARRAY ARRAY['amountCents','feeCents'] LOOP
  IF jsonb_typeof(p->k) IS DISTINCT FROM 'string' OR p->>k !~ '^(0|[1-9][0-9]{0,18})$' OR (p->>k)::numeric>9223372036854775807 THEN RAISE EXCEPTION 'Centavos inválidos.'; END IF;
 END LOOP;
 n:=(p->>'amountCents')::bigint;fee:=(p->>'feeCents')::bigint;
 IF n<=0 OR n::numeric+fee>9223372036854775807 OR (fee>0) IS DISTINCT FROM (fee_line IS NOT NULL)
 OR (v_type IN('income','expense') AND fee<>0) THEN RAISE EXCEPTION 'Importes incompatibles.'; END IF;
 IF (v_type='income' AND (source_id IS NOT NULL OR target_id IS NULL)) OR (v_type='expense' AND (source_id IS NULL OR target_id IS NOT NULL))
 OR (v_type IN('transfer','card_payment') AND (source_id IS NULL OR target_id IS NULL OR source_id=target_id OR cat IS NOT NULL OR p->'merchant'<>'null'::jsonb)) THEN RAISE EXCEPTION 'Cuentas incompatibles.'; END IF;
 v:=p->>'economicDate';
 IF jsonb_typeof(p->'economicDate') IS DISTINCT FROM 'string' OR v !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' OR left(v,4)='0000' OR to_char(v::date,'YYYY-MM-DD')<>v THEN RAISE EXCEPTION 'Fecha inválida.'; END IF;
 dt:=v::date;
 FOREACH k IN ARRAY ARRAY['description','merchant','notes'] LOOP
  IF k<>'description' AND p->k='null'::jsonb THEN CONTINUE; END IF;
  v:=p->>k;
  IF jsonb_typeof(p->k) IS DISTINCT FROM 'string' OR char_length(v) NOT BETWEEN 1 AND (CASE WHEN k='notes' THEN 1000 ELSE 300 END) OR v<>btrim(v) OR v COLLATE "C" ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'Texto inválido.'; END IF;
 END LOOP;
 IF jsonb_typeof(p->'tags') IS DISTINCT FROM 'array' THEN RAISE EXCEPTION 'Etiquetas inválidas.'; END IF;
 IF jsonb_array_length(p->'tags')>30 OR EXISTS(SELECT 1 FROM jsonb_array_elements(p->'tags') e(value) WHERE jsonb_typeof(e.value)<>'string' OR char_length(e.value#>>'{}') NOT BETWEEN 1 AND 80 OR (e.value#>>'{}')<>btrim(e.value#>>'{}') OR (e.value#>>'{}') COLLATE "C" ~ '[[:cntrl:]]')
 OR (SELECT count(DISTINCT e.value) FROM jsonb_array_elements(p->'tags') e(value))<>jsonb_array_length(p->'tags') THEN RAISE EXCEPTION 'Etiquetas inválidas.'; END IF;
 IF actor IS NULL OR NOT public.is_workspace_member(w,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Movimiento no autorizado.' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.workspaces WHERE id=w AND currency='MXN' FOR UPDATE;
 IF NOT FOUND OR NOT public.is_workspace_member(w,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Movimiento no autorizado.' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.user_devices WHERE id=d AND user_id=actor AND revoked_at IS NULL FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Movimiento no autorizado.' USING ERRCODE='42501'; END IF;
 fp:=encode(sha256(convert_to(jsonb_build_object('actor',actor,'command',jsonb_set(jsonb_set(c,'{protocolVersion}','1'::jsonb),'{sourceSchemaVersion}','32'::jsonb))::text,'UTF8')),'hex');
 SELECT * INTO prior FROM public.ordinary_ledger_receipts WHERE workspace_id=w AND op_id=op;
 IF FOUND THEN
  IF prior.actor_user_id<>actor OR prior.device_id<>d OR prior.fingerprint<>fp THEN RAISE EXCEPTION 'Conflicto de operación.' USING ERRCODE='23505'; END IF;
  RETURN jsonb_build_object('ok',true,'idempotent',true,'opId',op,'entryId',prior.entry_id);
 END IF;
 IF EXISTS(SELECT 1 FROM public.sync_operations WHERE workspace_id=w AND op_id=op) OR EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=w AND (id=eid OR op_id=op))
 OR EXISTS(SELECT 1 FROM public.journal_lines WHERE id IN(debit_line,credit_line,fee_line)) THEN RAISE EXCEPTION 'Conflicto de operación.' USING ERRCODE='23505'; END IF;
 IF dt>(clock_timestamp() AT TIME ZONE (SELECT timezone FROM public.workspaces WHERE id=w))::date THEN RAISE EXCEPTION 'Fecha futura no admitida.'; END IF;
 IF cat IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.categories a WHERE a.workspace_id=w AND a.id=cat AND a.flow=v_type AND NOT a.is_archived) THEN RAISE EXCEPTION 'Categoría incompatible.'; END IF;
 IF source_id IS NOT NULL THEN
  SELECT * INTO source_acc FROM public.accounts a WHERE a.workspace_id=w AND a.id=source_id AND a.currency='MXN' AND NOT a.is_archived FOR UPDATE;
  IF NOT FOUND OR NOT(source_acc.kind=ANY(funding) OR (v_type='expense' AND source_acc.kind='tarjeta_credito')) THEN RAISE EXCEPTION 'Origen incompatible.'; END IF;
 END IF;
 IF p?'creditInstrumentId' THEN
  IF v_type<>'expense' OR source_acc.kind IS DISTINCT FROM 'tarjeta_credito' OR jsonb_typeof(p->'creditInstrumentId') IS DISTINCT FROM 'string' OR (p->>'creditInstrumentId') COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'Procedencia de tarjeta incompatible.'; END IF;
  instrument_id:=(p->>'creditInstrumentId')::uuid;
  SELECT (clock_timestamp() AT TIME ZONE timezone)::date INTO capture_day FROM public.workspaces WHERE id=w;
  PERFORM 1 FROM public.credit_instruments i WHERE i.workspace_id=w AND i.account_id=source_id AND i.id=instrument_id AND i.active_from<=dt AND i.active_from<=capture_day AND i.archived_from IS NULL FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Tarjeta adicional inexistente o retirada.'; END IF;
 END IF;
 IF target_id IS NOT NULL THEN
  SELECT * INTO target_acc FROM public.accounts a WHERE a.workspace_id=w AND a.id=target_id AND a.currency='MXN' AND (NOT a.is_archived OR v_type='card_payment') FOR UPDATE;
  IF NOT FOUND OR (v_type='card_payment' AND target_acc.kind<>'tarjeta_credito') OR (v_type<>'card_payment' AND NOT target_acc.kind=ANY(funding)) THEN RAISE EXCEPTION 'Destino incompatible.'; END IF;
 END IF;
 IF v_type='income' THEN
  SELECT a.id INTO credit_account FROM public.accounts a WHERE a.workspace_id=w AND a.bootstrap_role='ingreso' AND a.kind='ingreso' AND a.currency='MXN' AND NOT a.is_archived FOR UPDATE;
  debit_account:=target_id;
 ELSIF v_type='expense' THEN
  SELECT a.id INTO debit_account FROM public.accounts a WHERE a.workspace_id=w AND a.bootstrap_role='gasto' AND a.kind='gasto' AND a.currency='MXN' AND NOT a.is_archived FOR UPDATE;
  credit_account:=source_id;
 ELSE debit_account:=target_id;credit_account:=source_id;
 END IF;
 IF debit_account IS NULL OR credit_account IS NULL THEN RAISE EXCEPTION 'Cuenta contable interna ausente.'; END IF;
 IF fee>0 THEN
  SELECT a.id INTO fee_account FROM public.accounts a WHERE a.workspace_id=w AND a.bootstrap_role='gasto' AND a.kind='gasto' AND a.currency='MXN' AND NOT a.is_archived FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Cuenta contable interna ausente.'; END IF;
 END IF;
 INSERT INTO public.journal_entries(id,workspace_id,op_id,actor_user_id,operation_type,economic_date,status,description,merchant,notes,tags,category_id,created_at,credit_line_account_id,credit_instrument_id)
 VALUES(eid,w,op,actor,v_type,dt,'posted',p->>'description',p->>'merchant',p->>'notes',ARRAY(SELECT jsonb_array_elements_text(p->'tags')),cat,(c->>'createdAt')::timestamptz,CASE WHEN instrument_id IS NOT NULL THEN source_id ELSE NULL END,instrument_id);
 INSERT INTO public.journal_lines(id,workspace_id,entry_id,account_id,signed_cents,currency)
 VALUES(debit_line,w,eid,debit_account,n,'MXN'),(credit_line,w,eid,credit_account,-(n+fee),'MXN');
 IF fee>0 THEN INSERT INTO public.journal_lines(id,workspace_id,entry_id,account_id,signed_cents,currency) VALUES(fee_line,w,eid,fee_account,fee,'MXN'); END IF;
 INSERT INTO public.sync_operations(workspace_id,op_id,actor_user_id,command_type,base_version,status,result_entry_id,command_fingerprint) VALUES(w,op,actor,v_type,0,'applied',eid,fp);
 INSERT INTO public.change_feed(workspace_id,entity_table,entity_id,action,actor_user_id) VALUES(w,'journal_entries',eid,'insert',actor);
 INSERT INTO public.audit_events(workspace_id,actor_user_id,event_type,metadata) VALUES(w,actor,'ordinary_ledger_posted',jsonb_build_object('entry_id',eid,'op_id',op,'device_id',d,'type',v_type));
 INSERT INTO public.ordinary_ledger_receipts(workspace_id,op_id,entry_id,actor_user_id,device_id,fingerprint) VALUES(w,op,eid,actor,d,fp);
 RETURN jsonb_build_object('ok',true,'idempotent',false,'opId',op,'entryId',eid);
END $$;
REVOKE ALL ON FUNCTION public.apply_ordinary_ledger(jsonb) FROM PUBLIC,anon,authenticated;

CREATE OR REPLACE FUNCTION public.apply_cloud_refund(c jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE
 actor uuid:=auth.uid(); ws_currency text; fingerprint_value text;
 prior public.cloud_command_receipts%ROWTYPE; p jsonb;
 p_workspace uuid; p_op uuid; p_purchase uuid; p_destination uuid; p_date date; p_items jsonb;
 device uuid; refund_id uuid; debit_id uuid; credit_id uuid; expected bigint; new_revision bigint;
 original public.journal_entries%ROWTYPE; purchase_total bigint; amount bigint;
 source_id uuid; expense_id uuid; source_kind text; dest public.accounts%ROWTYPE;
BEGIN
 PERFORM public.validate_refund_envelope(c);
 p:=c->'payload';
 p_workspace:=(c->>'workspaceId')::uuid; p_op:=(c->>'opId')::uuid; device:=(c->>'deviceId')::uuid;
 p_purchase:=(p->>'purchaseEntryId')::uuid; p_destination:=(p->>'destinationAccountId')::uuid;
 refund_id:=(p->>'refundEntryId')::uuid; debit_id:=(p->>'debitLineId')::uuid; credit_id:=(p->>'creditLineId')::uuid;
 p_date:=(p->>'economicDate')::date; p_items:=p->'items'; amount:=(p->>'amountCents')::bigint; expected:=(c->>'baseVersion')::bigint;
 IF actor IS NULL OR NOT public.is_workspace_member(p_workspace,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Devolución no autorizada.' USING ERRCODE='42501'; END IF;
 SELECT currency INTO ws_currency FROM public.workspaces WHERE id=p_workspace FOR UPDATE;
 IF NOT FOUND OR NOT public.is_workspace_member(p_workspace,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Devolución no autorizada.' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.user_devices WHERE id=device AND user_id=actor AND revoked_at IS NULL FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Dispositivo no autorizado.' USING ERRCODE='42501'; END IF;
 fingerprint_value:=encode(sha256(convert_to(jsonb_build_object('actor',actor,'command',jsonb_set(jsonb_set(c,'{protocolVersion}','1'::jsonb),'{sourceSchemaVersion}','32'::jsonb))::text,'UTF8')),'hex');
 SELECT * INTO prior FROM public.cloud_command_receipts WHERE workspace_id=p_workspace AND op_id=p_op;
 IF FOUND THEN
  IF prior.actor_user_id<>actor OR prior.device_id<>device OR prior.fingerprint<>fingerprint_value THEN RAISE EXCEPTION 'Conflicto de op_id de protocolo.' USING ERRCODE='23505'; END IF;
  RETURN jsonb_build_object('ok',true,'idempotent',true,'opId',p_op,'entryId',prior.entry_id,'purchaseRevision',prior.purchase_revision::text,'amountCents',prior.amount_cents::text);
 END IF;
 IF EXISTS(SELECT 1 FROM public.sync_operations WHERE workspace_id=p_workspace AND op_id=p_op)
 OR EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=p_workspace AND (id=refund_id OR op_id=p_op))
 OR EXISTS(SELECT 1 FROM public.journal_lines WHERE id IN(debit_id,credit_id)) THEN RAISE EXCEPTION 'Identificador de origen en conflicto.' USING ERRCODE='23505'; END IF;
 IF p->>'currency'<>ws_currency THEN RAISE EXCEPTION 'Moneda incompatible con evidencia.'; END IF;
 purchase_total:=public.ordinary_expense_evidence(p_workspace,p_purchase,'expense',ws_currency);
 SELECT * INTO original FROM public.journal_entries WHERE workspace_id=p_workspace AND id=p_purchase;
 IF p_date<original.economic_date OR p_date>(clock_timestamp() AT TIME ZONE (SELECT timezone FROM public.workspaces WHERE id=p_workspace))::date THEN RAISE EXCEPTION 'Fecha de devolución inválida.'; END IF;
 IF amount>purchase_total THEN RAISE EXCEPTION 'Devolución excede compra.'; END IF;
 -- Same two-leg ordinary purchase semantics as the local refund engine.
 IF (SELECT count(*) FROM public.journal_lines WHERE workspace_id=p_workspace AND entry_id=p_purchase)<>2 THEN RAISE EXCEPTION 'Compra no compatible con devolución ordinaria.'; END IF;
 PERFORM 1 FROM public.accounts WHERE workspace_id=p_workspace AND id IN(
 SELECT account_id FROM public.journal_lines WHERE workspace_id=p_workspace AND entry_id=p_purchase
 UNION SELECT p_destination) ORDER BY id FOR UPDATE;
 SELECT a.id INTO expense_id FROM public.journal_lines l JOIN public.accounts a ON a.workspace_id=l.workspace_id AND a.id=l.account_id
 WHERE l.workspace_id=p_workspace AND l.entry_id=p_purchase AND a.kind='gasto' AND l.signed_cents=purchase_total AND a.currency=ws_currency AND NOT a.is_archived;
 SELECT a.id,a.kind INTO source_id,source_kind FROM public.journal_lines l JOIN public.accounts a ON a.workspace_id=l.workspace_id AND a.id=l.account_id
 WHERE l.workspace_id=p_workspace AND l.entry_id=p_purchase AND a.kind IN('efectivo','debito','banco','ahorro','inversion','tarjeta_credito') AND l.signed_cents=-purchase_total AND a.currency=ws_currency;
 IF expense_id IS NULL OR source_id IS NULL THEN RAISE EXCEPTION 'Compra no compatible con devolución ordinaria.'; END IF;
 SELECT * INTO dest FROM public.accounts WHERE workspace_id=p_workspace AND id=p_destination AND currency=ws_currency AND NOT is_archived;
 IF NOT FOUND OR (source_kind='tarjeta_credito' AND p_destination<>source_id)
 OR (source_kind<>'tarjeta_credito' AND dest.kind NOT IN('efectivo','debito','banco','ahorro','inversion')) THEN RAISE EXCEPTION 'Cuenta de devolución incompatible.'; END IF;

 IF original.refund_revision<>expected THEN RAISE EXCEPTION 'Conflicto de revisión de compra.' USING ERRCODE='40001'; END IF;
 -- Exactly two derived inverse expense/funding legs; preserve client UUIDs.
 INSERT INTO public.journal_entries(id,workspace_id,op_id,actor_user_id,operation_type,economic_date,status,description,merchant,category_id,credit_line_account_id,credit_instrument_id)
 VALUES(refund_id,p_workspace,p_op,actor,'refund',p_date,'posted','Devolución: '||original.description,original.merchant,original.category_id,original.credit_line_account_id,original.credit_instrument_id);
 INSERT INTO public.journal_lines(id,workspace_id,entry_id,account_id,signed_cents,currency)
 VALUES(debit_id,p_workspace,refund_id,p_destination,amount,ws_currency),
 (credit_id,p_workspace,refund_id,expense_id,-amount,ws_currency);
 PERFORM public.link_commercial_refund(p_workspace,p_purchase,refund_id,p_items);
 SELECT refund_revision INTO new_revision FROM public.journal_entries WHERE workspace_id=p_workspace AND id=p_purchase;
 INSERT INTO public.sync_operations(workspace_id,op_id,actor_user_id,command_type,base_version,status,result_entry_id,command_fingerprint)
 VALUES(p_workspace,p_op,actor,'refund',expected,'applied',refund_id,fingerprint_value);
 INSERT INTO public.change_feed(workspace_id,entity_table,entity_id,action,actor_user_id)
 VALUES(p_workspace,'journal_entries',refund_id,'insert',actor),(p_workspace,'journal_entries',p_purchase,'update',actor);
 INSERT INTO public.audit_events(workspace_id,actor_user_id,event_type,metadata)
 VALUES(p_workspace,actor,'commercial_refund_posted',jsonb_build_object('entry_id',refund_id,'op_id',p_op,'purchase_entry_id',p_purchase,'device_id',device));
 INSERT INTO public.cloud_command_receipts(workspace_id,op_id,actor_user_id,device_id,protocol_version,fingerprint,entry_id,purchase_entry_id,amount_cents,purchase_revision)
 VALUES(p_workspace,p_op,actor,device,1,fingerprint_value,refund_id,p_purchase,amount,new_revision);
 RETURN jsonb_build_object('ok',true,'idempotent',false,'opId',p_op,'entryId',refund_id,'purchaseRevision',new_revision::text,'amountCents',amount::text);
END $$;
REVOKE ALL ON FUNCTION public.apply_cloud_refund(jsonb) FROM PUBLIC,anon,authenticated;


