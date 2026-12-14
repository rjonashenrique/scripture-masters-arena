-- Access to role information is limited to the caller and authorized administrators.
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
    SELECT 1 FROM public.user_roles
    WHERE user_id = _user_id AND role = _role
  );
END;
$$;

CREATE OR REPLACE FUNCTION public.is_staff(_user_id uuid)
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
  RETURN public.has_admin_role(_user_id, ARRAY['super_admin','admin','moderator','editor']);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.has_role(uuid, public.app_role) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.is_staff(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.has_role(uuid, public.app_role) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.is_staff(uuid) TO authenticated, service_role;

-- The application already has appointed administrators; self-service bootstrap is disabled.
REVOKE EXECUTE ON FUNCTION public.claim_admin() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.claim_admin() TO service_role;

-- Legacy score/progress entry points have no client caller and become server-only.
REVOKE EXECUTE ON FUNCTION public.add_championship_points(integer, integer, text) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.contribute_challenge_progress(uuid, text, integer) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.submit_tournament_score(uuid, integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.add_championship_points(integer, integer, text) TO service_role;
GRANT EXECUTE ON FUNCTION public.contribute_challenge_progress(uuid, text, integer) TO service_role;
GRANT EXECUTE ON FUNCTION public.submit_tournament_score(uuid, integer) TO service_role;

-- Invitation codes use cryptographic randomness and 60 bits of entropy.
CREATE OR REPLACE FUNCTION public.gen_invite_code()
RETURNS text
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  alphabet constant text := 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  code text;
  bytes bytea;
  i integer;
  tries integer := 0;
BEGIN
  LOOP
    bytes := extensions.gen_random_bytes(12);
    code := '';
    FOR i IN 1..12 LOOP
      code := code || substr(alphabet, 1 + (get_byte(bytes, i - 1) % length(alphabet)), 1);
    END LOOP;
    EXIT WHEN NOT EXISTS (SELECT 1 FROM public.clan_invites WHERE invite_code = code);
    tries := tries + 1;
    IF tries > 25 THEN RAISE EXCEPTION 'Não foi possível gerar código'; END IF;
  END LOOP;
  RETURN code;
END;
$$;

-- NULL roles must never pass leadership checks.
CREATE OR REPLACE FUNCTION public.accept_clan_application(p_request_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE v_clan uuid; v_user uuid; v_name text; v_count int; v_max int;
BEGIN
  SELECT clan_id, user_id, display_name INTO v_clan, v_user, v_name
    FROM public.clan_applications WHERE id = p_request_id AND status = 'pending';
  IF v_clan IS NULL THEN RAISE EXCEPTION 'Pedido não encontrado'; END IF;
  IF COALESCE(public.clan_role_of(v_clan, auth.uid()), '') NOT IN ('leader','vice') THEN
    RAISE EXCEPTION 'Sem permissão';
  END IF;
  IF EXISTS (SELECT 1 FROM public.clan_members WHERE user_id = v_user) THEN
    UPDATE public.clan_applications SET status = 'rejected' WHERE id = p_request_id;
    RAISE EXCEPTION 'Jogador já está em um clã';
  END IF;
  SELECT member_count, max_members INTO v_count, v_max FROM public.clans WHERE id = v_clan FOR UPDATE;
  IF v_count >= v_max THEN RAISE EXCEPTION 'Clã lotado'; END IF;
  INSERT INTO public.clan_members (clan_id, user_id, display_name, role)
  VALUES (v_clan, v_user, COALESCE(NULLIF(v_name,''),'Jogador'), 'member');
  UPDATE public.clans SET member_count = member_count + 1 WHERE id = v_clan;
  UPDATE public.clan_applications SET status = 'accepted' WHERE id = p_request_id;
  DELETE FROM public.clan_applications WHERE user_id = v_user AND status = 'pending';
END;
$$;

CREATE OR REPLACE FUNCTION public.reject_clan_application(p_request_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE v_clan uuid;
BEGIN
  SELECT clan_id INTO v_clan FROM public.clan_applications WHERE id = p_request_id AND status = 'pending';
  IF v_clan IS NULL THEN RAISE EXCEPTION 'Pedido não encontrado'; END IF;
  IF COALESCE(public.clan_role_of(v_clan, auth.uid()), '') NOT IN ('leader','vice') THEN
    RAISE EXCEPTION 'Sem permissão';
  END IF;
  UPDATE public.clan_applications SET status = 'rejected' WHERE id = p_request_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.cancel_clan_invite(p_invite_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE v_clan uuid;
BEGIN
  SELECT clan_id INTO v_clan FROM public.clan_invites WHERE id = p_invite_id AND status = 'pending';
  IF v_clan IS NULL THEN RAISE EXCEPTION 'Convite não encontrado'; END IF;
  IF COALESCE(public.clan_role_of(v_clan, auth.uid()), '') NOT IN ('leader','vice') THEN
    RAISE EXCEPTION 'Sem permissão';
  END IF;
  UPDATE public.clan_invites SET status = 'cancelled', updated_at = now() WHERE id = p_invite_id;
END;
$$;

-- Direct clan creation cannot choose competitive progress.
CREATE OR REPLACE FUNCTION public.protect_clan_insert_progress()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF current_user NOT IN ('authenticated', 'anon') THEN RETURN NEW; END IF;
  NEW.xp := 0;
  NEW.level := 1;
  NEW.league := 'bronze';
  NEW.member_count := 1;
  NEW.is_active := true;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS protect_clan_insert_progress ON public.clans;
CREATE TRIGGER protect_clan_insert_progress
BEFORE INSERT ON public.clans
FOR EACH ROW EXECUTE FUNCTION public.protect_clan_insert_progress();

-- Suspended clans no longer expose their XP activity to former/current members.
DROP POLICY IF EXISTS "Clan members read own clan xp log" ON public.clan_xp_log;
CREATE POLICY "Active clan members read own clan xp log"
ON public.clan_xp_log FOR SELECT TO authenticated
USING (
  clan_id = public.my_clan_id()
  AND EXISTS (
    SELECT 1 FROM public.clans c
    WHERE c.id = clan_xp_log.clan_id AND c.is_active
  )
);

-- Only participants can finish a 1v1 battle.
CREATE OR REPLACE FUNCTION public.finish_battle(p_battle_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_battle public.battles%ROWTYPE;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  SELECT * INTO v_battle FROM public.battles WHERE id = p_battle_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Battle not found'; END IF;
  IF v_battle.player1_id IS DISTINCT FROM v_uid AND v_battle.player2_id IS DISTINCT FROM v_uid THEN
    RAISE EXCEPTION 'Not a battle participant';
  END IF;
  IF jsonb_array_length(v_battle.player1_answers) >= jsonb_array_length(v_battle.question_ids)
     AND jsonb_array_length(v_battle.player2_answers) >= jsonb_array_length(v_battle.question_ids) THEN
    UPDATE public.battles SET status = 'finished', updated_at = now() WHERE id = p_battle_id;
  END IF;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.finish_battle(uuid) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.submit_battle_answer(uuid, integer, integer, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.finish_battle(uuid) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.submit_battle_answer(uuid, integer, integer, integer) TO authenticated, service_role;

-- Moderation fields and competitive statistics cannot be edited by the profile owner.
CREATE OR REPLACE FUNCTION public.validate_profile_stats_update()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF auth.uid() IS NULL
     OR public.has_admin_role(auth.uid(), ARRAY['super_admin','admin','moderator'])
     OR current_setting('app.stats_grant', true) = 'on' THEN
    RETURN NEW;
  END IF;
  IF NEW.total_answered IS DISTINCT FROM OLD.total_answered
     OR NEW.total_correct IS DISTINCT FROM OLD.total_correct
     OR NEW.total_points IS DISTINCT FROM OLD.total_points
     OR NEW.best_streak IS DISTINCT FROM OLD.best_streak
     OR NEW.current_streak IS DISTINCT FROM OLD.current_streak
     OR NEW.streak_days IS DISTINCT FROM OLD.streak_days
     OR NEW.last_play_date IS DISTINCT FROM OLD.last_play_date
     OR NEW.easy_answered IS DISTINCT FROM OLD.easy_answered
     OR NEW.easy_correct IS DISTINCT FROM OLD.easy_correct
     OR NEW.medium_answered IS DISTINCT FROM OLD.medium_answered
     OR NEW.medium_correct IS DISTINCT FROM OLD.medium_correct
     OR NEW.hard_answered IS DISTINCT FROM OLD.hard_answered
     OR NEW.hard_correct IS DISTINCT FROM OLD.hard_correct
     OR NEW.total_time_ms IS DISTINCT FROM OLD.total_time_ms
     OR NEW.status IS DISTINCT FROM OLD.status
     OR NEW.suspended_until IS DISTINCT FROM OLD.suspended_until
     OR NEW.competitive_blocked IS DISTINCT FROM OLD.competitive_blocked
     OR NEW.admin_note IS DISTINCT FROM OLD.admin_note THEN
    RAISE EXCEPTION 'Competitive statistics and moderation are managed by verified server actions';
  END IF;
  RETURN NEW;
END;
$$;

-- Battle Royale progress starts at zero and room state changes only through secured functions.
DROP POLICY IF EXISTS "Users can join rooms" ON public.battle_royale_players;
CREATE POLICY "Users can join waiting rooms with clean progress"
ON public.battle_royale_players FOR INSERT TO authenticated
WITH CHECK (
  auth.uid() = user_id
  AND score = 0
  AND alive = true
  AND answers = '[]'::jsonb
  AND eliminated_at_question IS NULL
  AND char_length(display_name) BETWEEN 1 AND 40
  AND EXISTS (
    SELECT 1 FROM public.battle_royale_rooms r
    WHERE r.id = room_id AND r.status = 'waiting'
      AND (SELECT count(*) FROM public.battle_royale_players p WHERE p.room_id = r.id) < r.max_players
  )
);
DROP POLICY IF EXISTS "Host can update rooms" ON public.battle_royale_rooms;

-- Church joins require the existing request/approval flow; owners may create their leader row.
DROP POLICY IF EXISTS "Users can join church" ON public.church_members;
CREATE POLICY "Church owners can create their leader membership"
ON public.church_members FOR INSERT TO authenticated
WITH CHECK (
  auth.uid() = user_id
  AND role = 'leader'
  AND points_contributed = 0
  AND EXISTS (
    SELECT 1 FROM public.churches c
    WHERE c.id = church_id AND c.owner_id = auth.uid()
  )
);

CREATE OR REPLACE FUNCTION public.protect_church_progress()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF current_user NOT IN ('authenticated', 'anon') THEN RETURN NEW; END IF;
  IF TG_OP = 'INSERT' THEN
    NEW.total_points := 0;
    NEW.member_count := 1;
    NEW.league_tier := 'bronze';
  ELSE
    NEW.total_points := OLD.total_points;
    NEW.member_count := OLD.member_count;
    NEW.league_tier := OLD.league_tier;
    NEW.owner_id := OLD.owner_id;
  END IF;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS protect_church_progress ON public.churches;
CREATE TRIGGER protect_church_progress
BEFORE INSERT OR UPDATE ON public.churches
FOR EACH ROW EXECUTE FUNCTION public.protect_church_progress();