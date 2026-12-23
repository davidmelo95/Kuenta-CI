-- NUBE-01-I: staged, append-only attribution of an existing ordinary purchase.
-- No budget-period copy: later rollups must select the current revision once
-- per entry and derive the eligible period/category from ledger evidence.
CREATE TABLE public.purchase_attribution_revisions (
 workspace_id uuid NOT NULL,
 entry_id uuid NOT NULL,
 revision bigint NOT NULL CHECK(revision>0),
 currency text NOT NULL CHECK(currency IN('MXN','USD','EUR')),
 economic_date date NOT NULL,
 purchase_cents bigint NOT NULL CHECK(purchase_cents>0),
 common_cents bigint NOT NULL CHECK(common_cents>=0 AND common_cents<=purchase_cents),
 actor_user_id uuid NOT NULL REFERENCES auth.users(id),
 reason text NOT NULL CHECK(char_length(trim(reason)) BETWEEN 1 AND 500),
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(workspace_id,entry_id,revision),
 FOREIGN KEY(workspace_id,entry_id) REFERENCES public.journal_entries(workspace_id,id)
);
CREATE TABLE public.purchase_attribution_members (
 workspace_id uuid NOT NULL,
 entry_id uuid NOT NULL,
 revision bigint NOT NULL,
 user_id uuid NOT NULL,
 amount_cents bigint NOT NULL CHECK(amount_cents>0),
 PRIMARY KEY(workspace_id,entry_id,revision,user_id),
 FOREIGN KEY(workspace_id,entry_id,revision) REFERENCES public.purchase_attribution_revisions(workspace_id,entry_id,revision),
 FOREIGN KEY(workspace_id,user_id) REFERENCES public.workspace_members(workspace_id,user_id)
);
ALTER TABLE public.purchase_attribution_revisions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.purchase_attribution_members ENABLE ROW LEVEL SECURITY;
CREATE POLICY purchase_attribution_read ON public.purchase_attribution_revisions FOR SELECT
 USING(public.is_workspace_member(workspace_id,ARRAY['owner','editor','viewer']));
CREATE POLICY purchase_attribution_members_read ON public.purchase_attribution_members FOR SELECT
 USING(public.is_workspace_member(workspace_id,ARRAY['owner','editor','viewer']));
REVOKE ALL ON public.purchase_attribution_revisions,public.purchase_attribution_members FROM PUBLIC,anon,authenticated;

CREATE FUNCTION public.check_purchase_attribution_total() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE expected bigint; actual numeric;
BEGIN
 SELECT purchase_cents-common_cents INTO expected FROM public.purchase_attribution_revisions
 WHERE workspace_id=NEW.workspace_id AND entry_id=NEW.entry_id AND revision=NEW.revision;
 IF NOT FOUND THEN RAISE EXCEPTION 'Revisión de consumo ausente.'; END IF;
 SELECT COALESCE(sum(amount_cents),0) INTO actual FROM public.purchase_attribution_members
 WHERE workspace_id=NEW.workspace_id AND entry_id=NEW.entry_id AND revision=NEW.revision;
 IF actual<>expected THEN RAISE EXCEPTION 'Consumo atribuido no cuadra con compra.'; END IF;
 RETURN NULL;
END $$;
CREATE CONSTRAINT TRIGGER trg_purchase_attribution_header_total AFTER INSERT ON public.purchase_attribution_revisions
DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.check_purchase_attribution_total();
CREATE CONSTRAINT TRIGGER trg_purchase_attribution_detail_total AFTER INSERT ON public.purchase_attribution_members
DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.check_purchase_attribution_total();
REVOKE ALL ON FUNCTION public.check_purchase_attribution_total() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER trg_purchase_attribution_header_immutable BEFORE UPDATE OR DELETE ON public.purchase_attribution_revisions
FOR EACH ROW EXECUTE FUNCTION public.prevent_allocation_history_change();
CREATE TRIGGER trg_purchase_attribution_detail_immutable BEFORE UPDATE OR DELETE ON public.purchase_attribution_members
FOR EACH ROW EXECUTE FUNCTION public.prevent_allocation_history_change();

CREATE FUNCTION public.save_purchase_attribution(
 p_workspace uuid,p_entry uuid,p_expected bigint,p_currency text,p_shares jsonb,p_reason text
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid:=auth.uid(); ws_currency text; source public.journal_entries%ROWTYPE;
 total numeric; allocated numeric:=0; old_revision bigint; new_revision bigint;
 item jsonb; subject uuid; amount bigint; seen uuid[]:=ARRAY[]::uuid[];
BEGIN
 IF actor IS NULL OR NOT public.is_workspace_member(p_workspace,ARRAY['owner','editor']) THEN
  RAISE EXCEPTION 'Atribución no autorizada.' USING ERRCODE='42501';
 END IF;
 SELECT currency INTO ws_currency FROM public.workspaces WHERE id=p_workspace FOR UPDATE;
 IF NOT FOUND OR NOT public.is_workspace_member(p_workspace,ARRAY['owner','editor']) THEN
  RAISE EXCEPTION 'Atribución no autorizada.' USING ERRCODE='42501';
 END IF;
 SELECT * INTO source FROM public.journal_entries WHERE workspace_id=p_workspace AND id=p_entry FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Compra no autorizada.' USING ERRCODE='42501'; END IF;
 IF source.operation_type<>'expense' OR source.status NOT IN('posted','reconciled')
 OR source.reversed_entry_id IS NOT NULL OR source.replaces_entry_id IS NOT NULL
 OR source.installment_plan_id IS NOT NULL OR source.loan_id IS NOT NULL
 OR source.shared_expense_id IS NOT NULL OR source.installment_number IS NOT NULL
 OR source.shared_participant_id IS NOT NULL THEN
  RAISE EXCEPTION 'Compra ordinaria vigente requerida.';
 END IF;
 IF p_currency IS DISTINCT FROM ws_currency OR EXISTS(
  SELECT 1 FROM public.journal_lines l JOIN public.accounts a ON a.workspace_id=l.workspace_id AND a.id=l.account_id
  WHERE l.workspace_id=p_workspace AND l.entry_id=p_entry
  AND (l.currency<>ws_currency OR a.currency<>ws_currency OR l.original_currency IS NOT NULL OR l.exchange_rate IS NOT NULL)
 ) THEN RAISE EXCEPTION 'Moneda incompatible con compra.'; END IF;
 SELECT COALESCE(sum(l.signed_cents) FILTER(WHERE a.kind='gasto'),0) INTO total
 FROM public.journal_lines l JOIN public.accounts a ON a.workspace_id=l.workspace_id AND a.id=l.account_id
 WHERE l.workspace_id=p_workspace AND l.entry_id=p_entry;
 IF total<=0 OR total>9223372036854775807::numeric THEN RAISE EXCEPTION 'Consumo original inválido.'; END IF;
 IF p_expected IS NULL OR p_expected<0 OR p_reason IS NULL OR char_length(trim(p_reason)) NOT BETWEEN 1 AND 500
 OR p_shares IS NULL OR jsonb_typeof(p_shares)<>'array' THEN RAISE EXCEPTION 'Atribución inválida.'; END IF;
 IF jsonb_array_length(p_shares)>500 OR octet_length(p_shares::text)>100000 THEN RAISE EXCEPTION 'Atribución inválida.'; END IF;
 SELECT COALESCE(max(revision),0) INTO old_revision FROM public.purchase_attribution_revisions WHERE workspace_id=p_workspace AND entry_id=p_entry;
 IF old_revision<>p_expected THEN RAISE EXCEPTION 'Conflicto de versión de consumo.' USING ERRCODE='40001'; END IF;
 FOR item IN SELECT value FROM jsonb_array_elements(p_shares) LOOP
  IF jsonb_typeof(item)<>'object' THEN RAISE EXCEPTION 'Atribución inválida.'; END IF;
  IF (SELECT count(*) FROM jsonb_object_keys(item))<>2 OR jsonb_typeof(item->'userId') IS DISTINCT FROM 'string'
  OR jsonb_typeof(item->'amountCents') IS DISTINCT FROM 'string' OR item->>'amountCents' !~ '^[1-9][0-9]{0,18}$' THEN RAISE EXCEPTION 'Atribución inválida.'; END IF;
  subject:=(item->>'userId')::uuid; amount:=(item->>'amountCents')::bigint;
  IF subject=ANY(seen) THEN RAISE EXCEPTION 'Integrante duplicado.'; END IF;
  IF NOT EXISTS(SELECT 1 FROM public.workspace_members WHERE workspace_id=p_workspace AND user_id=subject AND status='active') THEN
   RAISE EXCEPTION 'Integrante no activo en el espacio.' USING ERRCODE='42501';
  END IF;
  seen:=array_append(seen,subject); allocated:=allocated+amount;
 END LOOP;
 IF allocated>total THEN RAISE EXCEPTION 'Atribución excede consumo contabilizado.'; END IF;
 new_revision:=old_revision+1;
 INSERT INTO public.purchase_attribution_revisions(workspace_id,entry_id,revision,currency,economic_date,purchase_cents,common_cents,actor_user_id,reason)
 VALUES(p_workspace,p_entry,new_revision,ws_currency,source.economic_date,total::bigint,(total-allocated)::bigint,actor,trim(p_reason));
 INSERT INTO public.purchase_attribution_members(workspace_id,entry_id,revision,user_id,amount_cents)
 SELECT p_workspace,p_entry,new_revision,(value->>'userId')::uuid,(value->>'amountCents')::bigint FROM jsonb_array_elements(p_shares);
 RETURN jsonb_build_object('revision',new_revision::text,'purchaseCents',total::text,'commonCents',(total-allocated)::text);
END $$;
REVOKE ALL ON FUNCTION public.save_purchase_attribution(uuid,uuid,bigint,text,jsonb,text) FROM PUBLIC,anon,authenticated;
