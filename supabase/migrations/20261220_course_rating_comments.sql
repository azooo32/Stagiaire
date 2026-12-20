-- =====================================================================
-- 20261220_course_rating_comments.sql
--
-- A student may write an optional opinion with his stars.
--
--   1. course_ratings.comment: the opinion (NULL = stars only).
--   2. course_reviews(course): the stars and opinions of one course, for
--      the platform owner and the lecturers of that course only. The
--      student's name is returned to the owner only.
--
-- Who may rate does not change (the policies of 20261215_course_explore):
-- subscribers, each his own row, never the course's own lecturer. Students
-- never read each other's opinions.
--
-- ADDITIVE: no rating is changed. May be run again.
--
-- Rollback: supabase/rollback/20261220_course_rating_comments_ROLLBACK.sql
-- =====================================================================

BEGIN;

ALTER TABLE public.course_ratings ADD COLUMN IF NOT EXISTS comment text;

ALTER TABLE public.course_ratings DROP CONSTRAINT IF EXISTS course_ratings_comment_valid;
ALTER TABLE public.course_ratings ADD CONSTRAINT course_ratings_comment_valid CHECK (
  comment IS NULL OR (btrim(comment) <> '' AND char_length(comment) <= 2000)
);

CREATE OR REPLACE FUNCTION public.course_reviews(p_course_id uuid)
 RETURNS TABLE (stars smallint, comment text, student_name text, rated_at timestamptz)
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
#variable_conflict use_column
DECLARE
  v_owner boolean := public.is_owner() IS TRUE;
BEGIN
  IF public.is_course_editor(p_course_id) IS NOT TRUE THEN
    RAISE EXCEPTION 'غير مصرح';
  END IF;
  RETURN QUERY
    SELECT r.stars,
           r.comment,
           CASE WHEN v_owner THEN u.name::text END,
           r.updated_at
    FROM course_ratings r
    LEFT JOIN users u ON u.id = r.user_id
    WHERE r.course_id = p_course_id
    ORDER BY r.updated_at DESC
    LIMIT 500;
END;
$function$;
REVOKE ALL ON FUNCTION public.course_reviews(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.course_reviews(uuid) TO authenticated;

COMMIT;

NOTIFY pgrst, 'reload schema';
