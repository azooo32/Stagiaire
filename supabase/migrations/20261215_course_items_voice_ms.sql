-- =====================================================================
-- Theory courses: total voice length per lecture, stored on the lecture.
--
--   * course_items.voice_ms   new column, sum of pdf_lecture_recordings
--                             .duration_ms of the lecture's PDF (slide_id).
--                             course_items is readable by everyone who sees
--                             the course, so a student without a
--                             subscription sees the minutes too, without any
--                             access to the recordings themselves.
--   * trigger on pdf_lecture_recordings keeps it current on INSERT, DELETE
--     and UPDATE OF duration_ms / pdf_id (not on position moves).
--   * one backfill of the existing lectures.
--
-- Additive only: old app builds select course_items.* and ignore the
-- column. Clinical recordings match no course_items row: nothing changes.
--
-- Cascade safety: when a slides row is deleted directly, its recordings
-- and its course_items row are both removed by ON DELETE CASCADE. If the
-- recordings go first, updating course_items would fire
-- course_items_check, which raises because the slide is gone and would
-- abort the delete. The function therefore skips slides that no longer
-- exist.
-- =====================================================================

BEGIN;

ALTER TABLE public.course_items
  ADD COLUMN IF NOT EXISTS voice_ms bigint NOT NULL DEFAULT 0;

CREATE OR REPLACE FUNCTION public.course_item_voice_refresh(p_slide_id uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE
  v_total bigint;
BEGIN
  IF p_slide_id IS NULL
     OR NOT EXISTS (SELECT 1 FROM slides WHERE id = p_slide_id) THEN
    RETURN;
  END IF;
  SELECT COALESCE(sum(duration_ms), 0) INTO v_total
  FROM pdf_lecture_recordings WHERE pdf_id = p_slide_id;
  UPDATE course_items
     SET voice_ms = v_total
   WHERE slide_id = p_slide_id
     AND voice_ms IS DISTINCT FROM v_total;
END;
$function$;

CREATE OR REPLACE FUNCTION public.pdf_lecture_recordings_voice_sync()
 RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
BEGIN
  IF TG_OP IN ('INSERT', 'UPDATE') THEN
    PERFORM public.course_item_voice_refresh(NEW.pdf_id);
  END IF;
  IF TG_OP = 'DELETE'
     OR (TG_OP = 'UPDATE' AND NEW.pdf_id IS DISTINCT FROM OLD.pdf_id) THEN
    PERFORM public.course_item_voice_refresh(OLD.pdf_id);
  END IF;
  RETURN NULL;
END;
$function$;

DROP TRIGGER IF EXISTS pdf_lecture_recordings_voice_sync ON public.pdf_lecture_recordings;
CREATE TRIGGER pdf_lecture_recordings_voice_sync
  AFTER INSERT OR DELETE OR UPDATE OF duration_ms, pdf_id
  ON public.pdf_lecture_recordings
  FOR EACH ROW EXECUTE FUNCTION public.pdf_lecture_recordings_voice_sync();

-- Internal only: never called by clients.
REVOKE ALL ON FUNCTION
  public.course_item_voice_refresh(uuid),
  public.pdf_lecture_recordings_voice_sync()
FROM PUBLIC, anon, authenticated;

-- Backfill the lectures that already have recordings.
UPDATE public.course_items i
   SET voice_ms = r.total
  FROM (SELECT pdf_id, sum(duration_ms)::bigint AS total
          FROM public.pdf_lecture_recordings
         GROUP BY pdf_id) r
 WHERE r.pdf_id = i.slide_id
   AND i.voice_ms IS DISTINCT FROM r.total;

COMMIT;
