-- Course covers and lecturer photos in a PUBLIC bucket (2026-12-16).
--
-- Why: they show on every explore card. In the private bucket `course-pdfs`
-- every student downloaded them again (CDN cache miss per user = uncached
-- egress). A public bucket is served from the CDN (cached egress, cheaper)
-- and the app keeps the file on the device.
-- Covers are not paid content; lecture PDFs and recordings stay private.
--
-- Files: course-covers/<course_id>/cover-<ms>.jpg and lecturer-<ms>.jpg
-- (a new name on every change, so no cache ever shows an old picture).
-- courses.cover_path / lecturer_photo_path then hold the public URL; old
-- values (paths in course-pdfs) keep working in the app.
-- Additive only: nothing is changed or deleted.

INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES ('course-covers', 'course-covers', true, 1048576,
        ARRAY['image/jpeg', 'image/png', 'image/webp'])
ON CONFLICT (id) DO NOTHING;

-- Reading needs no policy (public bucket). Writing: the course's editors
-- only (owner, its lecturer, its members), like course-pdfs.
CREATE POLICY "Course editors upload covers"
  ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'course-covers'
              AND public.is_course_editor(public.course_storage_course_id(name)));

-- Removing a file needs SELECT and DELETE.
CREATE POLICY "Course editors list covers"
  ON storage.objects FOR SELECT TO authenticated
  USING (bucket_id = 'course-covers'
         AND public.is_course_editor(public.course_storage_course_id(name)));

CREATE POLICY "Course editors delete covers"
  ON storage.objects FOR DELETE TO authenticated
  USING (bucket_id = 'course-covers'
         AND public.is_course_editor(public.course_storage_course_id(name)));
