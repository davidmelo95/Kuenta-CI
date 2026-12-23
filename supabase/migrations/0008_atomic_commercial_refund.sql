-- NUBE-01-K: staged atomic commercial refund, not an exposed cloud API.
-- Core RPC is internal until all command families are safely enveloped.
REVOKE ALL ON FUNCTION public.apply_ledger_command(uuid,uuid,text,date,text,jsonb,uuid,text,uuid,bigint) FROM PUBLIC,anon,authenticated;
CREATE TABLE public.atomic_refund_commands (
 workspace_id uuid NOT NULL,
 op_id uuid NOT NULL,
 refund_entry_id uuid NOT NULL,
 actor_user_id uuid NOT NULL REFERENCES auth.users(id),
 fingerprint text NOT NULL CHECK(fingerprint ~ '^[0-9a-f]{64}$'),
 amount_cents bigint NOT NULL CHECK(amount_cents>0),
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(workspace_id,op_id),
 UNIQUE(workspace_id,refund_entry_id),
 FOREIGN KEY(workspace_id,refund_entry_id) REFERENCES public.commercial_refund_links(workspace_id,refund_entry_id)
);
ALTER TABLE public.atomic_refund_commands ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.atomic_refund_commands FROM PUBLIC,anon,authenticated;
CREATE TRIGGER immutable_atomic_refund BEFORE UPDATE OR DELETE ON public.atomic_refund_commands
FOR EACH ROW EXECUTE FUNCTION public.prevent_allocation_history_change();

CREATE FUNCTION public.post_commercial_refund(
 p_workspace uuid,p_op uuid,p_purchase uuid,p_destination uuid,p_amount text,p_date date,p_items jsonb
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE
 actor uuid:=auth.uid(); ws_currency text; fingerprint_value text;
 prior public.atomic_refund_commands%ROWTYPE;
 original public.journal_entries%ROWTYPE; purchase_total bigint; amount bigint;
 source_id uuid; expense_id uuid; source_kind text; dest public.accounts%ROWTYPE;
 result jsonb; refund_id uuid; refund_lines jsonb;
BEGIN
 IF actor IS NULL OR NOT public.is_workspace_member(p_workspace,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Devolución no autorizada.' USING ERRCODE='42501'; END IF;
 SELECT currency INTO ws_currency FROM public.workspaces WHERE id=p_workspace FOR UPDATE;
 IF NOT FOUND OR NOT public.is_workspace_member(p_workspace,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Devolución no autorizada.' USING ERRCODE='42501'; END IF;
 IF p_op IS NULL OR p_purchase IS NULL OR p_destination IS NULL OR p_amount IS NULL OR p_amount !~ '^[1-9][0-9]{0,18}$'
 OR p_date IS NULL OR p_items IS NULL OR jsonb_typeof(p_items)<>'array' THEN RAISE EXCEPTION 'Comando de devolución inválido.'; END IF;
 IF jsonb_array_length(p_items)>1000 OR octet_length(p_items::text)>2000000 THEN RAISE EXCEPTION 'Comando de devolución inválido.'; END IF;
 amount:=p_amount::bigint;
 fingerprint_value:=encode(sha256(convert_to(jsonb_build_object('schema',1,'actor',actor,'workspace',p_workspace,'op',p_op,
 'purchase',p_purchase,'destination',p_destination,'amount',p_amount,'date',p_date,'items',p_items)::text,'UTF8')),'hex');
 SELECT * INTO prior FROM public.atomic_refund_commands WHERE workspace_id=p_workspace AND op_id=p_op;
 IF FOUND THEN
  IF prior.actor_user_id<>actor OR prior.fingerprint<>fingerprint_value THEN RAISE EXCEPTION 'Conflicto de op_id de devolución.' USING ERRCODE='23505'; END IF;
  RETURN jsonb_build_object('ok',true,'idempotent',true,'entry_id',prior.refund_entry_id,'amountCents',prior.amount_cents::text);
 END IF;
 IF EXISTS(SELECT 1 FROM public.journal_entries WHERE workspace_id=p_workspace AND op_id=p_op) THEN RAISE EXCEPTION 'Conflicto de op_id de devolución.' USING ERRCODE='23505'; END IF;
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
 refund_lines:=jsonb_build_array(jsonb_build_object('account_id',expense_id,'signed_cents',(-amount)::text,'currency',ws_currency),
 jsonb_build_object('account_id',p_destination,'signed_cents',amount::text,'currency',ws_currency));
 result:=public.apply_ledger_command(p_workspace,p_op,'refund',p_date,'Devolución comercial',refund_lines,original.category_id,original.merchant);
 IF result->>'idempotent' IS DISTINCT FROM 'false' THEN RAISE EXCEPTION 'Evidencia de devolución incompleta.'; END IF;
 refund_id:=(result->>'entry_id')::uuid;
 PERFORM public.link_commercial_refund(p_workspace,p_purchase,refund_id,p_items);
 INSERT INTO public.atomic_refund_commands(workspace_id,op_id,refund_entry_id,actor_user_id,fingerprint,amount_cents)
 VALUES(p_workspace,p_op,refund_id,actor,fingerprint_value,amount);
 RETURN jsonb_build_object('ok',true,'idempotent',false,'entry_id',refund_id,'amountCents',amount::text);
END $$;
REVOKE ALL ON FUNCTION public.post_commercial_refund(uuid,uuid,uuid,uuid,text,date,jsonb) FROM PUBLIC,anon,authenticated;
