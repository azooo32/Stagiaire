-- =====================================================================
-- 20261216_course_bundles.sql
--
-- Theory courses: bundles ("الحزم"). Several courses sold at one price.
-- A bundle is only a way to show and sell courses: activating it (phase 4,
-- dashboard) gives the student ORDINARY course subscriptions, one per
-- course, so his course pages do not change at all.
--
-- Decisions (2026-12-16):
--   * Courses only (no banks / clinical inside a bundle for now).
--   * Admins and the owner create and edit bundles; lecturers do not.
--   * Price rule that protects lecturers: the bundle price is split over
--     its courses by each course's list price, and no course's share may
--     fall under that course's min_price.
--   * A student who already has some of the courses pays the bundle price
--     minus THOSE courses' shares (same split), to the whole dinar. Every
--     other course keeps exactly its full-bundle share, so the price rule
--     still holds. No time condition (all subscriptions end with the
--     study year).
--
-- ADDITIVE ONLY. No student answer, bank, clinical content, note, course or
-- subscription row is changed.
--   1. course_bundles, course_bundle_items: new tables.
--   2. user_subscriptions.bundle_id: new nullable column (NULL on every
--      existing row) recording that a course subscription came from a
--      bundle, for the earnings split and for cancelling a bundle sale.
--   3. bundle_price_problem(): the price rule (internal, not callable by
--      app users: it would show course minimum prices).
--   4. dashboard_save_bundle(), dashboard_delete_bundle(): the only way to
--      write bundles (admins and the owner).
--   5. explore_bundle_cards(): published bundles for the explore tab, with
--      the caller's own price (my_price). A bundle shows only while ALL its
--      courses are published, visible to the caller, and the price rule
--      still holds (a later course price change that breaks it hides the
--      bundle instead of selling it).
--
-- Safe to run again (every step checks what already exists).
--
-- Rollback: supabase/rollback/20261216_course_bundles_ROLLBACK.sql
-- =====================================================================

BEGIN;

-- 1. Tables ------------------------------------------------------------

CREATE TABLE IF NOT EXISTS public.course_bundles (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  title       text NOT NULL CHECK (btrim(title) <> ''),
  description text,
  price       numeric NOT NULL CHECK (price > 0),
  status      text NOT NULL DEFAULT 'draft'
              CHECK (status IN ('draft', 'published', 'archived')),
  created_by  uuid REFERENCES public.users(id) ON DELETE SET NULL,
  created_at  timestamptz NOT NULL DEFAULT timezone('utc'::text, now()),
  updated_at  timestamptz NOT NULL DEFAULT timezone('utc'::text, now())
);

CREATE TABLE IF NOT EXISTS public.course_bundle_items (
  bundle_id   uuid NOT NULL REFERENCES public.course_bundles(id) ON DELETE CASCADE,
  course_id   uuid NOT NULL REFERENCES public.courses(id) ON DELETE CASCADE,
  order_index integer NOT NULL DEFAULT 0,
  PRIMARY KEY (bundle_id, course_id)
);
CREATE INDEX IF NOT EXISTS course_bundle_items_course_idx
  ON public.course_bundle_items (course_id);

DROP TRIGGER IF EXISTS set_course_bundles_updated_at ON public.course_bundles;
CREATE TRIGGER set_course_bundles_updated_at
  BEFORE UPDATE ON public.course_bundles
  FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

-- 2. Where a course subscription came from ------------------------------
-- RESTRICT: a bundle that was sold is archived, never deleted.
ALTER TABLE public.user_subscriptions
  ADD COLUMN IF NOT EXISTS bundle_id uuid
  REFERENCES public.course_bundles(id) ON DELETE RESTRICT;
ALTER TABLE public.user_subscriptions DROP CONSTRAINT IF EXISTS chk_bundle_needs_course;
ALTER TABLE public.user_subscriptions ADD CONSTRAINT chk_bundle_needs_course
  CHECK (bundle_id IS NULL OR course_id IS NOT NULL);
CREATE INDEX IF NOT EXISTS user_subscriptions_bundle_idx
  ON public.user_subscriptions (bundle_id) WHERE bundle_id IS NOT NULL;

-- 3. Price rule ----------------------------------------------------------
-- NULL = the bundle may be sold at its price; otherwise the reason, in
-- Arabic, for the dashboard. Each course's share = bundle price * its list
-- price / sum of the list prices.
CREATE OR REPLACE FUNCTION public.bundle_price_problem(p_bundle_id uuid)
 RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE
  v_price numeric;
  v_total numeric;
  v_count integer;
  v_row   record;
  v_share numeric;
BEGIN
  SELECT b.price INTO v_price FROM course_bundles b WHERE b.id = p_bundle_id;
  IF v_price IS NULL THEN
    RETURN 'الحزمة غير موجودة';
  END IF;

  SELECT count(*) INTO v_count
  FROM course_bundle_items bi WHERE bi.bundle_id = p_bundle_id;
  IF v_count < 2 THEN
    RETURN 'الحزمة تحتاج كورسين على الأقل';
  END IF;

  FOR v_row IN
    SELECT c.title, c.list_price
    FROM course_bundle_items bi JOIN courses c ON c.id = bi.course_id
    WHERE bi.bundle_id = p_bundle_id
  LOOP
    IF v_row.list_price IS NULL OR v_row.list_price <= 0 THEN
      RETURN format('الكورس «%s» ليس له سعر، فلا يمكن تقسيم سعر الحزمة عليه', v_row.title);
    END IF;
  END LOOP;

  SELECT sum(c.list_price) INTO v_total
  FROM course_bundle_items bi JOIN courses c ON c.id = bi.course_id
  WHERE bi.bundle_id = p_bundle_id;
  IF v_price > v_total THEN
    RETURN format('سعر الحزمة (%s) أعلى من مجموع أسعار كورساتها (%s)', v_price, v_total);
  END IF;

  FOR v_row IN
    SELECT c.title, c.list_price, c.min_price
    FROM course_bundle_items bi JOIN courses c ON c.id = bi.course_id
    WHERE bi.bundle_id = p_bundle_id
  LOOP
    v_share := v_price * v_row.list_price / v_total;
    IF v_row.min_price IS NOT NULL AND v_share < v_row.min_price THEN
      RETURN format('حصة الكورس «%s» من سعر الحزمة (%s) أقل من حده الأدنى (%s). ارفع سعر الحزمة.',
                    v_row.title, round(v_share), v_row.min_price);
    END IF;
  END LOOP;

  RETURN NULL;
END;
$function$;
-- Internal only: called by the functions below (they run as their owner).
REVOKE ALL ON FUNCTION public.bundle_price_problem(uuid) FROM PUBLIC, anon, authenticated;

-- 4. Writing bundles (admins and the owner only) -------------------------

-- Creates (p_bundle_id NULL) or replaces a bundle and its course list in
-- one step. A published bundle needs 2+ courses, all published, and must
-- pass the price rule. Returns the bundle id.
CREATE OR REPLACE FUNCTION public.dashboard_save_bundle(
  p_bundle_id   uuid,
  p_title       text,
  p_description text,
  p_price       numeric,
  p_course_ids  uuid[],
  p_status      text DEFAULT 'draft'
)
 RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE
  v_id      uuid;
  v_wanted  integer;
  v_added   integer;
  v_problem text;
BEGIN
  IF NOT public.is_admin_or_owner() THEN
    RAISE EXCEPTION 'غير مصرح: الحزم يديرها المشرفون فقط';
  END IF;
  IF p_status NOT IN ('draft', 'published', 'archived') THEN
    RAISE EXCEPTION 'حالة غير معروفة: %', p_status;
  END IF;

  IF p_bundle_id IS NULL THEN
    INSERT INTO course_bundles (title, description, price, status, created_by)
    VALUES (btrim(p_title), NULLIF(btrim(COALESCE(p_description, '')), ''),
            p_price, p_status, auth.uid())
    RETURNING id INTO v_id;
  ELSE
    UPDATE course_bundles
       SET title       = btrim(p_title),
           description = NULLIF(btrim(COALESCE(p_description, '')), ''),
           price       = p_price,
           status      = p_status
     WHERE id = p_bundle_id
    RETURNING id INTO v_id;
    IF v_id IS NULL THEN
      RAISE EXCEPTION 'الحزمة غير موجودة';
    END IF;
  END IF;

  -- The course list, in the given order, each course once.
  DELETE FROM course_bundle_items WHERE bundle_id = v_id;
  SELECT count(DISTINCT x) INTO v_wanted FROM unnest(COALESCE(p_course_ids, '{}')) AS x;
  INSERT INTO course_bundle_items (bundle_id, course_id, order_index)
  SELECT v_id, d.id, (row_number() OVER (ORDER BY d.ord) - 1)::integer
  FROM (
    SELECT DISTINCT ON (x.id) x.id, x.ord
    FROM unnest(COALESCE(p_course_ids, '{}')) WITH ORDINALITY AS x(id, ord)
    ORDER BY x.id, x.ord
  ) d
  JOIN courses c ON c.id = d.id;
  GET DIAGNOSTICS v_added = ROW_COUNT;
  IF v_added <> v_wanted THEN
    RAISE EXCEPTION 'أحد الكورسات المختارة غير موجود';
  END IF;

  IF p_status = 'published' THEN
    IF EXISTS (SELECT 1
               FROM course_bundle_items bi JOIN courses c ON c.id = bi.course_id
               WHERE bi.bundle_id = v_id AND c.status <> 'published') THEN
      RAISE EXCEPTION 'لا تُنشر الحزمة إلا إذا كانت كل كورساتها منشورة';
    END IF;
    v_problem := public.bundle_price_problem(v_id);
    IF v_problem IS NOT NULL THEN
      RAISE EXCEPTION '%', v_problem;
    END IF;
  END IF;

  RETURN v_id;
END;
$function$;
REVOKE ALL ON FUNCTION public.dashboard_save_bundle(uuid, text, text, numeric, uuid[], text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.dashboard_save_bundle(uuid, text, text, numeric, uuid[], text) TO authenticated;

-- Deletes a bundle that was never sold. A sold bundle is archived instead
-- (dashboard_save_bundle with p_status 'archived').
CREATE OR REPLACE FUNCTION public.dashboard_delete_bundle(p_bundle_id uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
BEGIN
  IF NOT public.is_admin_or_owner() THEN
    RAISE EXCEPTION 'غير مصرح: الحزم يديرها المشرفون فقط';
  END IF;
  IF EXISTS (SELECT 1 FROM user_subscriptions WHERE bundle_id = p_bundle_id) THEN
    RAISE EXCEPTION 'هذه الحزمة بيعت لطلاب، فلا تُحذف. أرشفها بدلاً من ذلك.';
  END IF;
  DELETE FROM course_bundles WHERE id = p_bundle_id;
END;
$function$;
REVOKE ALL ON FUNCTION public.dashboard_delete_bundle(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.dashboard_delete_bundle(uuid) TO authenticated;

-- Reading: published bundles for every signed-in user, all for admins.
-- No write grants: writes go through the two functions above.
ALTER TABLE public.course_bundles      ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.course_bundle_items ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.course_bundles, public.course_bundle_items FROM anon, authenticated;
GRANT SELECT ON public.course_bundles, public.course_bundle_items TO authenticated;

DROP POLICY IF EXISTS "Published bundles readable" ON public.course_bundles;
CREATE POLICY "Published bundles readable"
  ON public.course_bundles FOR SELECT TO authenticated
  USING (status = 'published' OR public.is_admin_or_owner());

DROP POLICY IF EXISTS "Bundle courses readable with the bundle" ON public.course_bundle_items;
CREATE POLICY "Bundle courses readable with the bundle"
  ON public.course_bundle_items FOR SELECT TO authenticated
  USING (EXISTS (SELECT 1 FROM course_bundles b
                 WHERE b.id = bundle_id
                   AND (b.status = 'published' OR public.is_admin_or_owner())));

-- 5. Explore cards -------------------------------------------------------
-- One row per bundle on sale: its courses in order, the sum of their list
-- prices (for "بدل" and the saving), how many of them the caller can
-- already open, and the caller's price: the bundle price minus the shares
-- of the courses he already has (0 when he has them all).
-- DROP first: the result columns may differ from an earlier run of this file.
DROP FUNCTION IF EXISTS public.explore_bundle_cards();
CREATE FUNCTION public.explore_bundle_cards()
 RETURNS TABLE (
   bundle_id   uuid,
   title       text,
   description text,
   price       numeric,
   course_ids  uuid[],
   list_total  numeric,
   owned_count integer,
   my_price    numeric
 )
 LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  WITH cards AS (
    SELECT b.id,
           b.title,
           b.description,
           b.price,
           b.created_at,
           array_agg(bi.course_id ORDER BY bi.order_index)          AS course_ids,
           sum(c.list_price)                                         AS list_total,
           count(*) FILTER (WHERE a.owned)                           AS owned_count,
           COALESCE(sum(c.list_price) FILTER (WHERE a.owned), 0)     AS owned_list
    FROM course_bundles b
    JOIN course_bundle_items bi ON bi.bundle_id = b.id
    JOIN courses c ON c.id = bi.course_id
    CROSS JOIN LATERAL (SELECT public.has_course_access(c.id) AS owned) a
    WHERE b.status = 'published'
      AND auth.uid() IS NOT NULL
    GROUP BY b.id, b.title, b.description, b.price, b.created_at
    HAVING count(*) >= 2
       AND bool_and(c.status = 'published' AND public.can_view_course(c.id))
       AND public.bundle_price_problem(b.id) IS NULL
  )
  SELECT k.id,
         k.title,
         k.description,
         k.price,
         k.course_ids,
         k.list_total,
         k.owned_count::integer,
         round(k.price * (k.list_total - k.owned_list) / k.list_total)
  FROM cards k
  ORDER BY k.created_at DESC;
$function$;
REVOKE ALL ON FUNCTION public.explore_bundle_cards() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.explore_bundle_cards() TO authenticated;

COMMIT;
