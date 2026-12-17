-- =====================================================================
-- ROLLBACK of 20261215_course_classification.sql
--
-- Puts back the phase 1 can_view_course() (published course visible only
-- to students of its stage AND university) and has_course_access(), then
-- removes the stages table (multi-stage choices are lost; courses.stage
-- keeps the first stage) and the specialty column.
-- =====================================================================

BEGIN;

-- Phase 1 definitions, unchanged.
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
                  OR (ua.all_courses AND btrim(c.stage) = btrim(COALESCE(u.stage, '')))));
$function$;

-- May see the course in the list and browse its folder tree (locked or not).
-- Archived courses stay visible only to those with access (decision 8).
CREATE OR REPLACE FUNCTION public.can_view_course(p_course_id uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  SELECT public.has_course_access(p_course_id) OR EXISTS (
    SELECT 1
    FROM courses c
    JOIN users u ON u.id = auth.uid()
    WHERE c.id = p_course_id
      AND c.status = 'published'
      AND btrim(c.stage) = btrim(COALESCE(u.stage, ''))
      AND EXISTS (SELECT 1 FROM course_universities cu
                  WHERE cu.course_id = c.id
                    AND btrim(cu.university) = btrim(COALESCE(u.university, '')))
  );
$function$;

DROP TRIGGER IF EXISTS courses_stage_listed ON public.courses;
DROP FUNCTION IF EXISTS public.courses_stage_listed();

DROP TABLE IF EXISTS public.course_stages;

ALTER TABLE public.courses DROP CONSTRAINT IF EXISTS courses_specialty_not_blank;
ALTER TABLE public.courses DROP COLUMN IF EXISTS specialty;

COMMIT;
