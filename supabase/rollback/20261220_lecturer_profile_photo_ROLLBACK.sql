-- =====================================================================
-- ROLLBACK of 20261220_lecturer_profile_photo.sql
--
-- Courses keep the photo they show now. The files in the bucket
-- profile-photos stay (courses point to them); delete the bucket from the
-- Storage page only when no course uses it.
-- =====================================================================

BEGIN;

DROP TRIGGER IF EXISTS courses_photo_from_profile ON public.courses;
DROP TRIGGER IF EXISTS users_photo_to_courses ON public.users;
DROP TRIGGER IF EXISTS users_photo_guard ON public.users;
DROP FUNCTION IF EXISTS public.courses_photo_from_profile();
DROP FUNCTION IF EXISTS public.users_photo_to_courses();
DROP FUNCTION IF EXISTS public.users_photo_guard();

DROP POLICY IF EXISTS "Lecturers upload their profile photo" ON storage.objects;
DROP POLICY IF EXISTS "Users list their profile photo" ON storage.objects;
DROP POLICY IF EXISTS "Users delete their profile photo" ON storage.objects;

ALTER TABLE public.users DROP CONSTRAINT IF EXISTS users_photo_url_own;
ALTER TABLE public.users DROP COLUMN IF EXISTS photo_url;

COMMIT;

NOTIFY pgrst, 'reload schema';
