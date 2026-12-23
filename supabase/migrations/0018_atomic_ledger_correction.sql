-- NUBE-02-B4b: compose staged validators within a single transaction.
-- Only first correction of a posted ordinary entry, same operation family.
-- No public grants. Keep all three operation IDs reserved in sync_operations.
ALTER TABLE public.journal_entries ADD CONSTRAINT journal_replacement_same_space FOREIGN KEY(workspace_id,replaces_entry_id) REFERENCES public.journal_entries(workspace_id,id);
CREATE UNIQUE INDEX idx_journal_single_replacement ON public.journal_entries(workspace_id,replaces_entry_id) WHERE replaces_entry_id IS NOT NULL;
CREATE TABLE public.ledger_correction_receipts (
 workspace_id uuid NOT NULL,op_id uuid NOT NULL,original_entry_id uuid NOT NULL,reversal_entry_id uuid NOT NULL,replacement_entry_id uuid NOT NULL,
 reversal_op_id uuid NOT NULL,replacement_op_id uuid NOT NULL,
 actor_user_id uuid NOT NULL REFERENCES auth.users(id),device_id uuid NOT NULL REFERENCES public.user_devices(id),
 fingerprint text NOT NULL CHECK(fingerprint ~ '^[0-9a-f]{64}$'),created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(workspace_id,op_id),UNIQUE(workspace_id,original_entry_id),UNIQUE(workspace_id,reversal_entry_id),UNIQUE(workspace_id,replacement_entry_id),
 FOREIGN KEY(workspace_id,op_id) REFERENCES public.sync_operations(workspace_id,op_id),
 FOREIGN KEY(workspace_id,reversal_op_id) REFERENCES public.sync_operations(workspace_id,op_id),
 FOREIGN KEY(workspace_id,replacement_op_id) REFERENCES public.sync_operations(workspace_id,op_id),
 FOREIGN KEY(workspace_id,original_entry_id) REFERENCES public.journal_entries(workspace_id,id),
 FOREIGN KEY(workspace_id,reversal_entry_id) REFERENCES public.journal_entries(workspace_id,id),
 FOREIGN KEY(workspace_id,replacement_entry_id) REFERENCES public.journal_entries(workspace_id,id),
 CHECK(original_entry_id<>reversal_entry_id AND original_entry_id<>replacement_entry_id AND reversal_entry_id<>replacement_entry_id),
 CHECK(op_id<>reversal_op_id AND op_id<>replacement_op_id AND reversal_op_id<>replacement_op_id)
);
ALTER TABLE public.ledger_correction_receipts ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.ledger_correction_receipts FROM PUBLIC,anon,authenticated;
CREATE TRIGGER immutable_correction_receipt BEFORE UPDATE OR DELETE ON public.ledger_correction_receipts FOR EACH ROW EXECUTE FUNCTION public.prevent_allocation_history_change();

CREATE FUNCTION public.apply_ledger_correction(c jsonb) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid:=auth.uid(); w uuid; d uuid; op uuid; p jsonb; r jsonb; repl jsonb; k text; v text;
 original_id uuid; reversal_id uuid; replacement_id uuid; rop uuid; pop uuid; expected bigint; fp text;
 prior public.ledger_correction_receipts%ROWTYPE; orig public.journal_entries%ROWTYPE; answer jsonb;
 uuid_pattern text:='^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$';
BEGIN
 IF jsonb_typeof(c) IS DISTINCT FROM 'object' OR octet_length(c::text)>50000 THEN RAISE EXCEPTION 'Corrección inválida.'; END IF;
 IF (SELECT count(*) FROM jsonb_object_keys(c))<>9 OR NOT(c ?& ARRAY['protocolVersion','sourceSchemaVersion','workspaceId','deviceId','opId','baseVersion','createdAt','type','payload'])
 OR c->'protocolVersion' IS DISTINCT FROM '1'::jsonb OR c->'sourceSchemaVersion' IS DISTINCT FROM '32'::jsonb OR c->'type' IS DISTINCT FROM '"correct_entry"'::jsonb
 OR jsonb_typeof(c->'baseVersion') IS DISTINCT FROM 'string' OR c->>'baseVersion' !~ '^[1-9][0-9]{0,18}$' OR (c->>'baseVersion')::numeric>9223372036854775807 THEN RAISE EXCEPTION 'Corrección inválida.'; END IF;
 FOREACH k IN ARRAY ARRAY['workspaceId','deviceId','opId'] LOOP
  IF jsonb_typeof(c->k) IS DISTINCT FROM 'string' OR (c->>k) COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'UUID inválido.'; END IF;
 END LOOP;
 v:=c->>'createdAt';
 IF jsonb_typeof(c->'createdAt') IS DISTINCT FROM 'string' OR v !~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}Z$' OR left(v,4)='0000' OR to_char(v::timestamptz AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.MS"Z"')<>v THEN RAISE EXCEPTION 'Fecha inválida.'; END IF;
 w:=(c->>'workspaceId')::uuid;d:=(c->>'deviceId')::uuid;op:=(c->>'opId')::uuid;expected:=(c->>'baseVersion')::bigint;p:=c->'payload';
 IF jsonb_typeof(p) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Corrección inválida.'; END IF;
 IF (SELECT count(*) FROM jsonb_object_keys(p))<>2 OR NOT(p ?& ARRAY['reversal','replacement']) THEN RAISE EXCEPTION 'Corrección inválida.'; END IF;
 r:=p->'reversal';repl:=p->'replacement';
 IF jsonb_typeof(r) IS DISTINCT FROM 'object' OR jsonb_typeof(repl) IS DISTINCT FROM 'object'
 OR r->'type' IS DISTINCT FROM '"reverse_entry"'::jsonb OR r->'baseVersion' IS DISTINCT FROM c->'baseVersion'
 OR r->'workspaceId' IS DISTINCT FROM c->'workspaceId' OR repl->'workspaceId' IS DISTINCT FROM c->'workspaceId'
 OR r->'deviceId' IS DISTINCT FROM c->'deviceId' OR repl->'deviceId' IS DISTINCT FROM c->'deviceId'
 OR r->'protocolVersion' IS DISTINCT FROM c->'protocolVersion' OR repl->'protocolVersion' IS DISTINCT FROM c->'protocolVersion'
 OR r->'sourceSchemaVersion' IS DISTINCT FROM c->'sourceSchemaVersion' OR repl->'sourceSchemaVersion' IS DISTINCT FROM c->'sourceSchemaVersion'
 OR repl->'baseVersion' IS DISTINCT FROM '"0"'::jsonb THEN RAISE EXCEPTION 'Corrección incompatible.'; END IF;
 IF jsonb_typeof(r->'opId') IS DISTINCT FROM 'string' OR jsonb_typeof(repl->'opId') IS DISTINCT FROM 'string' OR (r->>'opId') COLLATE "C" !~ uuid_pattern OR (repl->>'opId') COLLATE "C" !~ uuid_pattern THEN RAISE EXCEPTION 'UUID inválido.'; END IF;
 rop:=(r->>'opId')::uuid;pop:=(repl->>'opId')::uuid;
 IF op IN(rop,pop) OR rop=pop THEN RAISE EXCEPTION 'Operaciones de corrección duplicadas.'; END IF;
 IF actor IS NULL OR NOT public.is_workspace_member(w,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Corrección no autorizada.' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.workspaces WHERE id=w AND currency='MXN' FOR UPDATE;
 IF NOT FOUND OR NOT public.is_workspace_member(w,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Corrección no autorizada.' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.user_devices WHERE id=d AND user_id=actor AND revoked_at IS NULL FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Corrección no autorizada.' USING ERRCODE='42501'; END IF;
 -- Normalize numeric version literals in the outer and both nested envelopes.
 fp:=encode(sha256(convert_to(jsonb_build_object('actor',actor,'command',
 jsonb_set(jsonb_set(jsonb_set(jsonb_set(jsonb_set(jsonb_set(c,'{protocolVersion}','1'::jsonb),'{sourceSchemaVersion}','32'::jsonb),'{payload,reversal,protocolVersion}','1'::jsonb),'{payload,reversal,sourceSchemaVersion}','32'::jsonb),'{payload,replacement,protocolVersion}','1'::jsonb),'{payload,replacement,sourceSchemaVersion}','32'::jsonb))::text,'UTF8')),'hex');
 SELECT * INTO prior FROM public.ledger_correction_receipts WHERE workspace_id=w AND op_id=op;
 IF FOUND THEN
  IF prior.actor_user_id<>actor OR prior.device_id<>d OR prior.fingerprint<>fp THEN RAISE EXCEPTION 'Conflicto de operación.' USING ERRCODE='23505'; END IF;
  RETURN jsonb_build_object('ok',true,'idempotent',true,'opId',op,'originalEntryId',prior.original_entry_id,'reversalEntryId',prior.reversal_entry_id,'replacementEntryId',prior.replacement_entry_id);
 END IF;
 IF EXISTS(SELECT 1 FROM public.sync_operations WHERE workspace_id=w AND op_id IN(op,rop,pop)) OR EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=w AND op_id IN(op,rop,pop)) THEN RAISE EXCEPTION 'Conflicto de operación.' USING ERRCODE='23505'; END IF;
 original_id:=(r->'payload'->>'originalEntryId')::uuid;
 SELECT * INTO orig FROM public.journal_entries WHERE workspace_id=w AND id=original_id FOR UPDATE;
 IF NOT FOUND OR orig.operation_type IS DISTINCT FROM repl->>'type' THEN RAISE EXCEPTION 'Tipo de corrección incompatible.'; END IF;
 -- Both subordinate RPCs validate independently and never accept supplied amounts
 -- for a reversal. Any later exception rolls back both subordinate receipts.
 answer:=public.apply_ledger_adjustment(r);
 IF answer->>'idempotent' IS DISTINCT FROM 'false' THEN RAISE EXCEPTION 'Reversión previamente aplicada.'; END IF;
 reversal_id:=(answer->>'entryId')::uuid;
 answer:=public.apply_ordinary_ledger(repl);
 IF answer->>'idempotent' IS DISTINCT FROM 'false' THEN RAISE EXCEPTION 'Reemplazo previamente aplicado.'; END IF;
 replacement_id:=(answer->>'entryId')::uuid;
 -- Do not silently invalidate a prior cash count. Conservative same-day guard.
 IF EXISTS(
 SELECT 1 FROM public.journal_lines affected JOIN public.journal_entries e ON e.workspace_id=affected.workspace_id AND e.id=affected.entry_id
 JOIN public.accounts a ON a.workspace_id=affected.workspace_id AND a.id=affected.account_id
 JOIN public.journal_lines counted ON counted.workspace_id=affected.workspace_id AND counted.account_id=affected.account_id
 JOIN public.journal_entries ce ON ce.workspace_id=counted.workspace_id AND ce.id=counted.entry_id
 WHERE affected.workspace_id=w AND affected.entry_id IN(original_id,replacement_id) AND a.kind='efectivo'
 AND ce.operation_type='cash_adjustment' AND ce.status IN('posted','reconciled') AND ce.reversed_entry_id IS NULL AND ce.economic_date>=e.economic_date
 ) THEN RAISE EXCEPTION 'Corrección requiere revisar arqueos posteriores.'; END IF;
 UPDATE public.journal_entries SET replaces_entry_id=original_id WHERE workspace_id=w AND id=replacement_id;
 INSERT INTO public.change_feed(workspace_id,entity_table,entity_id,action,actor_user_id) VALUES(w,'journal_entries',replacement_id,'update',actor);
 INSERT INTO public.sync_operations(workspace_id,op_id,actor_user_id,command_type,base_version,status,result_entry_id,command_fingerprint) VALUES(w,op,actor,'correct_entry',expected,'applied',replacement_id,fp);
 INSERT INTO public.audit_events(workspace_id,actor_user_id,event_type,metadata) VALUES(w,actor,'ledger_entry_corrected',jsonb_build_object('original_entry_id',original_id,'reversal_entry_id',reversal_id,'replacement_entry_id',replacement_id,'op_id',op,'device_id',d));
 INSERT INTO public.ledger_correction_receipts(workspace_id,op_id,original_entry_id,reversal_entry_id,replacement_entry_id,reversal_op_id,replacement_op_id,actor_user_id,device_id,fingerprint) VALUES(w,op,original_id,reversal_id,replacement_id,rop,pop,actor,d,fp);
 RETURN jsonb_build_object('ok',true,'idempotent',false,'opId',op,'originalEntryId',original_id,'reversalEntryId',reversal_id,'replacementEntryId',replacement_id);
END $$;
REVOKE ALL ON FUNCTION public.apply_ledger_correction(jsonb) FROM PUBLIC,anon,authenticated;
