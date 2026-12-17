-- =====================================================================
-- 20261216_course_question_links.sql
--
-- Theory courses: a lecture's MCQ (the practice card after its last page)
-- may also hold SINGLE questions picked by the lecturer, besides a whole
-- subject, a title or a subtitle (decision 2026-12-16).
--
-- ADDITIVE ONLY. No student answer, bank question, note or subscription is
-- changed; existing links keep working exactly as before.
--   1. course_item_links.question_id + link_type 'question'.
--   2. my_course_bank_keys(): also 'Q|<question id>' for those links.
--   3. Questions policy "readable through linked courses": also a question
--      opened one by one (only for course access, like the other links).
--   4. course_bank_question_list(): the lecturer sees the questions of one
--      title / subtitle (id + the start of the question text only, no
--      answers) to pick from. Lecturers of a course stage and the owner.
--
-- Rollback: supabase/rollback/20261216_course_question_links_ROLLBACK.sql
-- =====================================================================

BEGIN;

-- 1. Link to one question ------------------------------------------------
ALTER TABLE public.course_item_links
  ADD COLUMN IF NOT EXISTS question_id integer
  REFERENCES public.questions(id) ON DELETE CASCADE;
CREATE INDEX IF NOT EXISTS course_item_links_question_idx
  ON public.course_item_links (question_id) WHERE question_id IS NOT NULL;

ALTER TABLE public.course_item_links
  DROP CONSTRAINT IF EXISTS course_item_links_link_type_check;
ALTER TABLE public.course_item_links
  ADD CONSTRAINT course_item_links_link_type_check
  CHECK (link_type IN ('subject', 'title', 'subtitle', 'question'));

ALTER TABLE public.course_item_links
  DROP CONSTRAINT IF EXISTS course_item_links_shape;
ALTER TABLE public.course_item_links ADD CONSTRAINT course_item_links_shape CHECK (
     (link_type = 'subject'  AND title IS NULL AND sub_title IS NULL AND question_id IS NULL)
  OR (link_type = 'title'    AND btrim(COALESCE(title, '')) <> '' AND sub_title IS NULL
                             AND question_id IS NULL)
  OR (link_type = 'subtitle' AND btrim(COALESCE(title, '')) <> ''
                             AND btrim(COALESCE(sub_title, '')) <> '' AND question_id IS NULL)
  -- title / sub_title only say where the question comes from.
  OR (link_type = 'question' AND question_id IS NOT NULL)
);

-- 2. Keys of the caller's course links (phase 1 body + 'Q|<id>') ---------
CREATE OR REPLACE FUNCTION public.my_course_bank_keys()
 RETURNS text[] LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  SELECT COALESCE(array_agg(DISTINCT k), '{}'::text[])
  FROM (
    SELECT CASE l.link_type
             WHEN 'subject' THEN
               'S|' || lower(btrim(s.name))
             WHEN 'title' THEN
               'T|' || lower(btrim(s.name)) || '|' || lower(btrim(COALESCE(t.name, l.title)))
             WHEN 'question' THEN
               'Q|' || l.question_id::text
             ELSE
               'U|' || lower(btrim(s.name)) || '|' || lower(btrim(COALESCE(t.name, l.title)))
                    || '|' || lower(btrim(COALESCE(t.sub_title, l.sub_title)))
           END AS k
    FROM course_item_links l
    JOIN course_items i ON i.id = l.item_id AND NOT i.is_hidden
    JOIN courses c      ON c.id = i.course_id AND c.status IN ('published', 'archived')
    JOIN subjects s     ON s.id = l.subject_id
    LEFT JOIN titles t  ON t.id = l.title_row_id
    WHERE public.has_course_access(c.id)
  ) keys;
$function$;

-- 3. Questions opened by those links (same policy + one question) --------
DROP POLICY IF EXISTS "Questions readable through linked courses" ON public.questions;
CREATE POLICY "Questions readable through linked courses"
  ON public.questions FOR SELECT TO authenticated
  USING (
    cardinality((SELECT public.my_course_bank_keys())) > 0
    AND (
         ('S|' || lower(btrim(subject::text))) = ANY ((SELECT public.my_course_bank_keys())::text[])
      OR ('T|' || lower(btrim(subject::text)) || '|'
               || lower(btrim(COALESCE(title, '')::text))) = ANY ((SELECT public.my_course_bank_keys())::text[])
      OR ('U|' || lower(btrim(subject::text)) || '|'
               || lower(btrim(COALESCE(title, '')::text)) || '|'
               || lower(btrim(COALESCE(sub_title, '')::text))) = ANY ((SELECT public.my_course_bank_keys())::text[])
      OR ('Q|' || id::text) = ANY ((SELECT public.my_course_bank_keys())::text[])
    )
  );

-- 4. Questions to pick from (lecturer of that stage, or the owner) -------
-- p_sub_title NULL = every question of the title.
CREATE OR REPLACE FUNCTION public.course_bank_question_list(
  p_subject_id integer,
  p_title      text,
  p_sub_title  text DEFAULT NULL
)
 RETURNS TABLE (question_id integer, preview text, sub_title text, ref text)
 LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE
  v_subject text;
BEGIN
  IF NOT (public.is_owner() OR public.is_lecturer()) THEN
    RAISE EXCEPTION 'غير مصرح';
  END IF;
  SELECT s.name INTO v_subject FROM subjects s WHERE s.id = p_subject_id;
  IF v_subject IS NULL THEN
    RETURN;
  END IF;
  RETURN QUERY
    SELECT q.id,
           left(regexp_replace(btrim(q.question), '\s+', ' ', 'g'), 160),
           q.sub_title::text,
           q.ref::text
    FROM questions q
    WHERE lower(btrim(q.subject::text)) = lower(btrim(v_subject))
      AND lower(btrim(COALESCE(q.title, '')::text)) = lower(btrim(COALESCE(p_title, '')))
      AND (p_sub_title IS NULL
           OR lower(btrim(COALESCE(q.sub_title, '')::text)) = lower(btrim(p_sub_title)))
      AND COALESCE(q.is_deleted, false) = false
    ORDER BY q.id
    LIMIT 500;
END;
$function$;
REVOKE ALL ON FUNCTION public.course_bank_question_list(integer, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.course_bank_question_list(integer, text, text) TO authenticated;

COMMIT;
