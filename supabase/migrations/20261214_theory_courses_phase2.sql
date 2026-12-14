-- =====================================================================
-- 20261214_theory_courses_phase2.sql
--
-- Theory courses, phase 2 (lecturer tools in the app). Touches ONLY the
-- course-pdfs bucket and one function that only course files use, so no
-- student, bank, clinical content or note is affected.
--
-- 1. The bucket accepts the lecturer's voice recordings (.m4a, AAC).
--    Phase 1 allowed PDF and images only, so recordings were refused.
-- 2. A free-preview lecture also opens its voice recordings
--    (path <course_id>/lectures/<slide_id>/<file>) for students who can
--    see the course but did not buy it. Subscribers were already covered.
--
-- Rollback: run the phase 1 definition of course_storage_readable again and
-- set allowed_mime_types back to the four phase 1 types.
-- =====================================================================

BEGIN;

UPDATE storage.buckets
   SET allowed_mime_types = ARRAY[
         'application/pdf',
         'image/jpeg', 'image/png', 'image/webp',
         'audio/mp4', 'audio/x-m4a', 'audio/m4a', 'audio/aac', 'audio/mpeg'
       ]
 WHERE id = 'course-pdfs';

CREATE OR REPLACE FUNCTION public.course_storage_readable(p_name text)
 RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE
  v_course uuid := public.course_storage_course_id(p_name);
  v_parts  text[];
BEGIN
  IF v_course IS NULL THEN
    RETURN false;
  END IF;
  -- The cover image is shown on the course card, locked or not.
  IF p_name ~ '^[0-9a-fA-F-]{36}/cover\.(jpg|jpeg|png|webp)$' THEN
    RETURN public.can_view_course(v_course);
  END IF;
  IF public.has_course_access(v_course) THEN
    RETURN true;
  END IF;
  IF NOT public.can_view_course(v_course) THEN
    RETURN false;
  END IF;

  -- Voice recording of a free-preview lecture.
  IF p_name ~ '^[0-9a-fA-F-]{36}/lectures/[0-9a-fA-F-]{36}/' THEN
    v_parts := storage.foldername(p_name);
    RETURN EXISTS (
      SELECT 1 FROM course_items i
      WHERE i.course_id = v_course
        AND i.slide_id::text = v_parts[3]
        AND i.is_free_preview
        AND NOT i.is_hidden);
  END IF;

  -- The PDF of a free-preview lecture.
  RETURN EXISTS (
    SELECT 1 FROM course_items i
    JOIN slides s ON s.id = i.slide_id
    WHERE i.course_id = v_course
      AND i.is_free_preview
      AND NOT i.is_hidden
      AND s.pdf_url = p_name);
END;
$function$;

REVOKE ALL ON FUNCTION public.course_storage_readable(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.course_storage_readable(text) TO authenticated;

COMMIT;
