-- ROLLBACK of 20261220_course_activation_telegram.sql
-- Every course goes back to the main Telegram account; the accounts set per
-- course are lost.
BEGIN;
DROP TRIGGER IF EXISTS courses_telegram_guard ON public.courses;
DROP FUNCTION IF EXISTS public.courses_telegram_guard();
ALTER TABLE public.courses DROP CONSTRAINT IF EXISTS courses_activation_telegram_valid;
ALTER TABLE public.courses DROP COLUMN IF EXISTS activation_telegram;
COMMIT;
NOTIFY pgrst, 'reload schema';
