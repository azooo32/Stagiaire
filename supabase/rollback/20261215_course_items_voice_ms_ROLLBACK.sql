-- Rollback of 20261215_course_items_voice_ms.sql.
-- Only removes what that migration added; no other data is touched.
-- App builds that read course_items.voice_ms then show no minutes.

BEGIN;

DROP TRIGGER IF EXISTS pdf_lecture_recordings_voice_sync ON public.pdf_lecture_recordings;
DROP FUNCTION IF EXISTS public.pdf_lecture_recordings_voice_sync();
DROP FUNCTION IF EXISTS public.course_item_voice_refresh(uuid);
ALTER TABLE public.course_items DROP COLUMN IF EXISTS voice_ms;

COMMIT;
