-- NUBE-01-G: staged member budget limits, independent of financial postings.
-- Whole-space access only; no client grants until granular permissions and codecs.
ALTER TABLE public.budgets ADD COLUMN period text NOT NULL DEFAULT 'month'
 CHECK(period IN ('month','first_half','second_half'));
ALTER TABLE public.budgets ADD CONSTRAINT budgets_civil_month
 CHECK(month_key ~ '^[0-9]{4}-(0[1-9]|1[0-2])$' AND left(month_key,4)<>'0000');
ALTER TABLE public.budgets DROP CONSTRAINT budgets_workspace_id_category_key_month_key_key;
ALTER TABLE public.budgets ADD CONSTRAINT budgets_scope_period_unique UNIQUE(workspace_id,category_key,month_key,period);
DROP POLICY "editors_mutate_budgets" ON public.budgets;
REVOKE INSERT,UPDATE,DELETE,TRUNCATE ON public.budgets FROM PUBLIC,anon,authenticated;

CREATE TABLE public.budget_allocation_revisions (
 workspace_id uuid NOT NULL,
 budget_id uuid NOT NULL,
 revision bigint NOT NULL CHECK(revision>0),
 currency text NOT NULL CHECK(currency IN('MXN','USD','EUR')),
 limit_cents bigint NOT NULL CHECK(limit_cents>0),
 assigned_cents bigint NOT NULL CHECK(assigned_cents>=0 AND assigned_cents<=limit_cents),
 actor_user_id uuid NOT NULL REFERENCES auth.users(id),
 reason text NOT NULL CHECK(char_length(trim(reason)) BETWEEN 1 AND 500),
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(workspace_id,budget_id,revision),
 FOREIGN KEY(workspace_id,budget_id) REFERENCES public.budgets(workspace_id,id)
);
CREATE TABLE public.budget_member_allocations (
 workspace_id uuid NOT NULL,
 budget_id uuid NOT NULL,
 revision bigint NOT NULL,
 user_id uuid NOT NULL,
 amount_cents bigint NOT NULL CHECK(amount_cents>0),
 PRIMARY KEY(workspace_id,budget_id,revision,user_id),
 FOREIGN KEY(workspace_id,budget_id,revision) REFERENCES public.budget_allocation_revisions(workspace_id,budget_id,revision),
 FOREIGN KEY(workspace_id,user_id) REFERENCES public.workspace_members(workspace_id,user_id)
);
ALTER TABLE public.budget_allocation_revisions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.budget_member_allocations ENABLE ROW LEVEL SECURITY;
CREATE POLICY allocation_revisions_read ON public.budget_allocation_revisions FOR SELECT USING(public.is_workspace_member(workspace_id,ARRAY['owner','editor','viewer']));
CREATE POLICY allocation_members_read ON public.budget_member_allocations FOR SELECT USING(public.is_workspace_member(workspace_id,ARRAY['owner','editor','viewer']));
REVOKE ALL ON public.budget_allocation_revisions,public.budget_member_allocations FROM PUBLIC,anon,authenticated;

-- Preserve historical allocation scope. Changing the parent limit is staged
-- separately; it may never invalidate the current revision's assigned total.
CREATE FUNCTION public.guard_allocated_budget()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE latest public.budget_allocation_revisions%ROWTYPE;
BEGIN
 SELECT * INTO latest FROM public.budget_allocation_revisions
 WHERE workspace_id=OLD.workspace_id AND budget_id=OLD.id ORDER BY revision DESC LIMIT 1;
 IF FOUND THEN
  IF TG_OP='DELETE' THEN RAISE EXCEPTION 'Presupuesto con historial de asignaciones no se elimina.'; END IF;
  IF (NEW.workspace_id,NEW.id,NEW.category_key,NEW.month_key,NEW.period) IS DISTINCT FROM
     (OLD.workspace_id,OLD.id,OLD.category_key,OLD.month_key,OLD.period) THEN
   RAISE EXCEPTION 'Alcance de presupuesto con asignaciones inmutable.';
  END IF;
  IF NEW.limit_cents<latest.assigned_cents THEN RAISE EXCEPTION 'Límite inferior a asignaciones vigentes.'; END IF;
 END IF;
 IF TG_OP='DELETE' THEN RETURN OLD; END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER trg_guard_allocated_budget BEFORE UPDATE OR DELETE ON public.budgets
FOR EACH ROW EXECUTE FUNCTION public.guard_allocated_budget();
REVOKE ALL ON FUNCTION public.guard_allocated_budget() FROM PUBLIC,anon,authenticated;

-- Deferred check covers direct privileged maintenance too. Header and detail
-- must agree at transaction end, even if rows arrive in separate statements.
CREATE FUNCTION public.check_budget_allocation_total()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE w uuid; b uuid; v bigint; actual numeric; expected bigint;
BEGIN
 IF TG_OP='DELETE' THEN w:=OLD.workspace_id;b:=OLD.budget_id;v:=OLD.revision;
 ELSE w:=NEW.workspace_id;b:=NEW.budget_id;v:=NEW.revision; END IF;
 SELECT assigned_cents INTO expected FROM public.budget_allocation_revisions WHERE workspace_id=w AND budget_id=b AND revision=v;
 IF FOUND THEN
  SELECT COALESCE(sum(amount_cents),0) INTO actual FROM public.budget_member_allocations WHERE workspace_id=w AND budget_id=b AND revision=v;
  IF actual<>expected THEN RAISE EXCEPTION 'Detalle de asignaciones no cuadra con revisión.'; END IF;
 END IF;
 RETURN NULL;
END $$;
CREATE CONSTRAINT TRIGGER trg_alloc_revision_total AFTER INSERT OR UPDATE ON public.budget_allocation_revisions
DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.check_budget_allocation_total();
CREATE CONSTRAINT TRIGGER trg_alloc_detail_total AFTER INSERT OR UPDATE OR DELETE ON public.budget_member_allocations
DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION public.check_budget_allocation_total();
REVOKE ALL ON FUNCTION public.check_budget_allocation_total() FROM PUBLIC,anon,authenticated;

-- Append-only allocation revisions, including privileged accidental mutations.
CREATE FUNCTION public.prevent_allocation_history_change()
RETURNS trigger LANGUAGE plpgsql SET search_path=pg_catalog,pg_temp AS $$
BEGIN RAISE EXCEPTION 'Historial de asignaciones inmutable.'; END $$;
CREATE TRIGGER trg_alloc_revision_immutable BEFORE UPDATE OR DELETE ON public.budget_allocation_revisions FOR EACH ROW EXECUTE FUNCTION public.prevent_allocation_history_change();
CREATE TRIGGER trg_alloc_detail_immutable BEFORE UPDATE OR DELETE ON public.budget_member_allocations FOR EACH ROW EXECUTE FUNCTION public.prevent_allocation_history_change();
REVOKE ALL ON FUNCTION public.prevent_allocation_history_change() FROM PUBLIC,anon,authenticated;

CREATE FUNCTION public.save_budget_allocations(
 p_workspace uuid,p_budget uuid,p_expected_revision bigint,p_currency text,p_allocations jsonb,p_reason text
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE actor uuid:=auth.uid(); base public.budgets%ROWTYPE; currency_code text;
 old_revision bigint; next_revision bigint; allocated numeric:=0; item jsonb;
 subject uuid; amount bigint; seen uuid[]:=ARRAY[]::uuid[];
BEGIN
 IF actor IS NULL OR NOT public.is_workspace_member(p_workspace,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Asignación no autorizada.' USING ERRCODE='42501'; END IF;
 SELECT currency INTO currency_code FROM public.workspaces WHERE id=p_workspace FOR UPDATE;
 IF NOT FOUND OR NOT public.is_workspace_member(p_workspace,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Asignación no autorizada.' USING ERRCODE='42501'; END IF;
 SELECT * INTO base FROM public.budgets WHERE workspace_id=p_workspace AND id=p_budget FOR UPDATE;
 IF NOT FOUND THEN RAISE EXCEPTION 'Presupuesto no autorizado.' USING ERRCODE='42501'; END IF;
 IF p_currency IS DISTINCT FROM currency_code THEN RAISE EXCEPTION 'Moneda incompatible con presupuesto.'; END IF;
 IF p_expected_revision IS NULL OR p_expected_revision<0 OR p_reason IS NULL OR char_length(trim(p_reason)) NOT BETWEEN 1 AND 500
 OR p_allocations IS NULL OR jsonb_typeof(p_allocations)<>'array' THEN RAISE EXCEPTION 'Asignación inválida.'; END IF;
 IF jsonb_array_length(p_allocations)>500 OR octet_length(p_allocations::text)>100000 THEN RAISE EXCEPTION 'Asignación inválida.'; END IF;
 SELECT COALESCE(max(revision),0) INTO old_revision FROM public.budget_allocation_revisions WHERE workspace_id=p_workspace AND budget_id=p_budget;
 IF old_revision<>p_expected_revision THEN RAISE EXCEPTION 'Conflicto de versión de asignaciones.' USING ERRCODE='40001'; END IF;
 FOR item IN SELECT value FROM jsonb_array_elements(p_allocations) LOOP
  IF jsonb_typeof(item)<>'object' THEN RAISE EXCEPTION 'Asignación inválida.'; END IF;
  IF (SELECT count(*) FROM jsonb_object_keys(item))<>2 OR jsonb_typeof(item->'userId') IS DISTINCT FROM 'string' OR jsonb_typeof(item->'amountCents') IS DISTINCT FROM 'string'
   OR item->>'amountCents' !~ '^[1-9][0-9]{0,18}$' THEN RAISE EXCEPTION 'Asignación inválida.'; END IF;
  subject:=(item->>'userId')::uuid; amount:=(item->>'amountCents')::bigint;
  IF subject=ANY(seen) THEN RAISE EXCEPTION 'Integrante duplicado.'; END IF;
  IF NOT EXISTS(SELECT 1 FROM public.workspace_members WHERE workspace_id=p_workspace AND user_id=subject AND status='active') THEN RAISE EXCEPTION 'Integrante no activo en el espacio.' USING ERRCODE='42501'; END IF;
  seen:=array_append(seen,subject); allocated:=allocated+amount;
 END LOOP;
 IF allocated>base.limit_cents THEN RAISE EXCEPTION 'Asignaciones exceden presupuesto.'; END IF;
 next_revision:=old_revision+1;
 INSERT INTO public.budget_allocation_revisions(workspace_id,budget_id,revision,currency,limit_cents,assigned_cents,actor_user_id,reason)
 VALUES(p_workspace,p_budget,next_revision,currency_code,base.limit_cents,allocated::bigint,actor,trim(p_reason));
 INSERT INTO public.budget_member_allocations(workspace_id,budget_id,revision,user_id,amount_cents)
 SELECT p_workspace,p_budget,next_revision,(value->>'userId')::uuid,(value->>'amountCents')::bigint FROM jsonb_array_elements(p_allocations);
 RETURN jsonb_build_object('revision',next_revision::text,'limitCents',base.limit_cents::text,'assignedCents',allocated::text,'unassignedCents',(base.limit_cents-allocated)::text,'currency',currency_code);
END $$;
REVOKE ALL ON FUNCTION public.save_budget_allocations(uuid,uuid,bigint,text,jsonb,text) FROM PUBLIC,anon,authenticated;
