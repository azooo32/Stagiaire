-- =====================================================================
-- ROLLBACK of 20261217_course_activation.sql
--
-- Refuses to run once a course was sold (activation logs of type
-- 'course' or course earnings exist): those are money records and must
-- not lose their course link. Undo the sales by hand first if really
-- needed.
--
-- Not undone: the lecturers' can_activate switch (stays as it is now).
-- =====================================================================

BEGIN;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM public.activation_logs WHERE course_type = 'course' OR course_ids IS NOT NULL)
  OR EXISTS (SELECT 1 FROM public.activation_contributor_earnings WHERE course_id IS NOT NULL) THEN
    RAISE EXCEPTION 'Course sales exist: rollback refused (money records would lose their course).';
  END IF;
END $$;

DROP FUNCTION IF EXISTS public.dashboard_set_lecturer(text, boolean);
DROP FUNCTION IF EXISTS public.dashboard_set_course_pricing(uuid, numeric, numeric, numeric, jsonb);
DROP FUNCTION IF EXISTS public.dashboard_set_course_status(uuid, text);
DROP FUNCTION IF EXISTS public.dashboard_course_list();
DROP FUNCTION IF EXISTS public.dashboard_course_activation_options(text);
DROP FUNCTION IF EXISTS public.dashboard_activate_courses(uuid, uuid[], numeric[], integer, text);
DROP FUNCTION IF EXISTS public.dashboard_activate_bundle(uuid, uuid, numeric, integer, text);
DROP FUNCTION IF EXISTS public.dashboard_bundle_list();
DROP FUNCTION IF EXISTS public.dashboard_get_my_course_earnings();
DROP FUNCTION IF EXISTS public.course_subscription_put(uuid, uuid, timestamptz, uuid, numeric, uuid);
DROP FUNCTION IF EXISTS public.course_sale_book(uuid, uuid, numeric);
DROP FUNCTION IF EXISTS public.dashboard_student_scope_problem(uuid, uuid);
DROP FUNCTION IF EXISTS public.student_has_course(uuid, uuid);
DROP FUNCTION IF EXISTS public.course_sale_problem(uuid, boolean);

-- courses_protect_fields: the 20261216_course_offers version.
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

-- dashboard_get_my_earnings: the version before 2026-12-17.
CREATE OR REPLACE FUNCTION public.dashboard_get_my_earnings()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
DECLARE
  v_user_id     UUID := auth.uid();
  v_user_email  TEXT;
  v_contrib_unsettled NUMERIC := 0;
  v_contrib_settled   NUMERIC := 0;
  v_contrib_total     NUMERIC := 0;
  v_platform_debt     NUMERIC := 0;
  v_unsettled_collected NUMERIC := 0;
  v_total_collected   NUMERIC := 0;
  v_recent            JSONB;
BEGIN
  SELECT LOWER(email) INTO v_user_email FROM public.users WHERE id = v_user_id;

  SELECT
    COALESCE(SUM(amount) FILTER (WHERE is_settled = false), 0),
    COALESCE(SUM(amount) FILTER (WHERE is_settled = true), 0),
    COALESCE(SUM(amount), 0)
  INTO v_contrib_unsettled, v_contrib_settled, v_contrib_total
  FROM public.activation_contributor_earnings
  WHERE contributor_user_id = v_user_id OR contributor_email = v_user_email;

  SELECT
    COALESCE(SUM(platform_fee) FILTER (WHERE is_settled = false), 0),
    COALESCE(SUM(price_charged) FILTER (WHERE is_settled = false), 0),
    COALESCE(SUM(price_charged), 0)
  INTO v_platform_debt, v_unsettled_collected, v_total_collected
  FROM public.activation_logs
  WHERE activated_by = v_user_id;

  SELECT jsonb_agg(r) INTO v_recent FROM (
    SELECT
      ce.id,
      ce.course_type,
      ce.percentage,
      ce.amount,
      ce.is_settled,
      ce.created_at,
      u.name AS student_name,
      pr.label AS package_label
    FROM public.activation_contributor_earnings ce
    JOIN public.activation_logs al ON al.id = ce.activation_log_id
    JOIN public.users u ON u.id = al.student_id
    LEFT JOIN public.pricing_rules pr ON pr.id = ce.pricing_rule_id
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

-- dashboard_get_platform_debts: the version before 2026-12-17.
CREATE OR REPLACE FUNCTION public.dashboard_get_platform_debts()
 RETURNS TABLE(admin_id uuid, admin_name text, admin_email text, admin_role text, admin_scope text, total_collected numeric, unsettled_collected numeric, total_platform_fee numeric, unsettled_platform_fee numeric, unsettled_activations_count bigint, last_settlement timestamp with time zone)
 LANGUAGE sql
 SECURITY DEFINER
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
  WHERE u.role IN ('admin', 'owner')
    AND public.is_owner()
  GROUP BY u.id, u.name, u.email, u.role, u.admin_scope
  ORDER BY unsettled_platform_fee DESC, total_collected DESC;
$function$;

-- Columns
DROP INDEX IF EXISTS public.activation_contributor_earnings_course_idx;
DROP INDEX IF EXISTS public.activation_logs_bundle_idx;
ALTER TABLE public.activation_contributor_earnings DROP COLUMN IF EXISTS course_id;

ALTER TABLE public.activation_logs DROP CONSTRAINT IF EXISTS activation_logs_course_type_check;
ALTER TABLE public.activation_logs ADD CONSTRAINT activation_logs_course_type_check
  CHECK (course_type = ANY (ARRAY['theory'::text, 'clinical'::text]));
ALTER TABLE public.activation_logs DROP COLUMN IF EXISTS course_earnings;
ALTER TABLE public.activation_logs DROP COLUMN IF EXISTS course_fee;
ALTER TABLE public.activation_logs DROP COLUMN IF EXISTS course_price;
ALTER TABLE public.activation_logs DROP COLUMN IF EXISTS bundle_id;
ALTER TABLE public.activation_logs DROP COLUMN IF EXISTS course_ids;

ALTER TABLE public.courses DROP CONSTRAINT IF EXISTS courses_platform_fee_valid;
ALTER TABLE public.courses DROP COLUMN IF EXISTS platform_fee_pct;

COMMIT;
