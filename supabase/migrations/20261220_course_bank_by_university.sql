-- =====================================================================
-- 20261220_course_bank_by_university.sql
--
-- Theory courses: while linking MCQ to a lecture, the lecturer sees only
-- the bank questions of the course's own universities (course_universities),
-- with their counts, instead of the questions of every university.
--
-- ADDITIVE ONLY: two new read-only functions. No table, policy, question,
-- answer, link or subscription is changed. Older app builds keep using
-- course_bank_question_list() as before.
--   1. course_bank_titles(course, subject): titles / subtitles + counts.
--   2. course_bank_questions(course, subject, title, subtitle): the
--      questions to pick from (id + start of the text, no answers).
-- For the owner and the lecturers of that course only.
--
-- University rule, same as the app (universityMatches in
-- lib/core/constants/universities.dart): a question with no university is
-- for everyone; otherwise one of its names must match a course university.
-- A course with no university is not filtered.
--
-- Rollback: supabase/rollback/20261220_course_bank_by_university_ROLLBACK.sql
-- =====================================================================

BEGIN;

-- 1. Titles with the number of questions for the course ------------------
CREATE OR REPLACE FUNCTION public.course_bank_titles(
  p_course_id  uuid,
  p_subject_id integer
)
 RETURNS TABLE (id integer, name text, sub_title text, total_questions integer)
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
#variable_conflict use_column
DECLARE
  v_subject text;
  v_unis    text[];
BEGIN
  IF public.is_course_editor(p_course_id) IS NOT TRUE THEN
    RAISE EXCEPTION 'غير مصرح';
  END IF;
  SELECT s.name INTO v_subject FROM subjects s WHERE s.id = p_subject_id;
  IF v_subject IS NULL THEN
    RETURN;
  END IF;
  SELECT COALESCE(array_agg(lower(btrim(cu.university))), '{}') INTO v_unis
  FROM course_universities cu WHERE cu.course_id = p_course_id;

  RETURN QUERY
    WITH grouped AS (
      SELECT lower(btrim(COALESCE(q.title, '')::text))     AS title_key,
             lower(btrim(COALESCE(q.sub_title, '')::text)) AS sub_key,
             min(btrim(COALESCE(q.title, '')::text))       AS title_text,
             min(btrim(COALESCE(q.sub_title, '')::text))   AS sub_text,
             count(*)::integer                             AS n
      FROM questions q
      WHERE lower(btrim(q.subject::text)) = lower(btrim(v_subject))
        AND COALESCE(q.is_deleted, false) = false
        AND (cardinality(v_unis) = 0
             OR btrim(COALESCE(q.university, '')::text) = ''
             OR EXISTS (
                  SELECT 1
                  FROM unnest(v_unis) u
                  CROSS JOIN regexp_split_to_table(
                    lower(q.university::text), '[,;/،]') part
                  WHERE btrim(part) <> ''
                    AND (position(u IN btrim(part)) > 0
                         OR position(btrim(part) IN u) > 0)))
      GROUP BY 1, 2
    )
    SELECT t.id::integer,
           COALESCE(btrim(t.name::text), g.title_text),
           COALESCE(btrim(t.sub_title::text), g.sub_text),
           g.n
    FROM grouped g
    LEFT JOIN LATERAL (
      SELECT tt.id, tt.name, tt.sub_title, tt.title_order, tt.subtitle_order
      FROM titles tt
      WHERE tt.subject_id = p_subject_id
        AND lower(btrim(tt.name::text)) = g.title_key
        AND lower(btrim(COALESCE(tt.sub_title, '')::text)) = g.sub_key
      ORDER BY tt.id
      LIMIT 1
    ) t ON true
    ORDER BY t.title_order NULLS LAST, g.title_text,
             t.subtitle_order NULLS LAST, g.sub_text;
END;
$function$;
REVOKE ALL ON FUNCTION public.course_bank_titles(uuid, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.course_bank_titles(uuid, integer) TO authenticated;

-- 2. Questions to pick from ----------------------------------------------
-- p_sub_title NULL = every question of the title.
CREATE OR REPLACE FUNCTION public.course_bank_questions(
  p_course_id  uuid,
  p_subject_id integer,
  p_title      text,
  p_sub_title  text DEFAULT NULL
)
 RETURNS TABLE (question_id integer, preview text, sub_title text, ref text)
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
#variable_conflict use_column
DECLARE
  v_subject text;
  v_unis    text[];
BEGIN
  IF public.is_course_editor(p_course_id) IS NOT TRUE THEN
    RAISE EXCEPTION 'غير مصرح';
  END IF;
  SELECT s.name INTO v_subject FROM subjects s WHERE s.id = p_subject_id;
  IF v_subject IS NULL THEN
    RETURN;
  END IF;
  SELECT COALESCE(array_agg(lower(btrim(cu.university))), '{}') INTO v_unis
  FROM course_universities cu WHERE cu.course_id = p_course_id;

  RETURN QUERY
    SELECT q.id::integer,
           left(regexp_replace(btrim(q.question), '\s+', ' ', 'g'), 160),
           q.sub_title::text,
           q.ref::text
    FROM questions q
    WHERE lower(btrim(q.subject::text)) = lower(btrim(v_subject))
      AND lower(btrim(COALESCE(q.title, '')::text)) = lower(btrim(COALESCE(p_title, '')))
      AND (p_sub_title IS NULL
           OR lower(btrim(COALESCE(q.sub_title, '')::text)) = lower(btrim(p_sub_title)))
      AND COALESCE(q.is_deleted, false) = false
      AND (cardinality(v_unis) = 0
           OR btrim(COALESCE(q.university, '')::text) = ''
           OR EXISTS (
                SELECT 1
                FROM unnest(v_unis) u
                CROSS JOIN regexp_split_to_table(
                  lower(q.university::text), '[,;/،]') part
                WHERE btrim(part) <> ''
                  AND (position(u IN btrim(part)) > 0
                       OR position(btrim(part) IN u) > 0)))
    ORDER BY q.id
    LIMIT 500;
END;
$function$;
REVOKE ALL ON FUNCTION public.course_bank_questions(uuid, integer, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.course_bank_questions(uuid, integer, text, text) TO authenticated;

COMMIT;

-- The app finds the new functions at once.
NOTIFY pgrst, 'reload schema';
