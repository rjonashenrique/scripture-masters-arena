CREATE OR REPLACE FUNCTION public.has_admin_role(_user_id uuid, _roles text[])
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.user_roles ur
    JOIN public.profiles p ON p.id = ur.user_id
    WHERE ur.user_id = _user_id
      AND ur.role::text = ANY(_roles)
      AND p.status = 'active'
  );
$$;

CREATE OR REPLACE FUNCTION public.has_role(_user_id uuid, _role public.app_role)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF auth.uid() IS NULL THEN RETURN false; END IF;
  IF _user_id IS DISTINCT FROM auth.uid()
     AND NOT public.has_admin_role(auth.uid(), ARRAY['super_admin','admin']) THEN
    RETURN false;
  END IF;
  RETURN EXISTS (
    SELECT 1
    FROM public.user_roles ur
    JOIN public.profiles p ON p.id = ur.user_id
    WHERE ur.user_id = _user_id
      AND ur.role = _role
      AND p.status = 'active'
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.accept_clan_invite(
  p_token text DEFAULT NULL,
  p_code text DEFAULT NULL,
  p_display_name text DEFAULT NULL,
  p_invite_id uuid DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_inv public.clan_invites%ROWTYPE;
  v_clan public.clans%ROWTYPE;
  v_name text;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Não autenticado'; END IF;

  IF p_invite_id IS NOT NULL THEN
    SELECT * INTO v_inv FROM public.clan_invites
      WHERE id = p_invite_id AND invited_user_id = v_uid FOR UPDATE;
  ELSIF p_token IS NOT NULL THEN
    SELECT * INTO v_inv FROM public.clan_invites
      WHERE token_hash = encode(extensions.digest(p_token::text, 'sha256'::text), 'hex') FOR UPDATE;
  ELSIF p_code IS NOT NULL THEN
    SELECT * INTO v_inv FROM public.clan_invites
      WHERE invite_code = upper(trim(p_code)) FOR UPDATE;
  ELSE
    RAISE EXCEPTION 'Convite inválido';
  END IF;

  IF v_inv.id IS NULL THEN RAISE EXCEPTION 'Convite inválido'; END IF;
  IF v_inv.status <> 'pending' THEN RAISE EXCEPTION 'Este convite não está mais disponível'; END IF;
  IF v_inv.expires_at <= now() THEN
    UPDATE public.clan_invites SET status = 'expired' WHERE id = v_inv.id;
    RAISE EXCEPTION 'Este convite expirou';
  END IF;
  IF v_inv.invited_user_id IS NOT NULL AND v_inv.invited_user_id <> v_uid THEN
    RAISE EXCEPTION 'Este convite é de outro jogador';
  END IF;
  IF EXISTS (SELECT 1 FROM public.clan_members WHERE user_id = v_uid) THEN
    RAISE EXCEPTION 'Você já pertence a um clã';
  END IF;

  SELECT * INTO v_clan FROM public.clans WHERE id = v_inv.clan_id AND is_active FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Clã não encontrado'; END IF;

  IF COALESCE(public.clan_role_of(v_clan.id, v_inv.invited_by), '') NOT IN ('leader','vice') THEN
    UPDATE public.clan_invites SET status = 'cancelled', updated_at = now() WHERE id = v_inv.id;
    RAISE EXCEPTION 'Este convite não está mais disponível';
  END IF;

  IF v_clan.member_count >= LEAST(v_clan.max_members, 20) THEN
    RAISE EXCEPTION 'Este clã atingiu o limite de 20 membros.';
  END IF;

  SELECT COALESCE(NULLIF(trim(COALESCE(p_display_name,'')),''), display_name, 'Jogador')
    INTO v_name FROM public.profiles WHERE id = v_uid;

  INSERT INTO public.clan_members (clan_id, user_id, display_name, role)
  VALUES (v_clan.id, v_uid, COALESCE(v_name,'Jogador'), 'member');
  UPDATE public.clans SET member_count = member_count + 1, updated_at = now() WHERE id = v_clan.id;
  UPDATE public.clan_invites SET status = 'accepted', accepted_at = now(), updated_at = now() WHERE id = v_inv.id;
  UPDATE public.clan_invites SET status = 'cancelled', updated_at = now()
    WHERE invited_user_id = v_uid AND status = 'pending' AND id <> v_inv.id;
  DELETE FROM public.clan_applications WHERE user_id = v_uid AND status = 'pending';
  RETURN v_clan.id;
END;
$$;

CREATE OR REPLACE FUNCTION public.preview_clan_invite(p_token text DEFAULT NULL, p_code text DEFAULT NULL)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_inv public.clan_invites%ROWTYPE;
  v_clan public.clans%ROWTYPE;
  v_issuer_active boolean;
BEGIN
  IF v_uid IS NULL THEN RETURN jsonb_build_object('valid', false, 'reason', 'auth_required'); END IF;
  IF p_token IS NOT NULL THEN
    SELECT * INTO v_inv FROM public.clan_invites WHERE token_hash = encode(extensions.digest(p_token::text, 'sha256'::text), 'hex');
  ELSIF p_code IS NOT NULL THEN
    SELECT * INTO v_inv FROM public.clan_invites WHERE invite_code = upper(trim(p_code));
  END IF;
  IF NOT FOUND OR v_inv.id IS NULL THEN RETURN jsonb_build_object('valid', false, 'reason', 'not_found'); END IF;
  IF v_inv.invited_user_id IS NOT NULL AND v_inv.invited_user_id <> v_uid THEN
    RETURN jsonb_build_object('valid', false, 'reason', 'wrong_user');
  END IF;
  SELECT * INTO v_clan FROM public.clans WHERE id = v_inv.clan_id AND is_active;
  IF NOT FOUND THEN RETURN jsonb_build_object('valid', false, 'reason', 'clan_missing'); END IF;
  v_issuer_active := COALESCE(public.clan_role_of(v_inv.clan_id, v_inv.invited_by), '') IN ('leader','vice');
  RETURN jsonb_build_object(
    'valid', (v_inv.status = 'pending' AND v_inv.expires_at > now() AND v_issuer_active),
    'reason', CASE
      WHEN v_inv.status <> 'pending' THEN v_inv.status
      WHEN v_inv.expires_at <= now() THEN 'expired'
      WHEN NOT v_issuer_active THEN 'cancelled'
      ELSE 'ok' END,
    'invite_id', v_inv.id,
    'directed', v_inv.invited_user_id IS NOT NULL,
    'invited_by_name', v_inv.invited_by_name,
    'expires_at', v_inv.expires_at,
    'clan', jsonb_build_object(
      'id', v_clan.id, 'name', v_clan.name, 'tag', v_clan.tag, 'emblem', v_clan.emblem,
      'description', v_clan.description, 'league', v_clan.league, 'level', v_clan.level,
      'xp', v_clan.xp, 'member_count', v_clan.member_count, 'max_members', v_clan.max_members));
END;
$$;

CREATE OR REPLACE FUNCTION public.purchase_bundle(p_bundle_id text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_b public.shop_bundles%ROWTYPE;
  v_prof public.profiles%ROWTYPE;
  v_item public.shop_items%ROWTYPE;
  v_missing integer := 0;
  v_owned boolean;
  v_clan uuid;
  v_role text;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Não autenticado'; END IF;
  SELECT * INTO v_b FROM public.shop_bundles WHERE id = p_bundle_id AND is_active;
  IF NOT FOUND THEN RAISE EXCEPTION 'Pacote indisponível'; END IF;
  SELECT * INTO v_prof FROM public.profiles WHERE id = v_uid FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Perfil não encontrado'; END IF;
  IF v_prof.status IN ('banned','suspended') THEN RAISE EXCEPTION 'Conta restrita'; END IF;
  SELECT clan_id, role INTO v_clan, v_role FROM public.clan_members WHERE user_id = v_uid;

  FOR v_item IN
    SELECT si.* FROM public.shop_bundle_items bi
    JOIN public.shop_items si ON si.id = bi.item_id
    WHERE bi.bundle_id = p_bundle_id
    ORDER BY si.id
    FOR UPDATE OF si
  LOOP
    IF v_item.category = 'clan' THEN
      v_owned := v_clan IS NOT NULL AND EXISTS (
        SELECT 1 FROM public.clan_inventory ci WHERE ci.clan_id = v_clan AND ci.item_id = v_item.id
      );
    ELSE
      v_owned := EXISTS (
        SELECT 1 FROM public.user_inventory ui WHERE ui.user_id = v_uid AND ui.item_id = v_item.id
      );
    END IF;
    IF v_owned THEN CONTINUE; END IF;
    v_missing := v_missing + 1;

    IF NOT v_item.is_active OR NOT v_item.purchasable THEN RAISE EXCEPTION 'Item indisponível para compra'; END IF;
    IF v_item.starts_at IS NOT NULL AND now() < v_item.starts_at THEN RAISE EXCEPTION 'Item ainda não disponível'; END IF;
    IF v_item.ends_at IS NOT NULL AND now() > v_item.ends_at THEN RAISE EXCEPTION 'Evento encerrado'; END IF;
    IF v_item.stock_limit IS NOT NULL AND v_item.sold_count >= v_item.stock_limit THEN
      RAISE EXCEPTION 'Item esgotado: %', v_item.name;
    END IF;
    IF v_prof.level < v_item.min_level THEN RAISE EXCEPTION 'Nível % necessário', v_item.min_level; END IF;
    IF NOT public.shop_requirement_met(v_uid, v_item.requirement) THEN
      RAISE EXCEPTION 'Requisito não cumprido: %', v_item.requirement_label;
    END IF;
    IF v_item.category = 'clan' AND (v_clan IS NULL OR v_role NOT IN ('leader','vice')) THEN
      RAISE EXCEPTION 'Só líder ou vice-líder podem comprar itens do clã';
    END IF;
  END LOOP;

  IF v_missing = 0 THEN RAISE EXCEPTION 'Você já possui todos os itens deste pacote'; END IF;
  IF v_prof.coins < v_b.price THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'insufficient', 'balance', v_prof.coins, 'price', v_b.price);
  END IF;

  PERFORM set_config('app.xp_grant','on',true);
  UPDATE public.profiles SET coins = coins - v_b.price WHERE id = v_uid;
  PERFORM set_config('app.xp_grant','off',true);

  FOR v_item IN
    SELECT si.* FROM public.shop_bundle_items bi
    JOIN public.shop_items si ON si.id = bi.item_id
    WHERE bi.bundle_id = p_bundle_id
    ORDER BY si.id
  LOOP
    IF v_item.category = 'clan' THEN
      IF v_clan IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM public.clan_inventory ci WHERE ci.clan_id = v_clan AND ci.item_id = v_item.id
      ) THEN
        INSERT INTO public.clan_inventory(clan_id, item_id, bought_by) VALUES (v_clan, v_item.id, v_uid);
        UPDATE public.shop_items SET sold_count = sold_count + 1 WHERE id = v_item.id;
      END IF;
    ELSIF NOT EXISTS (
      SELECT 1 FROM public.user_inventory ui WHERE ui.user_id = v_uid AND ui.item_id = v_item.id
    ) THEN
      PERFORM public._grant_item(v_uid, v_item, 'bundle');
      UPDATE public.shop_items SET sold_count = sold_count + 1 WHERE id = v_item.id;
    END IF;
  END LOOP;

  INSERT INTO public.coin_transactions(user_id, amount, reason, ref, balance_after)
    VALUES (v_uid, -v_b.price, 'pacote', p_bundle_id, v_prof.coins - v_b.price);
  RETURN jsonb_build_object('ok', true, 'balance', v_prof.coins - v_b.price);
END;
$$;

DROP POLICY "Admins manage tournaments" ON public.tournaments;
REVOKE INSERT, UPDATE, DELETE ON public.tournaments FROM authenticated;

REVOKE EXECUTE ON FUNCTION public.has_admin_role(uuid, text[]) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.has_admin_role(uuid, text[]) TO authenticated, service_role;
REVOKE EXECUTE ON FUNCTION public.has_role(uuid, public.app_role) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.has_role(uuid, public.app_role) TO authenticated, service_role;
REVOKE EXECUTE ON FUNCTION public.accept_clan_invite(text, text, text, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.accept_clan_invite(text, text, text, uuid) TO authenticated, service_role;
REVOKE EXECUTE ON FUNCTION public.preview_clan_invite(text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.preview_clan_invite(text, text) TO authenticated, service_role;
REVOKE EXECUTE ON FUNCTION public.purchase_bundle(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.purchase_bundle(text) TO authenticated, service_role;