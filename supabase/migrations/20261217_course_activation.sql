-- =====================================================================
-- 20261217_course_activation.sql
--
-- Theory courses, phase 4 (database part): selling courses from the
-- dashboard and paying the lecturers.
--
-- Decisions (2026-12-17, the owner):
--   * The platform commission is one percentage PER COURSE, set by the
--     owner together with the course price, its minimum and the
--     lecturer/partner shares (not from pricing_rules).
--   * Lecturers use the dashboard: they activate students for THEIR OWN
--     courses only, and only while the owner allows it (can_activate).
--     New lecturers start with activation switched off.
--   * Every admin allowed to activate may activate courses, inside the
--     admin's own stage/university limits (same rule as the banks).
--   * Only the owner and the admins sell bundles; a bundle price is split
--     over its courses by their list price (same rule as before).
--   * The floor of a course sale is its min_price; the course's discount
--     (offer_price) is only the suggested price.
--
-- How the money of one course sale is booked (same chain as the banks):
--   fee  = round(price * platform_fee_pct / 100)   -> activation_logs.platform_fee
--   net  = price - fee                               -> activation_logs.admin_earnings
--   net is split over course_revenue_shares        -> activation_contributor_earnings
--   (rounded per person, the person with the biggest share gets the
--   rounding rest, so the parts always add up to net).
--   The person who activated owes the fee to the platform
--   (dashboard_settle_platform_debt), partners are paid with
--   dashboard_settle_contributor, exactly as today.
--
-- ADDITIVE ONLY. No student answer, bank, clinical content, note,
-- subscription, price rule, activation log or earning is changed.
--   1. courses.platform_fee_pct (new, NULL = not priced yet),
--      activation_logs.course_ids/bundle_id/course_price/course_fee/
--      course_earnings (new, NULL on every old row),
--      activation_contributor_earnings.course_id (new, NULL on old rows),
--      activation_logs.course_type may now also be 'course'.
--   2. courses_protect_fields(): platform_fee_pct is owner-only too.
--   3. The one existing lecturer: can_activate switched off (owner turns
--      it on from the dashboard when wanted).
--   4. Internal helpers (not callable from the apps).
--   5. Owner tools: dashboard_set_lecturer, dashboard_set_course_pricing,
--      dashboard_set_course_status, dashboard_course_list.
--   6. Selling: dashboard_course_activation_options,
--      dashboard_activate_courses, dashboard_activate_bundle,
--      dashboard_bundle_list.
--   7. Earnings: dashboard_get_my_course_earnings (new),
--      dashboard_get_my_earnings (course title as the package name, no
--      student names for lecturers), dashboard_get_platform_debts (also
--      lists lecturers who activated).
--
-- Rollback: supabase/rollback/20261217_course_activation_ROLLBACK.sql
-- =====================================================================

BEGIN;

-- ---------------------------------------------------------------------
-- 1. Columns
-- ---------------------------------------------------------------------
ALTER TABLE public.courses ADD COLUMN IF NOT EXISTS platform_fee_pct numeric;
ALTER TABLE public.courses DROP CONSTRAINT IF EXISTS courses_platform_fee_valid;
ALTER TABLE public.courses ADD CONSTRAINT courses_platform_fee_valid
  CHECK (platform_fee_pct IS NULL OR (platform_fee_pct >= 0 AND platform_fee_pct <= 100));

ALTER TABLE public.activation_logs ADD COLUMN IF NOT EXISTS course_ids uuid[];
ALTER TABLE public.activation_logs ADD COLUMN IF NOT EXISTS bundle_id uuid
  REFERENCES public.course_bundles(id) ON DELETE RESTRICT;
ALTER TABLE public.activation_logs ADD COLUMN IF NOT EXISTS course_price numeric;
ALTER TABLE public.activation_logs ADD COLUMN IF NOT EXISTS course_fee numeric;
ALTER TABLE public.activation_logs ADD COLUMN IF NOT EXISTS course_earnings numeric;

ALTER TABLE public.activation_logs DROP CONSTRAINT IF EXISTS activation_logs_course_type_check;
ALTER TABLE public.activation_logs ADD CONSTRAINT activation_logs_course_type_check
  CHECK (course_type = ANY (ARRAY['theory'::text, 'clinical'::text, 'course'::text]));

-- RESTRICT: a course that was sold is archived, never deleted.
ALTER TABLE public.activation_contributor_earnings ADD COLUMN IF NOT EXISTS course_id uuid
  REFERENCES public.courses(id) ON DELETE RESTRICT;
CREATE INDEX IF NOT EXISTS activation_contributor_earnings_course_idx
  ON public.activation_contributor_earnings (course_id) WHERE course_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS activation_logs_bundle_idx
  ON public.activation_logs (bundle_id) WHERE bundle_id IS NOT NULL;

-- ---------------------------------------------------------------------
-- 2. Field protection (offers version + platform_fee_pct)
-- ---------------------------------------------------------------------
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

  IF NEW.lecturer_id      IS DISTINCT FROM OLD.lecturer_id
  OR NEW.list_price       IS DISTINCT FROM OLD.list_price
  OR NEW.min_price        IS DISTINCT FROM OLD.min_price
  OR NEW.platform_fee_pct IS DISTINCT FROM OLD.platform_fee_pct
  OR NEW.published_at     IS DISTINCT FROM OLD.published_at THEN
    RAISE EXCEPTION 'غير مصرح: المحاضر والسعر ونسبة المنصة وتاريخ النشر يحددها مالك المنصة فقط';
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

-- ---------------------------------------------------------------------
-- 3. Lecturers start with activation switched off
-- ---------------------------------------------------------------------
UPDATE public.users SET can_activate = false
 WHERE role = 'lecturer' AND can_activate;

-- ---------------------------------------------------------------------
-- 4. Internal helpers (no EXECUTE for the apps)
-- ---------------------------------------------------------------------

-- NULL = the course can be sold; otherwise the reason, in Arabic.
-- p_check_status false: only the price parts (used before publishing).
CREATE OR REPLACE FUNCTION public.course_sale_problem(p_course_id uuid, p_check_status boolean DEFAULT true)
 RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE
  c       record;
  v_count integer;
  v_total numeric;
BEGIN
  SELECT id, title, status, list_price, min_price, platform_fee_pct
    INTO c FROM courses WHERE id = p_course_id;
  IF NOT FOUND THEN
    RETURN 'الكورس غير موجود';
  END IF;
  IF p_check_status AND c.status <> 'published' THEN
    RETURN format('الكورس «%s» غير منشور', c.title);
  END IF;
  IF c.list_price IS NULL OR c.list_price <= 0 THEN
    RETURN format('الكورس «%s» ليس له سعر بعد', c.title);
  END IF;
  IF c.min_price IS NULL THEN
    RETURN format('الكورس «%s» ليس له حد أدنى بعد', c.title);
  END IF;
  IF c.platform_fee_pct IS NULL THEN
    RETURN format('لم تُحدَّد نسبة المنصة للكورس «%s»', c.title);
  END IF;
  SELECT count(*), sum(percentage) INTO v_count, v_total
    FROM course_revenue_shares WHERE course_id = p_course_id;
  IF v_count = 0 OR v_total IS DISTINCT FROM 100 THEN
    RETURN format('لم تُحدَّد نسب المحاضر والمساهمين للكورس «%s»', c.title);
  END IF;
  RETURN NULL;
END;
$function$;

-- The student already has this course for real (a paid subscription that
-- has not ended, or the whole university has it). A temporary
-- activation does not count: paying replaces it.
CREATE OR REPLACE FUNCTION public.student_has_course(p_user_id uuid, p_course_id uuid)
 RETURNS boolean LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  SELECT EXISTS (
           SELECT 1 FROM user_subscriptions us
           WHERE us.user_id = p_user_id
             AND us.course_id = p_course_id
             AND us.status = 'active'
             AND NOT COALESCE(us.is_temporary, false)
             AND (us.expires_at IS NULL OR us.expires_at > now()))
      OR EXISTS (
           SELECT 1
           FROM users u
           JOIN university_course_access ua ON btrim(ua.university) = btrim(u.university)
           JOIN courses c ON c.id = p_course_id
           WHERE u.id = p_user_id
             AND ua.status = 'active'
             AND (ua.expires_at IS NULL OR ua.expires_at > now())
             AND (ua.course_id = p_course_id
                  OR (ua.all_courses
                      AND (btrim(c.stage) = btrim(COALESCE(u.stage, ''))
                           OR EXISTS (SELECT 1 FROM course_stages cs
                                      WHERE cs.course_id = c.id
                                        AND btrim(cs.stage) = btrim(COALESCE(u.stage, '')))))));
$function$;

-- NULL = the caller may serve this student. Same limits as
-- dashboard_search_student for admins; the owner and lecturers have none.
CREATE OR REPLACE FUNCTION public.dashboard_student_scope_problem(p_caller_id uuid, p_student_id uuid)
 RETURNS text LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE
  v_role    text;
  v_univ    text;
  v_stage   text;
  v_allowed text[];
  s_univ    text;
  s_stage   text;
BEGIN
  SELECT role, btrim(COALESCE(university, '')), btrim(COALESCE(stage, '')),
         COALESCE(allowed_stages, '{}')
    INTO v_role, v_univ, v_stage, v_allowed
    FROM users WHERE id = p_caller_id;
  IF v_role IN ('owner', 'lecturer') THEN
    RETURN NULL;
  END IF;

  SELECT btrim(COALESCE(university, '')), btrim(COALESCE(stage, ''))
    INTO s_univ, s_stage
    FROM users WHERE id = p_student_id;

  IF v_univ <> '' AND v_univ <> s_univ THEN
    RETURN format('ليس لديك صلاحية على هذا الطالب — جامعته: %s', s_univ);
  END IF;
  IF array_length(v_allowed, 1) > 0 THEN
    IF NOT (s_stage = ANY (v_allowed)) THEN
      RETURN format('ليس لديك صلاحية على هذا الطالب — مرحلته: %s', s_stage);
    END IF;
  ELSIF v_stage <> '' AND v_stage <> s_stage THEN
    RETURN format('ليس لديك صلاحية على هذا الطالب — مرحلته: %s', s_stage);
  END IF;
  RETURN NULL;
END;
$function$;

-- Books one course sale of one activation: the partners' earnings rows.
-- Returns {fee, net}. Called only by the activation functions below.
CREATE OR REPLACE FUNCTION public.course_sale_book(p_log_id uuid, p_course_id uuid, p_price numeric)
 RETURNS numeric[] LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE
  v_pct  numeric;
  v_fee  numeric;
  v_net  numeric;
  v_left numeric;
  v_rows integer;
  v_i    integer := 0;
  v_amt  numeric;
  r      record;
BEGIN
  SELECT platform_fee_pct INTO v_pct FROM courses WHERE id = p_course_id;
  v_fee  := round(p_price * COALESCE(v_pct, 0) / 100.0, 0);
  v_net  := p_price - v_fee;
  v_left := v_net;

  IF v_net > 0 THEN
    SELECT count(*) INTO v_rows FROM course_revenue_shares WHERE course_id = p_course_id;
    -- Smallest share first, so the biggest share gets the rounding rest.
    FOR r IN
      SELECT s.email, s.percentage,
             COALESCE(s.user_id,
                      (SELECT u.id FROM users u WHERE lower(u.email) = s.email LIMIT 1)) AS uid,
             s.name
      FROM course_revenue_shares s
      WHERE s.course_id = p_course_id
      ORDER BY s.percentage ASC, s.email
    LOOP
      v_i := v_i + 1;
      IF v_i = v_rows THEN
        v_amt := v_left;
      ELSE
        v_amt := round(v_net * r.percentage / 100.0, 0);
      END IF;
      v_left := v_left - v_amt;

      INSERT INTO activation_contributor_earnings (
        activation_log_id, pricing_rule_id, course_type, course_id,
        contributor_name, contributor_email, contributor_user_id,
        percentage, amount, is_settled
      ) VALUES (
        p_log_id, NULL, 'course', p_course_id,
        COALESCE(r.name, (SELECT u.name FROM users u WHERE u.id = r.uid), r.email),
        r.email, r.uid,
        r.percentage, v_amt, false
      );
    END LOOP;
  END IF;

  RETURN ARRAY[v_fee, v_net];
END;
$function$;

-- One student's course subscription after a paid activation.
CREATE OR REPLACE FUNCTION public.course_subscription_put(
  p_student_id uuid, p_course_id uuid, p_expires timestamptz,
  p_by uuid, p_price numeric, p_bundle_id uuid)
 RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
BEGIN
  INSERT INTO user_subscriptions (
    user_id, course_id, status, expires_at, activated_by, price_paid,
    is_temporary, temp_activation_id, bundle_id
  ) VALUES (
    p_student_id, p_course_id, 'active', p_expires, p_by, p_price,
    false, NULL, p_bundle_id
  )
  ON CONFLICT ON CONSTRAINT uq_user_course DO UPDATE SET
    status             = 'active',
    expires_at         = EXCLUDED.expires_at,
    activated_by       = EXCLUDED.activated_by,
    price_paid         = EXCLUDED.price_paid,
    is_temporary       = false,
    temp_activation_id = NULL,
    bundle_id          = EXCLUDED.bundle_id;
END;
$function$;

REVOKE ALL ON FUNCTION public.course_sale_problem(uuid, boolean) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.student_has_course(uuid, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.dashboard_student_scope_problem(uuid, uuid) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.course_sale_book(uuid, uuid, numeric) FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.course_subscription_put(uuid, uuid, timestamptz, uuid, numeric, uuid) FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------------
-- 5. Owner tools
-- ---------------------------------------------------------------------

-- Make a student a lecturer (activation off), or a lecturer a student
-- again. Admins and the owner are never changed here. Courses keep
-- their lecturer; archiving them is a separate step.
CREATE OR REPLACE FUNCTION public.dashboard_set_lecturer(p_email text, p_is_lecturer boolean)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE
  u record;
BEGIN
  IF NOT public.is_owner() THEN
    RETURN jsonb_build_object('success', false, 'error', 'هذه الصلاحية لمالك المنصة فقط');
  END IF;

  SELECT id, name, email, role INTO u
    FROM users WHERE lower(btrim(email)) = lower(btrim(p_email));
  IF NOT FOUND THEN
    RETURN jsonb_build_object('success', false, 'error', 'لا يوجد حساب بهذا البريد. يجب أن يسجّل في التطبيق أولاً');
  END IF;

  IF p_is_lecturer THEN
    IF u.role = 'lecturer' THEN
      RETURN jsonb_build_object('success', true, 'id', u.id, 'name', u.name, 'unchanged', true);
    END IF;
    IF u.role IS DISTINCT FROM 'student' THEN
      RETURN jsonb_build_object('success', false, 'error', 'هذا الحساب مشرف أو مالك، ولا يتحوّل إلى محاضر من هنا');
    END IF;
    UPDATE users SET role = 'lecturer', can_activate = false, updated_at = now() WHERE id = u.id;
  ELSE
    IF u.role IS DISTINCT FROM 'lecturer' THEN
      RETURN jsonb_build_object('success', false, 'error', 'هذا الحساب ليس محاضراً');
    END IF;
    UPDATE users SET role = 'student', can_activate = false, updated_at = now() WHERE id = u.id;
  END IF;

  RETURN jsonb_build_object('success', true, 'id', u.id, 'name', u.name);
END;
$function$;

-- Price, minimum, platform percentage and partner shares of one course,
-- in one call. p_shares: [{"email": "...", "name": "...", "percentage": 75}, ...]
-- A discount that no longer fits the new price is removed (offer_removed).
-- Bundles that the new price breaks are listed (bundle_problems).
CREATE OR REPLACE FUNCTION public.dashboard_set_course_pricing(
  p_course_id        uuid,
  p_list_price       numeric,
  p_min_price        numeric,
  p_platform_fee_pct numeric,
  p_shares           jsonb
)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE
  c               record;
  v_count         integer;
  v_distinct      integer;
  v_total         numeric;
  v_offer_removed boolean := false;
  v_problems      jsonb;
BEGIN
  IF NOT public.is_owner() THEN
    RETURN jsonb_build_object('success', false, 'error', 'هذه الصلاحية لمالك المنصة فقط');
  END IF;

  SELECT id, offer_price INTO c FROM courses WHERE id = p_course_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('success', false, 'error', 'الكورس غير موجود');
  END IF;

  IF p_list_price IS NULL OR p_list_price <= 0 THEN
    RETURN jsonb_build_object('success', false, 'error', 'سعر الكورس يجب أن يكون أكبر من صفر');
  END IF;
  IF p_min_price IS NULL OR p_min_price < 0 OR p_min_price > p_list_price THEN
    RETURN jsonb_build_object('success', false, 'error', 'الحد الأدنى يجب أن يكون بين صفر وسعر الكورس');
  END IF;
  IF p_platform_fee_pct IS NULL OR p_platform_fee_pct < 0 OR p_platform_fee_pct > 100 THEN
    RETURN jsonb_build_object('success', false, 'error', 'نسبة المنصة يجب أن تكون بين 0 و100');
  END IF;

  IF p_shares IS NULL OR jsonb_typeof(p_shares) <> 'array' OR jsonb_array_length(p_shares) = 0 THEN
    RETURN jsonb_build_object('success', false, 'error', 'أضف المحاضر ونسبته على الأقل');
  END IF;
  SELECT count(*),
         count(DISTINCT lower(btrim(COALESCE(e->>'email', '')))),
         sum(COALESCE((e->>'percentage')::numeric, 0))
    INTO v_count, v_distinct, v_total
    FROM jsonb_array_elements(p_shares) e;
  IF EXISTS (SELECT 1 FROM jsonb_array_elements(p_shares) e
             WHERE btrim(COALESCE(e->>'email', '')) = ''
                OR COALESCE((e->>'percentage')::numeric, 0) <= 0) THEN
    RETURN jsonb_build_object('success', false, 'error', 'لكل شريك بريد ونسبة أكبر من صفر');
  END IF;
  IF v_distinct <> v_count THEN
    RETURN jsonb_build_object('success', false, 'error', 'نفس البريد مكرر في النسب');
  END IF;
  IF v_total <> 100 THEN
    RETURN jsonb_build_object('success', false, 'error', format('مجموع النسب يجب أن يكون 100%% (الحالي %s)', v_total));
  END IF;

  IF c.offer_price IS NOT NULL
     AND (c.offer_price >= p_list_price OR c.offer_price < p_min_price) THEN
    v_offer_removed := true;
  END IF;

  UPDATE courses
     SET list_price       = p_list_price,
         min_price        = p_min_price,
         platform_fee_pct = p_platform_fee_pct,
         offer_price      = CASE WHEN v_offer_removed THEN NULL ELSE offer_price END,
         offer_ends_at    = CASE WHEN v_offer_removed THEN NULL ELSE offer_ends_at END
   WHERE id = p_course_id;

  DELETE FROM course_revenue_shares WHERE course_id = p_course_id;
  INSERT INTO course_revenue_shares (course_id, email, user_id, name, percentage)
  SELECT p_course_id,
         lower(btrim(e->>'email')),
         (SELECT u.id FROM users u WHERE lower(u.email) = lower(btrim(e->>'email')) LIMIT 1),
         NULLIF(btrim(COALESCE(e->>'name', '')), ''),
         (e->>'percentage')::numeric
  FROM jsonb_array_elements(p_shares) e;
  SET CONSTRAINTS course_shares_total_100 IMMEDIATE;

  SELECT COALESCE(jsonb_agg(jsonb_build_object('id', b.id, 'title', b.title, 'problem', x.problem)), '[]'::jsonb)
    INTO v_problems
    FROM course_bundles b
    CROSS JOIN LATERAL (SELECT public.bundle_price_problem(b.id) AS problem) x
   WHERE b.status = 'published'
     AND EXISTS (SELECT 1 FROM course_bundle_items bi WHERE bi.bundle_id = b.id AND bi.course_id = p_course_id)
     AND x.problem IS NOT NULL;

  RETURN jsonb_build_object('success', true,
                            'offer_removed', v_offer_removed,
                            'bundle_problems', v_problems);
END;
$function$;

-- draft / pending_review / published / archived. Publishing needs the
-- price parts first (price, minimum, platform percentage, shares).
CREATE OR REPLACE FUNCTION public.dashboard_set_course_status(p_course_id uuid, p_status text)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE
  v_problem text;
BEGIN
  IF NOT public.is_owner() THEN
    RETURN jsonb_build_object('success', false, 'error', 'هذه الصلاحية لمالك المنصة فقط');
  END IF;
  IF p_status NOT IN ('draft', 'pending_review', 'published', 'archived') THEN
    RETURN jsonb_build_object('success', false, 'error', 'حالة غير معروفة');
  END IF;
  IF NOT EXISTS (SELECT 1 FROM courses WHERE id = p_course_id) THEN
    RETURN jsonb_build_object('success', false, 'error', 'الكورس غير موجود');
  END IF;

  IF p_status = 'published' THEN
    v_problem := public.course_sale_problem(p_course_id, false);
    IF v_problem IS NOT NULL THEN
      RETURN jsonb_build_object('success', false, 'error', v_problem || '. حدّد التسعير قبل النشر');
    END IF;
  END IF;

  UPDATE courses SET status = p_status WHERE id = p_course_id;
  RETURN jsonb_build_object('success', true, 'status', p_status);
END;
$function$;

-- All courses for the owner; published ones for admins (for discounts
-- and bundles). Shares only for the owner.
CREATE OR REPLACE FUNCTION public.dashboard_course_list()
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE
  v_owner boolean := public.is_owner();
  v_rows  jsonb;
BEGIN
  IF NOT public.is_admin_or_owner() THEN
    RAISE EXCEPTION 'غير مصرح';
  END IF;

  SELECT COALESCE(jsonb_agg(r ORDER BY (r->>'sort_status')::int, r->>'title'), '[]'::jsonb)
    INTO v_rows
  FROM (
    SELECT jsonb_build_object(
      'id', c.id,
      'title', c.title,
      'description', c.description,
      'status', c.status,
      'sort_status', CASE c.status WHEN 'pending_review' THEN 0 WHEN 'published' THEN 1
                                   WHEN 'draft' THEN 2 ELSE 3 END,
      'specialty', c.specialty,
      'stages', COALESCE((SELECT array_agg(cs.stage ORDER BY cs.stage) FROM course_stages cs
                          WHERE cs.course_id = c.id), ARRAY[c.stage]),
      'universities', (SELECT COALESCE(array_agg(cu.university ORDER BY cu.university), '{}')
                       FROM course_universities cu WHERE cu.course_id = c.id),
      'lecturer_id', c.lecturer_id,
      'lecturer_name', lu.name,
      'lecturer_email', CASE WHEN v_owner THEN lu.email END,
      'items_count', (SELECT count(*) FROM course_items i WHERE i.course_id = c.id),
      'list_price', c.list_price,
      'min_price', c.min_price,
      'offer_price', c.offer_price,
      'offer_ends_at', c.offer_ends_at,
      'platform_fee_pct', c.platform_fee_pct,
      'shares', CASE WHEN v_owner THEN
                  (SELECT COALESCE(jsonb_agg(jsonb_build_object(
                            'email', s.email, 'name', COALESCE(s.name, su.name),
                            'user_id', s.user_id, 'percentage', s.percentage)
                          ORDER BY s.percentage DESC, s.email), '[]'::jsonb)
                   FROM course_revenue_shares s LEFT JOIN users su ON su.id = s.user_id
                   WHERE s.course_id = c.id)
                END,
      'problem', public.course_sale_problem(c.id, false),
      'subscribers', (SELECT count(*) FROM user_subscriptions us
                      WHERE us.course_id = c.id AND us.status = 'active'
                        AND NOT COALESCE(us.is_temporary, false)
                        AND (us.expires_at IS NULL OR us.expires_at > now())),
      'sales_total', CASE WHEN v_owner THEN
                       (SELECT COALESCE(sum(us.price_paid), 0) FROM user_subscriptions us
                        WHERE us.course_id = c.id AND NOT COALESCE(us.is_temporary, false))
                     END,
      'created_at', c.created_at,
      'published_at', c.published_at,
      'updated_at', c.updated_at
    ) AS r
    FROM courses c
    LEFT JOIN users lu ON lu.id = c.lecturer_id
    WHERE v_owner OR c.status = 'published'
  ) t;

  RETURN v_rows;
END;
$function$;

-- ---------------------------------------------------------------------
-- 6. Selling
-- ---------------------------------------------------------------------

-- Find a student by e-mail and list what the caller can sell him:
-- courses (lecturers: only their own) and, for owner/admins, bundles.
CREATE OR REPLACE FUNCTION public.dashboard_course_activation_options(p_email text)
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE
  v_me      record;
  s         record;
  v_problem text;
  v_courses jsonb;
  v_bundles jsonb := '[]'::jsonb;
BEGIN
  SELECT id, role, COALESCE(can_activate, false) AS can_activate
    INTO v_me FROM users WHERE id = auth.uid();
  IF v_me.id IS NULL OR v_me.role NOT IN ('owner', 'admin', 'lecturer') THEN
    RAISE EXCEPTION 'غير مصرح';
  END IF;

  SELECT id, name, email,
         btrim(COALESCE(university, '')) AS university,
         btrim(COALESCE(stage, ''))      AS stage,
         status
    INTO s
    FROM users
   WHERE lower(btrim(email)) = lower(btrim(p_email)) AND role = 'student';
  IF NOT FOUND THEN
    RAISE EXCEPTION 'لا يوجد طالب بهذا البريد الإلكتروني';
  END IF;

  v_problem := public.dashboard_student_scope_problem(v_me.id, s.id);
  IF v_problem IS NOT NULL THEN
    RAISE EXCEPTION '%', v_problem;
  END IF;

  SELECT COALESCE(jsonb_agg(x ORDER BY (x->>'matches_student')::boolean DESC, x->>'title'), '[]'::jsonb)
    INTO v_courses
  FROM (
    SELECT jsonb_build_object(
      'id', c.id,
      'title', c.title,
      'status', c.status,
      'lecturer_name', lu.name,
      'stages', st.stages,
      'matches_student', (s.stage = ANY (st.stages)
                          AND EXISTS (SELECT 1 FROM course_universities cu
                                      WHERE cu.course_id = c.id
                                        AND btrim(cu.university) = s.university)),
      'list_price', c.list_price,
      'min_price', c.min_price,
      'offer_price', CASE WHEN c.offer_price IS NOT NULL
                           AND (c.offer_ends_at IS NULL OR c.offer_ends_at > now())
                          THEN c.offer_price END,
      'offer_ends_at', CASE WHEN c.offer_price IS NOT NULL
                             AND (c.offer_ends_at IS NULL OR c.offer_ends_at > now())
                            THEN c.offer_ends_at END,
      'platform_fee_pct', c.platform_fee_pct,
      'problem', public.course_sale_problem(c.id, true),
      'owned', public.student_has_course(s.id, c.id),
      'is_subscribed', COALESCE(sub.status = 'active' AND NOT COALESCE(sub.is_temporary, false)
                                AND (sub.expires_at IS NULL OR sub.expires_at > now()), false),
      'is_temporary', COALESCE(sub.status = 'active' AND COALESCE(sub.is_temporary, false)
                               AND sub.expires_at > now(), false),
      'expires_at', sub.expires_at,
      'bundle_id', sub.bundle_id
    ) AS x
    FROM courses c
    LEFT JOIN users lu ON lu.id = c.lecturer_id
    CROSS JOIN LATERAL (
      SELECT COALESCE((SELECT array_agg(btrim(cs.stage) ORDER BY cs.stage)
                       FROM course_stages cs WHERE cs.course_id = c.id),
                      ARRAY[btrim(c.stage)]) AS stages
    ) st
    LEFT JOIN LATERAL (
      SELECT us.status, us.is_temporary, us.expires_at, us.bundle_id
      FROM user_subscriptions us
      WHERE us.user_id = s.id AND us.course_id = c.id
      ORDER BY us.created_at DESC
      LIMIT 1
    ) sub ON true
    WHERE (c.status = 'published' OR sub.status IS NOT NULL)
      AND (v_me.role <> 'lecturer'
           OR c.lecturer_id = v_me.id
           OR EXISTS (SELECT 1 FROM course_members m
                      WHERE m.course_id = c.id AND m.user_id = v_me.id))
  ) t;

  IF v_me.role IN ('owner', 'admin') THEN
    SELECT COALESCE(jsonb_agg(bx ORDER BY bx->>'created_at' DESC), '[]'::jsonb)
      INTO v_bundles
    FROM (
      SELECT jsonb_build_object(
        'id', b.id,
        'title', b.title,
        'price', b.price,
        'created_at', b.created_at,
        'courses', k.courses,
        'list_total', k.list_total,
        'owned_count', k.owned_count,
        'my_price', CASE WHEN k.list_total > 0
                         THEN round(b.price * (k.list_total - k.owned_list) / k.list_total) END,
        'problem', COALESCE(public.bundle_price_problem(b.id), k.course_problem)
      ) AS bx
      FROM course_bundles b
      CROSS JOIN LATERAL (
        SELECT jsonb_agg(jsonb_build_object(
                 'id', c.id, 'title', c.title, 'list_price', c.list_price,
                 'owned', o.owned) ORDER BY bi.order_index)              AS courses,
               sum(c.list_price)                                          AS list_total,
               count(*) FILTER (WHERE o.owned)                            AS owned_count,
               COALESCE(sum(c.list_price) FILTER (WHERE o.owned), 0)      AS owned_list,
               (array_agg(public.course_sale_problem(c.id, true))
                  FILTER (WHERE NOT o.owned
                            AND public.course_sale_problem(c.id, true) IS NOT NULL))[1]
                                                                          AS course_problem
        FROM course_bundle_items bi
        JOIN courses c ON c.id = bi.course_id
        CROSS JOIN LATERAL (SELECT public.student_has_course(s.id, c.id) AS owned) o
        WHERE bi.bundle_id = b.id
      ) k
      WHERE b.status = 'published'
    ) t;
  END IF;

  RETURN jsonb_build_object(
    'student', jsonb_build_object(
      'id', s.id, 'name', s.name, 'email', s.email,
      'university', s.university, 'stage', s.stage, 'status', s.status),
    'caller_role', v_me.role,
    'can_activate', (v_me.role = 'owner' OR v_me.can_activate),
    'courses', v_courses,
    'bundles', v_bundles
  );
END;
$function$;

-- Sell one or more courses to a student, each at its own price
-- (p_prices[i] is the price of p_course_ids[i], never under its minimum).
CREATE OR REPLACE FUNCTION public.dashboard_activate_courses(
  p_student_id      uuid,
  p_course_ids      uuid[],
  p_prices          numeric[],
  p_duration_months integer DEFAULT 12,
  p_notes           text DEFAULT NULL
)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE
  v_me      record;
  v_problem text;
  v_n       integer;
  i         integer;
  c         record;
  v_total   numeric := 0;
  v_min     numeric := 0;
  v_fee     numeric := 0;
  v_net     numeric := 0;
  v_split   numeric[];
  v_expires timestamptz;
  v_log     uuid;
BEGIN
  SELECT id, role, COALESCE(can_activate, false) AS can_activate
    INTO v_me FROM users WHERE id = auth.uid();
  IF v_me.id IS NULL OR v_me.role NOT IN ('owner', 'admin', 'lecturer') THEN
    RETURN jsonb_build_object('success', false, 'error', 'غير مصرّح لك بتفعيل الكورسات');
  END IF;
  IF v_me.role <> 'owner' AND NOT v_me.can_activate THEN
    RETURN jsonb_build_object('success', false, 'error', 'تم إيقاف صلاحية التفعيل لحسابك من قبل إدارة المنصة');
  END IF;

  -- One activation at a time per student.
  PERFORM 1 FROM users WHERE id = p_student_id AND role = 'student' FOR UPDATE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('success', false, 'error', 'لم يتم العثور على حساب الطالب');
  END IF;
  v_problem := public.dashboard_student_scope_problem(v_me.id, p_student_id);
  IF v_problem IS NOT NULL THEN
    RETURN jsonb_build_object('success', false, 'error', v_problem);
  END IF;

  v_n := COALESCE(array_length(p_course_ids, 1), 0);
  IF v_n = 0 THEN
    RETURN jsonb_build_object('success', false, 'error', 'اختر كورساً واحداً على الأقل');
  END IF;
  IF COALESCE(array_length(p_prices, 1), 0) <> v_n THEN
    RETURN jsonb_build_object('success', false, 'error', 'عدد الأسعار لا يطابق عدد الكورسات');
  END IF;
  IF (SELECT count(DISTINCT x) FROM unnest(p_course_ids) x) <> v_n THEN
    RETURN jsonb_build_object('success', false, 'error', 'نفس الكورس مكرر في القائمة');
  END IF;
  IF p_duration_months IS NULL OR p_duration_months < 1 OR p_duration_months > 24 THEN
    RETURN jsonb_build_object('success', false, 'error', 'مدة الاشتراك يجب أن تكون بين 1 و24 شهراً');
  END IF;

  FOR i IN 1..v_n LOOP
    SELECT id, title, min_price, lecturer_id INTO c FROM courses WHERE id = p_course_ids[i];
    IF NOT FOUND THEN
      RETURN jsonb_build_object('success', false, 'error', 'أحد الكورسات غير موجود');
    END IF;
    IF v_me.role = 'lecturer'
       AND c.lecturer_id IS DISTINCT FROM v_me.id
       AND NOT EXISTS (SELECT 1 FROM course_members m
                       WHERE m.course_id = c.id AND m.user_id = v_me.id) THEN
      RETURN jsonb_build_object('success', false, 'error', format('الكورس «%s» ليس من كورساتك', c.title));
    END IF;
    v_problem := public.course_sale_problem(c.id, true);
    IF v_problem IS NOT NULL THEN
      RETURN jsonb_build_object('success', false, 'error', v_problem);
    END IF;
    IF public.student_has_course(p_student_id, c.id) THEN
      RETURN jsonb_build_object('success', false, 'error', format('الطالب مشترك أصلاً في «%s»', c.title));
    END IF;
    IF p_prices[i] IS NULL OR p_prices[i] < c.min_price THEN
      RETURN jsonb_build_object('success', false, 'error',
        format('سعر «%s» (%s) أقل من حده الأدنى (%s)', c.title, COALESCE(p_prices[i], 0), c.min_price));
    END IF;
    v_total := v_total + p_prices[i];
    v_min   := v_min + c.min_price;
  END LOOP;

  v_expires := now() + make_interval(months => p_duration_months);

  INSERT INTO activation_logs (
    student_id, activated_by, theory_ids, clinical_ids, course_ids, bundle_id,
    price_charged, min_required, expires_at, notes,
    platform_fee, admin_earnings, course_type,
    course_price, course_fee, course_earnings, is_settled
  ) VALUES (
    p_student_id, v_me.id, NULL, NULL, p_course_ids, NULL,
    v_total, v_min, v_expires, p_notes,
    0, 0, 'course',
    v_total, 0, 0, false
  ) RETURNING id INTO v_log;

  FOR i IN 1..v_n LOOP
    v_split := public.course_sale_book(v_log, p_course_ids[i], p_prices[i]);
    v_fee := v_fee + v_split[1];
    v_net := v_net + v_split[2];
    PERFORM public.course_subscription_put(p_student_id, p_course_ids[i], v_expires,
                                           v_me.id, p_prices[i], NULL);
  END LOOP;

  UPDATE activation_logs
     SET platform_fee = v_fee, admin_earnings = v_net,
         course_fee = v_fee, course_earnings = v_net
   WHERE id = v_log;

  UPDATE users SET status = 'active' WHERE id = p_student_id;

  RETURN jsonb_build_object(
    'success',        true,
    'log_id',         v_log,
    'expires_at',     v_expires,
    'total_price',    v_total,
    'total_fee',      v_fee,
    'total_earnings', v_net
  );
END;
$function$;

-- Sell a published bundle. A student who already has some of its
-- courses gets only the others, at my_price (bundle price minus the
-- owned courses' shares). p_price NULL = my_price; never less.
CREATE OR REPLACE FUNCTION public.dashboard_activate_bundle(
  p_student_id      uuid,
  p_bundle_id       uuid,
  p_price           numeric DEFAULT NULL,
  p_duration_months integer DEFAULT 12,
  p_notes           text DEFAULT NULL
)
 RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE
  v_me        record;
  b           record;
  v_problem   text;
  v_ids       uuid[];
  v_lists     numeric[];
  v_n         integer;
  v_list_all  numeric;
  v_list_miss numeric;
  v_my_price  numeric;
  v_price     numeric;
  v_left      numeric;
  v_part      numeric;
  v_fee       numeric := 0;
  v_net       numeric := 0;
  v_split     numeric[];
  v_expires   timestamptz;
  v_log       uuid;
  i           integer;
BEGIN
  SELECT id, role, COALESCE(can_activate, false) AS can_activate
    INTO v_me FROM users WHERE id = auth.uid();
  IF v_me.id IS NULL OR v_me.role NOT IN ('owner', 'admin') THEN
    RETURN jsonb_build_object('success', false, 'error', 'بيع الحزم للمالك والمشرفين فقط');
  END IF;
  IF v_me.role <> 'owner' AND NOT v_me.can_activate THEN
    RETURN jsonb_build_object('success', false, 'error', 'تم إيقاف صلاحية التفعيل لحسابك من قبل إدارة المنصة');
  END IF;

  PERFORM 1 FROM users WHERE id = p_student_id AND role = 'student' FOR UPDATE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('success', false, 'error', 'لم يتم العثور على حساب الطالب');
  END IF;
  v_problem := public.dashboard_student_scope_problem(v_me.id, p_student_id);
  IF v_problem IS NOT NULL THEN
    RETURN jsonb_build_object('success', false, 'error', v_problem);
  END IF;
  IF p_duration_months IS NULL OR p_duration_months < 1 OR p_duration_months > 24 THEN
    RETURN jsonb_build_object('success', false, 'error', 'مدة الاشتراك يجب أن تكون بين 1 و24 شهراً');
  END IF;

  SELECT id, title, price, status INTO b FROM course_bundles WHERE id = p_bundle_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('success', false, 'error', 'الحزمة غير موجودة');
  END IF;
  IF b.status <> 'published' THEN
    RETURN jsonb_build_object('success', false, 'error', 'الحزمة غير منشورة');
  END IF;
  v_problem := public.bundle_price_problem(b.id);
  IF v_problem IS NOT NULL THEN
    RETURN jsonb_build_object('success', false, 'error', v_problem);
  END IF;
  IF EXISTS (SELECT 1 FROM course_bundle_items bi JOIN courses c ON c.id = bi.course_id
             WHERE bi.bundle_id = b.id AND c.status <> 'published') THEN
    RETURN jsonb_build_object('success', false, 'error', 'أحد كورسات الحزمة غير منشور');
  END IF;

  SELECT sum(c.list_price) INTO v_list_all
    FROM course_bundle_items bi JOIN courses c ON c.id = bi.course_id
   WHERE bi.bundle_id = b.id;

  -- The courses the student still needs, in the bundle's order.
  SELECT array_agg(c.id ORDER BY bi.order_index), array_agg(c.list_price ORDER BY bi.order_index)
    INTO v_ids, v_lists
    FROM course_bundle_items bi JOIN courses c ON c.id = bi.course_id
   WHERE bi.bundle_id = b.id
     AND NOT public.student_has_course(p_student_id, c.id);
  v_n := COALESCE(array_length(v_ids, 1), 0);
  IF v_n = 0 THEN
    RETURN jsonb_build_object('success', false, 'error', 'الطالب يملك كل كورسات هذه الحزمة');
  END IF;

  FOR i IN 1..v_n LOOP
    v_problem := public.course_sale_problem(v_ids[i], true);
    IF v_problem IS NOT NULL THEN
      RETURN jsonb_build_object('success', false, 'error', v_problem);
    END IF;
  END LOOP;

  SELECT sum(x) INTO v_list_miss FROM unnest(v_lists) x;
  v_my_price := round(b.price * v_list_miss / v_list_all);
  v_price := COALESCE(p_price, v_my_price);
  IF v_price < v_my_price THEN
    RETURN jsonb_build_object('success', false, 'error',
      format('سعر الحزمة لهذا الطالب لا يقل عن %s', v_my_price));
  END IF;

  v_expires := now() + make_interval(months => p_duration_months);

  INSERT INTO activation_logs (
    student_id, activated_by, theory_ids, clinical_ids, course_ids, bundle_id,
    price_charged, min_required, expires_at, notes,
    platform_fee, admin_earnings, course_type,
    course_price, course_fee, course_earnings, is_settled
  ) VALUES (
    p_student_id, v_me.id, NULL, NULL, v_ids, b.id,
    v_price, v_my_price, v_expires, p_notes,
    0, 0, 'course',
    v_price, 0, 0, false
  ) RETURNING id INTO v_log;

  -- Each course's part of the price by its list price; the last course
  -- gets the rounding rest so the parts add up to the price.
  v_left := v_price;
  FOR i IN 1..v_n LOOP
    IF i = v_n THEN
      v_part := v_left;
    ELSE
      v_part := round(v_price * v_lists[i] / v_list_miss, 0);
    END IF;
    v_left := v_left - v_part;

    v_split := public.course_sale_book(v_log, v_ids[i], v_part);
    v_fee := v_fee + v_split[1];
    v_net := v_net + v_split[2];
    PERFORM public.course_subscription_put(p_student_id, v_ids[i], v_expires,
                                           v_me.id, v_part, b.id);
  END LOOP;

  UPDATE activation_logs
     SET platform_fee = v_fee, admin_earnings = v_net,
         course_fee = v_fee, course_earnings = v_net
   WHERE id = v_log;

  UPDATE users SET status = 'active' WHERE id = p_student_id;

  RETURN jsonb_build_object(
    'success',        true,
    'log_id',         v_log,
    'expires_at',     v_expires,
    'course_ids',     to_jsonb(v_ids),
    'total_price',    v_price,
    'total_fee',      v_fee,
    'total_earnings', v_net
  );
END;
$function$;

-- Every bundle with its courses and whether it can be sold (problem).
CREATE OR REPLACE FUNCTION public.dashboard_bundle_list()
 RETURNS jsonb LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
DECLARE
  v_rows jsonb;
BEGIN
  IF NOT public.is_admin_or_owner() THEN
    RAISE EXCEPTION 'غير مصرح';
  END IF;

  SELECT COALESCE(jsonb_agg(bx ORDER BY bx->>'created_at' DESC), '[]'::jsonb)
    INTO v_rows
  FROM (
    SELECT jsonb_build_object(
      'id', b.id,
      'title', b.title,
      'description', b.description,
      'price', b.price,
      'status', b.status,
      'created_at', b.created_at,
      'courses', COALESCE(k.courses, '[]'::jsonb),
      'list_total', k.list_total,
      'problem', public.bundle_price_problem(b.id),
      'sales', (SELECT count(*) FROM activation_logs al WHERE al.bundle_id = b.id)
    ) AS bx
    FROM course_bundles b
    LEFT JOIN LATERAL (
      SELECT jsonb_agg(jsonb_build_object(
               'id', c.id, 'title', c.title, 'status', c.status,
               'list_price', c.list_price, 'min_price', c.min_price)
             ORDER BY bi.order_index) AS courses,
             sum(c.list_price) AS list_total
      FROM course_bundle_items bi JOIN courses c ON c.id = bi.course_id
      WHERE bi.bundle_id = b.id
    ) k ON true
  ) t;

  RETURN v_rows;
END;
$function$;

-- ---------------------------------------------------------------------
-- 7. Earnings
-- ---------------------------------------------------------------------

-- The caller's money per course: as a partner of the course, and (for
-- the course's lecturer) how many students have it now.
CREATE OR REPLACE FUNCTION public.dashboard_get_my_course_earnings()
 RETURNS TABLE(course_id uuid, title text, status text, is_my_course boolean,
               sales_count bigint, total_earned numeric, unsettled_amount numeric,
               settled_amount numeric, active_students bigint)
 LANGUAGE sql STABLE SECURITY DEFINER SET search_path TO 'public'
AS $function$
  WITH me AS (
    SELECT u.id, lower(u.email) AS email FROM users u WHERE u.id = auth.uid()
  ),
  mine AS (
    SELECT ce.course_id, ce.activation_log_id, ce.amount, ce.is_settled
    FROM activation_contributor_earnings ce, me
    WHERE ce.course_id IS NOT NULL
      AND (ce.contributor_user_id = me.id OR ce.contributor_email = me.email)
  ),
  courses_of_me AS (
    SELECT c.id FROM courses c, me
    WHERE c.lecturer_id = me.id
       OR EXISTS (SELECT 1 FROM course_members m WHERE m.course_id = c.id AND m.user_id = me.id)
    UNION
    SELECT DISTINCT m.course_id FROM mine m
  )
  SELECT c.id,
         c.title,
         c.status,
         (c.lecturer_id = (SELECT id FROM me)
          OR EXISTS (SELECT 1 FROM course_members m
                     WHERE m.course_id = c.id AND m.user_id = (SELECT id FROM me))),
         (SELECT count(DISTINCT x.activation_log_id) FROM mine x WHERE x.course_id = c.id),
         COALESCE((SELECT sum(x.amount) FROM mine x WHERE x.course_id = c.id), 0),
         COALESCE((SELECT sum(x.amount) FROM mine x WHERE x.course_id = c.id AND NOT x.is_settled), 0),
         COALESCE((SELECT sum(x.amount) FROM mine x WHERE x.course_id = c.id AND x.is_settled), 0),
         CASE WHEN c.lecturer_id = (SELECT id FROM me)
                OR EXISTS (SELECT 1 FROM course_members m
                           WHERE m.course_id = c.id AND m.user_id = (SELECT id FROM me))
              THEN (SELECT count(*) FROM user_subscriptions us
                    WHERE us.course_id = c.id AND us.status = 'active'
                      AND NOT COALESCE(us.is_temporary, false)
                      AND (us.expires_at IS NULL OR us.expires_at > now()))
         END
  FROM courses c
  WHERE c.id IN (SELECT id FROM courses_of_me)
  ORDER BY c.title;
$function$;

-- Same result as before, plus: course sales show the course title as the
-- package name, course_id/course_title in the list, and lecturers do not
-- see student names.
CREATE OR REPLACE FUNCTION public.dashboard_get_my_earnings()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_user_id     UUID := auth.uid();
  v_user_email  TEXT;
  v_user_role   TEXT;
  v_contrib_unsettled NUMERIC := 0;
  v_contrib_settled   NUMERIC := 0;
  v_contrib_total     NUMERIC := 0;
  v_platform_debt     NUMERIC := 0;
  v_unsettled_collected NUMERIC := 0;
  v_total_collected   NUMERIC := 0;
  v_recent            JSONB;
BEGIN
  SELECT LOWER(email), role INTO v_user_email, v_user_role FROM public.users WHERE id = v_user_id;

  -- أرباحه كمساهم في الباقات والكورسات
  SELECT
    COALESCE(SUM(amount) FILTER (WHERE is_settled = false), 0),
    COALESCE(SUM(amount) FILTER (WHERE is_settled = true), 0),
    COALESCE(SUM(amount), 0)
  INTO v_contrib_unsettled, v_contrib_settled, v_contrib_total
  FROM public.activation_contributor_earnings
  WHERE contributor_user_id = v_user_id OR contributor_email = v_user_email;

  -- ذمة المنصة وما تم قبضه كمشرف مفعّل
  SELECT
    COALESCE(SUM(platform_fee) FILTER (WHERE is_settled = false), 0),
    COALESCE(SUM(price_charged) FILTER (WHERE is_settled = false), 0),
    COALESCE(SUM(price_charged), 0)
  INTO v_platform_debt, v_unsettled_collected, v_total_collected
  FROM public.activation_logs
  WHERE activated_by = v_user_id;

  -- آخر 15 عملية مساهمة
  SELECT jsonb_agg(r) INTO v_recent FROM (
    SELECT
      ce.id,
      ce.course_type,
      ce.percentage,
      ce.amount,
      ce.is_settled,
      ce.created_at,
      CASE WHEN v_user_role = 'lecturer' THEN NULL ELSE u.name END AS student_name,
      COALESCE(pr.label, c.title) AS package_label,
      ce.course_id,
      c.title AS course_title
    FROM public.activation_contributor_earnings ce
    JOIN public.activation_logs al ON al.id = ce.activation_log_id
    JOIN public.users u ON u.id = al.student_id
    LEFT JOIN public.pricing_rules pr ON pr.id = ce.pricing_rule_id
    LEFT JOIN public.courses c ON c.id = ce.course_id
    WHERE ce.contributor_user_id = v_user_id OR ce.contributor_email = v_user_email
    ORDER BY ce.created_at DESC
    LIMIT 15
  ) r;

  RETURN jsonb_build_object(
    'contributor_unsettled', v_contrib_unsettled,
    'contributor_settled',   v_contrib_settled,
    'contributor_total',     v_contrib_total,
    'platform_debt',         v_platform_debt,
    'unsettled_collected',   v_unsettled_collected,
    'total_collected',       v_total_collected,
    'recent_earnings',       COALESCE(v_recent, '[]'::jsonb)
  );
END;
$function$;

-- Same as before, plus lecturers who activated students.
CREATE OR REPLACE FUNCTION public.dashboard_get_platform_debts()
 RETURNS TABLE(admin_id uuid, admin_name text, admin_email text, admin_role text, admin_scope text, total_collected numeric, unsettled_collected numeric, total_platform_fee numeric, unsettled_platform_fee numeric, unsettled_activations_count bigint, last_settlement timestamp with time zone)
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  SELECT
    u.id                                              AS admin_id,
    u.name                                            AS admin_name,
    u.email                                           AS admin_email,
    u.role                                            AS admin_role,
    COALESCE(u.admin_scope, 'both')                   AS admin_scope,
    COALESCE(SUM(al.price_charged), 0)                AS total_collected,
    COALESCE(SUM(al.price_charged) FILTER (WHERE al.is_settled = false), 0) AS unsettled_collected,
    COALESCE(SUM(al.platform_fee), 0)                 AS total_platform_fee,
    COALESCE(SUM(al.platform_fee) FILTER (WHERE al.is_settled = false), 0) AS unsettled_platform_fee,
    COUNT(al.id) FILTER (WHERE al.is_settled = false) AS unsettled_activations_count,
    (SELECT MAX(s.created_at)
       FROM public.admin_settlements s
      WHERE s.admin_id = u.id AND s.settlement_type = 'platform_debt') AS last_settlement
  FROM public.users u
  LEFT JOIN public.activation_logs al ON al.activated_by = u.id
  WHERE (u.role IN ('admin', 'owner')
         OR (u.role = 'lecturer'
             AND EXISTS (SELECT 1 FROM public.activation_logs x WHERE x.activated_by = u.id)))
    AND public.is_owner()
  GROUP BY u.id, u.name, u.email, u.role, u.admin_scope
  ORDER BY unsettled_platform_fee DESC, total_collected DESC;
$function$;

-- ---------------------------------------------------------------------
-- Grants
-- ---------------------------------------------------------------------
REVOKE ALL ON FUNCTION public.dashboard_set_lecturer(text, boolean) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.dashboard_set_course_pricing(uuid, numeric, numeric, numeric, jsonb) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.dashboard_set_course_status(uuid, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.dashboard_course_list() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.dashboard_course_activation_options(text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.dashboard_activate_courses(uuid, uuid[], numeric[], integer, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.dashboard_activate_bundle(uuid, uuid, numeric, integer, text) FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.dashboard_bundle_list() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.dashboard_get_my_course_earnings() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.dashboard_get_my_earnings() FROM PUBLIC, anon;
REVOKE ALL ON FUNCTION public.dashboard_get_platform_debts() FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.dashboard_set_lecturer(text, boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.dashboard_set_course_pricing(uuid, numeric, numeric, numeric, jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.dashboard_set_course_status(uuid, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.dashboard_course_list() TO authenticated;
GRANT EXECUTE ON FUNCTION public.dashboard_course_activation_options(text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.dashboard_activate_courses(uuid, uuid[], numeric[], integer, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.dashboard_activate_bundle(uuid, uuid, numeric, integer, text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.dashboard_bundle_list() TO authenticated;
GRANT EXECUTE ON FUNCTION public.dashboard_get_my_course_earnings() TO authenticated;
GRANT EXECUTE ON FUNCTION public.dashboard_get_my_earnings() TO authenticated;
GRANT EXECUTE ON FUNCTION public.dashboard_get_platform_debts() TO authenticated;

COMMIT;
