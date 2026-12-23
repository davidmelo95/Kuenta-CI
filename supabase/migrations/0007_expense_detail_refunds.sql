-- NUBE-01-J: staged detail and commercial refund evidence.
-- Existing ledger remains financial authority; no client access to new tables/RPCs.
CREATE TABLE public.expense_detail_headers (
 workspace_id uuid NOT NULL, entry_id uuid NOT NULL,
 total_cents bigint NOT NULL CHECK(total_cents>0),
 currency text NOT NULL CHECK(currency IN('MXN','USD','EUR')),
 actor_user_id uuid NOT NULL REFERENCES auth.users(id),
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(workspace_id,entry_id),
 FOREIGN KEY(workspace_id,entry_id) REFERENCES public.journal_entries(workspace_id,id)
);
CREATE TABLE public.expense_detail_items (
 workspace_id uuid NOT NULL, entry_id uuid NOT NULL,
 item_id text NOT NULL CHECK(char_length(trim(item_id)) BETWEEN 1 AND 160),
 position integer NOT NULL CHECK(position BETWEEN 1 AND 1000),
 description text NOT NULL CHECK(char_length(trim(description)) BETWEEN 1 AND 300),
 quantity text NOT NULL CHECK(quantity ~ '^[0-9]{1,12}(\.[0-9]{1,6})?$' AND quantity ~ '[1-9]'),
 unit text NOT NULL CHECK(char_length(trim(unit)) BETWEEN 1 AND 32),
 category_id uuid,
 gross_cents bigint NOT NULL CHECK(gross_cents>=0),
 discount_cents bigint NOT NULL CHECK(discount_cents>=0 AND discount_cents<=gross_cents),
 tax_cents bigint NOT NULL CHECK(tax_cents>=0),
 net_cents bigint NOT NULL CHECK(net_cents>=0 AND gross_cents::numeric-discount_cents+tax_cents=net_cents),
 PRIMARY KEY(workspace_id,entry_id,item_id),
 UNIQUE(workspace_id,entry_id,position),
 FOREIGN KEY(workspace_id,entry_id) REFERENCES public.expense_detail_headers(workspace_id,entry_id),
 FOREIGN KEY(workspace_id,category_id) REFERENCES public.categories(workspace_id,id)
);
CREATE TABLE public.commercial_refund_links (
 workspace_id uuid NOT NULL, refund_entry_id uuid NOT NULL, purchase_entry_id uuid NOT NULL,
 amount_cents bigint NOT NULL CHECK(amount_cents>0),
 currency text NOT NULL CHECK(currency IN('MXN','USD','EUR')),
 actor_user_id uuid NOT NULL REFERENCES auth.users(id),
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(workspace_id,refund_entry_id),
 UNIQUE(workspace_id,refund_entry_id,purchase_entry_id),
 CHECK(refund_entry_id<>purchase_entry_id),
 FOREIGN KEY(workspace_id,refund_entry_id) REFERENCES public.journal_entries(workspace_id,id),
 FOREIGN KEY(workspace_id,purchase_entry_id) REFERENCES public.journal_entries(workspace_id,id)
);
CREATE TABLE public.commercial_refund_items (
 workspace_id uuid NOT NULL, refund_entry_id uuid NOT NULL, purchase_entry_id uuid NOT NULL,
 item_id text NOT NULL, amount_cents bigint NOT NULL CHECK(amount_cents>0),
 PRIMARY KEY(workspace_id,refund_entry_id,item_id),
 FOREIGN KEY(workspace_id,refund_entry_id,purchase_entry_id) REFERENCES public.commercial_refund_links(workspace_id,refund_entry_id,purchase_entry_id),
 FOREIGN KEY(workspace_id,purchase_entry_id,item_id) REFERENCES public.expense_detail_items(workspace_id,entry_id,item_id)
);
DO $$ DECLARE t text; BEGIN
 FOREACH t IN ARRAY ARRAY['expense_detail_headers','expense_detail_items','commercial_refund_links','commercial_refund_items'] LOOP
  EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY',t);
  EXECUTE format('CREATE POLICY read_full_space ON public.%I FOR SELECT USING(public.is_workspace_member(workspace_id,ARRAY[''owner'',''editor'',''viewer'']))',t);
  EXECUTE format('REVOKE ALL ON public.%I FROM PUBLIC,anon,authenticated',t);
  EXECUTE format('CREATE TRIGGER immutable_history BEFORE UPDATE OR DELETE ON public.%I FOR EACH ROW EXECUTE FUNCTION public.prevent_allocation_history_change()',t);
 END LOOP;
END $$;

-- Shared ledger check, not a public endpoint.
CREATE FUNCTION public.ordinary_expense_evidence(p_workspace uuid,p_entry uuid,p_type text,p_currency text)
RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE e public.journal_entries%ROWTYPE; amount numeric;
BEGIN
 SELECT * INTO e FROM public.journal_entries WHERE workspace_id=p_workspace AND id=p_entry FOR UPDATE;
 IF NOT FOUND OR e.operation_type<>p_type OR e.status NOT IN('posted','reconciled')
 OR e.reversed_entry_id IS NOT NULL OR e.replaces_entry_id IS NOT NULL OR e.installment_plan_id IS NOT NULL
 OR e.installment_number IS NOT NULL OR e.loan_id IS NOT NULL OR e.shared_expense_id IS NOT NULL OR e.shared_participant_id IS NOT NULL THEN
  RAISE EXCEPTION 'Evidencia contable ordinaria vigente requerida.';
 END IF;
 IF EXISTS(SELECT 1 FROM public.journal_lines l JOIN public.accounts a ON a.workspace_id=l.workspace_id AND a.id=l.account_id
 WHERE l.workspace_id=p_workspace AND l.entry_id=p_entry AND (l.currency<>p_currency OR a.currency<>p_currency OR l.original_currency IS NOT NULL OR l.exchange_rate IS NOT NULL)) THEN
  RAISE EXCEPTION 'Moneda incompatible con evidencia.';
 END IF;
 SELECT COALESCE(sum(l.signed_cents) FILTER(WHERE a.kind='gasto'),0) INTO amount
 FROM public.journal_lines l JOIN public.accounts a ON a.workspace_id=l.workspace_id AND a.id=l.account_id
 WHERE l.workspace_id=p_workspace AND l.entry_id=p_entry;
 IF p_type='refund' THEN amount:=-amount; END IF;
 IF amount<=0 OR amount>9223372036854775807::numeric THEN RAISE EXCEPTION 'Consumo contable inválido.'; END IF;
 RETURN amount::bigint;
END $$;
REVOKE ALL ON FUNCTION public.ordinary_expense_evidence(uuid,uuid,text,text) FROM PUBLIC,anon,authenticated;

CREATE FUNCTION public.attach_expense_detail(p_workspace uuid,p_entry uuid,p_items jsonb)
RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE currency_code text; total bigint; actual numeric; row jsonb; n integer:=0;
BEGIN
 IF NOT public.is_workspace_member(p_workspace,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Detalle no autorizado.' USING ERRCODE='42501'; END IF;
 SELECT currency INTO currency_code FROM public.workspaces WHERE id=p_workspace FOR UPDATE;
 IF NOT FOUND OR NOT public.is_workspace_member(p_workspace,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Detalle no autorizado.' USING ERRCODE='42501'; END IF;
 total:=public.ordinary_expense_evidence(p_workspace,p_entry,'expense',currency_code);
 IF EXISTS(SELECT 1 FROM public.commercial_refund_links WHERE workspace_id=p_workspace AND purchase_entry_id=p_entry) THEN RAISE EXCEPTION 'Desglose posterior a devolución requiere migración histórica.'; END IF;
 IF p_items IS NULL OR jsonb_typeof(p_items)<>'array' THEN RAISE EXCEPTION 'Desglose inválido.'; END IF;
 IF jsonb_array_length(p_items) NOT BETWEEN 1 AND 1000 OR octet_length(p_items::text)>2000000 THEN RAISE EXCEPTION 'Desglose inválido.'; END IF;
 INSERT INTO public.expense_detail_headers VALUES(p_workspace,p_entry,total,currency_code,auth.uid(),clock_timestamp());
 FOR row IN SELECT value FROM jsonb_array_elements(p_items) LOOP
  n:=n+1;
  IF jsonb_typeof(row)<>'object' THEN RAISE EXCEPTION 'Artículo inválido.'; END IF;
  IF EXISTS(SELECT 1 FROM jsonb_object_keys(row) k WHERE k NOT IN('id','description','quantity','unit','categoryId','grossCents','discountCents','taxCents','netCents'))
  OR EXISTS(SELECT 1 FROM unnest(ARRAY['id','description','quantity','unit','grossCents','discountCents','taxCents','netCents']) k WHERE jsonb_typeof(row->k) IS DISTINCT FROM 'string')
  OR EXISTS(SELECT 1 FROM unnest(ARRAY['grossCents','discountCents','taxCents','netCents']) k WHERE row->>k !~ '^[0-9]{1,19}$')
  OR (row?'categoryId' AND (jsonb_typeof(row->'categoryId') IS DISTINCT FROM 'string' OR NOT EXISTS(SELECT 1 FROM public.categories WHERE workspace_id=p_workspace AND id=(row->>'categoryId')::uuid AND flow='expense' AND NOT is_archived)))
  THEN RAISE EXCEPTION 'Artículo inválido.'; END IF;
  INSERT INTO public.expense_detail_items(workspace_id,entry_id,item_id,position,description,quantity,unit,category_id,gross_cents,discount_cents,tax_cents,net_cents)
  VALUES(p_workspace,p_entry,row->>'id',n,row->>'description',row->>'quantity',row->>'unit',(row->>'categoryId')::uuid,
   (row->>'grossCents')::bigint,(row->>'discountCents')::bigint,(row->>'taxCents')::bigint,(row->>'netCents')::bigint);
 END LOOP;
 SELECT sum(net_cents) INTO actual FROM public.expense_detail_items WHERE workspace_id=p_workspace AND entry_id=p_entry;
 IF actual IS DISTINCT FROM total::numeric THEN RAISE EXCEPTION 'Desglose no cuadra con gasto.'; END IF;
 RETURN total;
END $$;
REVOKE ALL ON FUNCTION public.attach_expense_detail(uuid,uuid,jsonb) FROM PUBLIC,anon,authenticated;

-- Link an existing refund for synthetic/import staging only. Live issuance must
-- use an atomic posting + link command with one idempotency envelope.
CREATE FUNCTION public.link_commercial_refund(p_workspace uuid,p_purchase uuid,p_refund uuid,p_items jsonb)
RETURNS bigint LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE currency_code text; purchase_total bigint; refund_total bigint; used numeric; detail boolean;
 row jsonb; item_amount bigint; item_limit bigint; item_used numeric; actual numeric:=0;
BEGIN
 IF NOT public.is_workspace_member(p_workspace,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Devolución no autorizada.' USING ERRCODE='42501'; END IF;
 SELECT currency INTO currency_code FROM public.workspaces WHERE id=p_workspace FOR UPDATE;
 IF NOT FOUND OR NOT public.is_workspace_member(p_workspace,ARRAY['owner','editor']) THEN RAISE EXCEPTION 'Devolución no autorizada.' USING ERRCODE='42501'; END IF;
 purchase_total:=public.ordinary_expense_evidence(p_workspace,p_purchase,'expense',currency_code);
 refund_total:=public.ordinary_expense_evidence(p_workspace,p_refund,'refund',currency_code);
 IF (SELECT economic_date FROM public.journal_entries WHERE workspace_id=p_workspace AND id=p_refund)<
    (SELECT economic_date FROM public.journal_entries WHERE workspace_id=p_workspace AND id=p_purchase) THEN RAISE EXCEPTION 'Devolución anterior a compra.'; END IF;
 SELECT COALESCE(sum(l.amount_cents),0) INTO used FROM public.commercial_refund_links l JOIN public.journal_entries e ON e.workspace_id=l.workspace_id AND e.id=l.refund_entry_id
 WHERE l.workspace_id=p_workspace AND l.purchase_entry_id=p_purchase AND e.status IN('posted','reconciled');
 IF used+refund_total>purchase_total THEN RAISE EXCEPTION 'Devolución excede compra.'; END IF;
 detail:=EXISTS(SELECT 1 FROM public.expense_detail_headers WHERE workspace_id=p_workspace AND entry_id=p_purchase);
 IF p_items IS NULL OR jsonb_typeof(p_items)<>'array' THEN RAISE EXCEPTION 'Distribución de devolución inválida.'; END IF;
 IF jsonb_array_length(p_items)>1000 OR octet_length(p_items::text)>2000000 OR (detail AND jsonb_array_length(p_items)=0) OR (NOT detail AND jsonb_array_length(p_items)<>0) THEN RAISE EXCEPTION 'Distribución de devolución inválida.'; END IF;
 INSERT INTO public.commercial_refund_links VALUES(p_workspace,p_refund,p_purchase,refund_total,currency_code,auth.uid(),clock_timestamp());
 FOR row IN SELECT value FROM jsonb_array_elements(p_items) LOOP
  IF jsonb_typeof(row)<>'object' THEN RAISE EXCEPTION 'Distribución de devolución inválida.'; END IF;
  IF (SELECT count(*) FROM jsonb_object_keys(row))<>2 OR jsonb_typeof(row->'itemId') IS DISTINCT FROM 'string' OR jsonb_typeof(row->'amountCents') IS DISTINCT FROM 'string' OR row->>'amountCents' !~ '^[1-9][0-9]{0,18}$' THEN RAISE EXCEPTION 'Distribución de devolución inválida.'; END IF;
  item_amount:=(row->>'amountCents')::bigint;
  SELECT net_cents INTO item_limit FROM public.expense_detail_items WHERE workspace_id=p_workspace AND entry_id=p_purchase AND item_id=row->>'itemId';
  IF NOT FOUND THEN RAISE EXCEPTION 'Artículo ajeno a compra.'; END IF;
  SELECT COALESCE(sum(i.amount_cents),0) INTO item_used FROM public.commercial_refund_items i JOIN public.journal_entries e ON e.workspace_id=i.workspace_id AND e.id=i.refund_entry_id
  WHERE i.workspace_id=p_workspace AND i.purchase_entry_id=p_purchase AND i.item_id=row->>'itemId' AND e.status IN('posted','reconciled');
  IF item_used+item_amount>item_limit THEN RAISE EXCEPTION 'Devolución excede artículo.'; END IF;
  INSERT INTO public.commercial_refund_items VALUES(p_workspace,p_refund,p_purchase,row->>'itemId',item_amount);
  actual:=actual+item_amount;
 END LOOP;
 IF detail AND actual<>refund_total THEN RAISE EXCEPTION 'Distribución no cuadra con devolución.'; END IF;
 RETURN refund_total;
END $$;
REVOKE ALL ON FUNCTION public.link_commercial_refund(uuid,uuid,uuid,jsonb) FROM PUBLIC,anon,authenticated;

-- Do not allow reversing an original purchase with live linked commercial credits.
CREATE FUNCTION public.guard_purchase_refund_reversal() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
BEGIN
 IF NEW.status='reversed' AND OLD.status<>'reversed' AND EXISTS(
  SELECT 1 FROM public.commercial_refund_links l JOIN public.journal_entries e ON e.workspace_id=l.workspace_id AND e.id=l.refund_entry_id
  WHERE l.workspace_id=OLD.workspace_id AND l.purchase_entry_id=OLD.id AND e.status IN('posted','reconciled')
 ) THEN RAISE EXCEPTION 'Revierta primero las devoluciones comerciales vigentes.'; END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER trg_purchase_refund_reversal BEFORE UPDATE OF status ON public.journal_entries FOR EACH ROW EXECUTE FUNCTION public.guard_purchase_refund_reversal();
REVOKE ALL ON FUNCTION public.guard_purchase_refund_reversal() FROM PUBLIC,anon,authenticated;
