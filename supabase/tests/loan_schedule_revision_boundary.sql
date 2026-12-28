-- Execute only AFTER all migrations and historical fixture suites.
DO $$
DECLARE t record; f record; s record; role_name text; privilege_name text;
BEGIN
 FOR t IN SELECT c.oid,c.relname,c.relrowsecurity FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
 WHERE n.nspname='public' AND c.relkind IN('r','p','v','m','f') LOOP
  IF t.relname<>ALL(ARRAY['profiles','user_devices','user_preferences','workspaces','workspace_members','invitations','accounts','categories','journal_entries','journal_lines','installment_plans','installment_schedule','loans_and_debts','shared_expenses','budgets','goals','recurring_rules','shopping_lists','shopping_items','price_observations','sync_operations','change_feed','conflicts','audit_events','workspace_presentation','user_presentation_overrides','presentation_events','budget_allocation_revisions','budget_member_allocations','purchase_attribution_revisions','purchase_attribution_members','expense_detail_headers','expense_detail_items','commercial_refund_links','commercial_refund_items','atomic_refund_commands','cloud_command_receipts','workspace_bootstrap_receipts','account_creation_receipts','category_command_receipts','ordinary_ledger_receipts','ledger_adjustment_receipts','ledger_correction_receipts','itemized_purchase_receipts','catalog_products','refund_reversal_receipts','historical_detail_receipts','credit_instruments','credit_instrument_receipts','msi_purchase_receipts','msi_installment_payment_receipts','msi_payment_change_receipts','msi_settlement_receipts','msi_settlement_quotas','msi_settlement_undo_receipts','msi_calendar_revision_receipts','msi_calendar_revision_items','msi_credit_refund_receipts','msi_credit_refund_reversal_receipts','msi_schedule_refund_receipts','msi_schedule_refund_items','msi_schedule_refund_undo','loan_contract_installments','loan_command_receipts','loan_payment_reversal_receipts','loan_payment_allocations','loan_interest_waivers','loan_payment_extra_components','loan_schedule_revision_receipts','loan_schedule_void_receipts']) THEN RAISE EXCEPTION 'Unclassified application relation: %',t.relname; END IF;
  IF NOT t.relrowsecurity THEN RAISE EXCEPTION 'RLS absent: %',t.relname; END IF;
  FOREACH role_name IN ARRAY ARRAY['anon','authenticated'] LOOP
   FOREACH privilege_name IN ARRAY ARRAY['SELECT','INSERT','UPDATE','DELETE','TRUNCATE','REFERENCES','TRIGGER'] LOOP
    IF has_table_privilege(role_name,t.oid,privilege_name) THEN RAISE EXCEPTION 'Effective table grant: % % %',role_name,t.relname,privilege_name; END IF;
   END LOOP;
   FOREACH privilege_name IN ARRAY ARRAY['SELECT','INSERT','UPDATE','REFERENCES'] LOOP
    IF has_any_column_privilege(role_name,t.oid,privilege_name) THEN RAISE EXCEPTION 'Effective column grant: % % %',role_name,t.relname,privilege_name; END IF;
   END LOOP;
  END LOOP;
 END LOOP;
 IF (SELECT count(*) FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='public' AND c.relkind IN('r','p'))<>70 THEN RAISE EXCEPTION 'Application relation inventory changed'; END IF;
 FOR f IN SELECT p.oid,p.proname,p.prosecdef FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
 WHERE n.nspname='public' AND NOT EXISTS(SELECT 1 FROM pg_depend d WHERE d.classid='pg_proc'::regclass AND d.objid=p.oid AND d.deptype='e') LOOP
  IF f.proname<>ALL(ARRAY['prevent_last_owner_removal','record_change_feed','is_workspace_member','create_workspace_with_owner','apply_ledger_command','health_ping','guard_member_identity_and_version','audit_member_access_change','change_workspace_member_access','valid_presentation','save_presentation','guard_allocated_budget','check_budget_allocation_total','prevent_allocation_history_change','save_budget_allocations','check_purchase_attribution_total','save_purchase_attribution','ordinary_expense_evidence','attach_expense_detail','link_commercial_refund','guard_purchase_refund_reversal','post_commercial_refund','guard_account_identity','bump_purchase_refund_revision','validate_refund_envelope','apply_cloud_refund','apply_workspace_bootstrap','apply_account_opening','guard_category_identity','apply_category_command','apply_ordinary_ledger','apply_ledger_adjustment','apply_ledger_correction','assert_cash_checkpoint','guard_booked_cash_lines','guard_booked_entry_identity','apply_itemized_purchase','guard_catalog_product_identity','validate_catalog_snapshot','apply_catalog_product_creation','guard_item_catalog_snapshot','guard_refund_historical_classification','guard_refund_link_classification','read_itemized_refund_evidence','apply_refund_reversal','attach_historical_detail_internal','apply_historical_refund_detail','guard_credit_instrument_identity','guard_account_instrument_collision','apply_credit_instrument_mutation','guard_entry_credit_provenance','guard_refund_credit_provenance','guard_staged_msi_entry','guard_staged_msi_refund','apply_msi_purchase','apply_msi_installment_payment','apply_msi_payment_change','apply_msi_settlement','apply_msi_settlement_undo','guard_msi_calendar_terms','guard_msi_calendar_payment_chronology','apply_msi_calendar_revision','guard_msi_credit_refund_reversal','apply_msi_credit_refund','apply_msi_credit_refund_reversal','msi_active_reduction','guard_msi_adjusted_credit_reversal','apply_msi_schedule_refund','guard_loan_ledger','guard_loan_account_lines','apply_contract_loan','apply_loan_payment_reversal','calculate_generated_loan_terms','apply_loan_schedule_revision']) THEN RAISE EXCEPTION 'Unclassified app routine: %',f.proname; END IF;
  FOREACH role_name IN ARRAY ARRAY['anon','authenticated'] LOOP
   IF has_function_privilege(role_name,f.oid,'EXECUTE') IS DISTINCT FROM (f.oid='public.health_ping()'::regprocedure) THEN RAISE EXCEPTION 'Unexpected RPC privilege: % %',role_name,f.proname; END IF;
  END LOOP;
  IF f.proname='health_ping' AND f.prosecdef THEN RAISE EXCEPTION 'Health probe must not be security definer'; END IF;
 END LOOP;
 FOR s IN SELECT c.oid,c.relname FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='public' AND c.relkind='S' LOOP
  FOREACH role_name IN ARRAY ARRAY['anon','authenticated'] LOOP
   FOREACH privilege_name IN ARRAY ARRAY['USAGE','SELECT','UPDATE'] LOOP
    IF has_sequence_privilege(role_name,s.oid,privilege_name) THEN RAISE EXCEPTION 'Effective sequence grant: % % %',role_name,s.relname,privilege_name; END IF;
   END LOOP;
  END LOOP;
 END LOOP;
END $$;
BEGIN;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub','aaaaaaaa-1111-4111-8111-aaaaaaaaaaaa',true);
DO $$
BEGIN
 IF public.health_ping()->>'ok' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'Health unavailable'; END IF;
 BEGIN
  PERFORM 1 FROM public.journal_entries;
  RAISE EXCEPTION 'Financial read unexpectedly allowed';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
 BEGIN
  PERFORM public.create_workspace_with_owner('No autorizado','personal');
  RAISE EXCEPTION 'Workspace creation unexpectedly allowed';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
SET LOCAL ROLE anon;
SELECT set_config('request.jwt.claim.sub','',true);
DO $$
BEGIN
 IF public.health_ping()->>'ok' IS DISTINCT FROM 'true' THEN RAISE EXCEPTION 'Anonymous health unavailable'; END IF;
 BEGIN
  PERFORM 1 FROM public.profiles;
  RAISE EXCEPTION 'Anonymous private read unexpectedly allowed';
 EXCEPTION WHEN insufficient_privilege THEN NULL; END;
END $$;
ROLLBACK;
\echo PASS NUBE-02-C3h/C3i final boundary: 70 classified relations, no client data grants, only health RPC, effective privilege audit
