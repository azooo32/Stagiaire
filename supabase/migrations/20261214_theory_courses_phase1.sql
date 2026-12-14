-- =====================================================================
-- 20261214_theory_courses_phase1.sql
--
-- Theory courses ("نظري"), phase 1: database and security only.
-- A lecturer (new role 'lecturer') builds a course of nested folders
-- holding PDF lectures. Each PDF stays a row in public.slides inside one
-- hidden slide_stations row per course, so the existing PDF player,
-- student notes (user_pdf_workspaces), lecture recordings and 3D widgets
-- work unchanged.
--
-- Additive. No existing row is changed. Existing definitions touched
-- (each one is undone in supabase/rollback/20261214_theory_courses_phase1_ROLLBACK.sql):
--   * users_role_check                 widened: + 'lecturer'
--   * user_subscriptions check         widened: a row may now hold course_id
--   * slide_stations.subject_id        may be NULL for a course station
--                                      (exactly one of subject_id / course_id)
--   * pdf_lecture_recordings SELECT    narrowed: clinical recordings stay
--                                      readable by every signed-in user;
--                                      course recordings need course access
--   * questions                        + one more SELECT policy (OR-ed):
--                                      bank questions a subscribed course
--                                      links to (decision: the link opens them)
--   * slides, slide_stations,          + RESTRICTIVE write policies that only
--     pdf_lecture_recordings             bite on course stations: admins and
--                                      managers keep full rights on clinical
--                                      content, course content is edited by
--                                      its lecturer and the owner only
--
-- Not in this phase: offers, bundles, activation, earnings (phase 4).
--
-- App safety, checked 2026-12-14: every app query on slide_stations
-- filters by subject_id, by id, or compares subject_id with ==, so course
-- stations (subject_id NULL) are skipped. No course subscription row can
-- exist before phase 4, so screens reading user_subscriptions see no
-- row with both subject_id and clinical_subject_id NULL until then.
-- =====================================================================

BEGIN;

-- ---------------------------------------------------------------------
-- 1. Role
-- ---------------------------------------------------------------------
ALTER TABLE public.users DROP CONSTRAINT IF EXISTS users_role_check;
ALTER TABLE public.users ADD CONSTRAINT users_role_check
  CHECK ((role)::text = ANY (ARRAY['owner', 'admin', 'manager', 'student', 'lecturer']));

-- ---------------------------------------------------------------------
-- 2. Tables
-- ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.courses (
  id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  title        text NOT NULL CHECK (btrim(title) <> ''),
  description  text,
  cover_path   text,                        -- '<course_id>/cover.<ext>' in bucket course-pdfs
  stage        text NOT NULL CHECK (btrim(stage) <> ''),
  lecturer_id  uuid NOT NULL REFERENCES public.users(id) ON DELETE RESTRICT,
  status       text NOT NULL DEFAULT 'draft'
               CHECK (status IN ('draft', 'pending_review', 'published', 'archived')),
  list_price   numeric CHECK (list_price IS NULL OR list_price >= 0),
  min_price    numeric CHECK (min_price IS NULL OR min_price >= 0),
  published_at timestamptz,                 -- first publish; set by trigger
  created_at   timestamptz NOT NULL DEFAULT timezone('utc'::text, now()),
  updated_at   timestamptz NOT NULL DEFAULT timezone('utc'::text, now()),
  CONSTRAINT courses_min_le_list
    CHECK (min_price IS NULL OR list_price IS NULL OR min_price <= list_price)
);
CREATE INDEX IF NOT EXISTS courses_lecturer_idx ON public.courses (lecturer_id);
CREATE INDEX IF NOT EXISTS courses_stage_status_idx ON public.courses (stage, status);

-- One course, several universities (instead of comma-separated text).
CREATE TABLE IF NOT EXISTS public.course_universities (
  course_id  uuid NOT NULL REFERENCES public.courses(id) ON DELETE CASCADE,
  university text NOT NULL CHECK (btrim(university) <> ''),
  PRIMARY KEY (course_id, university)
);
CREATE INDEX IF NOT EXISTS course_universities_university_idx
  ON public.course_universities (university);

-- A second lecturer who may edit the same course.
CREATE TABLE IF NOT EXISTS public.course_members (
  course_id  uuid NOT NULL REFERENCES public.courses(id) ON DELETE CASCADE,
  user_id    uuid NOT NULL REFERENCES public.users(id) ON DELETE CASCADE,
  role       text NOT NULL DEFAULT 'editor' CHECK (role IN ('editor')),
  created_at timestamptz NOT NULL DEFAULT timezone('utc'::text, now()),
  PRIMARY KEY (course_id, user_id)
);
CREATE INDEX IF NOT EXISTS course_members_user_idx ON public.course_members (user_id);

-- Nested folders, any depth. parent_id NULL = top level.
CREATE TABLE IF NOT EXISTS public.course_folders (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  course_id   uuid NOT NULL REFERENCES public.courses(id) ON DELETE CASCADE,
  parent_id   uuid REFERENCES public.course_folders(id) ON DELETE CASCADE,
  title       text NOT NULL CHECK (btrim(title) <> ''),
  order_index integer NOT NULL DEFAULT 0,
  is_hidden   boolean NOT NULL DEFAULT false,   -- after publish: hide, do not delete
  created_at  timestamptz NOT NULL DEFAULT timezone('utc'::text, now()),
  updated_at  timestamptz NOT NULL DEFAULT timezone('utc'::text, now()),
  CONSTRAINT course_folders_not_own_parent CHECK (parent_id IS NULL OR parent_id <> id)
);
CREATE INDEX IF NOT EXISTS course_folders_tree_idx
  ON public.course_folders (course_id, parent_id, order_index);

-- One PDF lecture. slide_id is the PDF's identity for notes and recordings.
CREATE TABLE IF NOT EXISTS public.course_items (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  course_id       uuid NOT NULL REFERENCES public.courses(id) ON DELETE CASCADE,
  folder_id       uuid REFERENCES public.course_folders(id) ON DELETE CASCADE,
  slide_id        uuid NOT NULL UNIQUE REFERENCES public.slides(id) ON DELETE CASCADE,
  title           text NOT NULL CHECK (btrim(title) <> ''),
  order_index     integer NOT NULL DEFAULT 0,
  is_free_preview boolean NOT NULL DEFAULT false,
  is_hidden       boolean NOT NULL DEFAULT false,
  created_at      timestamptz NOT NULL DEFAULT timezone('utc'::text, now()),
  updated_at      timestamptz NOT NULL DEFAULT timezone('utc'::text, now())
);
CREATE INDEX IF NOT EXISTS course_items_tree_idx
  ON public.course_items (course_id, folder_id, order_index);

-- "Practice this lecture" links at the end of a PDF.
-- Questions are tied to banks by text (questions.subject/title/sub_title),
-- so the names are stored; title_row_id lets the app read a renamed title.
CREATE TABLE IF NOT EXISTS public.course_item_links (
  id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  item_id      uuid NOT NULL REFERENCES public.course_items(id) ON DELETE CASCADE,
  link_type    text NOT NULL CHECK (link_type IN ('subject', 'title', 'subtitle')),
  subject_id   integer NOT NULL REFERENCES public.subjects(id) ON DELETE CASCADE,
  title        text,
  sub_title    text,
  title_row_id integer REFERENCES public.titles(id) ON DELETE SET NULL,
  label        text,
  order_index  integer NOT NULL DEFAULT 0,
  created_by   uuid DEFAULT auth.uid() REFERENCES public.users(id) ON DELETE SET NULL,
  created_at   timestamptz NOT NULL DEFAULT timezone('utc'::text, now()),
  CONSTRAINT course_item_links_shape CHECK (
       (link_type = 'subject'  AND title IS NULL AND sub_title IS NULL)
    OR (link_type = 'title'    AND btrim(COALESCE(title, '')) <> '' AND sub_title IS NULL)
    OR (link_type = 'subtitle' AND btrim(COALESCE(title, '')) <> ''
                               AND btrim(COALESCE(sub_title, '')) <> '')
  )
);
CREATE INDEX IF NOT EXISTS course_item_links_item_idx ON public.course_item_links (item_id);
CREATE INDEX IF NOT EXISTS course_item_links_subject_idx ON public.course_item_links (subject_id);

-- Lecturer and partners of one course. Must total 100% (deferred check).
CREATE TABLE IF NOT EXISTS public.course_revenue_shares (
  course_id  uuid NOT NULL REFERENCES public.courses(id) ON DELETE CASCADE,
  email      text NOT NULL CHECK (email = lower(btrim(email)) AND email <> ''),
  user_id    uuid REFERENCES public.users(id) ON DELETE SET NULL,
  name       text,
  percentage numeric NOT NULL CHECK (percentage > 0 AND percentage <= 100),
  created_at timestamptz NOT NULL DEFAULT timezone('utc'::text, now()),
  PRIMARY KEY (course_id, email)
);

-- University-wide course access (like university_access for subjects).
-- A separate table so the existing chk_uni_only_one stays untouched.
CREATE TABLE IF NOT EXISTS public.university_course_access (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  university  text NOT NULL CHECK (btrim(university) <> ''),
  course_id   uuid REFERENCES public.courses(id) ON DELETE CASCADE,
  all_courses boolean NOT NULL DEFAULT false,      -- every course of the student's stage
  status      text NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'inactive')),
  expires_at  timestamptz,
  created_at  timestamptz NOT NULL DEFAULT timezone('utc'::text, now()),
  CONSTRAINT university_course_access_one CHECK ((course_id IS NOT NULL) <> all_courses)
);
CREATE INDEX IF NOT EXISTS university_course_access_university_idx
  ON public.university_course_access (university);

-- Existing tables -------------------------------------------------------

-- One hidden PDF station per course holds its PDFs.
ALTER TABLE public.slide_stations ALTER COLUMN subject_id DROP NOT NULL;
ALTER TABLE public.slide_stations
  ADD COLUMN IF NOT EXISTS course_id uuid REFERENCES public.courses(id) ON DELETE CASCADE;
ALTER TABLE public.slide_stations DROP CONSTRAINT IF EXISTS slide_stations_subject_or_course;
ALTER TABLE public.slide_stations ADD CONSTRAINT slide_stations_subject_or_course
  CHECK ((subject_id IS NULL) <> (course_id IS NULL));
CREATE UNIQUE INDEX IF NOT EXISTS slide_stations_course_uidx
  ON public.slide_stations (course_id) WHERE course_id IS NOT NULL;

-- A subscription row is now one of: bank subject, clinical subject, course.
-- RESTRICT: a course with subscribers is archived, never deleted.
ALTER TABLE public.user_subscriptions
  ADD COLUMN IF NOT EXISTS course_id uuid REFERENCES public.courses(id) ON DELETE RESTRICT;
ALTER TABLE public.user_subscriptions DROP CONSTRAINT IF EXISTS chk_only_one_subject_type;
ALTER TABLE public.user_subscriptions ADD CONSTRAINT chk_only_one_subject_type
  CHECK (num_nonnulls(subject_id, clinical_subject_id, course_id) = 1);
ALTER TABLE public.user_subscriptions DROP CONSTRAINT IF EXISTS uq_user_course;
ALTER TABLE public.user_subscriptions ADD CONSTRAINT uq_user_course UNIQUE (user_id, course_id);
CREATE INDEX IF NOT EXISTS user_subscriptions_course_idx
  ON public.user_subscriptions (course_id) WHERE course_id IS NOT NULL;

ALTER TABLE public.temporary_activations ADD COLUMN IF NOT EXISTS course_ids uuid[];

-- ---------------------------------------------------------------------
-- 3. Access functions (SECURITY DEFINER: they read past RLS, so policies
--    that call them never recurse)
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.is_lecturer()
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  SELECT EXISTS (SELECT 1 FROM users WHERE id = auth.uid() AND role = 'lecturer');
$function$;

-- Owner, admin, manager: read every course (roles table in the plan).
CREATE OR REPLACE FUNCTION public.is_course_staff()
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  SELECT public.is_owner()
      OR EXISTS (SELECT 1 FROM users WHERE id = auth.uid() AND role IN ('admin', 'manager'));
$function$;

-- Owner, or a lecturer who owns the course or is a member of it.
-- A lecturer whose role is taken back loses edit rights at once.
CREATE OR REPLACE FUNCTION public.is_course_editor(p_course_id uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  SELECT public.is_owner() OR EXISTS (
    SELECT 1
    FROM courses c
    JOIN users u ON u.id = auth.uid() AND u.role = 'lecturer'
    WHERE c.id = p_course_id
      AND (c.lecturer_id = u.id
           OR EXISTS (SELECT 1 FROM course_members m
                      WHERE m.course_id = c.id AND m.user_id = u.id))
  );
$function$;

-- May open the course content (all its PDFs).
CREATE OR REPLACE FUNCTION public.has_course_access(p_course_id uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  SELECT public.is_course_staff()
      OR public.is_course_editor(p_course_id)
      OR EXISTS (
           SELECT 1 FROM user_subscriptions us
           WHERE us.user_id = auth.uid()
             AND us.course_id = p_course_id
             AND us.status = 'active'
             AND (us.expires_at IS NULL OR us.expires_at > now()))
      OR EXISTS (
           SELECT 1
           FROM users u
           JOIN university_course_access ua ON btrim(ua.university) = btrim(u.university)
           JOIN courses c ON c.id = p_course_id
           WHERE u.id = auth.uid()
             AND ua.status = 'active'
             AND (ua.expires_at IS NULL OR ua.expires_at > now())
             AND (ua.course_id = p_course_id
                  OR (ua.all_courses AND btrim(c.stage) = btrim(COALESCE(u.stage, '')))));
$function$;

-- May see the course in the list and browse its folder tree (locked or not).
-- Archived courses stay visible only to those with access (decision 8).
CREATE OR REPLACE FUNCTION public.can_view_course(p_course_id uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  SELECT public.has_course_access(p_course_id) OR EXISTS (
    SELECT 1
    FROM courses c
    JOIN users u ON u.id = auth.uid()
    WHERE c.id = p_course_id
      AND c.status = 'published'
      AND btrim(c.stage) = btrim(COALESCE(u.stage, ''))
      AND EXISTS (SELECT 1 FROM course_universities cu
                  WHERE cu.course_id = c.id
                    AND btrim(cu.university) = btrim(COALESCE(u.university, '')))
  );
$function$;

CREATE OR REPLACE FUNCTION public.course_of_item(p_item_id uuid)
 RETURNS uuid LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  SELECT course_id FROM course_items WHERE id = p_item_id;
$function$;

-- Draft or in review, never published: hard deletes are allowed.
CREATE OR REPLACE FUNCTION public.course_is_unpublished(p_course_id uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  SELECT EXISTS (SELECT 1 FROM courses
                 WHERE id = p_course_id
                   AND status IN ('draft', 'pending_review')
                   AND published_at IS NULL);
$function$;

-- True only for a course station. Must bypass RLS: a student who cannot
-- see the station must still be told "yes, this is a course station".
CREATE OR REPLACE FUNCTION public.is_course_station(p_station_id uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  SELECT EXISTS (SELECT 1 FROM slide_stations
                 WHERE id = p_station_id AND course_id IS NOT NULL);
$function$;

CREATE OR REPLACE FUNCTION public.course_station_editable(p_station_id uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  SELECT EXISTS (SELECT 1 FROM slide_stations s
                 WHERE s.id = p_station_id
                   AND s.course_id IS NOT NULL
                   AND public.is_course_editor(s.course_id));
$function$;

-- A course PDF (slides row) is readable with course access, or when its
-- item is a free preview of a course the user can see (decision 7).
CREATE OR REPLACE FUNCTION public.course_slide_readable(p_station_id uuid, p_slide_id uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  SELECT EXISTS (
    SELECT 1 FROM slide_stations s
    WHERE s.id = p_station_id
      AND s.course_id IS NOT NULL
      AND (public.has_course_access(s.course_id)
           OR (EXISTS (SELECT 1 FROM course_items i
                       WHERE i.slide_id = p_slide_id
                         AND i.is_free_preview
                         AND NOT i.is_hidden)
               AND public.can_view_course(s.course_id)))
  );
$function$;

-- Bank question keys opened by the caller's course subscriptions
-- (decision 1: a link opens exactly the linked part, for course access
-- only, never for free-preview viewers). Read once per query by the
-- questions policy through an uncorrelated sub-select.
--   'S|<subject>'                       whole subject
--   'T|<subject>|<title>'               one title, all its subtitles
--   'U|<subject>|<title>|<sub_title>'   one subtitle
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

-- Storage: first folder of the object name is the course id.
CREATE OR REPLACE FUNCTION public.course_storage_course_id(p_name text)
 RETURNS uuid LANGUAGE plpgsql IMMUTABLE SET search_path TO ''
AS $function$
BEGIN
  RETURN ((storage.foldername(p_name))[1])::uuid;
EXCEPTION WHEN others THEN
  RETURN NULL;
END;
$function$;

CREATE OR REPLACE FUNCTION public.course_storage_readable(p_name text)
 RETURNS boolean LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE
  v_course uuid := public.course_storage_course_id(p_name);
BEGIN
  IF v_course IS NULL THEN
    RETURN false;
  END IF;
  -- The cover image is shown on the course card, locked or not.
  IF p_name ~ '^[0-9a-fA-F-]{36}/cover\.(jpg|jpeg|png|webp)$' THEN
    RETURN public.can_view_course(v_course);
  END IF;
  IF public.has_course_access(v_course) THEN
    RETURN true;
  END IF;
  RETURN public.can_view_course(v_course) AND EXISTS (
    SELECT 1 FROM course_items i
    JOIN slides s ON s.id = i.slide_id
    WHERE i.course_id = v_course
      AND i.is_free_preview
      AND NOT i.is_hidden
      AND s.pdf_url = p_name);
END;
$function$;

-- ---------------------------------------------------------------------
-- 4. Integrity triggers
-- ---------------------------------------------------------------------

-- Lecturers cannot change owner, price or publish state; only
-- draft <-> pending_review. The owner may change anything.
CREATE OR REPLACE FUNCTION public.courses_protect_fields()
 RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
BEGIN
  IF public.is_owner() THEN
    IF NEW.status = 'published' AND NEW.published_at IS NULL THEN
      NEW.published_at := timezone('utc'::text, now());
    END IF;
    RETURN NEW;
  END IF;

  IF NEW.lecturer_id  IS DISTINCT FROM OLD.lecturer_id
  OR NEW.list_price   IS DISTINCT FROM OLD.list_price
  OR NEW.min_price    IS DISTINCT FROM OLD.min_price
  OR NEW.published_at IS DISTINCT FROM OLD.published_at THEN
    RAISE EXCEPTION 'غير مصرح: المحاضر والسعر وتاريخ النشر يحددها مالك المنصة فقط';
  END IF;

  IF NEW.status IS DISTINCT FROM OLD.status AND NOT (
       (OLD.status = 'draft'          AND NEW.status = 'pending_review')
    OR (OLD.status = 'pending_review' AND NEW.status = 'draft')) THEN
    RAISE EXCEPTION 'غير مصرح: نشر الكورس أو أرشفته لمالك المنصة فقط';
  END IF;

  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS courses_protect_fields ON public.courses;
CREATE TRIGGER courses_protect_fields
  BEFORE UPDATE ON public.courses
  FOR EACH ROW EXECUTE FUNCTION public.courses_protect_fields();

-- Folder: parent in the same course, no cycles, course never changes.
CREATE OR REPLACE FUNCTION public.course_folders_check()
 RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
BEGIN
  IF TG_OP = 'UPDATE' AND NEW.course_id IS DISTINCT FROM OLD.course_id THEN
    RAISE EXCEPTION 'لا يمكن نقل فولدر إلى كورس آخر';
  END IF;
  IF NEW.parent_id IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1 FROM course_folders p
                   WHERE p.id = NEW.parent_id AND p.course_id = NEW.course_id) THEN
      RAISE EXCEPTION 'الفولدر الأب يجب أن يكون في نفس الكورس';
    END IF;
    IF TG_OP = 'UPDATE' AND EXISTS (
         WITH RECURSIVE up AS (
           SELECT f.id, f.parent_id FROM course_folders f WHERE f.id = NEW.parent_id
           UNION ALL
           SELECT f.id, f.parent_id FROM course_folders f JOIN up ON f.id = up.parent_id
         )
         SELECT 1 FROM up WHERE up.id = NEW.id) THEN
      RAISE EXCEPTION 'لا يمكن نقل الفولدر داخل نفسه أو داخل فولدر تحته';
    END IF;
  END IF;
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS course_folders_check ON public.course_folders;
CREATE TRIGGER course_folders_check
  BEFORE INSERT OR UPDATE ON public.course_folders
  FOR EACH ROW EXECUTE FUNCTION public.course_folders_check();

-- Item: folder and PDF belong to the same course.
CREATE OR REPLACE FUNCTION public.course_items_check()
 RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
BEGIN
  IF TG_OP = 'UPDATE' AND (NEW.course_id IS DISTINCT FROM OLD.course_id
                           OR NEW.slide_id IS DISTINCT FROM OLD.slide_id) THEN
    RAISE EXCEPTION 'لا يمكن نقل المحاضرة إلى كورس آخر أو تغيير ملفها من هنا';
  END IF;
  IF NEW.folder_id IS NOT NULL AND NOT EXISTS (
       SELECT 1 FROM course_folders f
       WHERE f.id = NEW.folder_id AND f.course_id = NEW.course_id) THEN
    RAISE EXCEPTION 'الفولدر يجب أن يكون في نفس الكورس';
  END IF;
  IF NOT EXISTS (
       SELECT 1 FROM slides s
       JOIN slide_stations st ON st.id = s.station_id
       WHERE s.id = NEW.slide_id AND st.course_id = NEW.course_id) THEN
    RAISE EXCEPTION 'ملف المحاضرة يجب أن يكون في محطة نفس الكورس';
  END IF;
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS course_items_check ON public.course_items;
CREATE TRIGGER course_items_check
  BEFORE INSERT OR UPDATE ON public.course_items
  FOR EACH ROW EXECUTE FUNCTION public.course_items_check();

-- Deleting an item removes its slides row too, so no orphan PDF stays in
-- the course station. (The storage file is removed by the app.)
CREATE OR REPLACE FUNCTION public.course_items_delete_slide()
 RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
BEGIN
  DELETE FROM slides WHERE id = OLD.slide_id;
  UPDATE slide_stations st
     SET slides_count = (SELECT count(*) FROM slides s WHERE s.station_id = st.id)
   WHERE st.course_id = OLD.course_id;
  RETURN OLD;
END;
$function$;

DROP TRIGGER IF EXISTS course_items_delete_slide ON public.course_items;
CREATE TRIGGER course_items_delete_slide
  AFTER DELETE ON public.course_items
  FOR EACH ROW EXECUTE FUNCTION public.course_items_delete_slide();

-- Links: only banks of the course's stage (decision 1); the owner may
-- link anything. subjects.stage may list several stages in one text.
CREATE OR REPLACE FUNCTION public.course_item_links_check()
 RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE
  v_course_stage  text;
  v_subject_stage text;
BEGIN
  IF public.is_owner() THEN
    RETURN NEW;
  END IF;
  SELECT btrim(c.stage) INTO v_course_stage
  FROM course_items i JOIN courses c ON c.id = i.course_id
  WHERE i.id = NEW.item_id;
  SELECT btrim(COALESCE(stage, '')) INTO v_subject_stage
  FROM subjects WHERE id = NEW.subject_id;
  IF v_subject_stage <> '' AND position(v_course_stage IN v_subject_stage) = 0 THEN
    RAISE EXCEPTION 'يمكن ربط بنوك مرحلة الكورس فقط (%)', v_course_stage;
  END IF;
  RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS course_item_links_check ON public.course_item_links;
CREATE TRIGGER course_item_links_check
  BEFORE INSERT OR UPDATE ON public.course_item_links
  FOR EACH ROW EXECUTE FUNCTION public.course_item_links_check();

-- Shares of one course total exactly 100% (checked at commit, so the
-- owner can rewrite all rows in one transaction).
CREATE OR REPLACE FUNCTION public.course_shares_check_total()
 RETURNS trigger LANGUAGE plpgsql SET search_path TO 'public'
AS $function$
DECLARE
  v_course uuid := COALESCE(NEW.course_id, OLD.course_id);
  v_total  numeric;
BEGIN
  SELECT sum(percentage) INTO v_total
  FROM course_revenue_shares WHERE course_id = v_course;
  IF v_total IS NOT NULL AND v_total <> 100 THEN
    RAISE EXCEPTION 'مجموع نسب الكورس يجب أن يكون 100%% (الحالي %)', v_total;
  END IF;
  RETURN NULL;
END;
$function$;

DROP TRIGGER IF EXISTS course_shares_total_100 ON public.course_revenue_shares;
CREATE CONSTRAINT TRIGGER course_shares_total_100
  AFTER INSERT OR UPDATE OR DELETE ON public.course_revenue_shares
  DEFERRABLE INITIALLY DEFERRED
  FOR EACH ROW EXECUTE FUNCTION public.course_shares_check_total();

-- updated_at
DROP TRIGGER IF EXISTS set_courses_updated_at ON public.courses;
CREATE TRIGGER set_courses_updated_at
  BEFORE UPDATE ON public.courses
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
DROP TRIGGER IF EXISTS set_course_folders_updated_at ON public.course_folders;
CREATE TRIGGER set_course_folders_updated_at
  BEFORE UPDATE ON public.course_folders
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();
DROP TRIGGER IF EXISTS set_course_items_updated_at ON public.course_items;
CREATE TRIGGER set_course_items_updated_at
  BEFORE UPDATE ON public.course_items
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- ---------------------------------------------------------------------
-- 5. Actions (RPC)
-- ---------------------------------------------------------------------

-- Creates the course, its universities and its hidden PDF station
-- together. The only way to insert a course.
CREATE OR REPLACE FUNCTION public.create_course(
  p_title        text,
  p_stage        text,
  p_universities text[],
  p_description  text DEFAULT NULL,
  p_lecturer_id  uuid DEFAULT NULL     -- owner only: create for a lecturer
)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE
  v_lecturer uuid;
  v_course   uuid;
BEGIN
  IF public.is_owner() THEN
    v_lecturer := COALESCE(p_lecturer_id, auth.uid());
  ELSIF public.is_lecturer() THEN
    v_lecturer := auth.uid();
  ELSE
    RAISE EXCEPTION 'غير مصرح: إنشاء الكورسات للمحاضرين فقط';
  END IF;

  IF v_lecturer IS NULL OR NOT EXISTS (
       SELECT 1 FROM users WHERE id = v_lecturer AND role IN ('lecturer', 'owner')) THEN
    RAISE EXCEPTION 'المحاضر المحدد غير موجود أو ليس محاضراً';
  END IF;
  IF btrim(COALESCE(p_title, '')) = '' OR btrim(COALESCE(p_stage, '')) = '' THEN
    RAISE EXCEPTION 'اسم الكورس والمرحلة مطلوبان';
  END IF;
  IF p_universities IS NULL OR NOT EXISTS (
       SELECT 1 FROM unnest(p_universities) u WHERE btrim(u) <> '') THEN
    RAISE EXCEPTION 'اختر جامعة واحدة على الأقل';
  END IF;

  INSERT INTO courses (title, description, stage, lecturer_id)
  VALUES (btrim(p_title), p_description, btrim(p_stage), v_lecturer)
  RETURNING id INTO v_course;

  INSERT INTO course_universities (course_id, university)
  SELECT DISTINCT v_course, btrim(u) FROM unnest(p_universities) u WHERE btrim(u) <> '';

  INSERT INTO slide_stations (course_id, title, station_type, slides_count, station_index)
  VALUES (v_course, btrim(p_title), 'pdf', 0, 0);

  RETURN v_course;
END;
$function$;

-- Registers an uploaded PDF: one slides row + one course_items row.
-- Upload the file first to course-pdfs at '<course_id>/<file_id>.pdf'
-- (file_id: any new uuid made by the app), then call this.
CREATE OR REPLACE FUNCTION public.course_add_pdf(
  p_course_id       uuid,
  p_folder_id       uuid,
  p_title           text,
  p_storage_path    text,
  p_is_free_preview boolean DEFAULT false
)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE
  v_station uuid;
  v_slide   uuid;
  v_item    uuid;
  v_index   integer;
  v_order   integer;
BEGIN
  IF NOT public.is_course_editor(p_course_id) THEN
    RAISE EXCEPTION 'غير مصرح: هذا الكورس ليس لك';
  END IF;
  IF public.course_storage_course_id(p_storage_path) IS DISTINCT FROM p_course_id
     OR p_storage_path !~* '\.pdf$' THEN
    RAISE EXCEPTION 'مسار الملف يجب أن يكون <معرّف الكورس>/<اسم>.pdf';
  END IF;

  SELECT id INTO v_station FROM slide_stations WHERE course_id = p_course_id;
  IF v_station IS NULL THEN
    RAISE EXCEPTION 'محطة الكورس غير موجودة';
  END IF;

  -- Serialise uploads to one course (slides has UNIQUE(station_id, slide_index)).
  PERFORM pg_advisory_xact_lock(hashtext(v_station::text));

  SELECT COALESCE(max(slide_index), 0) + 1 INTO v_index
  FROM slides WHERE station_id = v_station;

  INSERT INTO slides (station_id, slide_index, title, pdf_url)
  VALUES (v_station, v_index, btrim(p_title), p_storage_path)
  RETURNING id INTO v_slide;

  SELECT COALESCE(max(order_index), -1) + 1 INTO v_order
  FROM course_items
  WHERE course_id = p_course_id AND folder_id IS NOT DISTINCT FROM p_folder_id;

  INSERT INTO course_items (course_id, folder_id, slide_id, title, order_index, is_free_preview)
  VALUES (p_course_id, p_folder_id, v_slide, btrim(p_title), v_order,
          COALESCE(p_is_free_preview, false))
  RETURNING id INTO v_item;

  UPDATE slide_stations SET slides_count = slides_count + 1 WHERE id = v_station;

  RETURN jsonb_build_object('item_id', v_item, 'slide_id', v_slide, 'station_id', v_station);
END;
$function$;

-- Owner sets the lecturer/partner shares of one course in one call.
-- p_shares: [{"email": "...", "name": "...", "percentage": 75}, ...]
CREATE OR REPLACE FUNCTION public.dashboard_set_course_shares(p_course_id uuid, p_shares jsonb)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
BEGIN
  IF NOT public.is_owner() THEN
    RETURN jsonb_build_object('success', false, 'error', 'هذه الصلاحية لمالك المنصة فقط');
  END IF;

  DELETE FROM course_revenue_shares WHERE course_id = p_course_id;

  INSERT INTO course_revenue_shares (course_id, email, user_id, name, percentage)
  SELECT p_course_id,
         lower(btrim(e->>'email')),
         (SELECT u.id FROM users u WHERE lower(u.email) = lower(btrim(e->>'email')) LIMIT 1),
         NULLIF(btrim(COALESCE(e->>'name', '')), ''),
         (e->>'percentage')::numeric
  FROM jsonb_array_elements(COALESCE(p_shares, '[]'::jsonb)) e;

  -- Check now, so the caller gets a clear error instead of a failed commit.
  SET CONSTRAINTS course_shares_total_100 IMMEDIATE;

  RETURN jsonb_build_object('success', true);
END;
$function$;

-- ---------------------------------------------------------------------
-- 6. Row level security
-- ---------------------------------------------------------------------
ALTER TABLE public.courses                  ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.course_universities      ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.course_members           ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.course_folders           ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.course_items             ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.course_item_links        ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.course_revenue_shares    ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.university_course_access ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON public.courses, public.course_universities, public.course_members,
              public.course_folders, public.course_items, public.course_item_links,
              public.course_revenue_shares, public.university_course_access
  FROM anon;

-- courses (insert only through create_course)
DROP POLICY IF EXISTS "Courses visible to their audience" ON public.courses;
CREATE POLICY "Courses visible to their audience"
  ON public.courses FOR SELECT TO authenticated
  USING (public.can_view_course(id));

DROP POLICY IF EXISTS "Course editors update their courses" ON public.courses;
CREATE POLICY "Course editors update their courses"
  ON public.courses FOR UPDATE TO authenticated
  USING (public.is_course_editor(id))
  WITH CHECK (public.is_course_editor(id));

DROP POLICY IF EXISTS "Owner deletes courses" ON public.courses;
CREATE POLICY "Owner deletes courses"
  ON public.courses FOR DELETE TO authenticated
  USING (public.is_owner());

-- course_universities
DROP POLICY IF EXISTS "Course universities visible with the course" ON public.course_universities;
CREATE POLICY "Course universities visible with the course"
  ON public.course_universities FOR SELECT TO authenticated
  USING (public.can_view_course(course_id));

DROP POLICY IF EXISTS "Course editors add universities" ON public.course_universities;
CREATE POLICY "Course editors add universities"
  ON public.course_universities FOR INSERT TO authenticated
  WITH CHECK (public.is_course_editor(course_id));

DROP POLICY IF EXISTS "Course editors remove universities" ON public.course_universities;
CREATE POLICY "Course editors remove universities"
  ON public.course_universities FOR DELETE TO authenticated
  USING (public.is_course_editor(course_id));

-- course_members (owner manages; members and editors read)
DROP POLICY IF EXISTS "Course members readable by editors and self" ON public.course_members;
CREATE POLICY "Course members readable by editors and self"
  ON public.course_members FOR SELECT TO authenticated
  USING (user_id = (SELECT auth.uid()) OR public.is_course_editor(course_id));

DROP POLICY IF EXISTS "Owner manages course members" ON public.course_members;
CREATE POLICY "Owner manages course members"
  ON public.course_members FOR ALL TO authenticated
  USING (public.is_owner())
  WITH CHECK (public.is_owner());

-- course_folders (names visible to the audience; hard delete before first publish)
DROP POLICY IF EXISTS "Course folders visible with the course" ON public.course_folders;
CREATE POLICY "Course folders visible with the course"
  ON public.course_folders FOR SELECT TO authenticated
  USING (public.can_view_course(course_id));

DROP POLICY IF EXISTS "Course editors add folders" ON public.course_folders;
CREATE POLICY "Course editors add folders"
  ON public.course_folders FOR INSERT TO authenticated
  WITH CHECK (public.is_course_editor(course_id));

DROP POLICY IF EXISTS "Course editors update folders" ON public.course_folders;
CREATE POLICY "Course editors update folders"
  ON public.course_folders FOR UPDATE TO authenticated
  USING (public.is_course_editor(course_id))
  WITH CHECK (public.is_course_editor(course_id));

DROP POLICY IF EXISTS "Course editors delete unpublished folders" ON public.course_folders;
CREATE POLICY "Course editors delete unpublished folders"
  ON public.course_folders FOR DELETE TO authenticated
  USING (public.is_owner()
         OR (public.is_course_editor(course_id) AND public.course_is_unpublished(course_id)));

-- course_items (insert through course_add_pdf)
DROP POLICY IF EXISTS "Course items visible with the course" ON public.course_items;
CREATE POLICY "Course items visible with the course"
  ON public.course_items FOR SELECT TO authenticated
  USING (public.can_view_course(course_id));

DROP POLICY IF EXISTS "Course editors update items" ON public.course_items;
CREATE POLICY "Course editors update items"
  ON public.course_items FOR UPDATE TO authenticated
  USING (public.is_course_editor(course_id))
  WITH CHECK (public.is_course_editor(course_id));

DROP POLICY IF EXISTS "Course editors delete unpublished items" ON public.course_items;
CREATE POLICY "Course editors delete unpublished items"
  ON public.course_items FOR DELETE TO authenticated
  USING (public.is_owner()
         OR (public.is_course_editor(course_id) AND public.course_is_unpublished(course_id)));

-- course_item_links (a removed link closes the questions again: decision 1)
DROP POLICY IF EXISTS "Course links visible with the course" ON public.course_item_links;
CREATE POLICY "Course links visible with the course"
  ON public.course_item_links FOR SELECT TO authenticated
  USING (public.can_view_course(public.course_of_item(item_id)));

DROP POLICY IF EXISTS "Course editors manage links" ON public.course_item_links;
CREATE POLICY "Course editors manage links"
  ON public.course_item_links FOR ALL TO authenticated
  USING (public.is_course_editor(public.course_of_item(item_id)))
  WITH CHECK (public.is_course_editor(public.course_of_item(item_id)));

-- course_revenue_shares (owner writes; each partner reads his own row)
DROP POLICY IF EXISTS "Course shares readable by owner and partner" ON public.course_revenue_shares;
CREATE POLICY "Course shares readable by owner and partner"
  ON public.course_revenue_shares FOR SELECT TO authenticated
  USING (public.is_owner() OR user_id = (SELECT auth.uid()));

DROP POLICY IF EXISTS "Owner manages course shares" ON public.course_revenue_shares;
CREATE POLICY "Owner manages course shares"
  ON public.course_revenue_shares FOR ALL TO authenticated
  USING (public.is_owner())
  WITH CHECK (public.is_owner());

-- university_course_access (admins read, owner writes)
DROP POLICY IF EXISTS "University course access readable by admins" ON public.university_course_access;
CREATE POLICY "University course access readable by admins"
  ON public.university_course_access FOR SELECT TO authenticated
  USING (public.is_admin_or_owner());

DROP POLICY IF EXISTS "Owner manages university course access" ON public.university_course_access;
CREATE POLICY "Owner manages university course access"
  ON public.university_course_access FOR ALL TO authenticated
  USING (public.is_owner())
  WITH CHECK (public.is_owner());

-- slide_stations: course stations visible with the course (new, OR-ed)
DROP POLICY IF EXISTS "Course stations visible with the course" ON public.slide_stations;
CREATE POLICY "Course stations visible with the course"
  ON public.slide_stations FOR SELECT TO authenticated
  USING (course_id IS NOT NULL AND public.can_view_course(course_id));

-- slides: course PDFs (new, OR-ed with the clinical policies)
DROP POLICY IF EXISTS "Course slides readable with course access" ON public.slides;
CREATE POLICY "Course slides readable with course access"
  ON public.slides FOR SELECT TO authenticated
  USING (public.course_slide_readable(station_id, id));

DROP POLICY IF EXISTS "Course editors update course slides" ON public.slides;
CREATE POLICY "Course editors update course slides"
  ON public.slides FOR UPDATE TO authenticated
  USING (public.course_station_editable(station_id))
  WITH CHECK (public.course_station_editable(station_id));

-- Course content is edited by its editors only, not by admins or managers
-- (roles table in the plan). RESTRICTIVE policies are AND-ed with the
-- existing admin/manager write policies; clinical stations pass as before.
DROP POLICY IF EXISTS "Course slides inserted only by course editors" ON public.slides;
CREATE POLICY "Course slides inserted only by course editors"
  ON public.slides AS RESTRICTIVE FOR INSERT TO authenticated
  WITH CHECK (NOT public.is_course_station(station_id)
              OR public.course_station_editable(station_id));

DROP POLICY IF EXISTS "Course slides updated only by course editors" ON public.slides;
CREATE POLICY "Course slides updated only by course editors"
  ON public.slides AS RESTRICTIVE FOR UPDATE TO authenticated
  USING (NOT public.is_course_station(station_id)
         OR public.course_station_editable(station_id))
  WITH CHECK (NOT public.is_course_station(station_id)
              OR public.course_station_editable(station_id));

DROP POLICY IF EXISTS "Course slides deleted only by course editors" ON public.slides;
CREATE POLICY "Course slides deleted only by course editors"
  ON public.slides AS RESTRICTIVE FOR DELETE TO authenticated
  USING (NOT public.is_course_station(station_id)
         OR public.course_station_editable(station_id));

DROP POLICY IF EXISTS "Course stations changed only by the owner" ON public.slide_stations;
CREATE POLICY "Course stations changed only by the owner"
  ON public.slide_stations AS RESTRICTIVE FOR UPDATE TO authenticated
  USING (course_id IS NULL OR public.is_owner())
  WITH CHECK (course_id IS NULL OR public.is_owner());

DROP POLICY IF EXISTS "Course stations deleted only by the owner" ON public.slide_stations;
CREATE POLICY "Course stations deleted only by the owner"
  ON public.slide_stations AS RESTRICTIVE FOR DELETE TO authenticated
  USING (course_id IS NULL OR public.is_owner());

DROP POLICY IF EXISTS "Course recordings written only by course editors" ON public.pdf_lecture_recordings;
CREATE POLICY "Course recordings written only by course editors"
  ON public.pdf_lecture_recordings AS RESTRICTIVE FOR INSERT TO authenticated
  WITH CHECK (NOT public.is_course_station(station_id)
              OR public.course_station_editable(station_id));

DROP POLICY IF EXISTS "Course recordings updated only by course editors" ON public.pdf_lecture_recordings;
CREATE POLICY "Course recordings updated only by course editors"
  ON public.pdf_lecture_recordings AS RESTRICTIVE FOR UPDATE TO authenticated
  USING (NOT public.is_course_station(station_id)
         OR public.course_station_editable(station_id))
  WITH CHECK (NOT public.is_course_station(station_id)
              OR public.course_station_editable(station_id));

DROP POLICY IF EXISTS "Course recordings deleted only by course editors" ON public.pdf_lecture_recordings;
CREATE POLICY "Course recordings deleted only by course editors"
  ON public.pdf_lecture_recordings AS RESTRICTIVE FOR DELETE TO authenticated
  USING (NOT public.is_course_station(station_id)
         OR public.course_station_editable(station_id));

-- pdf_lecture_recordings: replace the open read policy.
DROP POLICY IF EXISTS "All authenticated users can read lecture recordings" ON public.pdf_lecture_recordings;
DROP POLICY IF EXISTS "Lecture recordings readable (course ones need access)" ON public.pdf_lecture_recordings;
CREATE POLICY "Lecture recordings readable (course ones need access)"
  ON public.pdf_lecture_recordings FOR SELECT TO authenticated
  USING (NOT public.is_course_station(station_id)
         OR public.course_slide_readable(station_id, pdf_id));

DROP POLICY IF EXISTS "Course editors insert lecture recordings" ON public.pdf_lecture_recordings;
CREATE POLICY "Course editors insert lecture recordings"
  ON public.pdf_lecture_recordings FOR INSERT TO authenticated
  WITH CHECK (public.course_station_editable(station_id)
              AND created_by = (SELECT auth.uid()));

DROP POLICY IF EXISTS "Course editors update lecture recordings" ON public.pdf_lecture_recordings;
CREATE POLICY "Course editors update lecture recordings"
  ON public.pdf_lecture_recordings FOR UPDATE TO authenticated
  USING (public.course_station_editable(station_id))
  WITH CHECK (public.course_station_editable(station_id));

DROP POLICY IF EXISTS "Course editors delete lecture recordings" ON public.pdf_lecture_recordings;
CREATE POLICY "Course editors delete lecture recordings"
  ON public.pdf_lecture_recordings FOR DELETE TO authenticated
  USING (public.course_station_editable(station_id));

-- questions: bank questions opened by a subscribed course's links (new, OR-ed).
-- my_course_bank_keys() is an uncorrelated sub-select: it runs once per
-- query, not once per row (about 24 000 rows in questions). The ::text[]
-- cast is required: without it "= ANY (SELECT ...)" is read as a row set.
-- The cardinality guard skips the per-row work for every student with no
-- course links. Measured in a rolled-back run on 2026-12-14, counting all
-- questions as a student: 13-20 ms before, 15-22 ms with this policy and
-- no links; with one link 122 ms for a full count, 13 ms filtered by subject.
DROP POLICY IF EXISTS "Questions readable through linked courses" ON public.questions;
CREATE POLICY "Questions readable through linked courses"
  ON public.questions FOR SELECT TO authenticated
  USING (
    cardinality((SELECT public.my_course_bank_keys())::text[]) > 0
    AND (
         ('S|' || lower(btrim(subject)))
           = ANY ((SELECT public.my_course_bank_keys())::text[])
      OR ('T|' || lower(btrim(subject)) || '|' || lower(btrim(COALESCE(title, ''))))
           = ANY ((SELECT public.my_course_bank_keys())::text[])
      OR ('U|' || lower(btrim(subject)) || '|' || lower(btrim(COALESCE(title, '')))
                || '|' || lower(btrim(COALESCE(sub_title, ''))))
           = ANY ((SELECT public.my_course_bank_keys())::text[])
    )
  );

-- ---------------------------------------------------------------------
-- 7. Private storage bucket for course files
--    No public URL. The app asks for a signed URL (5 minutes) and
--    Supabase checks course_storage_readable() before issuing it.
-- ---------------------------------------------------------------------
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES ('course-pdfs', 'course-pdfs', false, 104857600,
        ARRAY['application/pdf', 'image/jpeg', 'image/png', 'image/webp'])
ON CONFLICT (id) DO NOTHING;

DROP POLICY IF EXISTS "Course files readable with course access" ON storage.objects;
CREATE POLICY "Course files readable with course access"
  ON storage.objects FOR SELECT TO authenticated
  USING (bucket_id = 'course-pdfs' AND public.course_storage_readable(name));

DROP POLICY IF EXISTS "Course editors upload course files" ON storage.objects;
CREATE POLICY "Course editors upload course files"
  ON storage.objects FOR INSERT TO authenticated
  WITH CHECK (bucket_id = 'course-pdfs'
              AND public.is_course_editor(public.course_storage_course_id(name)));

DROP POLICY IF EXISTS "Course editors update course files" ON storage.objects;
CREATE POLICY "Course editors update course files"
  ON storage.objects FOR UPDATE TO authenticated
  USING (bucket_id = 'course-pdfs'
         AND public.is_course_editor(public.course_storage_course_id(name)))
  WITH CHECK (bucket_id = 'course-pdfs'
              AND public.is_course_editor(public.course_storage_course_id(name)));

DROP POLICY IF EXISTS "Course editors delete course files" ON storage.objects;
CREATE POLICY "Course editors delete course files"
  ON storage.objects FOR DELETE TO authenticated
  USING (bucket_id = 'course-pdfs'
         AND public.is_course_editor(public.course_storage_course_id(name)));

-- ---------------------------------------------------------------------
-- 8. Function grants: signed-in users only, never anon
-- ---------------------------------------------------------------------
REVOKE ALL ON FUNCTION
  public.is_lecturer(),
  public.is_course_staff(),
  public.is_course_editor(uuid),
  public.has_course_access(uuid),
  public.can_view_course(uuid),
  public.course_of_item(uuid),
  public.course_is_unpublished(uuid),
  public.is_course_station(uuid),
  public.course_station_editable(uuid),
  public.course_slide_readable(uuid, uuid),
  public.my_course_bank_keys(),
  public.course_storage_course_id(text),
  public.course_storage_readable(text),
  public.create_course(text, text, text[], text, uuid),
  public.course_add_pdf(uuid, uuid, text, text, boolean),
  public.dashboard_set_course_shares(uuid, jsonb)
FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION
  public.is_lecturer(),
  public.is_course_staff(),
  public.is_course_editor(uuid),
  public.has_course_access(uuid),
  public.can_view_course(uuid),
  public.course_of_item(uuid),
  public.course_is_unpublished(uuid),
  public.is_course_station(uuid),
  public.course_station_editable(uuid),
  public.course_slide_readable(uuid, uuid),
  public.my_course_bank_keys(),
  public.course_storage_course_id(text),
  public.course_storage_readable(text),
  public.create_course(text, text, text[], text, uuid),
  public.course_add_pdf(uuid, uuid, text, text, boolean),
  public.dashboard_set_course_shares(uuid, jsonb)
TO authenticated;

-- Trigger functions are never called directly.
REVOKE ALL ON FUNCTION
  public.courses_protect_fields(),
  public.course_folders_check(),
  public.course_items_check(),
  public.course_items_delete_slide(),
  public.course_item_links_check(),
  public.course_shares_check_total()
FROM PUBLIC, anon, authenticated;

COMMIT;
