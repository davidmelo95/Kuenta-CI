-- NUBE-01-M: explicit closed boundary for the dedicated Kuenta+ schema.
-- No financial or identity API is released yet. RLS policies remain as
-- defense in depth for future narrowly granted operations.
DO $$
DECLARE t text; f record; seq record; col record;
BEGIN
 FOREACH t IN ARRAY ARRAY['profiles','user_devices','user_preferences','workspaces','workspace_members','invitations','accounts','categories','journal_entries','journal_lines','installment_plans','installment_schedule','loans_and_debts','shared_expenses','budgets','goals','recurring_rules','shopping_lists','shopping_items','price_observations','sync_operations','change_feed','conflicts','audit_events','workspace_presentation','user_presentation_overrides','presentation_events','budget_allocation_revisions','budget_member_allocations','purchase_attribution_revisions','purchase_attribution_members','expense_detail_headers','expense_detail_items','commercial_refund_links','commercial_refund_items','atomic_refund_commands'] LOOP
  EXECUTE format('REVOKE ALL PRIVILEGES ON TABLE public.%I FROM PUBLIC, anon, authenticated',t);
  -- Also remove column-specific grants (table REVOKE alone is insufficient).
  FOR col IN SELECT a.attname FROM pg_attribute a WHERE a.attrelid=format('public.%I',t)::regclass AND a.attnum>0 AND NOT a.attisdropped LOOP
   EXECUTE format('REVOKE ALL PRIVILEGES (%I) ON TABLE public.%I FROM PUBLIC, anon, authenticated',col.attname,t);
  END LOOP;
 END LOOP;
 FOR f IN SELECT p.oid::regprocedure AS signature FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
 WHERE n.nspname='public' AND p.proname=ANY(ARRAY['prevent_last_owner_removal','record_change_feed','is_workspace_member','create_workspace_with_owner','apply_ledger_command','health_ping','guard_member_identity_and_version','audit_member_access_change','change_workspace_member_access','valid_presentation','save_presentation','guard_allocated_budget','check_budget_allocation_total','prevent_allocation_history_change','save_budget_allocations','check_purchase_attribution_total','save_purchase_attribution','ordinary_expense_evidence','attach_expense_detail','link_commercial_refund','guard_purchase_refund_reversal','post_commercial_refund','guard_account_identity']) LOOP
  EXECUTE format('REVOKE ALL PRIVILEGES ON FUNCTION %s FROM PUBLIC, anon, authenticated',f.signature);
 END LOOP;
 -- Sequences owned by managed table columns, not unrelated extension objects.
 FOR seq IN SELECT DISTINCT s.oid::regclass AS qualified FROM pg_class s JOIN pg_depend d ON d.classid='pg_class'::regclass AND d.objid=s.oid
 JOIN pg_class t ON t.oid=d.refobjid JOIN pg_namespace n ON n.oid=t.relnamespace
 WHERE s.relkind='S' AND d.deptype IN('a','i') AND n.nspname='public' AND t.relname=ANY(ARRAY['profiles','user_devices','user_preferences','workspaces','workspace_members','invitations','accounts','categories','journal_entries','journal_lines','installment_plans','installment_schedule','loans_and_debts','shared_expenses','budgets','goals','recurring_rules','shopping_lists','shopping_items','price_observations','sync_operations','change_feed','conflicts','audit_events','workspace_presentation','user_presentation_overrides','presentation_events','budget_allocation_revisions','budget_member_allocations','purchase_attribution_revisions','purchase_attribution_members','expense_detail_headers','expense_detail_items','commercial_refund_links','commercial_refund_items','atomic_refund_commands']) LOOP
  EXECUTE format('REVOKE ALL PRIVILEGES ON SEQUENCE %s FROM PUBLIC, anon, authenticated',seq.qualified);
 END LOOP;
END $$;
-- The only intentionally exposed app RPC is a minimal, non-definer health probe.
CREATE OR REPLACE FUNCTION public.health_ping() RETURNS jsonb
LANGUAGE sql STABLE SECURITY INVOKER SET search_path=pg_catalog,pg_temp
AS $$ SELECT jsonb_build_object('ok',true,'ts',now()); $$;
GRANT EXECUTE ON FUNCTION public.health_ping() TO anon,authenticated;
-- Membership helper stays callable for RLS when a future migration explicitly
-- grants table reads; no client table permissions are present now.
-- It can answer only membership of the current auth.uid() and is not exposed here.
