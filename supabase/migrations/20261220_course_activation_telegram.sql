-- =====================================================================
-- 20261220_course_activation_telegram.sql
--
-- A course may have its own Telegram account for activation. The
-- activation button of that course opens this account; NULL = the main one.
--
--   1. courses.activation_telegram: the account name without @ or link, or
--      a phone number (+964...).
--   2. Only the platform owner sets it (not lecturers, not admins).
--
-- ADDITIVE: no course, price or subscription is changed. May be run again.
--
-- Rollback: supabase/rollback/20261220_course_activation_telegram_ROLLBACK.sql
-- =====================================================================

BEGIN;

ALTER TABLE public.courses ADD COLUMN IF NOT EXISTS activation_telegram text;

ALTER TABLE public.courses DROP CONSTRAINT IF EXISTS courses_activation_telegram_valid;
ALTER TABLE public.courses ADD CONSTRAINT courses_activation_telegram_valid CHECK (
  activation_telegram IS NULL
  OR activation_telegram ~ '^([A-Za-z][A-Za-z0-9_]{3,31}|\+[0-9]{8,15})$'
);

CREATE OR REPLACE FUNCTION public.courses_telegram_guard()
 RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
BEGIN
  IF public.is_owner() IS TRUE THEN
    RETURN NEW;
  END IF;
  IF TG_OP = 'INSERT' THEN
    NEW.activation_telegram := NULL;
  ELSIF NEW.activation_telegram IS DISTINCT FROM OLD.activation_telegram THEN
    RAISE EXCEPTION 'غير مصرح: حساب التفعيل يحدده مالك المنصة فقط';
  END IF;
  RETURN NEW;
END;
$function$;
REVOKE ALL ON FUNCTION public.courses_telegram_guard() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS courses_telegram_guard ON public.courses;
CREATE TRIGGER courses_telegram_guard
  BEFORE INSERT OR UPDATE OF activation_telegram ON public.courses
  FOR EACH ROW EXECUTE FUNCTION public.courses_telegram_guard();

COMMIT;

NOTIFY pgrst, 'reload schema';
