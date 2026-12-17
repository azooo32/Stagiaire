-- Rollback of 20261216_course_covers_public.sql
-- Covers already uploaded stay in the bucket; the app still shows them
-- (public URLs). To remove the bucket itself, empty it first in the
-- dashboard (Storage > course-covers), then run the last statement.

DROP POLICY IF EXISTS "Course editors upload covers" ON storage.objects;
DROP POLICY IF EXISTS "Course editors list covers" ON storage.objects;
DROP POLICY IF EXISTS "Course editors delete covers" ON storage.objects;

-- Only when the bucket is empty:
-- DELETE FROM storage.buckets WHERE id = 'course-covers';
