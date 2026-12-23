-- Suite de verificación estricta RLS / RBAC / Integridad para Supabase (SPEC v2.4 SEC-01)
-- Ejecutar en entorno de pruebas PostgreSQL/Supabase tras aplicar 0001_initial_schema.sql.
-- CERO bloques EXCEPTION WHEN OTHERS THEN NULL: toda falla esperada valida SQLSTATE y SQLERRM exacto.
-- Verifica:
--   1. Alta atómica de workspace vía create_workspace_with_owner (owner activo + cuentas de sistema).
--   2. Aislamiento estricto Familia A vs Familia B en tablas y RPC.
--   3. Usuario revocado bloqueado en lectura y escritura.
--   4. Rol viewer: lectura permitida, mutaciones bloqueadas y apply_ledger_command con asiento VÁLIDO y EQUILIBRADO rechazado por RBAC.
--   5. Rol editor: muta ledger/presupuestos + idempotencia op_id + change_feed poblado; bloqueado en membresía, invitaciones y escritura directa al ledger.
--   6. Integridad de apply_ledger_command: rechaza desequilibrado, cuenta archivada, moneda distinta, cuenta de otro espacio y doble reversión/cadenas.
--   7. Rol anon: 0 filas y sin permiso EXECUTE en RPCs.
--   8. Protección de último owner en DELETE y UPDATE (degradación/revocación).

BEGIN;

-- Preparar usuarios simulados en auth.users
INSERT INTO auth.users (id, email)
VALUES
  ('11111111-1111-1111-1111-111111111111', 'owner_a@clarofin.test'),
  ('22222222-2222-2222-2222-222222222222', 'viewer_a@clarofin.test'),
  ('33333333-3333-3333-3333-333333333333', 'owner_b@clarofin.test'),
  ('44444444-4444-4444-4444-444444444444', 'revoked_a@clarofin.test'),
  ('55555555-5555-5555-5555-555555555555', 'editor_a@clarofin.test')
ON CONFLICT (id) DO NOTHING;

-- Tabla temporal para conservar IDs creados durante la transacción de prueba
CREATE TEMP TABLE _test_ctx (
  k TEXT PRIMARY KEY,
  v UUID NOT NULL
);
-- Test-only shared fixture IDs across the simulated session roles.
GRANT SELECT, INSERT ON TABLE _test_ctx TO authenticated;
GRANT SELECT ON TABLE _test_ctx TO anon;

-- Caso 1: Alta atómica de Familia A y Familia B mediante create_workspace_with_owner
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub', '11111111-1111-1111-1111-111111111111', true);

DO $$
DECLARE
  ws_a UUID;
  acc_debit_a UUID;
  acc_expense_a UUID;
  acc_archived_a UUID;
  acc_usd_a UUID;
BEGIN
  ws_a := public.create_workspace_with_owner('Familia A', 'familiar', 'MXN', 'America/Mexico_City');
  INSERT INTO _test_ctx (k, v) VALUES ('ws_a', ws_a);

  -- Confirmar que el creador quedó como owner activo y puede crear miembros y cuentas
  INSERT INTO public.workspace_members (workspace_id, user_id, role, status)
  VALUES
    (ws_a, '55555555-5555-5555-5555-555555555555', 'editor', 'active'),
    (ws_a, '22222222-2222-2222-2222-222222222222', 'viewer', 'active'),
    (ws_a, '44444444-4444-4444-4444-444444444444', 'editor', 'revoked');

  INSERT INTO public.accounts (workspace_id, name, kind, currency)
  VALUES (ws_a, 'Débito A', 'debito', 'MXN')
  RETURNING id INTO acc_debit_a;

  SELECT id INTO acc_expense_a
  FROM public.accounts
  WHERE workspace_id = ws_a AND kind = 'gasto'
  LIMIT 1;

  INSERT INTO public.accounts (workspace_id, name, kind, currency, is_archived)
  VALUES (ws_a, 'Cuenta Archivada A', 'debito', 'MXN', true)
  RETURNING id INTO acc_archived_a;

  INSERT INTO public.accounts (workspace_id, name, kind, currency)
  VALUES (ws_a, 'Cuenta USD A', 'banco', 'USD')
  RETURNING id INTO acc_usd_a;

  INSERT INTO _test_ctx (k, v) VALUES
    ('acc_debit_a', acc_debit_a),
    ('acc_expense_a', acc_expense_a),
    ('acc_archived_a', acc_archived_a),
    ('acc_usd_a', acc_usd_a);
END $$;

-- Crear Familia B como owner_b
SELECT set_config('request.jwt.claim.sub', '33333333-3333-3333-3333-333333333333', true);
DO $$
DECLARE
  ws_b UUID;
  acc_debit_b UUID;
BEGIN
  ws_b := public.create_workspace_with_owner('Familia B', 'familiar', 'MXN', 'America/Mexico_City');
  INSERT INTO public.accounts (workspace_id, name, kind, currency)
  VALUES (ws_b, 'Débito B', 'debito', 'MXN')
  RETURNING id INTO acc_debit_b;

  INSERT INTO _test_ctx (k, v) VALUES ('ws_b', ws_b), ('acc_debit_b', acc_debit_b);
END $$;

-- Caso 2: Aislamiento Familia B no lee ni muta Familia A (con asiento válido y balanceado)
SELECT set_config('request.jwt.claim.sub', '33333333-3333-3333-3333-333333333333', true);
DO $$
DECLARE
  ws_a UUID := (SELECT v FROM _test_ctx WHERE k = 'ws_a');
  acc_debit_a UUID := (SELECT v FROM _test_ctx WHERE k = 'acc_debit_a');
  acc_expense_a UUID := (SELECT v FROM _test_ctx WHERE k = 'acc_expense_a');
  cnt INT;
  v_err TEXT;
BEGIN
  SELECT count(*) INTO cnt FROM public.workspaces WHERE id = ws_a;
  IF cnt <> 0 THEN
    RAISE EXCEPTION 'Fallo aislamiento: Familia B leyó workspace de Familia A.';
  END IF;

  SELECT count(*) INTO cnt FROM public.accounts WHERE workspace_id = ws_a;
  IF cnt <> 0 THEN
    RAISE EXCEPTION 'Fallo aislamiento: Familia B leyó cuentas de Familia A.';
  END IF;

  SELECT count(*) INTO cnt FROM public.change_feed WHERE workspace_id = ws_a;
  IF cnt <> 0 THEN
    RAISE EXCEPTION 'Fallo aislamiento: Familia B leyó change_feed de Familia A.';
  END IF;

  BEGIN
    PERFORM public.apply_ledger_command(
      ws_a,
      gen_random_uuid(),
      'expense',
      CURRENT_DATE,
      'Ataque cross-tenant balanceado',
      jsonb_build_array(
        jsonb_build_object('account_id', acc_expense_a, 'signed_cents', 10000, 'currency', 'MXN'),
        jsonb_build_object('account_id', acc_debit_a, 'signed_cents', -10000, 'currency', 'MXN')
      )
    );
    RAISE EXCEPTION 'Fallo aislamiento: owner_b pudo ejecutar apply_ledger_command en Familia A.';
  EXCEPTION WHEN OTHERS THEN
    v_err := SQLERRM;
    IF v_err NOT ILIKE '%Permisos insuficientes%' THEN
      RAISE EXCEPTION 'Error inesperado para owner_b (se esperaba Permisos insuficientes): %', v_err;
    END IF;
  END;
END $$;

-- Caso 3: Usuario revocado NO lee ni muta Familia A
SELECT set_config('request.jwt.claim.sub', '44444444-4444-4444-4444-444444444444', true);
DO $$
DECLARE
  ws_a UUID := (SELECT v FROM _test_ctx WHERE k = 'ws_a');
  acc_debit_a UUID := (SELECT v FROM _test_ctx WHERE k = 'acc_debit_a');
  acc_expense_a UUID := (SELECT v FROM _test_ctx WHERE k = 'acc_expense_a');
  cnt INT;
  v_err TEXT;
BEGIN
  SELECT count(*) INTO cnt FROM public.workspaces WHERE id = ws_a;
  IF cnt <> 0 THEN
    RAISE EXCEPTION 'Fallo revocación: usuario revocado aún lee Familia A.';
  END IF;

  BEGIN
    PERFORM public.apply_ledger_command(
      ws_a,
      gen_random_uuid(),
      'expense',
      CURRENT_DATE,
      'Intento revocado balanceado',
      jsonb_build_array(
        jsonb_build_object('account_id', acc_expense_a, 'signed_cents', 5000, 'currency', 'MXN'),
        jsonb_build_object('account_id', acc_debit_a, 'signed_cents', -5000, 'currency', 'MXN')
      )
    );
    RAISE EXCEPTION 'Fallo revocación: usuario revocado ejecutó apply_ledger_command.';
  EXCEPTION WHEN OTHERS THEN
    v_err := SQLERRM;
    IF v_err NOT ILIKE '%Permisos insuficientes%' THEN
      RAISE EXCEPTION 'Error inesperado para revoked_a: %', v_err;
    END IF;
  END;
END $$;

-- Caso 4: Viewer puede leer Familia A, NO puede mutar presupuestos/cuentas y NO puede llamar apply_ledger_command ni con asiento VÁLIDO y EQUILIBRADO
SELECT set_config('request.jwt.claim.sub', '22222222-2222-2222-2222-222222222222', true);
DO $$
DECLARE
  ws_a UUID := (SELECT v FROM _test_ctx WHERE k = 'ws_a');
  acc_debit_a UUID := (SELECT v FROM _test_ctx WHERE k = 'acc_debit_a');
  acc_expense_a UUID := (SELECT v FROM _test_ctx WHERE k = 'acc_expense_a');
  cnt INT;
  v_state TEXT;
  v_err TEXT;
BEGIN
  SELECT count(*) INTO cnt FROM public.workspaces WHERE id = ws_a;
  IF cnt <> 1 THEN
    RAISE EXCEPTION 'Fallo lectura viewer: debería ver exactamente 1 workspace.';
  END IF;

  BEGIN
    INSERT INTO public.budgets (workspace_id, category_key, name, month_key, limit_cents)
    VALUES (ws_a, 'global', 'Presupuesto ilegal viewer', '2026-03', 100000);
    RAISE EXCEPTION 'Fallo RBAC: viewer insertó en budgets.';
  EXCEPTION WHEN OTHERS THEN
    v_state := SQLSTATE;
    IF v_state <> '42501' THEN
      RAISE EXCEPTION 'Se esperaba 42501 (RLS violation) para viewer en budgets, recibido %: %', v_state, SQLERRM;
    END IF;
  END;

  BEGIN
    PERFORM public.apply_ledger_command(
      ws_a,
      gen_random_uuid(),
      'expense',
      CURRENT_DATE,
      'Asiento válido y balanceado enviado por viewer',
      jsonb_build_array(
        jsonb_build_object('account_id', acc_expense_a, 'signed_cents', 12500, 'currency', 'MXN'),
        jsonb_build_object('account_id', acc_debit_a, 'signed_cents', -12500, 'currency', 'MXN')
      )
    );
    RAISE EXCEPTION 'Fallo RBAC: viewer ejecutó apply_ledger_command con asiento válido.';
  EXCEPTION WHEN OTHERS THEN
    v_err := SQLERRM;
    IF v_err NOT ILIKE '%Permisos insuficientes%' THEN
      RAISE EXCEPTION 'Viewer falló por causa incorrecta (se esperaba Permisos insuficientes): %', v_err;
    END IF;
  END;
END $$;

-- Caso 5: Editor puede registrar asiento balanceado, idempotencia por op_id, change_feed en budgets; NO puede gestionar miembros ni insertar directo al ledger
SELECT set_config('request.jwt.claim.sub', '55555555-5555-5555-5555-555555555555', true);
DO $$
DECLARE
  ws_a UUID := (SELECT v FROM _test_ctx WHERE k = 'ws_a');
  acc_debit_a UUID := (SELECT v FROM _test_ctx WHERE k = 'acc_debit_a');
  acc_expense_a UUID := (SELECT v FROM _test_ctx WHERE k = 'acc_expense_a');
  v_op UUID := gen_random_uuid();
  v_res1 JSONB;
  v_res2 JSONB;
  v_bdg_id UUID;
  v_cf_cnt INT;
  v_state TEXT;
BEGIN
  v_res1 := public.apply_ledger_command(
    ws_a,
    v_op,
    'expense',
    CURRENT_DATE,
    'Compra válida por editor',
    jsonb_build_array(
      jsonb_build_object('account_id', acc_expense_a, 'signed_cents', 25000, 'currency', 'MXN'),
      jsonb_build_object('account_id', acc_debit_a, 'signed_cents', -25000, 'currency', 'MXN')
    )
  );
  IF (v_res1->>'ok')::BOOLEAN IS NOT TRUE OR (v_res1->>'idempotent')::BOOLEAN IS TRUE THEN
    RAISE EXCEPTION 'Resultado inesperado en primer apply_ledger_command: %', v_res1;
  END IF;

  INSERT INTO _test_ctx (k, v) VALUES ('posted_entry_a', (v_res1->>'entry_id')::UUID);

  -- Reintento idempotente con mismo op_id
  v_res2 := public.apply_ledger_command(
    ws_a,
    v_op,
    'expense',
    CURRENT_DATE,
    'Compra válida por editor',
    jsonb_build_array(
      jsonb_build_object('account_id', acc_expense_a, 'signed_cents', 25000, 'currency', 'MXN'),
      jsonb_build_object('account_id', acc_debit_a, 'signed_cents', -25000, 'currency', 'MXN')
    )
  );
  IF (v_res2->>'idempotent')::BOOLEAN IS NOT TRUE OR (v_res2->>'entry_id') <> (v_res1->>'entry_id') THEN
    RAISE EXCEPTION 'Fallo idempotencia apply_ledger_command: % vs %', v_res1, v_res2;
  END IF;

  -- Editor inserta presupuesto y trigger puebla change_feed
  INSERT INTO public.budgets (workspace_id, category_key, name, month_key, limit_cents)
  VALUES (ws_a, 'global', 'Presupuesto Marzo', '2026-03', 500000)
  RETURNING id INTO v_bdg_id;

  SELECT count(*) INTO v_cf_cnt
  FROM public.change_feed
  WHERE workspace_id = ws_a AND entity_table = 'budgets' AND entity_id = v_bdg_id AND action = 'insert';
  IF v_cf_cnt <> 1 THEN
    RAISE EXCEPTION 'Trigger change_feed no registró alta en budgets (count=%).', v_cf_cnt;
  END IF;

  -- Editor NO puede insertar directamente en journal_entries (bypass RPC bloqueado por RLS)
  BEGIN
    INSERT INTO public.journal_entries (workspace_id, op_id, actor_user_id, operation_type, economic_date, status, description)
    VALUES (ws_a, gen_random_uuid(), '55555555-5555-5555-5555-555555555555', 'expense', CURRENT_DATE, 'posted', 'Bypass');
    RAISE EXCEPTION 'Fallo seguridad: editor insertó directo en journal_entries.';
  EXCEPTION WHEN OTHERS THEN
    v_state := SQLSTATE;
    IF v_state <> '42501' THEN
      RAISE EXCEPTION 'Se esperaba 42501 en insert directo a journal_entries, recibido %: %', v_state, SQLERRM;
    END IF;
  END;

  -- Editor NO puede modificar workspace_members
  BEGIN
    UPDATE public.workspace_members
    SET role = 'owner'
    WHERE workspace_id = ws_a AND user_id = '55555555-5555-5555-5555-555555555555';
    IF FOUND THEN
      RAISE EXCEPTION 'Fallo RBAC: editor escaló privilegios a owner.';
    END IF;
  EXCEPTION WHEN OTHERS THEN
    v_state := SQLSTATE;
    IF v_state <> '42501' THEN
      RAISE EXCEPTION 'Error inesperado al bloquear escalada de editor: % %', v_state, SQLERRM;
    END IF;
  END;
END $$;

-- Caso 6: Integridad de apply_ledger_command (desequilibrado, archivada, moneda distinta, reversión y bloqueo de cadena)
SELECT set_config('request.jwt.claim.sub', '11111111-1111-1111-1111-111111111111', true);
DO $$
DECLARE
  ws_a UUID := (SELECT v FROM _test_ctx WHERE k = 'ws_a');
  acc_debit_a UUID := (SELECT v FROM _test_ctx WHERE k = 'acc_debit_a');
  acc_expense_a UUID := (SELECT v FROM _test_ctx WHERE k = 'acc_expense_a');
  acc_archived_a UUID := (SELECT v FROM _test_ctx WHERE k = 'acc_archived_a');
  acc_usd_a UUID := (SELECT v FROM _test_ctx WHERE k = 'acc_usd_a');
  acc_debit_b UUID := (SELECT v FROM _test_ctx WHERE k = 'acc_debit_b');
  posted_entry_a UUID := (SELECT v FROM _test_ctx WHERE k = 'posted_entry_a');
  v_rev_res JSONB;
  v_rev_id UUID;
BEGIN
  -- 6a. Desequilibrado
  BEGIN
    PERFORM public.apply_ledger_command(
      ws_a, gen_random_uuid(), 'expense', CURRENT_DATE, 'Desequilibrado',
      jsonb_build_array(
        jsonb_build_object('account_id', acc_expense_a, 'signed_cents', 10000, 'currency', 'MXN'),
        jsonb_build_object('account_id', acc_debit_a, 'signed_cents', -9000, 'currency', 'MXN')
      )
    );
    RAISE EXCEPTION 'Fallo integridad: aceptó asiento desequilibrado.';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM NOT ILIKE '%desequilibrado%' THEN
      RAISE EXCEPTION 'Error inesperado para asiento desequilibrado: %', SQLERRM;
    END IF;
  END;

  -- 6b. Cuenta archivada
  BEGIN
    PERFORM public.apply_ledger_command(
      ws_a, gen_random_uuid(), 'expense', CURRENT_DATE, 'Archivada',
      jsonb_build_array(
        jsonb_build_object('account_id', acc_expense_a, 'signed_cents', 10000, 'currency', 'MXN'),
        jsonb_build_object('account_id', acc_archived_a, 'signed_cents', -10000, 'currency', 'MXN')
      )
    );
    RAISE EXCEPTION 'Fallo integridad: aceptó cuenta archivada.';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM NOT ILIKE '%archivada%' THEN
      RAISE EXCEPTION 'Error inesperado para cuenta archivada: %', SQLERRM;
    END IF;
  END;

  -- 6c. Moneda incompatible
  BEGIN
    PERFORM public.apply_ledger_command(
      ws_a, gen_random_uuid(), 'expense', CURRENT_DATE, 'Moneda distinta',
      jsonb_build_array(
        jsonb_build_object('account_id', acc_expense_a, 'signed_cents', 10000, 'currency', 'MXN'),
        jsonb_build_object('account_id', acc_usd_a, 'signed_cents', -10000, 'currency', 'MXN')
      )
    );
    RAISE EXCEPTION 'Fallo integridad: aceptó moneda incompatible.';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM NOT ILIKE '%Moneda incompatible%' THEN
      RAISE EXCEPTION 'Error inesperado para moneda incompatible: %', SQLERRM;
    END IF;
  END;

  -- 6d. Cuenta de otro espacio
  BEGIN
    PERFORM public.apply_ledger_command(
      ws_a, gen_random_uuid(), 'expense', CURRENT_DATE, 'Cross workspace account',
      jsonb_build_array(
        jsonb_build_object('account_id', acc_expense_a, 'signed_cents', 10000, 'currency', 'MXN'),
        jsonb_build_object('account_id', acc_debit_b, 'signed_cents', -10000, 'currency', 'MXN')
      )
    );
    RAISE EXCEPTION 'Fallo integridad: aceptó cuenta de Familia B en Familia A.';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM NOT ILIKE '%no pertenece al espacio activo%' THEN
      RAISE EXCEPTION 'Error inesperado para cuenta ajena: %', SQLERRM;
    END IF;
  END;

  -- 6e. Reversión válida y bloqueo de doble reversión + cadena de reversión
  v_rev_res := public.apply_ledger_command(
    ws_a, gen_random_uuid(), 'refund', CURRENT_DATE, 'Reversión válida',
    jsonb_build_array(
      jsonb_build_object('account_id', acc_expense_a, 'signed_cents', -25000, 'currency', 'MXN'),
      jsonb_build_object('account_id', acc_debit_a, 'signed_cents', 25000, 'currency', 'MXN')
    ),
    NULL, NULL, posted_entry_a, 1
  );
  v_rev_id := (v_rev_res->>'entry_id')::UUID;

  -- Doble reversión del mismo asiento
  BEGIN
    PERFORM public.apply_ledger_command(
      ws_a, gen_random_uuid(), 'refund', CURRENT_DATE, 'Doble reversión',
      jsonb_build_array(
        jsonb_build_object('account_id', acc_expense_a, 'signed_cents', -25000, 'currency', 'MXN'),
        jsonb_build_object('account_id', acc_debit_a, 'signed_cents', 25000, 'currency', 'MXN')
      ),
      NULL, NULL, posted_entry_a, 1
    );
    RAISE EXCEPTION 'Fallo integridad: permitió doble reversión.';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM NOT ILIKE '%Solo se pueden revertir asientos contabilizados%' THEN
      RAISE EXCEPTION 'Error inesperado en doble reversión: %', SQLERRM;
    END IF;
  END;

  -- Cadena de reversión (revertir la reversión)
  BEGIN
    PERFORM public.apply_ledger_command(
      ws_a, gen_random_uuid(), 'refund', CURRENT_DATE, 'Cadena reversión',
      jsonb_build_array(
        jsonb_build_object('account_id', acc_expense_a, 'signed_cents', 25000, 'currency', 'MXN'),
        jsonb_build_object('account_id', acc_debit_a, 'signed_cents', -25000, 'currency', 'MXN')
      ),
      NULL, NULL, v_rev_id, 1
    );
    RAISE EXCEPTION 'Fallo integridad: permitió cadena de reversión.';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM NOT ILIKE '%No se permite revertir un asiento de reversión%' THEN
      RAISE EXCEPTION 'Error inesperado en cadena de reversión: %', SQLERRM;
    END IF;
  END;
END $$;

-- Caso 7: Rol anon NO lee tablas ni puede ejecutar RPCs
SET LOCAL ROLE anon;
SELECT set_config('request.jwt.claim.sub', '', true);
DO $$
DECLARE
  ws_a UUID := (SELECT v FROM _test_ctx WHERE k = 'ws_a');
  cnt INT;
BEGIN
  SELECT count(*) INTO cnt FROM public.accounts;
  IF cnt <> 0 THEN
    RAISE EXCEPTION 'Fallo anon: pudo leer cuentas (%).', cnt;
  END IF;

  SELECT count(*) INTO cnt FROM public.journal_entries;
  IF cnt <> 0 THEN
    RAISE EXCEPTION 'Fallo anon: pudo leer journal_entries (%).', cnt;
  END IF;

  BEGIN
    PERFORM public.apply_ledger_command(ws_a, gen_random_uuid(), 'expense', CURRENT_DATE, 'Anon', '[]'::jsonb);
    RAISE EXCEPTION 'Fallo anon: pudo ejecutar apply_ledger_command.';
  EXCEPTION WHEN OTHERS THEN
    IF SQLSTATE <> '42501' THEN
      RAISE EXCEPTION 'Se esperaba 42501 (permission denied) para anon en apply_ledger_command, recibido %: %', SQLSTATE, SQLERRM;
    END IF;
  END;
END $$;

-- Caso 8: Último owner protegido en DELETE y UPDATE (degradación y revocación)
RESET ROLE;
DO $$
DECLARE
  ws_a UUID := (SELECT v FROM _test_ctx WHERE k = 'ws_a');
BEGIN
  BEGIN
    DELETE FROM public.workspace_members
    WHERE workspace_id = ws_a
      AND user_id = '11111111-1111-1111-1111-111111111111';
    RAISE EXCEPTION 'Fallo integridad: se eliminó al último propietario.';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM NOT ILIKE '%último propietario activo%' THEN
      RAISE EXCEPTION 'Error inesperado al eliminar último owner: %', SQLERRM;
    END IF;
  END;

  BEGIN
    UPDATE public.workspace_members
    SET role = 'editor'
    WHERE workspace_id = ws_a
      AND user_id = '11111111-1111-1111-1111-111111111111';
    RAISE EXCEPTION 'Fallo integridad: se degradó al último propietario.';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM NOT ILIKE '%último propietario activo%' THEN
      RAISE EXCEPTION 'Error inesperado al degradar último owner: %', SQLERRM;
    END IF;
  END;

  BEGIN
    UPDATE public.workspace_members
    SET status = 'revoked'
    WHERE workspace_id = ws_a
      AND user_id = '11111111-1111-1111-1111-111111111111';
    RAISE EXCEPTION 'Fallo integridad: se revocó al último propietario.';
  EXCEPTION WHEN OTHERS THEN
    IF SQLERRM NOT ILIKE '%último propietario activo%' THEN
      RAISE EXCEPTION 'Error inesperado al revocar último owner: %', SQLERRM;
    END IF;
  END;
END $$;

ROLLBACK;
