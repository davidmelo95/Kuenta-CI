-- NUBE-01-F: independent presentation state and private identity/device boundary.
-- No client mutation grants yet: resource-level visibility and codecs not complete.
REVOKE INSERT,UPDATE,DELETE,TRUNCATE ON public.user_devices,public.user_preferences FROM PUBLIC,anon,authenticated;

-- A bounded subset of the existing visual vocabulary. Reject unknown keys,
-- arbitrary content, sensitive fields and coercion. Complete catalog codec later.
CREATE FUNCTION public.valid_presentation(p_kind text,p_value jsonb)
RETURNS boolean LANGUAGE plpgsql IMMUTABLE SET search_path=pg_catalog,pg_temp AS $$
DECLARE
 k text; v jsonb; s text;
 widgets text[]:=ARRAY['hero_balance','quick_actions','kpi_summary','budget_summary','cashflow_chart','wallet_cards','upcoming_bills','recent_entries'];
BEGIN
 IF p_value IS NULL OR jsonb_typeof(p_value)<>'object' OR octet_length(p_value::text)>4096 THEN RETURN false; END IF;
 IF p_kind='home' THEN
  IF NOT (p_value ? 'widgets') OR NOT (p_value ? 'hiddenWidgets') THEN RETURN false; END IF;
  FOR k,v IN SELECT key,value FROM jsonb_each(p_value) LOOP
   IF k NOT IN ('widgets','hiddenWidgets') OR jsonb_typeof(v)<>'array' THEN RETURN false; END IF;
   IF jsonb_array_length(v)>cardinality(widgets) THEN RETURN false; END IF;
   IF EXISTS(SELECT 1 FROM jsonb_array_elements(v) e(value) WHERE jsonb_typeof(e.value)<>'string' OR NOT ((e.value#>>'{}')=ANY(widgets))) THEN RETURN false; END IF;
   IF (SELECT count(DISTINCT e.value) FROM jsonb_array_elements(v) e(value))<>jsonb_array_length(v) THEN RETURN false; END IF;
  END LOOP;
  IF jsonb_array_length(p_value->'widgets')=0 OR EXISTS(SELECT 1 FROM jsonb_array_elements_text(p_value->'hiddenWidgets') h(value) WHERE NOT ((p_value->'widgets') ? h.value)) THEN RETURN false; END IF;
  RETURN true;
 ELSIF p_kind='card' THEN
  IF p_value='{}'::jsonb THEN RETURN false; END IF;
  FOR k,v IN SELECT key,value FROM jsonb_each(p_value) LOOP
   IF k='showChip' THEN
    IF jsonb_typeof(v)<>'boolean' THEN RETURN false; END IF;
    CONTINUE;
   END IF;
   IF jsonb_typeof(v)<>'string' THEN RETURN false; END IF;
   s:=v#>>'{}';
   CASE k
    WHEN 'customHex','customSecondaryHex' THEN IF s !~ '^#[0-9A-Fa-f]{6}$' THEN RETURN false; END IF;
    WHEN 'finish' THEN IF s NOT IN ('minimal','matte','metallic','gradient','geometric','neutral','glass','satin','titanium','brushed_steel','anodized_aluminum','champagne_gold','brushed_bronze','ceramic','velvet_slate','frosted_glass','smoked_glass','prism_crystal','pearlescent','mother_of_pearl','iridescent','aurora_silk','carbon_fiber','marble_vein','woven_linen','herringbone','fine_leather','topographic','guilloche','micro_grid','organic_dunes') THEN RETURN false; END IF;
    WHEN 'pattern' THEN IF s NOT IN ('none','waves','rings','mesh','dots','diagonal','prism') THEN RETURN false; END IF;
    WHEN 'layout' THEN IF s NOT IN ('classic','minimal','executive') THEN RETURN false; END IF;
    WHEN 'intensity' THEN IF s NOT IN ('soft','balanced','vivid') THEN RETURN false; END IF;
    ELSE RETURN false;
   END CASE;
  END LOOP;
  RETURN true;
 END IF;
 RETURN false;
END $$;

CREATE TABLE public.workspace_presentation (
 workspace_id uuid NOT NULL REFERENCES public.workspaces(id),
 kind text NOT NULL CHECK(kind IN('home','card')),
 target_id uuid NOT NULL,
 account_id uuid,
 payload jsonb NOT NULL CHECK(public.valid_presentation(kind,payload)),
 version bigint NOT NULL CHECK(version>0),
 updated_by uuid NOT NULL REFERENCES auth.users(id),
 updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(workspace_id,kind,target_id),
 FOREIGN KEY(workspace_id,account_id) REFERENCES public.accounts(workspace_id,id),
 CHECK((kind='home' AND account_id IS NULL AND target_id=workspace_id) OR
       (kind='card' AND account_id IS NOT NULL AND target_id=account_id))
);
CREATE TABLE public.user_presentation_overrides (
 workspace_id uuid NOT NULL REFERENCES public.workspaces(id),
 user_id uuid NOT NULL REFERENCES auth.users(id),
 kind text NOT NULL CHECK(kind IN('home','card')),
 target_id uuid NOT NULL,
 account_id uuid,
 -- NULL is an explicit inherit tombstone. Retain version to prevent ABA.
 payload jsonb CHECK(payload IS NULL OR public.valid_presentation(kind,payload)),
 version bigint NOT NULL CHECK(version>0),
 updated_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 PRIMARY KEY(workspace_id,user_id,kind,target_id),
 FOREIGN KEY(workspace_id,account_id) REFERENCES public.accounts(workspace_id,id),
 CHECK((kind='home' AND account_id IS NULL AND target_id=workspace_id) OR
       (kind='card' AND account_id IS NOT NULL AND target_id=account_id))
);
CREATE TABLE public.presentation_events (
 id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
 workspace_id uuid NOT NULL REFERENCES public.workspaces(id),
 kind text NOT NULL CHECK(kind IN('home','card')),
 target_id uuid NOT NULL,
 actor_user_id uuid NOT NULL REFERENCES auth.users(id),
 version bigint NOT NULL CHECK(version>0),
 before_payload jsonb,
 after_payload jsonb NOT NULL,
 created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
 UNIQUE(workspace_id,kind,target_id,version)
);
ALTER TABLE public.workspace_presentation ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.user_presentation_overrides ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.presentation_events ENABLE ROW LEVEL SECURITY;
CREATE POLICY presentation_member_read ON public.workspace_presentation FOR SELECT
 USING(public.is_workspace_member(workspace_id,ARRAY['owner','editor','viewer']));
CREATE POLICY presentation_self_read ON public.user_presentation_overrides FOR SELECT
 USING(user_id=auth.uid() AND public.is_workspace_member(workspace_id,ARRAY['owner','editor','viewer']));
CREATE POLICY presentation_events_member_read ON public.presentation_events FOR SELECT
 USING(public.is_workspace_member(workspace_id,ARRAY['owner','editor','viewer']));
-- No public clients yet, including read grants: whole-space policy is not a
-- replacement for future granular resource permissions.
REVOKE ALL ON public.workspace_presentation,public.user_presentation_overrides,public.presentation_events FROM PUBLIC,anon,authenticated;

CREATE FUNCTION public.save_presentation(
 p_workspace uuid,p_kind text,p_target uuid,p_personal boolean,p_expected bigint,p_payload jsonb
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog,public,pg_temp AS $$
DECLARE
 actor uuid:=auth.uid();
 roles text[];
 acc uuid;
 old_payload jsonb;
 old_version bigint;
 next_version bigint;
BEGIN
 IF p_personal IS NULL OR p_expected IS NULL OR p_expected<0 OR p_kind IS NULL OR p_kind NOT IN('home','card') OR p_target IS NULL THEN RAISE EXCEPTION 'Presentación inválida.'; END IF;
 roles:=CASE WHEN p_personal THEN ARRAY['owner','editor','viewer'] ELSE ARRAY['owner'] END;
 IF actor IS NULL OR NOT public.is_workspace_member(p_workspace,roles) THEN RAISE EXCEPTION 'Presentación no autorizada.' USING ERRCODE='42501'; END IF;
 PERFORM 1 FROM public.workspaces WHERE id=p_workspace FOR UPDATE;
 IF NOT FOUND OR NOT public.is_workspace_member(p_workspace,roles) THEN RAISE EXCEPTION 'Presentación no autorizada.' USING ERRCODE='42501'; END IF;
 IF p_kind='home' THEN
  IF p_target IS DISTINCT FROM p_workspace THEN RAISE EXCEPTION 'Destino de Inicio inválido.'; END IF;
 ELSE
  SELECT id INTO acc FROM public.accounts WHERE workspace_id=p_workspace AND id=p_target AND NOT is_archived AND kind IN ('tarjeta_credito','debito');
  IF NOT FOUND THEN RAISE EXCEPTION 'Tarjeta no autorizada o no disponible.' USING ERRCODE='42501'; END IF;
 END IF;
 IF (p_payload IS NULL AND NOT p_personal) OR (p_payload IS NOT NULL AND NOT public.valid_presentation(p_kind,p_payload)) THEN RAISE EXCEPTION 'Contenido de presentación inválido.'; END IF;
 IF p_personal THEN
  SELECT version,payload INTO old_version,old_payload FROM public.user_presentation_overrides WHERE workspace_id=p_workspace AND user_id=actor AND kind=p_kind AND target_id=p_target;
 ELSE
  SELECT version,payload INTO old_version,old_payload FROM public.workspace_presentation WHERE workspace_id=p_workspace AND kind=p_kind AND target_id=p_target;
 END IF;
 old_version:=COALESCE(old_version,0);
 IF old_version<>p_expected THEN RAISE EXCEPTION 'Conflicto de versión de presentación.' USING ERRCODE='40001'; END IF;
 IF old_version>0 AND old_payload IS NOT DISTINCT FROM p_payload THEN RETURN jsonb_build_object('version',old_version::text,'inherits',p_personal AND p_payload IS NULL); END IF;
 next_version:=old_version+1;
 IF p_personal THEN
  INSERT INTO public.user_presentation_overrides(workspace_id,user_id,kind,target_id,account_id,payload,version)
  VALUES(p_workspace,actor,p_kind,p_target,acc,p_payload,next_version)
  ON CONFLICT(workspace_id,user_id,kind,target_id) DO UPDATE SET payload=EXCLUDED.payload,version=EXCLUDED.version,updated_at=clock_timestamp();
 ELSE
  INSERT INTO public.workspace_presentation(workspace_id,kind,target_id,account_id,payload,version,updated_by)
  VALUES(p_workspace,p_kind,p_target,acc,p_payload,next_version,actor)
  ON CONFLICT(workspace_id,kind,target_id) DO UPDATE SET payload=EXCLUDED.payload,version=EXCLUDED.version,updated_by=actor,updated_at=clock_timestamp();
  INSERT INTO public.presentation_events(workspace_id,kind,target_id,actor_user_id,version,before_payload,after_payload)
  VALUES(p_workspace,p_kind,p_target,actor,next_version,old_payload,p_payload);
 END IF;
 RETURN jsonb_build_object('version',next_version::text,'inherits',p_personal AND p_payload IS NULL);
END $$;
REVOKE ALL ON FUNCTION public.save_presentation(uuid,text,uuid,boolean,bigint,jsonb) FROM PUBLIC,anon,authenticated;
