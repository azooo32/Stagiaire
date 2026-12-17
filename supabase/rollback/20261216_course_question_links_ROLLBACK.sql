-- =====================================================================
-- ROLLBACK of 20261216_course_question_links.sql
--
-- Removes single-question links (those rows are deleted: the lectures keep
-- their subject / title / subtitle links), and puts back the phase 1 key
-- function, questions policy and link checks.
-- =====================================================================

BEGIN;

DROP FUNCTION IF EXISTS public.course_bank_question_list(integer, text, text);

DELETE FROM public.course_item_links WHERE link_type = 'question';

-- Phase 1 policy, unchanged.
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
    )
  );

-- Phase 1 function, unchanged.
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

ALTER TABLE public.course_item_links DROP CONSTRAINT IF EXISTS course_item_links_shape;
ALTER TABLE public.course_item_links ADD CONSTRAINT course_item_links_shape CHECK (
     (link_type = 'subject'  AND title IS NULL AND sub_title IS NULL)
  OR (link_type = 'title'    AND btrim(COALESCE(title, '')) <> '' AND sub_title IS NULL)
  OR (link_type = 'subtitle' AND btrim(COALESCE(title, '')) <> ''
                             AND btrim(COALESCE(sub_title, '')) <> '')
);
ALTER TABLE public.course_item_links DROP CONSTRAINT IF EXISTS course_item_links_link_type_check;
ALTER TABLE public.course_item_links
  ADD CONSTRAINT course_item_links_link_type_check
  CHECK (link_type IN ('subject', 'title', 'subtitle'));

DROP INDEX IF EXISTS public.course_item_links_question_idx;
ALTER TABLE public.course_item_links DROP COLUMN IF EXISTS question_id;

COMMIT;
