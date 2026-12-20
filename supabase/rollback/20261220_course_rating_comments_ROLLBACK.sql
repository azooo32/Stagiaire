-- ROLLBACK of 20261220_course_rating_comments.sql
-- The stars stay; the written opinions are deleted.
BEGIN;
DROP FUNCTION IF EXISTS public.course_reviews(uuid);
ALTER TABLE public.course_ratings DROP CONSTRAINT IF EXISTS course_ratings_comment_valid;
ALTER TABLE public.course_ratings DROP COLUMN IF EXISTS comment;
COMMIT;
NOTIFY pgrst, 'reload schema';
