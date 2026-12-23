-- ClaroFin SPEC v2.4 — Esquema relacional completo, RLS estricto, auditoría, idempotencia y RPCs transaccionales
-- Alcance nube (decisión explícita SPEC v2.4): SIN E2EE en Supabase
-- (TLS + RLS por espacio/rol + permisos mínimos + validación SQL + cifrado en reposo del proveedor).
-- Modo local mantiene cifrado autenticado AES-256-GCM y respaldos cifrados obligatorios.

CREATE EXTENSION IF NOT EXISTS pgcrypto;

-- 1. Identidad y preferencias de usuario (sin datos biométricos)
CREATE TABLE IF NOT EXISTS public.profiles (
  user_id UUID PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  display_name TEXT NOT NULL,
  avatar_url TEXT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.user_devices (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  device_label TEXT NOT NULL,
  platform TEXT NOT NULL CHECK (platform IN ('web', 'pwa', 'android')),
  revoked_at TIMESTAMPTZ,
  last_seen_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.user_preferences (
  user_id UUID PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  theme TEXT NOT NULL DEFAULT 'system' CHECK (theme IN ('light', 'dark', 'system')),
  accent TEXT NOT NULL DEFAULT 'petroleo' CHECK (accent IN ('petroleo', 'azul', 'salvia', 'lavanda', 'ambar')),
  privacy_mode BOOLEAN NOT NULL DEFAULT false,
  reduced_motion BOOLEAN NOT NULL DEFAULT false,
  version BIGINT NOT NULL DEFAULT 1,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- 2. Espacios, membresía e invitaciones de un solo uso con token hash
CREATE TABLE IF NOT EXISTS public.workspaces (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  owner_user_id UUID NOT NULL REFERENCES auth.users(id),
  name TEXT NOT NULL CHECK (char_length(trim(name)) > 0),
  kind TEXT NOT NULL CHECK (kind IN ('personal', 'familiar')),
  currency TEXT NOT NULL DEFAULT 'MXN' CHECK (currency IN ('MXN', 'USD', 'EUR')),
  timezone TEXT NOT NULL DEFAULT 'America/Mexico_City',
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.workspace_members (
  workspace_id UUID NOT NULL REFERENCES public.workspaces(id) ON DELETE CASCADE,
  user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  role TEXT NOT NULL CHECK (role IN ('owner', 'editor', 'viewer')),
  status TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'revoked')),
  version BIGINT NOT NULL DEFAULT 1,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (workspace_id, user_id)
);

CREATE TABLE IF NOT EXISTS public.invitations (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  workspace_id UUID NOT NULL REFERENCES public.workspaces(id) ON DELETE CASCADE,
  invited_by UUID NOT NULL REFERENCES auth.users(id),
  target_email TEXT NOT NULL,
  role TEXT NOT NULL CHECK (role IN ('editor', 'viewer')),
  token_hash TEXT NOT NULL UNIQUE,
  expires_at TIMESTAMPTZ NOT NULL,
  consumed_at TIMESTAMPTZ,
  consumed_by UUID REFERENCES auth.users(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- 3. Catálogo de cuentas y categorías con llaves compuestas por espacio
CREATE TABLE IF NOT EXISTS public.accounts (
  id UUID NOT NULL DEFAULT gen_random_uuid(),
  workspace_id UUID NOT NULL REFERENCES public.workspaces(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (char_length(trim(name)) > 0),
  kind TEXT NOT NULL CHECK (
    kind IN (
      'efectivo', 'debito', 'banco', 'ahorro', 'inversion',
      'cuenta_por_cobrar', 'tarjeta_credito', 'prestamo',
      'patrimonio', 'ingreso', 'gasto', 'financiamiento_externo'
    )
  ),
  currency TEXT NOT NULL DEFAULT 'MXN' CHECK (currency IN ('MXN', 'USD', 'EUR')),
  last4 TEXT,
  color_tone TEXT,
  credit_limit_cents BIGINT CHECK (credit_limit_cents IS NULL OR credit_limit_cents >= 0),
  cutoff_day SMALLINT CHECK (cutoff_day BETWEEN 1 AND 31),
  payment_due_days SMALLINT CHECK (payment_due_days BETWEEN 1 AND 45),
  is_archived BOOLEAN NOT NULL DEFAULT false,
  is_hidden_from_liquid BOOLEAN NOT NULL DEFAULT false,
  version BIGINT NOT NULL DEFAULT 1,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (workspace_id, id)
);

CREATE TABLE IF NOT EXISTS public.categories (
  id UUID NOT NULL DEFAULT gen_random_uuid(),
  workspace_id UUID NOT NULL REFERENCES public.workspaces(id) ON DELETE CASCADE,
  name TEXT NOT NULL CHECK (char_length(trim(name)) > 0),
  flow TEXT NOT NULL CHECK (flow IN ('expense', 'income', 'system')),
  icon TEXT NOT NULL DEFAULT 'tag',
  is_ant_expense BOOLEAN NOT NULL DEFAULT false,
  is_archived BOOLEAN NOT NULL DEFAULT false,
  version BIGINT NOT NULL DEFAULT 1,
  PRIMARY KEY (workspace_id, id)
);

-- 4. Libro contable de partida doble (escrituras únicamente vía RPC transaccional)
CREATE TABLE IF NOT EXISTS public.journal_entries (
  id UUID NOT NULL DEFAULT gen_random_uuid(),
  workspace_id UUID NOT NULL REFERENCES public.workspaces(id) ON DELETE CASCADE,
  op_id UUID NOT NULL,
  actor_user_id UUID NOT NULL REFERENCES auth.users(id),
  operation_type TEXT NOT NULL CHECK (
    operation_type IN (
      'expense', 'income', 'transfer', 'card_payment',
      'loan_disbursement', 'loan_payment', 'loan_collection',
      'refund', 'opening_balance', 'cash_adjustment',
      'external_expense', 'shared_expense', 'shared_settlement'
    )
  ),
  economic_date DATE NOT NULL,
  status TEXT NOT NULL CHECK (status IN ('draft', 'planned', 'posted', 'reconciled', 'reversed')),
  description TEXT NOT NULL CHECK (char_length(trim(description)) > 0),
  merchant TEXT,
  category_id UUID,
  tags TEXT[] NOT NULL DEFAULT '{}',
  notes TEXT,
  reversed_entry_id UUID,
  replaces_entry_id UUID,
  installment_plan_id UUID,
  installment_number INT,
  loan_id UUID,
  shared_expense_id UUID,
  shared_participant_id UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (workspace_id, id),
  UNIQUE (workspace_id, op_id),
  FOREIGN KEY (workspace_id, category_id) REFERENCES public.categories(workspace_id, id),
  FOREIGN KEY (workspace_id, reversed_entry_id) REFERENCES public.journal_entries(workspace_id, id)
);

CREATE UNIQUE INDEX IF NOT EXISTS idx_journal_entries_single_reversal
  ON public.journal_entries (workspace_id, reversed_entry_id)
  WHERE reversed_entry_id IS NOT NULL;

CREATE TABLE IF NOT EXISTS public.journal_lines (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  workspace_id UUID NOT NULL,
  entry_id UUID NOT NULL,
  account_id UUID NOT NULL,
  signed_cents BIGINT NOT NULL CHECK (signed_cents <> 0),
  currency TEXT NOT NULL DEFAULT 'MXN' CHECK (currency IN ('MXN', 'USD', 'EUR')),
  original_amount_cents BIGINT,
  original_currency TEXT,
  exchange_rate TEXT,
  FOREIGN KEY (workspace_id, entry_id) REFERENCES public.journal_entries(workspace_id, id) ON DELETE CASCADE,
  FOREIGN KEY (workspace_id, account_id) REFERENCES public.accounts(workspace_id, id)
);

-- 5. Entidades auxiliares: MSI, Préstamos, Gastos compartidos, Presupuestos, Metas, Recurrentes y Súper
CREATE TABLE IF NOT EXISTS public.installment_plans (
  id UUID NOT NULL DEFAULT gen_random_uuid(),
  workspace_id UUID NOT NULL REFERENCES public.workspaces(id) ON DELETE CASCADE,
  card_account_id UUID NOT NULL,
  entry_id UUID NOT NULL,
  description TEXT NOT NULL,
  total_cents BIGINT NOT NULL CHECK (total_cents > 0),
  months INT NOT NULL CHECK (months BETWEEN 2 AND 60),
  purchase_date DATE NOT NULL,
  is_historical_import BOOLEAN NOT NULL DEFAULT false,
  is_cancelled BOOLEAN NOT NULL DEFAULT false,
  version BIGINT NOT NULL DEFAULT 1,
  PRIMARY KEY (workspace_id, id),
  FOREIGN KEY (workspace_id, card_account_id) REFERENCES public.accounts(workspace_id, id),
  FOREIGN KEY (workspace_id, entry_id) REFERENCES public.journal_entries(workspace_id, id)
);

CREATE TABLE IF NOT EXISTS public.installment_schedule (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  workspace_id UUID NOT NULL,
  plan_id UUID NOT NULL,
  installment_number INT NOT NULL CHECK (installment_number >= 1),
  due_date DATE NOT NULL,
  amount_cents BIGINT NOT NULL CHECK (amount_cents > 0),
  status TEXT NOT NULL CHECK (status IN ('futura', 'facturada', 'pagada', 'cancelada')),
  FOREIGN KEY (workspace_id, plan_id) REFERENCES public.installment_plans(workspace_id, id) ON DELETE CASCADE,
  UNIQUE (workspace_id, plan_id, installment_number)
);

CREATE TABLE IF NOT EXISTS public.loans_and_debts (
  id UUID NOT NULL DEFAULT gen_random_uuid(),
  workspace_id UUID NOT NULL REFERENCES public.workspaces(id) ON DELETE CASCADE,
  account_id UUID NOT NULL,
  name TEXT NOT NULL,
  direction TEXT NOT NULL CHECK (direction IN ('taken', 'given')),
  principal_cents BIGINT NOT NULL CHECK (principal_cents >= 0),
  initial_principal_cents BIGINT NOT NULL CHECK (initial_principal_cents > 0),
  annual_rate_percent NUMERIC(7, 4) NOT NULL DEFAULT 0,
  term_months INT NOT NULL CHECK (term_months >= 1),
  next_due_date DATE NOT NULL,
  monthly_payment_cents BIGINT NOT NULL CHECK (monthly_payment_cents >= 0),
  status TEXT NOT NULL CHECK (status IN ('active', 'paid', 'cancelled')),
  version BIGINT NOT NULL DEFAULT 1,
  PRIMARY KEY (workspace_id, id),
  FOREIGN KEY (workspace_id, account_id) REFERENCES public.accounts(workspace_id, id)
);

CREATE TABLE IF NOT EXISTS public.shared_expenses (
  id UUID NOT NULL DEFAULT gen_random_uuid(),
  workspace_id UUID NOT NULL REFERENCES public.workspaces(id) ON DELETE CASCADE,
  entry_id UUID NOT NULL,
  description TEXT NOT NULL,
  total_cents BIGINT NOT NULL CHECK (total_cents > 0),
  economic_date DATE NOT NULL,
  participants JSONB NOT NULL DEFAULT '[]'::jsonb,
  status TEXT NOT NULL CHECK (status IN ('open', 'settled', 'cancelled')),
  version BIGINT NOT NULL DEFAULT 1,
  PRIMARY KEY (workspace_id, id),
  FOREIGN KEY (workspace_id, entry_id) REFERENCES public.journal_entries(workspace_id, id)
);

CREATE TABLE IF NOT EXISTS public.budgets (
  id UUID NOT NULL DEFAULT gen_random_uuid(),
  workspace_id UUID NOT NULL REFERENCES public.workspaces(id) ON DELETE CASCADE,
  category_key TEXT NOT NULL, -- 'global' o UUID de categoría
  name TEXT NOT NULL,
  month_key TEXT NOT NULL CHECK (month_key ~ '^\d{4}-\d{2}$'),
  limit_cents BIGINT NOT NULL CHECK (limit_cents > 0),
  version BIGINT NOT NULL DEFAULT 1,
  PRIMARY KEY (workspace_id, id),
  UNIQUE (workspace_id, category_key, month_key)
);

CREATE TABLE IF NOT EXISTS public.goals (
  id UUID NOT NULL DEFAULT gen_random_uuid(),
  workspace_id UUID NOT NULL REFERENCES public.workspaces(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  target_cents BIGINT NOT NULL CHECK (target_cents > 0),
  current_cents BIGINT NOT NULL DEFAULT 0 CHECK (current_cents >= 0),
  target_date DATE NOT NULL,
  linked_account_id UUID NOT NULL,
  is_emergency_fund BOOLEAN NOT NULL DEFAULT false,
  version BIGINT NOT NULL DEFAULT 1,
  PRIMARY KEY (workspace_id, id),
  FOREIGN KEY (workspace_id, linked_account_id) REFERENCES public.accounts(workspace_id, id)
);

CREATE TABLE IF NOT EXISTS public.recurring_rules (
  id UUID NOT NULL DEFAULT gen_random_uuid(),
  workspace_id UUID NOT NULL REFERENCES public.workspaces(id) ON DELETE CASCADE,
  title TEXT NOT NULL,
  operation_type TEXT NOT NULL CHECK (operation_type IN ('expense', 'income', 'card_payment')),
  amount_cents BIGINT NOT NULL CHECK (amount_cents > 0),
  account_id UUID NOT NULL,
  target_account_id UUID,
  category_id UUID,
  frequency TEXT NOT NULL CHECK (frequency IN ('weekly', 'biweekly', 'monthly')),
  next_date DATE NOT NULL,
  is_paused BOOLEAN NOT NULL DEFAULT false,
  version BIGINT NOT NULL DEFAULT 1,
  PRIMARY KEY (workspace_id, id),
  FOREIGN KEY (workspace_id, account_id) REFERENCES public.accounts(workspace_id, id)
);

CREATE TABLE IF NOT EXISTS public.shopping_lists (
  id UUID NOT NULL DEFAULT gen_random_uuid(),
  workspace_id UUID NOT NULL REFERENCES public.workspaces(id) ON DELETE CASCADE,
  title TEXT NOT NULL DEFAULT 'Lista principal',
  updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (workspace_id, id)
);

CREATE TABLE IF NOT EXISTS public.shopping_items (
  id UUID NOT NULL DEFAULT gen_random_uuid(),
  workspace_id UUID NOT NULL REFERENCES public.workspaces(id) ON DELETE CASCADE,
  list_id UUID,
  name TEXT NOT NULL,
  store TEXT,
  quantity NUMERIC(12, 3) NOT NULL CHECK (quantity > 0),
  unit TEXT NOT NULL CHECK (unit IN ('pza', 'kg', 'g', 'L', 'ml')),
  estimated_unit_price_cents BIGINT NOT NULL DEFAULT 0 CHECK (estimated_unit_price_cents >= 0),
  checked BOOLEAN NOT NULL DEFAULT false,
  version BIGINT NOT NULL DEFAULT 1,
  PRIMARY KEY (workspace_id, id),
  FOREIGN KEY (workspace_id, list_id) REFERENCES public.shopping_lists(workspace_id, id) ON DELETE SET NULL
);

CREATE TABLE IF NOT EXISTS public.price_observations (
  id UUID NOT NULL DEFAULT gen_random_uuid(),
  workspace_id UUID NOT NULL REFERENCES public.workspaces(id) ON DELETE CASCADE,
  product_key TEXT NOT NULL,
  product_name TEXT NOT NULL,
  store TEXT NOT NULL,
  quantity NUMERIC(12, 3) NOT NULL CHECK (quantity > 0),
  unit TEXT NOT NULL CHECK (unit IN ('pza', 'kg', 'g', 'L', 'ml')),
  total_price_cents BIGINT NOT NULL CHECK (total_price_cents >= 0),
  normalized_price_per_base_cents BIGINT NOT NULL CHECK (normalized_price_per_base_cents >= 0),
  base_unit TEXT NOT NULL CHECK (base_unit IN ('kg', 'L', 'pza')),
  observed_date DATE NOT NULL,
  PRIMARY KEY (workspace_id, id)
);

-- 6. Sincronización, idempotencia, resolución de conflictos y auditoría
CREATE TABLE IF NOT EXISTS public.sync_operations (
  workspace_id UUID NOT NULL REFERENCES public.workspaces(id) ON DELETE CASCADE,
  op_id UUID NOT NULL,
  actor_user_id UUID NOT NULL REFERENCES auth.users(id),
  command_type TEXT NOT NULL,
  base_version BIGINT NOT NULL DEFAULT 1,
  status TEXT NOT NULL CHECK (status IN ('applied', 'rejected', 'conflict')),
  result_entry_id UUID,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  PRIMARY KEY (workspace_id, op_id)
);

CREATE TABLE IF NOT EXISTS public.change_feed (
  seq BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  workspace_id UUID NOT NULL REFERENCES public.workspaces(id) ON DELETE CASCADE,
  entity_table TEXT NOT NULL,
  entity_id UUID NOT NULL,
  action TEXT NOT NULL CHECK (action IN ('insert', 'update', 'tombstone')),
  actor_user_id UUID REFERENCES auth.users(id),
  server_ts TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_change_feed_ws_seq ON public.change_feed (workspace_id, seq);

CREATE TABLE IF NOT EXISTS public.conflicts (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  workspace_id UUID NOT NULL REFERENCES public.workspaces(id) ON DELETE CASCADE,
  entity_table TEXT NOT NULL,
  entity_id UUID NOT NULL,
  local_payload JSONB NOT NULL,
  server_payload JSONB NOT NULL,
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'resolved_keep_server', 'resolved_keep_local', 'merged')),
  created_by UUID REFERENCES auth.users(id),
  resolved_by UUID REFERENCES auth.users(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
  resolved_at TIMESTAMPTZ
);

CREATE TABLE IF NOT EXISTS public.audit_events (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  workspace_id UUID REFERENCES public.workspaces(id) ON DELETE CASCADE,
  actor_user_id UUID REFERENCES auth.users(id),
  event_type TEXT NOT NULL,
  metadata JSONB NOT NULL DEFAULT '{}'::jsonb,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- 7. Protección concurrente de último propietario (OWNER) con bloqueo transaccional FOR UPDATE
CREATE OR REPLACE FUNCTION public.prevent_last_owner_removal()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  remaining_owners INT;
BEGIN
  IF (TG_OP = 'DELETE' AND OLD.role = 'owner' AND OLD.status = 'active')
     OR (TG_OP = 'UPDATE' AND OLD.role = 'owner' AND OLD.status = 'active' AND (NEW.role <> 'owner' OR NEW.status <> 'active')) THEN
    -- Bloquear el espacio padre FOR UPDATE serializa cualquier cambio concurrente de propietarios
    PERFORM 1 FROM public.workspaces WHERE id = OLD.workspace_id FOR UPDATE;

    SELECT count(*) INTO remaining_owners
    FROM public.workspace_members
    WHERE workspace_id = OLD.workspace_id
      AND user_id <> OLD.user_id
      AND role = 'owner'
      AND status = 'active';

    IF remaining_owners < 1 THEN
      RAISE EXCEPTION 'No se puede degradar, revocar ni eliminar al último propietario activo del espacio.';
    END IF;
  END IF;
  RETURN COALESCE(NEW, OLD);
END;
$$;

DROP TRIGGER IF EXISTS trg_prevent_last_owner ON public.workspace_members;
CREATE TRIGGER trg_prevent_last_owner
BEFORE UPDATE OR DELETE ON public.workspace_members
FOR EACH ROW EXECUTE FUNCTION public.prevent_last_owner_removal();

-- 7b. Trigger genérico de change_feed para TODAS las entidades sincronizables
CREATE OR REPLACE FUNCTION public.record_change_feed()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_ws_id UUID;
  v_entity_id UUID;
  v_action TEXT;
  v_row JSONB;
BEGIN
  IF TG_OP = 'INSERT' THEN
    v_action := 'insert';
    v_row := to_jsonb(NEW);
  ELSIF TG_OP = 'UPDATE' THEN
    v_action := 'update';
    v_row := to_jsonb(NEW);
  ELSE
    v_action := 'tombstone';
    v_row := to_jsonb(OLD);
  END IF;

  v_ws_id := (v_row->>'workspace_id')::UUID;
  v_entity_id := COALESCE((v_row->>'id')::UUID, (v_row->>'user_id')::UUID);

  IF v_ws_id IS NOT NULL AND v_entity_id IS NOT NULL THEN
    INSERT INTO public.change_feed (workspace_id, entity_table, entity_id, action, actor_user_id)
    VALUES (v_ws_id, TG_TABLE_NAME, v_entity_id, v_action, auth.uid());
  END IF;

  RETURN COALESCE(NEW, OLD);
END;
$$;

DO $$
DECLARE
  t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY[
    'workspace_members',
    'accounts',
    'categories',
    'installment_plans',
    'installment_schedule',
    'loans_and_debts',
    'shared_expenses',
    'budgets',
    'goals',
    'recurring_rules',
    'shopping_lists',
    'shopping_items',
    'price_observations'
  ]
  LOOP
    EXECUTE format('DROP TRIGGER IF EXISTS trg_change_feed_%I ON public.%I;', t, t);
    EXECUTE format(
      'CREATE TRIGGER trg_change_feed_%I AFTER INSERT OR UPDATE OR DELETE ON public.%I FOR EACH ROW EXECUTE FUNCTION public.record_change_feed();',
      t, t
    );
  END LOOP;
END $$;

-- 8. Función de membresía estricta
CREATE OR REPLACE FUNCTION public.is_workspace_member(ws_id UUID, min_roles TEXT[])
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.workspace_members m
    WHERE m.workspace_id = ws_id
      AND m.user_id = auth.uid()
      AND m.status = 'active'
      AND m.role = ANY(min_roles)
  );
$$;

-- 9. Habilitar RLS en todas las tablas expuestas
ALTER TABLE public.profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.user_devices ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.user_preferences ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.workspaces ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.workspace_members ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.invitations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.accounts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.categories ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.journal_entries ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.journal_lines ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.installment_plans ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.installment_schedule ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.loans_and_debts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.shared_expenses ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.budgets ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.goals ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.recurring_rules ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.shopping_lists ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.shopping_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.price_observations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.sync_operations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.change_feed ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.conflicts ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.audit_events ENABLE ROW LEVEL SECURITY;

-- Políticas de usuario propio
CREATE POLICY "self_profiles_select" ON public.profiles FOR SELECT USING (user_id = auth.uid());
CREATE POLICY "self_profiles_upsert" ON public.profiles FOR INSERT WITH CHECK (user_id = auth.uid());
CREATE POLICY "self_profiles_update" ON public.profiles FOR UPDATE USING (user_id = auth.uid()) WITH CHECK (user_id = auth.uid());

CREATE POLICY "self_devices_all" ON public.user_devices
  FOR ALL USING (user_id = auth.uid()) WITH CHECK (user_id = auth.uid());

CREATE POLICY "self_prefs_all" ON public.user_preferences
  FOR ALL USING (user_id = auth.uid()) WITH CHECK (user_id = auth.uid());

-- Políticas de espacios y miembros
-- La creación de workspaces por usuarios autenticados se realiza de forma atómica vía RPC create_workspace_with_owner
-- para garantizar que nunca exista un workspace huérfano sin owner activo en workspace_members.
CREATE POLICY "members_select_workspaces" ON public.workspaces
  FOR SELECT USING (public.is_workspace_member(id, ARRAY['owner', 'editor', 'viewer']));
CREATE POLICY "owner_update_workspace" ON public.workspaces
  FOR UPDATE USING (public.is_workspace_member(id, ARRAY['owner']))
  WITH CHECK (public.is_workspace_member(id, ARRAY['owner']));

CREATE POLICY "members_select_membership" ON public.workspace_members
  FOR SELECT USING (public.is_workspace_member(workspace_id, ARRAY['owner', 'editor', 'viewer']));
CREATE POLICY "owner_manage_membership" ON public.workspace_members
  FOR ALL USING (public.is_workspace_member(workspace_id, ARRAY['owner']))
  WITH CHECK (public.is_workspace_member(workspace_id, ARRAY['owner']));

CREATE POLICY "owner_manage_invitations" ON public.invitations
  FOR ALL USING (public.is_workspace_member(workspace_id, ARRAY['owner']))
  WITH CHECK (public.is_workspace_member(workspace_id, ARRAY['owner']));

-- Políticas de entidades financieras (viewer lectura; editor+owner escritura; sin escritura directa al ledger)
CREATE POLICY "members_select_accounts" ON public.accounts
  FOR SELECT USING (public.is_workspace_member(workspace_id, ARRAY['owner', 'editor', 'viewer']));
CREATE POLICY "editors_mutate_accounts" ON public.accounts
  FOR ALL USING (public.is_workspace_member(workspace_id, ARRAY['owner', 'editor']))
  WITH CHECK (public.is_workspace_member(workspace_id, ARRAY['owner', 'editor']));

CREATE POLICY "members_select_categories" ON public.categories
  FOR SELECT USING (public.is_workspace_member(workspace_id, ARRAY['owner', 'editor', 'viewer']));
CREATE POLICY "editors_mutate_categories" ON public.categories
  FOR ALL USING (public.is_workspace_member(workspace_id, ARRAY['owner', 'editor']))
  WITH CHECK (public.is_workspace_member(workspace_id, ARRAY['owner', 'editor']));

-- Restringir mutaciones directas a journal_entries / journal_lines (solo SELECT; escritura exclusiva vía RPC apply_ledger_command)
CREATE POLICY "members_select_entries" ON public.journal_entries
  FOR SELECT USING (public.is_workspace_member(workspace_id, ARRAY['owner', 'editor', 'viewer']));
CREATE POLICY "members_select_lines" ON public.journal_lines
  FOR SELECT USING (public.is_workspace_member(workspace_id, ARRAY['owner', 'editor', 'viewer']));

CREATE POLICY "members_select_msi" ON public.installment_plans
  FOR SELECT USING (public.is_workspace_member(workspace_id, ARRAY['owner', 'editor', 'viewer']));
CREATE POLICY "members_select_msi_sched" ON public.installment_schedule
  FOR SELECT USING (public.is_workspace_member(workspace_id, ARRAY['owner', 'editor', 'viewer']));
CREATE POLICY "members_select_loans" ON public.loans_and_debts
  FOR SELECT USING (public.is_workspace_member(workspace_id, ARRAY['owner', 'editor', 'viewer']));
CREATE POLICY "members_select_shared" ON public.shared_expenses
  FOR SELECT USING (public.is_workspace_member(workspace_id, ARRAY['owner', 'editor', 'viewer']));

CREATE POLICY "members_select_budgets" ON public.budgets
  FOR SELECT USING (public.is_workspace_member(workspace_id, ARRAY['owner', 'editor', 'viewer']));
CREATE POLICY "editors_mutate_budgets" ON public.budgets
  FOR ALL USING (public.is_workspace_member(workspace_id, ARRAY['owner', 'editor']))
  WITH CHECK (public.is_workspace_member(workspace_id, ARRAY['owner', 'editor']));

CREATE POLICY "members_select_goals" ON public.goals
  FOR SELECT USING (public.is_workspace_member(workspace_id, ARRAY['owner', 'editor', 'viewer']));
CREATE POLICY "editors_mutate_goals" ON public.goals
  FOR ALL USING (public.is_workspace_member(workspace_id, ARRAY['owner', 'editor']))
  WITH CHECK (public.is_workspace_member(workspace_id, ARRAY['owner', 'editor']));

CREATE POLICY "members_select_recurring" ON public.recurring_rules
  FOR SELECT USING (public.is_workspace_member(workspace_id, ARRAY['owner', 'editor', 'viewer']));
CREATE POLICY "editors_mutate_recurring" ON public.recurring_rules
  FOR ALL USING (public.is_workspace_member(workspace_id, ARRAY['owner', 'editor']))
  WITH CHECK (public.is_workspace_member(workspace_id, ARRAY['owner', 'editor']));

CREATE POLICY "members_select_shopping_lists" ON public.shopping_lists
  FOR SELECT USING (public.is_workspace_member(workspace_id, ARRAY['owner', 'editor', 'viewer']));
CREATE POLICY "editors_mutate_shopping_lists" ON public.shopping_lists
  FOR ALL USING (public.is_workspace_member(workspace_id, ARRAY['owner', 'editor']))
  WITH CHECK (public.is_workspace_member(workspace_id, ARRAY['owner', 'editor']));

CREATE POLICY "members_select_shopping_items" ON public.shopping_items
  FOR SELECT USING (public.is_workspace_member(workspace_id, ARRAY['owner', 'editor', 'viewer']));
CREATE POLICY "editors_mutate_shopping_items" ON public.shopping_items
  FOR ALL USING (public.is_workspace_member(workspace_id, ARRAY['owner', 'editor']))
  WITH CHECK (public.is_workspace_member(workspace_id, ARRAY['owner', 'editor']));

CREATE POLICY "members_select_observations" ON public.price_observations
  FOR SELECT USING (public.is_workspace_member(workspace_id, ARRAY['owner', 'editor', 'viewer']));
CREATE POLICY "editors_mutate_observations" ON public.price_observations
  FOR ALL USING (public.is_workspace_member(workspace_id, ARRAY['owner', 'editor']))
  WITH CHECK (public.is_workspace_member(workspace_id, ARRAY['owner', 'editor']));

CREATE POLICY "members_select_sync_ops" ON public.sync_operations
  FOR SELECT USING (public.is_workspace_member(workspace_id, ARRAY['owner', 'editor', 'viewer']));
CREATE POLICY "members_select_change_feed" ON public.change_feed
  FOR SELECT USING (public.is_workspace_member(workspace_id, ARRAY['owner', 'editor', 'viewer']));
CREATE POLICY "members_select_conflicts" ON public.conflicts
  FOR SELECT USING (public.is_workspace_member(workspace_id, ARRAY['owner', 'editor', 'viewer']));
CREATE POLICY "editors_resolve_conflicts" ON public.conflicts
  FOR UPDATE USING (public.is_workspace_member(workspace_id, ARRAY['owner', 'editor']))
  WITH CHECK (public.is_workspace_member(workspace_id, ARRAY['owner', 'editor']));
CREATE POLICY "members_select_audit" ON public.audit_events
  FOR SELECT USING (public.is_workspace_member(workspace_id, ARRAY['owner', 'editor']));

-- 10a. RPC atómica para alta de espacio + membresía owner + cuentas de sistema iniciales
CREATE OR REPLACE FUNCTION public.create_workspace_with_owner(
  p_name TEXT,
  p_kind TEXT DEFAULT 'personal',
  p_currency TEXT DEFAULT 'MXN',
  p_timezone TEXT DEFAULT 'America/Mexico_City'
)
RETURNS UUID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_actor UUID := auth.uid();
  v_ws_id UUID;
BEGIN
  IF v_actor IS NULL THEN
    RAISE EXCEPTION 'Sesión no autenticada.';
  END IF;

  IF p_name IS NULL OR char_length(trim(p_name)) = 0 THEN
    RAISE EXCEPTION 'El nombre del espacio es obligatorio.';
  END IF;

  IF p_kind NOT IN ('personal', 'familiar') THEN
    RAISE EXCEPTION 'Tipo de espacio inválido: %.', p_kind;
  END IF;

  IF p_currency NOT IN ('MXN', 'USD', 'EUR') THEN
    RAISE EXCEPTION 'Moneda no soportada: %.', p_currency;
  END IF;

  INSERT INTO public.workspaces (owner_user_id, name, kind, currency, timezone)
  VALUES (v_actor, trim(p_name), p_kind, p_currency, COALESCE(NULLIF(trim(p_timezone), ''), 'America/Mexico_City'))
  RETURNING id INTO v_ws_id;

  INSERT INTO public.workspace_members (workspace_id, user_id, role, status)
  VALUES (v_ws_id, v_actor, 'owner', 'active');

  -- Cuentas contables de sistema necesarias para partida doble
  INSERT INTO public.accounts (workspace_id, name, kind, currency, is_hidden_from_liquid)
  VALUES
    (v_ws_id, 'Patrimonio / Saldos iniciales', 'patrimonio', p_currency, true),
    (v_ws_id, 'Ingresos', 'ingreso', p_currency, true),
    (v_ws_id, 'Gastos', 'gasto', p_currency, true),
    (v_ws_id, 'Financiamiento externo', 'financiamiento_externo', p_currency, true),
    (v_ws_id, 'Cuentas por cobrar', 'cuenta_por_cobrar', p_currency, true);

  INSERT INTO public.change_feed (workspace_id, entity_table, entity_id, action, actor_user_id)
  VALUES (v_ws_id, 'workspaces', v_ws_id, 'insert', v_actor);

  INSERT INTO public.audit_events (workspace_id, actor_user_id, event_type, metadata)
  VALUES (v_ws_id, v_actor, 'workspace_created', jsonb_build_object('workspace_id', v_ws_id, 'kind', p_kind));

  RETURN v_ws_id;
END;
$$;

REVOKE ALL ON FUNCTION public.create_workspace_with_owner(TEXT, TEXT, TEXT, TEXT) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.create_workspace_with_owner(TEXT, TEXT, TEXT, TEXT) TO authenticated;

-- 10b. RPC transaccional endurecida del libro contable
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
SET search_path = public
AS $$
DECLARE
  v_actor UUID := auth.uid();
  v_existing_id UUID;
  v_entry_id UUID;
  v_sum BIGINT := 0;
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

  -- Idempotencia estricta por (workspace_id, op_id) posterior a validación RBAC
  SELECT id INTO v_existing_id
  FROM public.journal_entries
  WHERE workspace_id = p_workspace_id AND op_id = p_op_id;

  IF v_existing_id IS NOT NULL THEN
    RETURN jsonb_build_object('ok', true, 'idempotent', true, 'entry_id', v_existing_id);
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
  END LOOP;

  IF v_line_count < 2 OR v_sum <> 0 THEN
    RAISE EXCEPTION 'Asiento inválido o desequilibrado (partidas=%, suma=%).', v_line_count, v_sum;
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

  INSERT INTO public.sync_operations (workspace_id, op_id, actor_user_id, command_type, base_version, status, result_entry_id)
  VALUES (p_workspace_id, p_op_id, v_actor, p_operation_type, COALESCE(p_base_version, 1), 'applied', v_entry_id);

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

-- 11. Health check de solo lectura (sin exponer datos financieros) para monitor cada 12h
CREATE OR REPLACE FUNCTION public.health_ping()
RETURNS JSONB
LANGUAGE sql
STABLE
AS $$
  SELECT jsonb_build_object('ok', true, 'ts', now());
$$;
