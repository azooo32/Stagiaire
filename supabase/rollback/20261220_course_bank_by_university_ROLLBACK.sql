-- =====================================================================
-- ROLLBACK of 20261220_course_bank_by_university.sql
--
-- Removes the two read-only functions. The app goes back by itself to the
-- titles table and course_bank_question_list() (every university).
-- =====================================================================

BEGIN;
DROP FUNCTION IF EXISTS public.course_bank_titles(uuid, integer);
DROP FUNCTION IF EXISTS public.course_bank_questions(uuid, integer, text, text);
COMMIT;

NOTIFY pgrst, 'reload schema';
