-- NUBE-02-C1c: derive immutable commercial refund evidence from original item.
-- Do not consult the mutable product catalog or require an active category.
-- No client grant. This projection is not yet a sync/feed or granular ACL API.
CREATE FUNCTION public.guard_refund_historical_classification() RETURNS trigger
LANGUAGE plpgsql SET search_path=pg_catalog,pg_temp AS $$
BEGIN
 IF OLD.status IN('posted','reconciled','reversed') AND OLD.operation_type IN('expense','refund')
 AND (NEW.category_id,NEW.merchant) IS DISTINCT FROM (OLD.category_id,OLD.merchant) THEN
  RAISE EXCEPTION 'Clasificación comercial contabilizada inmutable.';
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER trg_refund_historical_classification BEFORE UPDATE ON public.journal_entries
FOR EACH ROW EXECUTE FUNCTION public.guard_refund_historical_classification();
REVOKE ALL ON FUNCTION public.guard_refund_historical_classification() FROM PUBLIC,anon,authenticated;

CREATE FUNCTION public.guard_refund_link_classification() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE original public.journal_entries%ROWTYPE; credit public.journal_entries%ROWTYPE;
BEGIN
 SELECT * INTO original FROM public.journal_entries WHERE workspace_id=NEW.workspace_id AND id=NEW.purchase_entry_id;
 IF NOT FOUND THEN RAISE EXCEPTION 'Compra original ausente.'; END IF;
 SELECT * INTO credit FROM public.journal_entries WHERE workspace_id=NEW.workspace_id AND id=NEW.refund_entry_id;
 IF NOT FOUND THEN RAISE EXCEPTION 'Devolución ausente.'; END IF;
 IF original.operation_type<>'expense' OR credit.operation_type<>'refund'
 OR (original.category_id,original.merchant) IS DISTINCT FROM (credit.category_id,credit.merchant) THEN
  RAISE EXCEPTION 'Devolución no conserva clasificación original.';
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER trg_refund_link_classification BEFORE INSERT ON public.commercial_refund_links
FOR EACH ROW EXECUTE FUNCTION public.guard_refund_link_classification();
REVOKE ALL ON FUNCTION public.guard_refund_link_classification() FROM PUBLIC,anon,authenticated;

CREATE FUNCTION public.read_itemized_refund_evidence(p_workspace uuid,p_purchase uuid)
RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE evidence jsonb;
BEGIN
 IF auth.uid() IS NULL OR NOT public.is_workspace_member(p_workspace,ARRAY['owner','editor','viewer']) THEN
  RAISE EXCEPTION 'Historial no autorizado.' USING ERRCODE='42501';
 END IF;
 SELECT jsonb_build_object(
  'purchaseEntryId',e.id,'currency',h.currency,'categoryId',e.category_id,'merchant',e.merchant,
  'status',e.status,'purchaseRevision',e.refund_revision::text,'purchaseCents',h.total_cents::text,
  'refundedCents',tot.amount::text,'remainingCents',(h.total_cents-tot.amount)::text,
  'items',COALESCE((
   SELECT jsonb_agg(jsonb_build_object('itemId',i.item_id,'description',i.description,
    'categoryId',i.category_id,'catalogSnapshot',i.catalog_snapshot,'originalCents',i.net_cents::text,
    'refundedCents',used.amount::text,'remainingCents',(i.net_cents-used.amount)::text)
    ORDER BY i.position)
   FROM public.expense_detail_items i
   CROSS JOIN LATERAL (
    SELECT COALESCE(sum(ri.amount_cents),0) AS amount
    FROM public.commercial_refund_items ri
    JOIN public.journal_entries re ON re.workspace_id=ri.workspace_id AND re.id=ri.refund_entry_id
    WHERE ri.workspace_id=i.workspace_id AND ri.purchase_entry_id=i.entry_id AND ri.item_id=i.item_id
    AND re.status IN('posted','reconciled')
   ) used
   WHERE i.workspace_id=e.workspace_id AND i.entry_id=e.id
  ),'[]'::jsonb),
  'refunds',COALESCE((
   SELECT jsonb_agg(jsonb_build_object('refundEntryId',r.refund_entry_id,'economicDate',re.economic_date,
     'status',re.status,'amountCents',r.amount_cents::text,'categoryId',e.category_id,'merchant',e.merchant,
     'items',COALESCE((
      SELECT jsonb_agg(jsonb_build_object('itemId',ri.item_id,'amountCents',ri.amount_cents::text,
       'categoryId',i.category_id,'catalogSnapshot',i.catalog_snapshot) ORDER BY i.position)
      FROM public.commercial_refund_items ri
      JOIN public.expense_detail_items i ON i.workspace_id=ri.workspace_id AND i.entry_id=ri.purchase_entry_id AND i.item_id=ri.item_id
      WHERE ri.workspace_id=r.workspace_id AND ri.refund_entry_id=r.refund_entry_id AND ri.purchase_entry_id=r.purchase_entry_id
     ),'[]'::jsonb)) ORDER BY re.economic_date,r.refund_entry_id)
   FROM public.commercial_refund_links r
   JOIN public.journal_entries re ON re.workspace_id=r.workspace_id AND re.id=r.refund_entry_id
   WHERE r.workspace_id=e.workspace_id AND r.purchase_entry_id=e.id
  ),'[]'::jsonb)
 ) INTO evidence
 FROM public.journal_entries e
 JOIN public.expense_detail_headers h ON h.workspace_id=e.workspace_id AND h.entry_id=e.id
 CROSS JOIN LATERAL (
  SELECT COALESCE(sum(r.amount_cents),0) AS amount FROM public.commercial_refund_links r
  JOIN public.journal_entries re ON re.workspace_id=r.workspace_id AND re.id=r.refund_entry_id
  WHERE r.workspace_id=e.workspace_id AND r.purchase_entry_id=e.id AND re.status IN('posted','reconciled')
 ) tot
 WHERE e.workspace_id=p_workspace AND e.id=p_purchase AND e.operation_type='expense';
 IF evidence IS NULL THEN RAISE EXCEPTION 'Historial no autorizado.' USING ERRCODE='42501'; END IF;
 RETURN evidence;
END $$;
REVOKE ALL ON FUNCTION public.read_itemized_refund_evidence(uuid,uuid) FROM PUBLIC,anon,authenticated;
