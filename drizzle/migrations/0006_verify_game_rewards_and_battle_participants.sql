CREATE TABLE public.quiz_rounds (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  mode text NOT NULL CHECK (mode IN ('quiz', 'challenge')),
  question_ids jsonb NOT NULL,
  answers jsonb NOT NULL DEFAULT '[]'::jsonb,
  total_questions integer NOT NULL CHECK (total_questions BETWEEN 1 AND 20),
  correct_answers integer NOT NULL DEFAULT 0,
  score integer NOT NULL DEFAULT 0,
  status text NOT NULL DEFAULT 'in_progress' CHECK (status IN ('in_progress', 'completed')),
  started_at timestamptz NOT NULL DEFAULT now(),
  question_started_at timestamptz NOT NULL DEFAULT now(),
  completed_at timestamptz,
  updated_at timestamptz NOT NULL DEFAULT now()
);
GRANT ALL ON public.quiz_rounds TO service_role;
ALTER TABLE public.quiz_rounds ENABLE ROW LEVEL SECURITY;

CREATE TABLE public.game_reward_receipts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  source text NOT NULL CHECK (source IN ('quiz', 'challenge', 'battle', 'battle_royale')),
  game_id text NOT NULL,
  correct_answers integer NOT NULL CHECK (correct_answers >= 0),
  total_questions integer NOT NULL CHECK (total_questions BETWEEN 1 AND 20),
  duration_ms bigint NOT NULL CHECK (duration_ms >= 0),
  player_claimed_at timestamptz,
  clan_claimed_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (user_id, source, game_id),
  CHECK (correct_answers <= total_questions)
);
GRANT ALL ON public.game_reward_receipts TO service_role;
ALTER TABLE public.game_reward_receipts ENABLE ROW LEVEL SECURITY;
CREATE INDEX game_reward_receipts_player_claim_idx ON public.game_reward_receipts (user_id, source, created_at) WHERE player_claimed_at IS NULL;
CREATE INDEX game_reward_receipts_clan_claim_idx ON public.game_reward_receipts (user_id, source, created_at) WHERE clan_claimed_at IS NULL;

ALTER TABLE public.battles ADD COLUMN player1_id uuid REFERENCES public.profiles(id) ON DELETE SET NULL;
ALTER TABLE public.battles ADD COLUMN player2_id uuid REFERENCES public.profiles(id) ON DELETE SET NULL;
ALTER TABLE public.battles ADD COLUMN started_at timestamptz;
CREATE INDEX battles_player1_id_idx ON public.battles (player1_id);
CREATE INDEX battles_player2_id_idx ON public.battles (player2_id);

CREATE OR REPLACE FUNCTION public._record_profile_answer(
  p_user_id uuid,
  p_correct boolean,
  p_difficulty text,
  p_time_ms integer
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_base integer := 0;
  v_bonus integer := 0;
  v_points integer := 0;
  v_time integer := LEAST(60000, GREATEST(0, COALESCE(p_time_ms, 0)));
  v_today text := current_date::text;
  v_prof public.profiles%ROWTYPE;
  v_achievements jsonb;
BEGIN
  IF p_difficulty NOT IN ('easy', 'medium', 'hard') THEN
    RAISE EXCEPTION 'Invalid difficulty';
  END IF;

  IF p_correct THEN
    v_base := CASE p_difficulty WHEN 'easy' THEN 10 WHEN 'medium' THEN 20 ELSE 40 END;
    v_bonus := GREATEST(0, FLOOR((10000 - v_time)::numeric / 1000))::integer;
    v_points := v_base + v_bonus;
  END IF;

  PERFORM set_config('app.stats_grant', 'on', true);
  UPDATE public.profiles SET
    total_answered = total_answered + 1,
    total_correct = total_correct + CASE WHEN p_correct THEN 1 ELSE 0 END,
    total_points = total_points + v_points,
    current_streak = CASE WHEN p_correct THEN current_streak + 1 ELSE 0 END,
    best_streak = GREATEST(best_streak, CASE WHEN p_correct THEN current_streak + 1 ELSE 0 END),
    easy_answered = easy_answered + CASE WHEN p_difficulty = 'easy' THEN 1 ELSE 0 END,
    easy_correct = easy_correct + CASE WHEN p_difficulty = 'easy' AND p_correct THEN 1 ELSE 0 END,
    medium_answered = medium_answered + CASE WHEN p_difficulty = 'medium' THEN 1 ELSE 0 END,
    medium_correct = medium_correct + CASE WHEN p_difficulty = 'medium' AND p_correct THEN 1 ELSE 0 END,
    hard_answered = hard_answered + CASE WHEN p_difficulty = 'hard' THEN 1 ELSE 0 END,
    hard_correct = hard_correct + CASE WHEN p_difficulty = 'hard' AND p_correct THEN 1 ELSE 0 END,
    total_time_ms = total_time_ms + v_time,
    streak_days = CASE
      WHEN last_play_date = v_today THEN streak_days
      WHEN last_play_date = (current_date - 1)::text THEN streak_days + 1
      ELSE 1
    END,
    last_play_date = v_today,
    updated_at = now()
  WHERE id = p_user_id;

  IF NOT FOUND THEN
    PERFORM set_config('app.stats_grant', 'off', true);
    RAISE EXCEPTION 'Profile not found';
  END IF;

  SELECT * INTO v_prof FROM public.profiles WHERE id = p_user_id;
  v_achievements := COALESCE(v_prof.achievements, '[]'::jsonb);
  IF v_prof.best_streak >= 10 AND NOT (v_achievements ? '10_streak') THEN v_achievements := v_achievements || to_jsonb('10_streak'::text); END IF;
  IF v_prof.total_answered >= 100 AND NOT (v_achievements ? '100_answered') THEN v_achievements := v_achievements || to_jsonb('100_answered'::text); END IF;
  IF v_prof.streak_days >= 7 AND NOT (v_achievements ? '7_day_streak') THEN v_achievements := v_achievements || to_jsonb('7_day_streak'::text); END IF;
  IF v_prof.streak_days >= 30 AND NOT (v_achievements ? '30_day_streak') THEN v_achievements := v_achievements || to_jsonb('30_day_streak'::text); END IF;
  IF v_prof.total_points >= 500 AND NOT (v_achievements ? '500_points') THEN v_achievements := v_achievements || to_jsonb('500_points'::text); END IF;
  IF v_prof.total_points >= 1000 AND NOT (v_achievements ? '1000_points') THEN v_achievements := v_achievements || to_jsonb('1000_points'::text); END IF;
  IF v_prof.total_points >= 5000 AND NOT (v_achievements ? '5000_points') THEN v_achievements := v_achievements || to_jsonb('5000_points'::text); END IF;

  UPDATE public.profiles SET achievements = v_achievements WHERE id = p_user_id;
  PERFORM set_config('app.stats_grant', 'off', true);
  RETURN v_points;
END;
$function$;

CREATE OR REPLACE FUNCTION public.start_quiz_round(p_question_ids jsonb, p_mode text)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_id uuid;
  v_expected integer;
  v_found integer;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Não autenticado'; END IF;
  IF p_mode NOT IN ('quiz', 'challenge') THEN RAISE EXCEPTION 'Modo inválido'; END IF;
  IF p_question_ids IS NULL OR jsonb_typeof(p_question_ids) <> 'array'
     OR jsonb_array_length(p_question_ids) NOT BETWEEN 1 AND 20 THEN
    RAISE EXCEPTION 'Quantidade de perguntas inválida';
  END IF;
  IF EXISTS (
    SELECT 1 FROM jsonb_array_elements(p_question_ids) AS e(value)
    WHERE jsonb_typeof(e.value) <> 'number' OR e.value::text !~ '^[0-9]+$'
  ) THEN
    RAISE EXCEPTION 'Pergunta inválida';
  END IF;

  SELECT count(DISTINCT (e.value::text)::integer) INTO v_expected
  FROM jsonb_array_elements(p_question_ids) AS e(value);
  IF v_expected <> jsonb_array_length(p_question_ids) THEN
    RAISE EXCEPTION 'Perguntas repetidas não são permitidas';
  END IF;

  SELECT count(*) INTO v_found
  FROM (SELECT DISTINCT (e.value::text)::integer AS id FROM jsonb_array_elements(p_question_ids) AS e(value)) AS ids
  JOIN public.quiz_questions q ON q.id = ids.id AND q.status = 'published';
  IF v_found <> v_expected THEN RAISE EXCEPTION 'Uma ou mais perguntas não estão disponíveis'; END IF;

  INSERT INTO public.quiz_rounds (user_id, mode, question_ids, total_questions)
  VALUES (v_uid, p_mode, p_question_ids, v_expected)
  RETURNING id INTO v_id;
  RETURN v_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.submit_quiz_answer(
  p_round_id uuid,
  p_question_index integer,
  p_answer integer
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_round public.quiz_rounds%ROWTYPE;
  v_qid integer;
  v_correct_answer integer;
  v_difficulty text;
  v_is_correct boolean;
  v_elapsed integer;
  v_points integer;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Não autenticado'; END IF;
  IF p_answer NOT BETWEEN -1 AND 3 THEN RAISE EXCEPTION 'Resposta inválida'; END IF;

  SELECT * INTO v_round FROM public.quiz_rounds WHERE id = p_round_id FOR UPDATE;
  IF NOT FOUND OR v_round.user_id <> v_uid THEN RAISE EXCEPTION 'Rodada não encontrada'; END IF;
  IF v_round.status <> 'in_progress' THEN RAISE EXCEPTION 'Rodada já finalizada'; END IF;
  IF p_question_index < 0 OR p_question_index >= v_round.total_questions
     OR jsonb_array_length(v_round.answers) <> p_question_index THEN
    RAISE EXCEPTION 'Resposta fora de ordem';
  END IF;

  v_qid := (v_round.question_ids ->> p_question_index)::integer;
  SELECT correct_answer, difficulty INTO v_correct_answer, v_difficulty
  FROM public.quiz_questions WHERE id = v_qid;
  IF NOT FOUND THEN RAISE EXCEPTION 'Pergunta não encontrada'; END IF;

  v_elapsed := LEAST(60000, GREATEST(0, ROUND(EXTRACT(EPOCH FROM (now() - v_round.question_started_at)) * 1000)))::integer;
  v_is_correct := p_answer = v_correct_answer;
  v_points := public._record_profile_answer(v_uid, v_is_correct, v_difficulty, v_elapsed);

  UPDATE public.quiz_rounds SET
    answers = answers || jsonb_build_array(jsonb_build_object(
      'answer', p_answer, 'correct', v_is_correct, 'elapsed_ms', v_elapsed
    )),
    correct_answers = correct_answers + CASE WHEN v_is_correct THEN 1 ELSE 0 END,
    score = score + v_points,
    question_started_at = now(),
    updated_at = now()
  WHERE id = p_round_id;

  RETURN jsonb_build_object('correct', v_is_correct, 'points', v_points);
END;
$function$;

CREATE OR REPLACE FUNCTION public.finish_quiz_round(p_round_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_round public.quiz_rounds%ROWTYPE;
  v_duration bigint;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Não autenticado'; END IF;
  SELECT * INTO v_round FROM public.quiz_rounds WHERE id = p_round_id FOR UPDATE;
  IF NOT FOUND OR v_round.user_id <> v_uid THEN RAISE EXCEPTION 'Rodada não encontrada'; END IF;

  IF v_round.status = 'in_progress' THEN
    IF jsonb_array_length(v_round.answers) <> v_round.total_questions THEN
      RAISE EXCEPTION 'Responda todas as perguntas antes de finalizar';
    END IF;
    v_duration := GREATEST(0, FLOOR(EXTRACT(EPOCH FROM (now() - v_round.started_at)) * 1000))::bigint;
    UPDATE public.quiz_rounds SET status = 'completed', completed_at = now(), updated_at = now()
    WHERE id = p_round_id;

    INSERT INTO public.game_reward_receipts (
      user_id, source, game_id, correct_answers, total_questions, duration_ms
    ) VALUES (
      v_uid, v_round.mode, p_round_id::text, v_round.correct_answers, v_round.total_questions, v_duration
    ) ON CONFLICT (user_id, source, game_id) DO NOTHING;
  ELSE
    v_duration := GREATEST(0, FLOOR(EXTRACT(EPOCH FROM (v_round.completed_at - v_round.started_at)) * 1000))::bigint;
  END IF;

  RETURN jsonb_build_object(
    'correct_answers', v_round.correct_answers,
    'total_questions', v_round.total_questions,
    'score', v_round.score,
    'duration_ms', v_duration
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public._set_battle_owner()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  NEW.player1_id := auth.uid();
  NEW.player2_id := NULL;
  NEW.started_at := NULL;
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS set_battle_owner ON public.battles;
CREATE TRIGGER set_battle_owner
BEFORE INSERT ON public.battles
FOR EACH ROW EXECUTE FUNCTION public._set_battle_owner();

CREATE OR REPLACE FUNCTION public.join_battle(p_code text, p_player_name text)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_id uuid;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  IF char_length(trim(COALESCE(p_player_name, ''))) NOT BETWEEN 1 AND 40 THEN
    RAISE EXCEPTION 'Invalid player name';
  END IF;

  UPDATE public.battles
    SET player2_id = v_uid,
        player2_name = trim(p_player_name),
        status = 'playing',
        started_at = now(),
        updated_at = now()
    WHERE code = upper(trim(p_code)) AND status = 'waiting'
      AND (player1_id IS NULL OR player1_id <> v_uid)
    RETURNING id INTO v_id;
  IF v_id IS NULL THEN RAISE EXCEPTION 'Battle not found or already started'; END IF;
  RETURN v_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.submit_battle_answer(
  p_battle_id uuid,
  p_player_num integer,
  p_question_index integer,
  p_answer integer
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_battle public.battles%ROWTYPE;
  v_qid integer;
  v_correct integer;
  v_difficulty text;
  v_points integer := 0;
  v_previous jsonb;
  v_new_answers jsonb;
  v_correct_count integer;
  v_duration bigint;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  IF p_player_num NOT IN (1, 2) THEN RAISE EXCEPTION 'Invalid player'; END IF;
  IF p_answer NOT BETWEEN -1 AND 3 THEN RAISE EXCEPTION 'Invalid answer'; END IF;

  SELECT * INTO v_battle FROM public.battles WHERE id = p_battle_id FOR UPDATE;
  IF NOT FOUND OR v_battle.status <> 'playing' THEN RAISE EXCEPTION 'Battle not active'; END IF;
  IF (p_player_num = 1 AND v_battle.player1_id IS DISTINCT FROM v_uid)
     OR (p_player_num = 2 AND v_battle.player2_id IS DISTINCT FROM v_uid) THEN
    RAISE EXCEPTION 'Not a battle participant';
  END IF;
  IF p_question_index < 0 OR p_question_index >= jsonb_array_length(v_battle.question_ids) THEN
    RAISE EXCEPTION 'Invalid question index';
  END IF;

  v_previous := CASE WHEN p_player_num = 1 THEN v_battle.player1_answers ELSE v_battle.player2_answers END;
  IF jsonb_array_length(v_previous) <> p_question_index THEN RAISE EXCEPTION 'Out of order answer'; END IF;

  v_qid := (v_battle.question_ids ->> p_question_index)::integer;
  SELECT correct_answer, difficulty INTO v_correct, v_difficulty
  FROM public.quiz_questions WHERE id = v_qid;
  IF NOT FOUND THEN RAISE EXCEPTION 'Question not found'; END IF;
  IF p_answer = v_correct THEN
    v_points := CASE v_difficulty WHEN 'easy' THEN 10 WHEN 'medium' THEN 20 WHEN 'hard' THEN 40 ELSE 10 END;
  END IF;
  v_new_answers := v_previous || to_jsonb(p_answer);

  IF p_player_num = 1 THEN
    UPDATE public.battles SET
      player1_answers = v_new_answers,
      player1_score = player1_score + v_points,
      updated_at = now()
    WHERE id = p_battle_id;
  ELSE
    UPDATE public.battles SET
      player2_answers = v_new_answers,
      player2_score = player2_score + v_points,
      updated_at = now()
    WHERE id = p_battle_id;
  END IF;

  IF jsonb_array_length(v_new_answers) = jsonb_array_length(v_battle.question_ids) THEN
    SELECT count(*) INTO v_correct_count
    FROM jsonb_array_elements_text(v_new_answers) WITH ORDINALITY AS a(answer, position)
    JOIN public.quiz_questions q
      ON q.id = (v_battle.question_ids ->> ((a.position - 1)::integer))::integer
    WHERE a.answer::integer = q.correct_answer;

    v_duration := GREATEST(0, FLOOR(EXTRACT(EPOCH FROM (now() - COALESCE(v_battle.started_at, v_battle.created_at))) * 1000))::bigint;
    INSERT INTO public.game_reward_receipts (
      user_id, source, game_id, correct_answers, total_questions, duration_ms
    ) VALUES (
      v_uid, 'battle', p_battle_id::text || ':p' || p_player_num,
      v_correct_count, jsonb_array_length(v_battle.question_ids), v_duration
    ) ON CONFLICT (user_id, source, game_id) DO NOTHING;
  END IF;
END;
$function$;

CREATE OR REPLACE FUNCTION public.award_player_xp(p_source text, p_correct integer, p_total integer, p_duration_ms integer)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_receipt public.game_reward_receipts%ROWTYPE;
  v_prof public.profiles%ROWTYPE;
  v_xp integer;
  v_today integer;
  v_last timestamptz;
  v_flag boolean := false;
  v_old_level integer;
  v_new_level integer;
  v_level_coins integer := 0;
  v_round_coins integer := 0;
  v_coins integer;
  v_titles jsonb := '[]'::jsonb;
  v_t text;
  v_cur_titles jsonb;
  i integer;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Não autenticado'; END IF;
  IF p_source NOT IN ('quiz', 'challenge', 'battle', 'battle_royale') THEN RAISE EXCEPTION 'Origem inválida'; END IF;

  SELECT * INTO v_receipt
  FROM public.game_reward_receipts
  WHERE user_id = v_uid AND source = p_source AND player_claimed_at IS NULL
  ORDER BY created_at
  LIMIT 1
  FOR UPDATE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('granted', 0, 'reason', 'partida_nao_verificada');
  END IF;

  -- The browser arguments are deliberately ignored: only the verified receipt is authoritative.
  p_correct := v_receipt.correct_answers;
  p_total := v_receipt.total_questions;
  p_duration_ms := LEAST(v_receipt.duration_ms, 2147483647)::integer;

  SELECT * INTO v_prof FROM public.profiles WHERE id = v_uid FOR UPDATE;
  IF v_prof.status IN ('banned', 'suspended') THEN
    RETURN jsonb_build_object('granted', 0, 'reason', 'conta_restrita');
  END IF;

  v_xp := CASE p_source WHEN 'quiz' THEN p_correct * 10 WHEN 'challenge' THEN p_correct * 15 ELSE p_correct * 10 + 20 END;
  IF p_duration_ms < p_total * 1500 THEN v_flag := true; v_xp := 0; END IF;

  SELECT MAX(created_at) INTO v_last FROM public.player_xp_log WHERE user_id = v_uid;
  IF v_last IS NOT NULL AND v_last > now() - interval '10 seconds' THEN
    RETURN jsonb_build_object('granted', 0, 'reason', 'muito_rapido');
  END IF;

  SELECT COALESCE(SUM(xp), 0) INTO v_today FROM public.player_xp_log
  WHERE user_id = v_uid AND created_at >= date_trunc('day', now());
  v_xp := GREATEST(0, LEAST(v_xp, 1500 - v_today));

  INSERT INTO public.player_xp_log(user_id, source, xp, correct_answers, total_questions, duration_ms, flagged)
  VALUES (v_uid, p_source, v_xp, p_correct, p_total, p_duration_ms, v_flag);
  UPDATE public.game_reward_receipts SET player_claimed_at = now() WHERE id = v_receipt.id;

  IF v_xp = 0 THEN
    RETURN jsonb_build_object(
      'granted', 0,
      'reason', CASE WHEN v_flag THEN 'em_analise' WHEN p_correct = 0 THEN 'sem_acertos' ELSE 'limite_diario' END,
      'info', public.player_level_info(v_prof.xp)
    );
  END IF;

  IF (SELECT count(*) FROM public.coin_transactions WHERE user_id = v_uid AND reason = 'partida'
      AND created_at >= date_trunc('day', now())) < 20 THEN
    v_round_coins := 5;
  END IF;

  v_old_level := v_prof.level;
  v_new_level := (public.player_level_info(v_prof.xp + v_xp)->>'level')::integer;
  v_cur_titles := COALESCE(v_prof.titles, '[]'::jsonb);
  IF v_new_level > v_old_level THEN
    FOR i IN (v_old_level + 1)..v_new_level LOOP
      v_level_coins := v_level_coins + public.level_milestone_coins(i);
      v_t := public.level_title(i);
      IF v_t IS NOT NULL AND NOT (v_cur_titles ? v_t) THEN
        v_cur_titles := v_cur_titles || to_jsonb(v_t);
        v_titles := v_titles || to_jsonb(v_t);
      END IF;
    END LOOP;
  END IF;
  IF NOT (v_cur_titles ? '🌱 Iniciante') THEN v_cur_titles := v_cur_titles || to_jsonb('🌱 Iniciante'::text); END IF;
  v_level_coins := LEAST(v_level_coins, 500);
  v_coins := v_round_coins + v_level_coins;

  PERFORM set_config('app.xp_grant', 'on', true);
  UPDATE public.profiles SET
    xp = xp + v_xp,
    level = v_new_level,
    coins = coins + v_coins,
    titles = v_cur_titles,
    level_reached_at = CASE WHEN v_new_level > v_old_level THEN now() ELSE level_reached_at END
  WHERE id = v_uid;
  PERFORM set_config('app.xp_grant', 'off', true);

  IF v_round_coins > 0 THEN
    INSERT INTO public.coin_transactions(user_id, amount, reason, ref, balance_after)
    VALUES (v_uid, v_round_coins, 'partida', p_source, v_prof.coins + v_round_coins);
  END IF;
  IF v_level_coins > 0 THEN
    INSERT INTO public.coin_transactions(user_id, amount, reason, ref, balance_after)
    VALUES (v_uid, v_level_coins, 'nivel', v_new_level::text, v_prof.coins + v_coins);
  END IF;

  RETURN jsonb_build_object(
    'granted', v_xp, 'old_level', v_old_level, 'new_level', v_new_level,
    'coins', v_level_coins, 'round_coins', v_round_coins, 'new_titles', v_titles,
    'info', public.player_level_info(v_prof.xp + v_xp)
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.award_clan_xp(p_correct integer, p_total integer, p_source text DEFAULT 'quiz'::text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_user uuid := auth.uid();
  v_receipt public.game_reward_receipts%ROWTYPE;
  v_clan uuid;
  v_xp integer;
  v_today integer;
  v_last timestamptz;
  v_new_xp integer;
  v_level integer;
  v_league text;
BEGIN
  IF v_user IS NULL THEN RAISE EXCEPTION 'Não autenticado'; END IF;
  IF p_source NOT IN ('quiz', 'challenge', 'battle', 'battle_royale') THEN RAISE EXCEPTION 'Origem inválida'; END IF;

  SELECT * INTO v_receipt
  FROM public.game_reward_receipts
  WHERE user_id = v_user AND source = p_source AND clan_claimed_at IS NULL
  ORDER BY created_at
  LIMIT 1
  FOR UPDATE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('granted', 0, 'reason', 'partida_nao_verificada');
  END IF;

  -- The browser arguments are deliberately ignored: only the verified receipt is authoritative.
  p_correct := v_receipt.correct_answers;
  p_total := v_receipt.total_questions;

  SELECT clan_id INTO v_clan FROM public.clan_members WHERE user_id = v_user FOR UPDATE;
  IF v_clan IS NULL THEN
    UPDATE public.game_reward_receipts SET clan_claimed_at = now() WHERE id = v_receipt.id;
    RETURN jsonb_build_object('granted', 0, 'reason', 'sem_cla');
  END IF;

  v_xp := LEAST(p_correct * 5, 100);
  IF v_xp <= 0 THEN
    UPDATE public.game_reward_receipts SET clan_claimed_at = now() WHERE id = v_receipt.id;
    RETURN jsonb_build_object('granted', 0, 'reason', 'sem_acertos');
  END IF;

  SELECT MAX(created_at) INTO v_last FROM public.clan_xp_log WHERE user_id = v_user;
  IF v_last IS NOT NULL AND v_last > now() - interval '10 seconds' THEN
    RETURN jsonb_build_object('granted', 0, 'reason', 'muito_rapido');
  END IF;

  SELECT COALESCE(SUM(xp), 0) INTO v_today
  FROM public.clan_xp_log
  WHERE user_id = v_user AND created_at >= date_trunc('day', now());
  IF v_today >= 600 THEN
    UPDATE public.game_reward_receipts SET clan_claimed_at = now() WHERE id = v_receipt.id;
    RETURN jsonb_build_object('granted', 0, 'reason', 'limite_diario');
  END IF;

  v_xp := LEAST(v_xp, 600 - v_today);
  INSERT INTO public.clan_xp_log (clan_id, user_id, xp, source, correct_answers)
  VALUES (v_clan, v_user, v_xp, p_source, p_correct);
  UPDATE public.game_reward_receipts SET clan_claimed_at = now() WHERE id = v_receipt.id;

  UPDATE public.clan_members
  SET xp_contributed = xp_contributed + v_xp
  WHERE user_id = v_user AND clan_id = v_clan;

  UPDATE public.clans
  SET xp = xp + v_xp,
      level = public.clan_level_from_xp(xp + v_xp),
      league = public.clan_league_from_xp(xp + v_xp),
      updated_at = now()
  WHERE id = v_clan
  RETURNING xp, level, league INTO v_new_xp, v_level, v_league;

  RETURN jsonb_build_object(
    'granted', v_xp,
    'clan_xp', v_new_xp,
    'level', v_level,
    'league', v_league,
    'daily_remaining', GREATEST(600 - (v_today + v_xp), 0)
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.validate_profile_stats_update()
RETURNS trigger
LANGUAGE plpgsql
SET search_path TO 'public'
AS $function$
BEGIN
  IF auth.uid() IS NULL OR public.has_role(auth.uid(), 'admin')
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
     OR NEW.total_time_ms IS DISTINCT FROM OLD.total_time_ms THEN
    RAISE EXCEPTION 'Competitive statistics are managed by verified games';
  END IF;

  RETURN NEW;
END;
$function$;

DROP POLICY "Authenticated can view battles" ON public.battles;
CREATE POLICY "Battle participants and staff can view battles"
ON public.battles FOR SELECT TO authenticated
USING (
  auth.uid() = player1_id
  OR auth.uid() = player2_id
  OR public.is_staff(auth.uid())
);

REVOKE ALL ON FUNCTION public._record_profile_answer(uuid, boolean, text, integer) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public._record_profile_answer(uuid, boolean, text, integer) TO service_role;
REVOKE ALL ON FUNCTION public._set_battle_owner() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public._set_battle_owner() TO service_role;

REVOKE ALL ON FUNCTION public.start_quiz_round(jsonb, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.start_quiz_round(jsonb, text) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.submit_quiz_answer(uuid, integer, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.submit_quiz_answer(uuid, integer, integer) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.finish_quiz_round(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.finish_quiz_round(uuid) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.award_player_xp(text, integer, integer, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.award_player_xp(text, integer, integer, integer) TO authenticated, service_role;
REVOKE ALL ON FUNCTION public.award_clan_xp(integer, integer, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.award_clan_xp(integer, integer, text) TO authenticated, service_role;
