-- =====================================================================
-- 20261216_course_offers.sql
--
-- Theory courses: a discount ("خصم") on one course.
--
-- Decisions (2026-12-16):
--   * The owner and the admins set a course's discount; lecturers do not.
--     The course's own price (list_price, min_price) stays owner-only.
--   * The discounted price can never go under the course's min_price, so
--     the lecturer's share stays protected, and must be below list_price.
--   * Optional end date: after it the course is back to its own price
--     (nothing to switch off by hand).
--   * Bundles keep using list_price (their split is unchanged).
--
-- ADDITIVE ONLY. No student answer, bank, clinical content, note,
-- subscription or existing course value is changed.
--   1. courses.offer_price, courses.offer_ends_at: new nullable columns
--      (NULL on every existing row = no discount).
--   2. courses_offer_valid: the discount is below the price and not under
--      the minimum.
--   3. courses_protect_fields(): same as before, plus lecturers may not
--      change the discount.
--   4. set_course_offer(): the way the owner and admins set or remove a
--      discount (admins cannot update courses directly).
--
-- Rollback: supabase/rollback/20261216_course_offers_ROLLBACK.sql
-- =====================================================================

BEGIN;

-- 1. Columns ----------------------------------------------------------
ALTER TABLE public.courses ADD COLUMN IF NOT EXISTS offer_price numeric;
ALTER TABLE public.courses ADD COLUMN IF NOT EXISTS offer_ends_at timestamptz;

-- 2. A valid discount -------------------------------------------------
ALTER TABLE public.courses DROP CONSTRAINT IF EXISTS courses_offer_valid;
ALTER TABLE public.courses ADD CONSTRAINT courses_offer_valid CHECK (
  offer_price IS NULL OR (
    offer_price >= 0
    AND list_price IS NOT NULL
    AND offer_price < list_price
    AND (min_price IS NULL OR offer_price >= min_price)));

-- 3. Field protection (phase 1 body + the discount rule) ---------------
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

  -- The discount: the owner and the admins only (through set_course_offer).
  IF (NEW.offer_price   IS DISTINCT FROM OLD.offer_price
   OR NEW.offer_ends_at IS DISTINCT FROM OLD.offer_ends_at)
     AND NOT public.is_admin_or_owner() THEN
    RAISE EXCEPTION 'غير مصرح: خصم الكورس يحدده المالك والمشرفون فقط';
  END IF;

  IF NEW.status IS DISTINCT FROM OLD.status AND NOT (
       (OLD.status = 'draft'          AND NEW.status = 'pending_review')
    OR (OLD.status = 'pending_review' AND NEW.status = 'draft')) THEN
    RAISE EXCEPTION 'غير مصرح: نشر الكورس أو أرشفته لمالك المنصة فقط';
  END IF;

  RETURN NEW;
END;
$function$;

-- 4. Set / remove a discount -------------------------------------------
-- p_offer_price NULL removes the discount. p_ends_at NULL = no end date.
CREATE OR REPLACE FUNCTION public.set_course_offer(
  p_course_id   uuid,
  p_offer_price numeric,
  p_ends_at     timestamptz DEFAULT NULL
)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE
  v_list numeric;
  v_min  numeric;
BEGIN
  IF NOT public.is_admin_or_owner() THEN
    RAISE EXCEPTION 'غير مصرح: خصم الكورس يحدده المالك والمشرفون فقط';
  END IF;

  SELECT c.list_price, c.min_price INTO v_list, v_min
  FROM courses c WHERE c.id = p_course_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'الكورس غير موجود';
  END IF;

  IF p_offer_price IS NULL THEN
    UPDATE courses SET offer_price = NULL, offer_ends_at = NULL
     WHERE id = p_course_id;
    RETURN;
  END IF;

  IF v_list IS NULL OR v_list <= 0 THEN
    RAISE EXCEPTION 'حدّد سعر الكورس أولاً';
  END IF;
  IF p_offer_price >= v_list THEN
    RAISE EXCEPTION 'السعر بعد الخصم يجب أن يكون أقل من سعر الكورس (%)', v_list;
  END IF;
  IF p_offer_price < 0 OR (v_min IS NOT NULL AND p_offer_price < v_min) THEN
    RAISE EXCEPTION 'السعر بعد الخصم أقل من الحد الأدنى للكورس (%)', COALESCE(v_min, 0);
  END IF;
  IF p_ends_at IS NOT NULL AND p_ends_at <= now() THEN
    RAISE EXCEPTION 'تاريخ انتهاء الخصم يجب أن يكون في المستقبل';
  END IF;

  UPDATE courses
     SET offer_price = p_offer_price, offer_ends_at = p_ends_at
   WHERE id = p_course_id;
END;
$function$;
REVOKE ALL ON FUNCTION public.set_course_offer(uuid, numeric, timestamptz) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_course_offer(uuid, numeric, timestamptz) TO authenticated;

COMMIT;
