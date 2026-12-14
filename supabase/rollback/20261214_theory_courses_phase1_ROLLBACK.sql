-- =====================================================================
-- 20261214_theory_courses_phase1_ROLLBACK.sql
--
-- Undoes supabase/migrations/20261214_theory_courses_phase1.sql.
-- Restores the definitions that migration widened or narrowed, exactly as
-- they were read from the database on 2026-12-14.
--
-- WARNING: this deletes every course, folder, lecture, link and share,
-- the course PDF rows in slides (and, by cascade, students' notes and
-- lecture recordings on those PDFs).
--
-- It stops with an error instead of deleting when:
--   * a user still has role 'lecturer'   -> set them back to 'student' first
--   * a course subscription row exists   -> remove those rows first
--   * the course-pdfs bucket holds files -> empty it from the Storage page
-- =====================================================================

BEGIN;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM public.users WHERE role = 'lecturer') THEN
    RAISE EXCEPTION 'Rollback stopped: users with role lecturer still exist';
  END IF;
  IF EXISTS (SELECT 1 FROM public.user_subscriptions WHERE course_id IS NOT NULL) THEN
    RAISE EXCEPTION 'Rollback stopped: course subscriptions still exist';
  END IF;
  IF EXISTS (SELECT 1 FROM storage.objects WHERE bucket_id = 'course-pdfs') THEN
    RAISE EXCEPTION 'Rollback stopped: bucket course-pdfs is not empty';
  END IF;
END $$;

-- Storage --------------------------------------------------------------
DROP POLICY IF EXISTS "Course files readable with course access" ON storage.objects;
DROP POLICY IF EXISTS "Course editors upload course files" ON storage.objects;
DROP POLICY IF EXISTS "Course editors update course files" ON storage.objects;
DROP POLICY IF EXISTS "Course editors delete course files" ON storage.objects;
-- If Supabase refuses direct deletes on storage tables, remove this line
-- and delete the empty bucket from the Storage page instead.
DELETE FROM storage.buckets WHERE id = 'course-pdfs';

-- Policies on existing tables ----------------------------------------------
DROP POLICY IF EXISTS "Questions readable through linked courses" ON public.questions;

DROP POLICY IF EXISTS "Course stations visible with the course" ON public.slide_stations;
DROP POLICY IF EXISTS "Course stations changed only by the owner" ON public.slide_stations;
DROP POLICY IF EXISTS "Course stations deleted only by the owner" ON public.slide_stations;

DROP POLICY IF EXISTS "Course slides readable with course access" ON public.slides;
DROP POLICY IF EXISTS "Course editors update course slides" ON public.slides;
DROP POLICY IF EXISTS "Course slides inserted only by course editors" ON public.slides;
DROP POLICY IF EXISTS "Course slides updated only by course editors" ON public.slides;
DROP POLICY IF EXISTS "Course slides deleted only by course editors" ON public.slides;

DROP POLICY IF EXISTS "Lecture recordings readable (course ones need access)" ON public.pdf_lecture_recordings;
DROP POLICY IF EXISTS "Course editors insert lecture recordings" ON public.pdf_lecture_recordings;
DROP POLICY IF EXISTS "Course editors update lecture recordings" ON public.pdf_lecture_recordings;
DROP POLICY IF EXISTS "Course editors delete lecture recordings" ON public.pdf_lecture_recordings;
DROP POLICY IF EXISTS "Course recordings written only by course editors" ON public.pdf_lecture_recordings;
DROP POLICY IF EXISTS "Course recordings updated only by course editors" ON public.pdf_lecture_recordings;
DROP POLICY IF EXISTS "Course recordings deleted only by course editors" ON public.pdf_lecture_recordings;

-- Original read policy, as it was.
DROP POLICY IF EXISTS "All authenticated users can read lecture recordings" ON public.pdf_lecture_recordings;
CREATE POLICY "All authenticated users can read lecture recordings"
  ON public.pdf_lecture_recordings FOR SELECT TO authenticated
  USING (true);

-- Course PDF rows and their station (cascades notes and recordings on them).
DELETE FROM public.slide_stations WHERE course_id IS NOT NULL;

-- Columns and constraints on existing tables -------------------------------
ALTER TABLE public.slide_stations DROP CONSTRAINT IF EXISTS slide_stations_subject_or_course;
DROP INDEX IF EXISTS public.slide_stations_course_uidx;
ALTER TABLE public.slide_stations DROP COLUMN IF EXISTS course_id;
ALTER TABLE public.slide_stations ALTER COLUMN subject_id SET NOT NULL;

ALTER TABLE public.user_subscriptions DROP CONSTRAINT IF EXISTS uq_user_course;
ALTER TABLE public.user_subscriptions DROP CONSTRAINT IF EXISTS chk_only_one_subject_type;
DROP INDEX IF EXISTS public.user_subscriptions_course_idx;
ALTER TABLE public.user_subscriptions DROP COLUMN IF EXISTS course_id;
ALTER TABLE public.user_subscriptions ADD CONSTRAINT chk_only_one_subject_type
  CHECK ((((subject_id IS NOT NULL) AND (clinical_subject_id IS NULL))
       OR ((subject_id IS NULL) AND (clinical_subject_id IS NOT NULL))));

ALTER TABLE public.temporary_activations DROP COLUMN IF EXISTS course_ids;

ALTER TABLE public.users DROP CONSTRAINT IF EXISTS users_role_check;
ALTER TABLE public.users ADD CONSTRAINT users_role_check
  CHECK (((role)::text = ANY (ARRAY[('owner'::character varying)::text,
                                    ('admin'::character varying)::text,
                                    ('manager'::character varying)::text,
                                    ('student'::character varying)::text])));

-- New tables (their policies, triggers and indexes go with them) ----------
DROP TABLE IF EXISTS public.course_item_links;
DROP TABLE IF EXISTS public.course_items;
DROP TABLE IF EXISTS public.course_folders;
DROP TABLE IF EXISTS public.course_members;
DROP TABLE IF EXISTS public.course_universities;
DROP TABLE IF EXISTS public.course_revenue_shares;
DROP TABLE IF EXISTS public.university_course_access;
DROP TABLE IF EXISTS public.courses;

-- Functions ----------------------------------------------------------------
DROP FUNCTION IF EXISTS public.dashboard_set_course_shares(uuid, jsonb);
DROP FUNCTION IF EXISTS public.course_add_pdf(uuid, uuid, text, text, boolean);
DROP FUNCTION IF EXISTS public.create_course(text, text, text[], text, uuid);
DROP FUNCTION IF EXISTS public.course_shares_check_total();
DROP FUNCTION IF EXISTS public.course_item_links_check();
DROP FUNCTION IF EXISTS public.course_items_delete_slide();
DROP FUNCTION IF EXISTS public.course_items_check();
DROP FUNCTION IF EXISTS public.course_folders_check();
DROP FUNCTION IF EXISTS public.courses_protect_fields();
DROP FUNCTION IF EXISTS public.course_storage_readable(text);
DROP FUNCTION IF EXISTS public.course_storage_course_id(text);
DROP FUNCTION IF EXISTS public.my_course_bank_keys();
DROP FUNCTION IF EXISTS public.course_slide_readable(uuid, uuid);
DROP FUNCTION IF EXISTS public.course_station_editable(uuid);
DROP FUNCTION IF EXISTS public.is_course_station(uuid);
DROP FUNCTION IF EXISTS public.course_is_unpublished(uuid);
DROP FUNCTION IF EXISTS public.course_of_item(uuid);
DROP FUNCTION IF EXISTS public.can_view_course(uuid);
DROP FUNCTION IF EXISTS public.has_course_access(uuid);
DROP FUNCTION IF EXISTS public.is_course_editor(uuid);
DROP FUNCTION IF EXISTS public.is_course_staff();
DROP FUNCTION IF EXISTS public.is_lecturer();

COMMIT;
