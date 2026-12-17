-- =====================================================================
-- 20261215_course_explore.sql
--
-- Theory courses: the "استكشف" (explore) tab. ADDITIVE ONLY: one new
-- column, one new table, one new read function, and one course-files
-- function extended. No student answer, bank, clinical content, note or
-- subscription row is changed.
--
-- 1. courses.lecturer_photo_path: the lecturer's photo on the course card,
--    stored like the cover: '<course_id>/lecturer.<ext>' in course-pdfs.
-- 2. course_storage_readable(): the lecturer photo is readable by everyone
--    who can see the course (like the cover), locked or not. Everything
--    else keeps the phase 2 rules exactly.
-- 3. course_ratings: one row per (course, student), 1-5 stars. Only a
--    subscriber may rate, never the course's own lecturer or the owner.
--    Each user reads only his own row; averages come from (4).
-- 4. explore_course_cards(): one row per course the caller may see, with
--    the lecturer name, access, and the card numbers: visible PDFs, free
--    PDFs, total voice length, bank links, average stars and count, and the
--    caller's own stars. Hidden lectures and lectures inside hidden folders
--    (at any depth) are not counted.
--
-- my_course_cards() stays as it is, so older app builds keep working.
-- Rollback: supabase/rollback/20261215_course_explore_ROLLBACK.sql
-- =====================================================================

BEGIN;

-- 1. Lecturer photo ----------------------------------------------------
ALTER TABLE public.courses
  ADD COLUMN IF NOT EXISTS lecturer_photo_path text;

-- 2. Storage read rule (phase 2 body + the lecturer photo) -------------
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
  -- The cover image and the lecturer's photo are shown on the course card,
  -- locked or not.
  IF p_name ~ '^[0-9a-fA-F-]{36}/(cover|lecturer)\.(jpg|jpeg|png|webp)$' THEN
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

-- 3. Ratings -----------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.course_ratings (
  course_id  uuid NOT NULL REFERENCES public.courses(id) ON DELETE CASCADE,
  user_id    uuid NOT NULL REFERENCES public.users(id) ON DELETE CASCADE,
  stars      smallint NOT NULL CHECK (stars BETWEEN 1 AND 5),
  created_at timestamptz NOT NULL DEFAULT timezone('utc'::text, now()),
  updated_at timestamptz NOT NULL DEFAULT timezone('utc'::text, now()),
  PRIMARY KEY (course_id, user_id)
);
CREATE INDEX IF NOT EXISTS course_ratings_user_idx ON public.course_ratings (user_id);

DROP TRIGGER IF EXISTS set_course_ratings_updated_at ON public.course_ratings;
CREATE TRIGGER set_course_ratings_updated_at
  BEFORE UPDATE ON public.course_ratings
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

ALTER TABLE public.course_ratings ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.course_ratings FROM anon;
GRANT SELECT, INSERT, UPDATE, DELETE ON public.course_ratings TO authenticated;

DROP POLICY IF EXISTS "Users read their own course ratings" ON public.course_ratings;
CREATE POLICY "Users read their own course ratings"
  ON public.course_ratings FOR SELECT TO authenticated
  USING (user_id = (SELECT auth.uid()));

DROP POLICY IF EXISTS "Subscribers rate courses" ON public.course_ratings;
CREATE POLICY "Subscribers rate courses"
  ON public.course_ratings FOR INSERT TO authenticated
  WITH CHECK (user_id = (SELECT auth.uid())
              AND public.has_course_access(course_id)
              AND NOT public.is_course_editor(course_id));

DROP POLICY IF EXISTS "Subscribers change their rating" ON public.course_ratings;
CREATE POLICY "Subscribers change their rating"
  ON public.course_ratings FOR UPDATE TO authenticated
  USING (user_id = (SELECT auth.uid()))
  WITH CHECK (user_id = (SELECT auth.uid())
              AND public.has_course_access(course_id)
              AND NOT public.is_course_editor(course_id));

DROP POLICY IF EXISTS "Users remove their rating" ON public.course_ratings;
CREATE POLICY "Users remove their rating"
  ON public.course_ratings FOR DELETE TO authenticated
  USING (user_id = (SELECT auth.uid()));

-- 4. Explore cards -----------------------------------------------------
CREATE OR REPLACE FUNCTION public.explore_course_cards()
 RETURNS TABLE (
   course_id     uuid,
   lecturer_name text,
   has_access    boolean,
   pdf_count     integer,
   free_count    integer,
   voice_ms      bigint,
   has_bank      boolean,
   rating_avg    numeric,
   rating_count  integer,
   my_rating     smallint
 )
 LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  WITH RECURSIVE visible AS (
    SELECT c.id, c.lecturer_id
    FROM courses c
    WHERE public.can_view_course(c.id)
  ),
  hidden_folders AS (
    SELECT f.id
    FROM course_folders f
    JOIN visible v ON v.id = f.course_id
    WHERE f.is_hidden
    UNION
    SELECT f.id
    FROM course_folders f
    JOIN hidden_folders h ON f.parent_id = h.id
  ),
  item_stats AS (
    SELECT i.course_id,
           count(*)::integer                                   AS pdf_count,
           (count(*) FILTER (WHERE i.is_free_preview))::integer AS free_count,
           COALESCE(sum(i.voice_ms), 0)::bigint                AS voice_ms,
           bool_or(EXISTS (SELECT 1 FROM course_item_links l
                           WHERE l.item_id = i.id))            AS has_bank
    FROM course_items i
    JOIN visible v ON v.id = i.course_id
    WHERE NOT i.is_hidden
      AND (i.folder_id IS NULL
           OR NOT EXISTS (SELECT 1 FROM hidden_folders h WHERE h.id = i.folder_id))
    GROUP BY i.course_id
  ),
  rating_stats AS (
    SELECT r.course_id,
           round(avg(r.stars), 1)  AS rating_avg,
           count(*)::integer       AS rating_count
    FROM course_ratings r
    JOIN visible v ON v.id = r.course_id
    GROUP BY r.course_id
  )
  SELECT v.id,
         COALESCE(NULLIF(btrim(u.name), ''), 'محاضر'),
         public.has_course_access(v.id),
         COALESCE(s.pdf_count, 0),
         COALESCE(s.free_count, 0),
         COALESCE(s.voice_ms, 0),
         COALESCE(s.has_bank, false),
         rs.rating_avg,
         COALESCE(rs.rating_count, 0),
         (SELECT r.stars FROM course_ratings r
          WHERE r.course_id = v.id AND r.user_id = auth.uid())
  FROM visible v
  JOIN users u ON u.id = v.lecturer_id
  LEFT JOIN item_stats s   ON s.course_id = v.id
  LEFT JOIN rating_stats rs ON rs.course_id = v.id;
$function$;

REVOKE ALL ON FUNCTION public.explore_course_cards() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.explore_course_cards() TO authenticated;

COMMIT;

-- Check after running (each line should return one row; ratings start at 0):
--   SELECT proname FROM pg_proc WHERE proname = 'explore_course_cards';
--   SELECT column_name FROM information_schema.columns
--    WHERE table_schema = 'public' AND table_name = 'courses'
--      AND column_name = 'lecturer_photo_path';
--   SELECT count(*) FROM public.course_ratings;
