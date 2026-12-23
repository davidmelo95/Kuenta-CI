-- NUBE-02-B4c: common cash-checkpoint boundary, independent of RPC family.
-- All staged posting RPCs already serialize on the workspace row.
-- Conservative civil-day rule: no new cash posting on or before a saved count.
CREATE FUNCTION public.assert_cash_checkpoint(p_workspace uuid,p_account uuid,p_date date,p_entry uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
BEGIN
 IF EXISTS(SELECT 1 FROM public.accounts a WHERE a.workspace_id=p_workspace AND a.id=p_account AND a.kind='efectivo')
 AND EXISTS(
  SELECT 1 FROM public.journal_lines l JOIN public.journal_entries e ON e.workspace_id=l.workspace_id AND e.id=l.entry_id
  WHERE l.workspace_id=p_workspace AND l.account_id=p_account AND e.id<>p_entry
  AND e.operation_type='cash_adjustment' AND e.status IN('posted','reconciled')
  AND e.reversed_entry_id IS NULL AND e.economic_date>=p_date
 ) THEN RAISE EXCEPTION 'Movimiento requiere revisar arqueos existentes.' USING ERRCODE='40001'; END IF;
END $$;
REVOKE ALL ON FUNCTION public.assert_cash_checkpoint(uuid,uuid,date,uuid) FROM PUBLIC,anon,authenticated;

CREATE FUNCTION public.guard_booked_cash_lines() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE entry_record public.journal_entries%ROWTYPE;
BEGIN
 IF TG_OP<>'INSERT' THEN
  -- Staged ledger is append-only. Draft editing will require its own contract.
  RAISE EXCEPTION 'Las partidas contables no se modifican ni eliminan.';
 END IF;
 PERFORM 1 FROM public.workspaces WHERE id=NEW.workspace_id FOR UPDATE;
 SELECT * INTO entry_record FROM public.journal_entries WHERE workspace_id=NEW.workspace_id AND id=NEW.entry_id;
 IF NOT FOUND THEN RAISE EXCEPTION 'Asiento de partida ausente.'; END IF;
 IF entry_record.status IN('posted','reconciled','reversed') THEN
  PERFORM public.assert_cash_checkpoint(NEW.workspace_id,NEW.account_id,entry_record.economic_date,NEW.entry_id);
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER trg_guard_booked_cash_lines BEFORE INSERT OR UPDATE OR DELETE ON public.journal_lines
FOR EACH ROW EXECUTE FUNCTION public.guard_booked_cash_lines();
REVOKE ALL ON FUNCTION public.guard_booked_cash_lines() FROM PUBLIC,anon,authenticated;

CREATE FUNCTION public.guard_booked_entry_identity() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE l record;
BEGIN
 IF (NEW.workspace_id,NEW.id,NEW.op_id,NEW.actor_user_id,NEW.operation_type,NEW.economic_date,NEW.created_at,NEW.reversed_entry_id) IS DISTINCT FROM
 (OLD.workspace_id,OLD.id,OLD.op_id,OLD.actor_user_id,OLD.operation_type,OLD.economic_date,OLD.created_at,OLD.reversed_entry_id) THEN
  RAISE EXCEPTION 'Identidad y fecha contable inmutables.';
 END IF;
 IF OLD.status IN('posted','reconciled','reversed') AND NEW.status NOT IN('posted','reconciled','reversed') THEN
  RAISE EXCEPTION 'No se retira un asiento contabilizado sin reversión.';
 END IF;
 IF OLD.status='reversed' AND NEW.status<>'reversed' THEN
  RAISE EXCEPTION 'No se reactiva un asiento revertido.';
 END IF;
 IF OLD.status NOT IN('posted','reconciled','reversed') AND NEW.status IN('posted','reconciled','reversed') THEN
  PERFORM 1 FROM public.workspaces WHERE id=NEW.workspace_id FOR UPDATE;
  FOR l IN SELECT account_id FROM public.journal_lines WHERE workspace_id=NEW.workspace_id AND entry_id=NEW.id LOOP
   PERFORM public.assert_cash_checkpoint(NEW.workspace_id,l.account_id,NEW.economic_date,NEW.id);
  END LOOP;
 END IF;
 -- A count cannot be made ineffective by changing only its status.
 IF OLD.operation_type='cash_adjustment' AND OLD.status IN('posted','reconciled') AND NEW.status='reversed' THEN
  RAISE EXCEPTION 'Reversión de arqueo requiere contrato específico.';
 END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER trg_guard_booked_entry_identity BEFORE UPDATE ON public.journal_entries
FOR EACH ROW EXECUTE FUNCTION public.guard_booked_entry_identity();
REVOKE ALL ON FUNCTION public.guard_booked_entry_identity() FROM PUBLIC,anon,authenticated;
