-- Student practice exams ("اختبارات"): one row per finished exam.
-- Additive only: creates a new table, touches no existing table.
-- The app keeps exams on the device first and uploads finished ones, so the
-- app works before this runs; finished exams wait locally until it does.

CREATE TABLE IF NOT EXISTS public.user_exams (
  id uuid PRIMARY KEY,                       -- generated on the device
  user_id uuid NOT NULL REFERENCES public.users(id) ON DELETE CASCADE,
  subject text NOT NULL,
  question_ids jsonb NOT NULL DEFAULT '[]'::jsonb,  -- ordered list of questions.id
  answers jsonb NOT NULL DEFAULT '{}'::jsonb,       -- { "<question_id>": <0-based option> }
  flagged jsonb NOT NULL DEFAULT '[]'::jsonb,       -- questions marked "not sure"
  duration_seconds int NOT NULL,
  started_at timestamptz NOT NULL,
  finished_at timestamptz,
  status text NOT NULL DEFAULT 'finished',
  score int,
  total int,
  config jsonb NOT NULL DEFAULT '{}'::jsonb,        -- chosen sources / topics
  created_at timestamptz NOT NULL DEFAULT timezone('utc'::text, now()),
  updated_at timestamptz NOT NULL DEFAULT timezone('utc'::text, now())
);

CREATE INDEX IF NOT EXISTS user_exams_user_subject_idx
  ON public.user_exams (user_id, subject, started_at DESC);

ALTER TABLE public.user_exams ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users can read their own exams" ON public.user_exams;
CREATE POLICY "Users can read their own exams"
  ON public.user_exams FOR SELECT TO authenticated
  USING ((SELECT auth.uid()) = user_id);

DROP POLICY IF EXISTS "Users can insert their own exams" ON public.user_exams;
CREATE POLICY "Users can insert their own exams"
  ON public.user_exams FOR INSERT TO authenticated
  WITH CHECK ((SELECT auth.uid()) = user_id);

DROP POLICY IF EXISTS "Users can update their own exams" ON public.user_exams;
CREATE POLICY "Users can update their own exams"
  ON public.user_exams FOR UPDATE TO authenticated
  USING ((SELECT auth.uid()) = user_id)
  WITH CHECK ((SELECT auth.uid()) = user_id);

DROP POLICY IF EXISTS "Users can delete their own exams" ON public.user_exams;
CREATE POLICY "Users can delete their own exams"
  ON public.user_exams FOR DELETE TO authenticated
  USING ((SELECT auth.uid()) = user_id);

DROP TRIGGER IF EXISTS set_user_exams_updated_at ON public.user_exams;
CREATE TRIGGER set_user_exams_updated_at
  BEFORE UPDATE ON public.user_exams
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
