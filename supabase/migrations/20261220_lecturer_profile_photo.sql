-- =====================================================================
-- 20261220_lecturer_profile_photo.sql
--
-- The lecturer's photo comes from his profile page (one photo), not from
-- a separate upload for every course.
--
--   1. users.photo_url: public URL of the profile photo (NULL = none).
--   2. Public bucket profile-photos: '<user id>/photo-<ms>.jpg'. Only a
--      lecturer or the owner writes, and only in his own folder.
--   3. Changing users.photo_url writes it to courses.lecturer_photo_path of
--      all his courses; a new course gets it by itself. The apps keep
--      reading courses.lecturer_photo_path, so older builds show it too.
--   4. Students (and every other role) cannot upload, set or change a
--      profile photo, not even with a direct request to the database.
--
-- May be run again: running it twice gives the same result.
--
-- ADDITIVE: no row is changed when this runs. A lecturer who has not set a
-- profile photo yet keeps the photos his courses already have.
--
-- Rollback: supabase/rollback/20261220_lecturer_profile_photo_ROLLBACK.sql
-- =====================================================================

BEGIN;

-- 0. Safety: a function that returns "all columns of users" in a fixed
--    list would break with one more column. Stop before changing anything.
DO $$
DECLARE
  v_names text;
BEGIN
  SELECT string_agg(p.proname, ', ') INTO v_names
  FROM pg_proc p
  JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public'
    AND p.proretset
    AND p.prorettype = 'record'::regtype
    AND p.prosrc ~* '\*\s+from\s+(public\.)?users\M|\mu\.\*';
  IF v_names IS NOT NULL THEN
    RAISE EXCEPTION 'Stopped, nothing changed. Functions to check first: %', v_names;
  END IF;
END $$;

-- 1. The photo -----------------------------------------------------------
ALTER TABLE public.users ADD COLUMN IF NOT EXISTS photo_url text;

-- Only a file of the user's own folder, not any web address.
ALTER TABLE public.users DROP CONSTRAINT IF EXISTS users_photo_url_own;
ALTER TABLE public.users ADD CONSTRAINT users_photo_url_own CHECK (
  photo_url IS NULL
  OR photo_url ~ ('^https://[a-z0-9-]+\.supabase\.co/storage/v1/object/public/profile-photos/'
                  || id::text || '/[A-Za-z0-9._-]+$')
);

-- Only a lecturer changes his own photo; the owner may change any.
CREATE OR REPLACE FUNCTION public.users_photo_guard()
 RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
BEGIN
  IF public.is_owner() IS TRUE THEN
    RETURN NEW;
  END IF;
  IF TG_OP = 'INSERT' THEN
    NEW.photo_url := NULL;
    RETURN NEW;
  END IF;
  -- OLD.role: the role before this update, whatever the request sends.
  IF NEW.photo_url IS DISTINCT FROM OLD.photo_url
     AND (OLD.role = 'lecturer' AND OLD.id = auth.uid()) IS NOT TRUE THEN
    RAISE EXCEPTION 'غير مصرح: صورة البروفايل للمحاضرين فقط';
  END IF;
  RETURN NEW;
END;
$function$;
REVOKE ALL ON FUNCTION public.users_photo_guard() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS users_photo_guard ON public.users;
CREATE TRIGGER users_photo_guard
  BEFORE INSERT OR UPDATE OF photo_url ON public.users
  FOR EACH ROW EXECUTE FUNCTION public.users_photo_guard();

-- 2. Files ---------------------------------------------------------------
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES ('profile-photos', 'profile-photos', true, 524288, ARRAY['image/jpeg'])
ON CONFLICT (id) DO NOTHING;

-- Reading needs no policy (public bucket).
DROP POLICY IF EXISTS "Lecturers upload their profile photo" ON storage.objects;
CREATE POLICY "Lecturers upload their profile photo"
  ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'profile-photos'
              AND split_part(name, '/', 1) = (SELECT auth.uid())::text
              AND (public.is_lecturer() OR public.is_owner()));

-- Removing a file needs SELECT and DELETE.
DROP POLICY IF EXISTS "Users list their profile photo" ON storage.objects;
CREATE POLICY "Users list their profile photo"
  ON storage.objects FOR SELECT TO authenticated
  USING (bucket_id = 'profile-photos'
         AND split_part(name, '/', 1) = (SELECT auth.uid())::text);

DROP POLICY IF EXISTS "Users delete their profile photo" ON storage.objects;
CREATE POLICY "Users delete their profile photo"
  ON storage.objects FOR DELETE TO authenticated
  USING (bucket_id = 'profile-photos'
         AND split_part(name, '/', 1) = (SELECT auth.uid())::text);

-- 3. Profile photo -> all his courses ------------------------------------
CREATE OR REPLACE FUNCTION public.users_photo_to_courses()
 RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
BEGIN
  UPDATE courses
  SET lecturer_photo_path = NEW.photo_url
  WHERE lecturer_id = NEW.id
    AND lecturer_photo_path IS DISTINCT FROM NEW.photo_url;
  RETURN NULL;
END;
$function$;

DROP TRIGGER IF EXISTS users_photo_to_courses ON public.users;
CREATE TRIGGER users_photo_to_courses
  AFTER UPDATE OF photo_url ON public.users
  FOR EACH ROW
  WHEN (NEW.photo_url IS DISTINCT FROM OLD.photo_url)
  EXECUTE FUNCTION public.users_photo_to_courses();

-- A new course, a course moved to another lecturer, or an older app build
-- that still uploads a photo per course: the profile photo wins.
CREATE OR REPLACE FUNCTION public.courses_photo_from_profile()
 RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE
  v_photo text;
BEGIN
  SELECT u.photo_url INTO v_photo FROM users u WHERE u.id = NEW.lecturer_id;
  IF v_photo IS NOT NULL THEN
    NEW.lecturer_photo_path := v_photo;
  ELSIF TG_OP = 'UPDATE' AND NEW.lecturer_id IS DISTINCT FROM OLD.lecturer_id THEN
    NEW.lecturer_photo_path := NULL;  -- not the previous lecturer's face
  END IF;
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS courses_photo_from_profile ON public.courses;
CREATE TRIGGER courses_photo_from_profile
  BEFORE INSERT OR UPDATE OF lecturer_id, lecturer_photo_path ON public.courses
  FOR EACH ROW EXECUTE FUNCTION public.courses_photo_from_profile();

REVOKE ALL ON FUNCTION public.users_photo_to_courses() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.courses_photo_from_profile() FROM PUBLIC, anon, authenticated;

COMMIT;

NOTIFY pgrst, 'reload schema';
