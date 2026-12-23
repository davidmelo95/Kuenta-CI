-- NUBE-01-C: narrow ledger integrity hardening, NOT a complete cloud protocol.
-- Keep baseline migration immutable. Legacy operations without fingerprint fail
-- closed on replay; no synthetic reconstruction of an unavailable wire command.
ALTER TABLE public.sync_operations ADD COLUMN command_fingerprint TEXT
  CHECK (command_fingerprint IS NULL OR command_fingerprint ~ '^[0-9a-f]{64}$');

CREATE OR REPLACE FUNCTION public.apply_ledger_command(
  p_workspace_id UUID,
  p_op_id UUID,
  p_operation_type TEXT,
  p_economic_date DATE,
  p_description TEXT,
  p_lines JSONB,
  p_category_id UUID DEFAULT NULL,
  p_merchant TEXT DEFAULT NULL,
  p_reversed_entry_id UUID DEFAULT NULL,
  p_base_version BIGINT DEFAULT 1
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, pg_temp
AS $$
DECLARE
  v_actor UUID := auth.uid();
  v_entry_id UUID;
  v_sum NUMERIC := 0;
  v_currency_sums JSONB := '{}'::jsonb;
  v_fingerprint TEXT;
  v_existing RECORD;
  v_line_count INT := 0;
  v_line JSONB;
  v_acc_id UUID;
  v_signed BIGINT;
  v_line_currency TEXT;
  v_acc RECORD;
  v_rev_target RECORD;
BEGIN
  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'Sesión no autenticada.';
  END IF;

  IF NOT public.is_workspace_member(p_workspace_id, ARRAY['owner', 'editor']) THEN
    RAISE EXCEPTION 'Permisos insuficientes para mutar el libro contable de este espacio.';
  END IF;

  IF p_op_id IS NULL THEN
    RAISE EXCEPTION 'op_id obligatorio.';
  END IF;
  -- Serialize ledger calls in the same workspace, including duplicate requests.
  -- Other mutation paths and commit-ordered pull need separate hardening.
  PERFORM 1 FROM public.workspaces WHERE id = p_workspace_id FOR UPDATE;
  IF NOT FOUND OR NOT public.is_workspace_member(p_workspace_id, ARRAY['owner', 'editor']) THEN
    RAISE EXCEPTION 'Permisos insuficientes para mutar el libro contable de este espacio.';
  END IF;

  -- Exact wire-command equality (JSONB canonical object keys; array order
  -- intentionally significant). Actor derives from the authenticated session.
  v_fingerprint := encode(sha256(convert_to(jsonb_build_object(
    'workspace',p_workspace_id,'actor',v_actor,'op',p_op_id,
    'type',p_operation_type,'date',p_economic_date,'description',p_description,
    'lines',p_lines,'category',p_category_id,'merchant',p_merchant,
    'reverses',p_reversed_entry_id,'base_version',p_base_version
  )::text,'UTF8')),'hex');
  SELECT j.id, o.command_fingerprint, o.actor_user_id, o.status, o.result_entry_id
    INTO v_existing
  FROM public.journal_entries j
  LEFT JOIN public.sync_operations o ON o.workspace_id=j.workspace_id AND o.op_id=j.op_id
  WHERE j.workspace_id=p_workspace_id AND j.op_id=p_op_id;

  IF FOUND THEN
    IF v_existing.command_fingerprint IS DISTINCT FROM v_fingerprint
       OR v_existing.actor_user_id IS DISTINCT FROM v_actor
       OR v_existing.status IS DISTINCT FROM 'applied'
       OR v_existing.result_entry_id IS DISTINCT FROM v_existing.id THEN
      RAISE EXCEPTION 'Conflicto de op_id: comando diferente o evidencia anterior no verificable.' USING ERRCODE='23505';
    END IF;
    RETURN jsonb_build_object('ok',true,'idempotent',true,'entry_id',v_existing.id);
  END IF;

  IF p_operation_type NOT IN (
    'expense', 'income', 'transfer', 'card_payment',
    'loan_disbursement', 'loan_payment', 'loan_collection',
    'refund', 'opening_balance', 'cash_adjustment',
    'external_expense', 'shared_expense', 'shared_settlement'
  ) THEN
    RAISE EXCEPTION 'Tipo de operación contable inválido: %.', p_operation_type;
  END IF;

  IF p_economic_date IS NULL THEN
    RAISE EXCEPTION 'La fecha económica es obligatoria.';
  END IF;

  IF p_description IS NULL OR char_length(trim(p_description)) = 0 THEN
    RAISE EXCEPTION 'La descripción del asiento es obligatoria.';
  END IF;

  IF p_category_id IS NOT NULL THEN
    IF NOT EXISTS (
      SELECT 1 FROM public.categories c
      WHERE c.workspace_id = p_workspace_id
        AND c.id = p_category_id
        AND c.is_archived = false
    ) THEN
      RAISE EXCEPTION 'La categoría % no existe, está archivada o no pertenece al espacio activo.', p_category_id;
    END IF;
  END IF;

  -- Guardas estrictas de reversión atómica
  IF p_reversed_entry_id IS NOT NULL THEN
    SELECT id, status, reversed_entry_id
    INTO v_rev_target
    FROM public.journal_entries
    WHERE workspace_id = p_workspace_id AND id = p_reversed_entry_id
    FOR UPDATE;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'El asiento objetivo de reversión % no existe en este espacio.', p_reversed_entry_id;
    END IF;

    IF v_rev_target.status NOT IN ('posted', 'reconciled') THEN
      RAISE EXCEPTION 'Solo se pueden revertir asientos contabilizados o conciliados (estado actual: %).', v_rev_target.status;
    END IF;

    IF v_rev_target.reversed_entry_id IS NOT NULL THEN
      RAISE EXCEPTION 'No se permite revertir un asiento de reversión.';
    END IF;

    IF EXISTS (
      SELECT 1 FROM public.journal_entries
      WHERE workspace_id = p_workspace_id AND reversed_entry_id = p_reversed_entry_id
    ) THEN
      RAISE EXCEPTION 'El asiento % ya fue revertido anteriormente.', p_reversed_entry_id;
    END IF;
  END IF;

  IF p_lines IS NULL OR jsonb_typeof(p_lines) <> 'array' THEN
    RAISE EXCEPTION 'Se requiere un arreglo de partidas.';
  END IF;

  FOR v_line IN SELECT * FROM jsonb_array_elements(p_lines)
  LOOP
    v_line_count := v_line_count + 1;

    IF (v_line->>'account_id') IS NULL OR (v_line->>'signed_cents') IS NULL THEN
      RAISE EXCEPTION 'Cada partida debe incluir account_id y signed_cents.';
    END IF;

    v_acc_id := (v_line->>'account_id')::UUID;
    v_signed := (v_line->>'signed_cents')::BIGINT;

    IF v_signed = 0 THEN
      RAISE EXCEPTION 'No se permiten partidas con importe cero.';
    END IF;

    SELECT id, currency, is_archived
    INTO v_acc
    FROM public.accounts a
    WHERE a.workspace_id = p_workspace_id AND a.id = v_acc_id;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'La cuenta % no pertenece al espacio activo.', v_acc_id;
    END IF;

    IF v_acc.is_archived THEN
      RAISE EXCEPTION 'No se puede registrar un movimiento sobre la cuenta archivada %.', v_acc_id;
    END IF;

    v_line_currency := COALESCE(NULLIF(trim(v_line->>'currency'), ''), v_acc.currency);
    IF v_line_currency <> v_acc.currency THEN
      RAISE EXCEPTION 'Moneda incompatible en la partida (% vs moneda de cuenta %).', v_line_currency, v_acc.currency;
    END IF;

    v_sum := v_sum + v_signed;
    v_currency_sums := jsonb_set(v_currency_sums, ARRAY[v_line_currency],
      to_jsonb(COALESCE((v_currency_sums->>v_line_currency)::numeric,0)+v_signed));
  END LOOP;

  IF v_line_count < 2 OR v_sum <> 0 THEN
    RAISE EXCEPTION 'Asiento inválido o desequilibrado (partidas=%, suma=%).', v_line_count, v_sum;
  END IF;

  IF EXISTS (SELECT 1 FROM jsonb_each_text(v_currency_sums) c WHERE c.value::numeric <> 0) THEN
    RAISE EXCEPTION 'Asiento desequilibrado por moneda; FX aún no disponible en este RPC.';
  END IF;

  -- Compare the complete multiset of inverse postings, not merely their sum.
  IF p_reversed_entry_id IS NOT NULL AND EXISTS (
    WITH supplied AS (
      SELECT (line->>'account_id')::uuid AS account_id,
             COALESCE(NULLIF(trim(line->>'currency'),''),a.currency) AS currency,
             (line->>'signed_cents')::numeric AS cents
      FROM jsonb_array_elements(p_lines) l(line)
      JOIN public.accounts a ON a.workspace_id=p_workspace_id AND a.id=(line->>'account_id')::uuid
    ), expected AS (
      SELECT account_id,currency,-signed_cents::numeric AS cents
      FROM public.journal_lines WHERE workspace_id=p_workspace_id AND entry_id=p_reversed_entry_id
    )
    (SELECT * FROM supplied EXCEPT ALL SELECT * FROM expected)
    UNION ALL
    (SELECT * FROM expected EXCEPT ALL SELECT * FROM supplied)
  ) THEN
    RAISE EXCEPTION 'La reversión debe reproducir exactamente las partidas inversas del asiento original.';
  END IF;

  INSERT INTO public.journal_entries (
    workspace_id, op_id, actor_user_id, operation_type, economic_date,
    status, description, merchant, category_id, reversed_entry_id
  )
  VALUES (
    p_workspace_id, p_op_id, v_actor, p_operation_type, p_economic_date,
    'posted', trim(p_description), p_merchant, p_category_id, p_reversed_entry_id
  )
  RETURNING id INTO v_entry_id;

  FOR v_line IN SELECT * FROM jsonb_array_elements(p_lines)
  LOOP
    SELECT currency INTO v_line_currency
    FROM public.accounts
    WHERE workspace_id = p_workspace_id AND id = (v_line->>'account_id')::UUID;

    INSERT INTO public.journal_lines (workspace_id, entry_id, account_id, signed_cents, currency)
    VALUES (
      p_workspace_id,
      v_entry_id,
      (v_line->>'account_id')::UUID,
      (v_line->>'signed_cents')::BIGINT,
      COALESCE(NULLIF(trim(v_line->>'currency'), ''), v_line_currency)
    );
  END LOOP;

  IF p_reversed_entry_id IS NOT NULL THEN
    UPDATE public.journal_entries
    SET status = 'reversed'
    WHERE workspace_id = p_workspace_id AND id = p_reversed_entry_id;

    INSERT INTO public.change_feed (workspace_id, entity_table, entity_id, action, actor_user_id)
    VALUES (p_workspace_id, 'journal_entries', p_reversed_entry_id, 'update', v_actor);
  END IF;

  INSERT INTO public.sync_operations (workspace_id, op_id, actor_user_id, command_type, base_version, status, result_entry_id, command_fingerprint)
  VALUES (p_workspace_id, p_op_id, v_actor, p_operation_type, COALESCE(p_base_version, 1), 'applied', v_entry_id, v_fingerprint);

  INSERT INTO public.change_feed (workspace_id, entity_table, entity_id, action, actor_user_id)
  VALUES (p_workspace_id, 'journal_entries', v_entry_id, 'insert', v_actor);

  INSERT INTO public.audit_events (workspace_id, actor_user_id, event_type, metadata)
  VALUES (
    p_workspace_id,
    v_actor,
    CASE WHEN p_reversed_entry_id IS NOT NULL THEN 'ledger_entry_reversed' ELSE 'ledger_entry_created' END,
    jsonb_build_object(
      'entry_id', v_entry_id,
      'op_id', p_op_id,
      'reversed_entry_id', p_reversed_entry_id
    )
  );

  RETURN jsonb_build_object('ok', true, 'idempotent', false, 'entry_id', v_entry_id);
END;
$$;

REVOKE ALL ON FUNCTION public.apply_ledger_command(UUID, UUID, TEXT, DATE, TEXT, JSONB, UUID, TEXT, UUID, BIGINT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.apply_ledger_command(UUID, UUID, TEXT, DATE, TEXT, JSONB, UUID, TEXT, UUID, BIGINT) TO authenticated;


-- Explicitly revoke anonymous invocation even in environments with role grants.
REVOKE ALL ON FUNCTION public.apply_ledger_command(UUID, UUID, TEXT, DATE, TEXT, JSONB, UUID, TEXT, UUID, BIGINT) FROM anon;
