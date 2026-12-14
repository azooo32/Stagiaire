-- =====================================================================
-- 20261214_theory_courses_phase3.sql
--
-- Theory courses, phase 3 (student side). Adds ONE read-only function.
-- No table, policy or existing function changes, so no student, bank,
-- clinical content or note is affected.
--
-- my_course_cards(): for every course the caller may see, the lecturer's
-- display name (students cannot read public.users) and whether the caller
-- may open its content. One call for the whole course list instead of one
-- has_course_access() call per course.
--
-- Rollback: DROP FUNCTION public.my_course_cards();
-- =====================================================================

BEGIN;

CREATE OR REPLACE FUNCTION public.my_course_cards()
 RETURNS TABLE (course_id uuid, lecturer_name text, has_access boolean)
 LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  SELECT c.id,
         COALESCE(NULLIF(btrim(u.name), ''), 'محاضر'),
         public.has_course_access(c.id)
  FROM courses c
  JOIN users u ON u.id = c.lecturer_id
  WHERE public.can_view_course(c.id);
$function$;

REVOKE ALL ON FUNCTION public.my_course_cards() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.my_course_cards() TO authenticated;

COMMIT;
