CREATE INDEX quiz_rounds_user_id_idx ON public.quiz_rounds (user_id, started_at DESC);

DROP POLICY "Battle participants and staff can view battles" ON public.battles;
CREATE POLICY "Battle participants and staff can view battles"
ON public.battles FOR SELECT TO authenticated
USING (
  player1_id = (select auth.uid())
  OR player2_id = (select auth.uid())
  OR (select public.is_staff((select auth.uid())))
);