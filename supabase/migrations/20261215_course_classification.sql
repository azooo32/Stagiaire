-- =====================================================================
-- 20261215_course_classification.sql
--
-- Theory courses: classify a course by specialty, by one OR MORE stages
-- and by university, and let students browse courses of other stages and
-- universities from the explore tab (the app filters by the student's own
-- stage and university by default).
--
-- No student answer, bank, clinical content, note or subscription row is
-- changed. Two existing course-only functions are replaced (5, 6).
--
-- 1. courses.specialty: 'طب' for every course now (default).
-- 2. course_stages: the stages of a course (one row each), like
--    course_universities. courses.stage stays: it holds the first stage,
--    so older app builds keep working.
-- 3. Backfill: every course gets its current stage as its first row.
-- 4. Trigger: a course inserted or given a new courses.stage (older app
--    builds, create_course) always has that stage in course_stages.
-- 5. can_view_course(): a PUBLISHED course is visible to every signed-in
--    user (card, folder names, cover, lecturer photo, free-preview
--    lectures). Before: only to students of its stage AND university.
--    Opening the paid lectures still needs has_course_access().
--    Archived courses stay visible only to those with access.
-- 6. has_course_access(): a university's "all courses of the student's
--    stage" access also covers courses that list that stage in
--    course_stages (not only in courses.stage).
--
-- Rollback: supabase/rollback/20261215_course_classification_ROLLBACK.sql
-- =====================================================================

BEGIN;

-- 1. Specialty ---------------------------------------------------------
ALTER TABLE public.courses
  ADD COLUMN IF NOT EXISTS specialty text NOT NULL DEFAULT 'طب';
ALTER TABLE public.courses DROP CONSTRAINT IF EXISTS courses_specialty_not_blank;
ALTER TABLE public.courses
  ADD CONSTRAINT courses_specialty_not_blank CHECK (btrim(specialty) <> '');

-- 2. Stages ------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.course_stages (
  course_id uuid NOT NULL REFERENCES public.courses(id) ON DELETE CASCADE,
  stage     text NOT NULL CHECK (btrim(stage) <> ''),
  PRIMARY KEY (course_id, stage)
);
CREATE INDEX IF NOT EXISTS course_stages_stage_idx ON public.course_stages (stage);

ALTER TABLE public.course_stages ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.course_stages FROM anon;
GRANT SELECT, INSERT, DELETE ON public.course_stages TO authenticated;

DROP POLICY IF EXISTS "Course stages visible with the course" ON public.course_stages;
CREATE POLICY "Course stages visible with the course"
  ON public.course_stages FOR SELECT TO authenticated
  USING (public.can_view_course(course_id));

DROP POLICY IF EXISTS "Course editors add stages" ON public.course_stages;
CREATE POLICY "Course editors add stages"
  ON public.course_stages FOR INSERT TO authenticated
  WITH CHECK (public.is_course_editor(course_id));

DROP POLICY IF EXISTS "Course editors remove stages" ON public.course_stages;
CREATE POLICY "Course editors remove stages"
  ON public.course_stages FOR DELETE TO authenticated
  USING (public.is_course_editor(course_id));

-- 3. Backfill ----------------------------------------------------------
INSERT INTO public.course_stages (course_id, stage)
SELECT id, btrim(stage) FROM public.courses
ON CONFLICT DO NOTHING;

-- 4. courses.stage always listed in course_stages ------------------------
CREATE OR REPLACE FUNCTION public.courses_stage_listed()
 RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
BEGIN
  INSERT INTO course_stages (course_id, stage)
  VALUES (NEW.id, btrim(NEW.stage))
  ON CONFLICT DO NOTHING;
  RETURN NULL;
END;
$function$;
REVOKE ALL ON FUNCTION public.courses_stage_listed() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS courses_stage_listed ON public.courses;
CREATE TRIGGER courses_stage_listed
  AFTER INSERT OR UPDATE OF stage ON public.courses
  FOR EACH ROW EXECUTE FUNCTION public.courses_stage_listed();

-- 5. Who sees a course -------------------------------------------------
CREATE OR REPLACE FUNCTION public.can_view_course(p_course_id uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  SELECT public.has_course_access(p_course_id) OR EXISTS (
    SELECT 1 FROM courses c
    WHERE c.id = p_course_id
      AND c.status = 'published'
      AND auth.uid() IS NOT NULL
  );
$function$;

-- 6. University-wide access by stage -------------------------------------
CREATE OR REPLACE FUNCTION public.has_course_access(p_course_id uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  SELECT public.is_course_staff()
      OR public.is_course_editor(p_course_id)
      OR EXISTS (
           SELECT 1 FROM user_subscriptions us
           WHERE us.user_id = auth.uid()
             AND us.course_id = p_course_id
             AND us.status = 'active'
             AND (us.expires_at IS NULL OR us.expires_at > now()))
      OR EXISTS (
           SELECT 1
           FROM users u
           JOIN university_course_access ua ON btrim(ua.university) = btrim(u.university)
           JOIN courses c ON c.id = p_course_id
           WHERE u.id = auth.uid()
             AND ua.status = 'active'
             AND (ua.expires_at IS NULL OR ua.expires_at > now())
             AND (ua.course_id = p_course_id
                  OR (ua.all_courses
                      AND (btrim(c.stage) = btrim(COALESCE(u.stage, ''))
                           OR EXISTS (SELECT 1 FROM course_stages cs
                                      WHERE cs.course_id = c.id
                                        AND btrim(cs.stage) = btrim(COALESCE(u.stage, '')))))));
$function$;

REVOKE ALL ON FUNCTION public.can_view_course(uuid), public.has_course_access(uuid)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.can_view_course(uuid), public.has_course_access(uuid)
  TO authenticated;

COMMIT;

-- Check after running:
--   SELECT c.title, c.specialty, array_agg(s.stage) AS stages
--   FROM public.courses c LEFT JOIN public.course_stages s ON s.course_id = c.id
--   GROUP BY c.id, c.title, c.specialty;
