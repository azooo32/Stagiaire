-- =====================================================================
-- ROLLBACK of 20261215_course_explore.sql
--
-- Removes the explore function, the ratings table (and every rating in it),
-- the lecturer photo column, and puts back the phase 2 storage read rule.
-- Lecturer photo FILES stay in the bucket (harmless); delete them from the
-- Storage UI if wanted: <course_id>/lecturer.*
-- =====================================================================

BEGIN;

DROP FUNCTION IF EXISTS public.explore_course_cards();

DROP TABLE IF EXISTS public.course_ratings;

-- Phase 2 definition, unchanged.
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

ALTER TABLE public.courses DROP COLUMN IF EXISTS lecturer_photo_path;

COMMIT;
