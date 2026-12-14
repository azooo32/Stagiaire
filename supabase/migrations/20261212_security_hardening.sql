-- =====================================================================
-- 20261212_security_hardening.sql
--
-- Closes the holes found in the 2026-12-12 audit. Changes functions,
-- one trigger and function grants only. No table, column, row or RLS
-- policy is changed.
--
-- Undo: supabase/rollback/20261212_security_hardening_ROLLBACK.sql
--
-- Part 1  is_owner() / is_admin_or_owner() returned TRUE for everyone.
-- Part 2  protect_user_fields() never protected anything.
-- Part 3  Finance functions had no caller check.
-- Part 4  Helper functions let a caller act on another user.
-- Part 5  SECURITY DEFINER functions were callable without login.
-- =====================================================================


-- ---------------------------------------------------------------------
-- Part 1: is_owner() and is_admin_or_owner()
--
-- Both are SECURITY DEFINER and owned by postgres, so inside them
-- current_user is always 'postgres'. The old test
--   current_user IN ('postgres', 'supabase_admin', 'service_role')
-- was therefore true for every caller, and every policy that relies on
-- these functions let any logged-in user through (read all users, update
-- or delete any user, manage pricing tiers).
--
-- session_user is not changed by SECURITY DEFINER. For API traffic it is
-- 'authenticator'; it is 'postgres' or 'supabase_admin' only for a direct
-- database login (SQL Editor, migrations, cron).
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.is_owner()
 RETURNS boolean
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
    SELECT (
        -- Direct database login with no API token.
        (session_user IN ('postgres', 'supabase_admin')
            AND auth.uid() IS NULL
            AND COALESCE(auth.role(), '') NOT IN ('anon', 'authenticated'))
        -- Server-side service key.
        OR COALESCE(auth.role(), '') = 'service_role'
        -- Logged-in platform owner.
        OR EXISTS (
            SELECT 1 FROM users
            WHERE id = auth.uid() AND role = 'owner'
        )
    );
$function$;

CREATE OR REPLACE FUNCTION public.is_admin_or_owner()
 RETURNS boolean
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
    SELECT (
        public.is_owner()
        OR EXISTS (
            SELECT 1 FROM users
            WHERE id = auth.uid() AND role IN ('admin', 'owner')
        )
    );
$function$;


-- ---------------------------------------------------------------------
-- Part 2: protect_user_fields()
--
-- The old version returned early for every caller (same current_user
-- bug), so a student could set role = 'owner' on their own row.
--
-- Rules for anyone who is not the owner:
--   role, email, admin_scope, can_activate, allowed_stages: owner only.
--   status: admins and the owner.
--   university: can be filled once while empty, then owner only.
--
-- When a user updates their OWN row, a protected field keeps its old
-- value instead of raising. The apps send role/status/email as fixed
-- values in their sign-up upsert, and that upsert must keep working.
-- A change to ANOTHER user's protected field raises, as before.
--
-- The function now also runs BEFORE INSERT, so a client cannot create
-- its own row with a role or status of its choosing.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.protect_user_fields()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
    v_self boolean;
BEGIN
    -- Owner, service key and direct database logins may change anything.
    IF public.is_owner() THEN
        RETURN NEW;
    END IF;

    IF TG_OP = 'INSERT' THEN
        NEW.role   := 'student';
        NEW.status := 'inactive';
        NEW.email  := COALESCE(NULLIF(auth.jwt() ->> 'email', ''), NEW.email);
        RETURN NEW;
    END IF;

    v_self := (auth.uid() IS NOT NULL AND auth.uid() = OLD.id);

    IF NEW.role IS DISTINCT FROM OLD.role THEN
        IF v_self THEN
            NEW.role := OLD.role;
        ELSE
            RAISE EXCEPTION 'غير مصرح: تعديل رتب المشرفين وصلاحية الأدمن مخصصة لمالك المنصة (Owner) فقط';
        END IF;
    END IF;

    IF NEW.email IS DISTINCT FROM OLD.email THEN
        IF v_self THEN
            NEW.email := OLD.email;
        ELSE
            RAISE EXCEPTION 'غير مصرح: تعديل البريد الإلكتروني مخصص للمالك فقط';
        END IF;
    END IF;

    IF NEW.admin_scope IS DISTINCT FROM OLD.admin_scope
       OR NEW.can_activate IS DISTINCT FROM OLD.can_activate
       OR NEW.allowed_stages IS DISTINCT FROM OLD.allowed_stages THEN
        IF v_self THEN
            NEW.admin_scope    := OLD.admin_scope;
            NEW.can_activate   := OLD.can_activate;
            NEW.allowed_stages := OLD.allowed_stages;
        ELSE
            RAISE EXCEPTION 'غير مصرح: تعديل صلاحيات المشرف مخصص لمالك المنصة فقط';
        END IF;
    END IF;

    IF NEW.status IS DISTINCT FROM OLD.status AND NOT public.is_admin() THEN
        IF v_self THEN
            NEW.status := OLD.status;
        ELSE
            RAISE EXCEPTION 'غير مصرح: ليس لديك صلاحية تعديل حالة المستخدم';
        END IF;
    END IF;

    -- University: owner only, except that an empty value can be filled once.
    -- The app relies on this raising (it shows the change as failed).
    IF COALESCE(BTRIM(NEW.university), '') IS DISTINCT FROM COALESCE(BTRIM(OLD.university), '')
       AND COALESCE(BTRIM(OLD.university), '') <> '' THEN
        RAISE EXCEPTION 'غير مصرح: تعديل الجامعة مخصص لمالك المنصة فقط';
    END IF;

    RETURN NEW;
END;
$function$;

DROP TRIGGER IF EXISTS trigger_protect_user_fields_insert ON public.users;
CREATE TRIGGER trigger_protect_user_fields_insert
    BEFORE INSERT ON public.users
    FOR EACH ROW EXECUTE FUNCTION public.protect_user_fields();


-- ---------------------------------------------------------------------
-- Part 3: finance functions return rows to the owner only.
-- The dashboard calls them from the owner-only settlements screen.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.dashboard_get_admin_balances()
 RETURNS TABLE(admin_id uuid, admin_name character varying, admin_email character varying, admin_role character varying, admin_scope text, total_earned numeric, total_platform numeric, unsettled_amount numeric, unsettled_count bigint, theory_activations bigint, clinical_activations bigint, last_settlement timestamp with time zone)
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
    COALESCE(SUM(al.price_charged), 0)                AS total_earned,
    COALESCE(SUM(al.platform_fee), 0)                 AS total_platform,
    COALESCE(SUM(al.platform_fee) FILTER (WHERE al.is_settled = false), 0) AS unsettled_amount,
    COUNT(al.id) FILTER (WHERE al.is_settled = false) AS unsettled_count,
    COUNT(al.id) FILTER (WHERE al.course_type = 'theory')   AS theory_activations,
    COUNT(al.id) FILTER (WHERE al.course_type = 'clinical') AS clinical_activations,
    MAX(s.created_at)                                 AS last_settlement
  FROM public.users u
  LEFT JOIN public.activation_logs al ON al.activated_by = u.id
  LEFT JOIN public.admin_settlements s ON s.admin_id = u.id
  WHERE u.role IN ('admin', 'owner')
    AND public.is_owner()
  GROUP BY u.id, u.name, u.email, u.role, u.admin_scope
  ORDER BY unsettled_amount DESC;
$function$;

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

CREATE OR REPLACE FUNCTION public.dashboard_get_contributor_balances()
 RETURNS TABLE(contributor_email text, contributor_name text, contributor_user_id uuid, total_earned numeric, unsettled_amount numeric, settled_amount numeric, activations_count bigint, last_settlement timestamp with time zone)
 LANGUAGE sql
 SECURITY DEFINER
AS $function$
  SELECT
    ce.contributor_email,
    MAX(COALESCE(u.name, ce.contributor_name, ce.contributor_email))        AS contributor_name,
    (array_agg(ce.contributor_user_id) FILTER (WHERE ce.contributor_user_id IS NOT NULL))[1] AS contributor_user_id,
    COALESCE(SUM(ce.amount), 0)                                             AS total_earned,
    COALESCE(SUM(ce.amount) FILTER (WHERE ce.is_settled = false), 0)        AS unsettled_amount,
    COALESCE(SUM(ce.amount) FILTER (WHERE ce.is_settled = true), 0)         AS settled_amount,
    COUNT(ce.id)                                                            AS activations_count,
    MAX(ce.settled_at)                                                      AS last_settlement
  FROM public.activation_contributor_earnings ce
  LEFT JOIN public.users u ON u.id = ce.contributor_user_id OR LOWER(u.email) = ce.contributor_email
  WHERE public.is_owner()
  GROUP BY ce.contributor_email
  ORDER BY unsettled_amount DESC, total_earned DESC;
$function$;


-- ---------------------------------------------------------------------
-- Part 4: helpers that acted on any user id passed in.
-- Now: the caller's own id, or an admin/owner.
-- ---------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.update_leaderboard_visibility(p_user_id uuid, p_is_visible boolean)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
BEGIN
    IF auth.uid() IS DISTINCT FROM p_user_id AND NOT public.is_admin_or_owner() THEN
        RETURN false;
    END IF;

    -- التحقق من وجود السجل
    IF NOT EXISTS (SELECT 1 FROM leaderboard WHERE user_id = p_user_id) THEN
        RETURN false;
    END IF;

    -- تحديث إعدادات الخصوصية
    UPDATE leaderboard
    SET is_visible = p_is_visible,
        updated_at = NOW()
    WHERE user_id = p_user_id;

    RETURN true;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_user_progress(user_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
    IF auth.uid() IS DISTINCT FROM user_id AND NOT public.is_admin_or_owner() THEN
        RAISE EXCEPTION 'not allowed';
    END IF;

    -- إنشاء سجل في user_progress
    INSERT INTO user_progress (user_id)
    VALUES (user_id)
    ON CONFLICT (user_id) DO NOTHING;

    -- إنشاء سجل في leaderboard مع تحديد الجدول بوضوح
    INSERT INTO leaderboard (user_id, user_name, user_university, user_stage)
    SELECT
        u.id,
        COALESCE(u.name, ''),
        COALESCE(u.university, ''),
        COALESCE(u.stage, '')
    FROM public.users u
    WHERE u.id = user_id
    ON CONFLICT (user_id) DO UPDATE SET
        user_name = EXCLUDED.user_name,
        user_university = EXCLUDED.user_university,
        user_stage = EXCLUDED.user_stage,
        updated_at = now();

    RAISE NOTICE 'تم إنشاء user_progress و leaderboard للمستخدم: %', user_id;
END;
$function$;

CREATE OR REPLACE FUNCTION public.create_user_safely(user_id uuid, user_email text, user_name text, user_university text, user_stage text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
    result jsonb := '{}';
    user_exists boolean := false;
BEGIN
    IF auth.uid() IS DISTINCT FROM user_id AND NOT public.is_admin_or_owner() THEN
        RETURN jsonb_build_object(
            'success', false,
            'error', 'not allowed',
            'error_code', '42501'
        );
    END IF;

    -- التحقق من وجود المستخدم
    SELECT EXISTS(SELECT 1 FROM users WHERE id = user_id OR email = user_email) INTO user_exists;

    IF user_exists THEN
        -- تحديث المستخدم الموجود
        UPDATE users
        SET
            name = user_name,
            university = user_university,
            stage = user_stage,
            status = 'active',
            updated_at = now()
        WHERE id = user_id OR email = user_email;

        result := jsonb_build_object(
            'success', true,
            'action', 'updated',
            'user_id', user_id,
            'message', 'تم تحديث بيانات المستخدم'
        );
    ELSE
        -- إنشاء مستخدم جديد
        INSERT INTO users (id, email, name, university, stage, role, status, created_at, updated_at)
        VALUES (user_id, user_email, user_name, user_university, user_stage, 'student', 'active', now(), now());

        result := jsonb_build_object(
            'success', true,
            'action', 'created',
            'user_id', user_id,
            'message', 'تم إنشاء المستخدم بنجاح'
        );
    END IF;

    -- إنشاء user_progress إذا لم يكن موجوداً
    INSERT INTO user_progress (user_id, created_at, updated_at)
    VALUES (user_id, now(), now())
    ON CONFLICT (user_id) DO NOTHING;

    -- إنشاء leaderboard entry إذا لم يكن موجوداً
    INSERT INTO leaderboard (user_id, user_name, user_university, user_stage, created_at, updated_at)
    VALUES (user_id, user_name, user_university, user_stage, now(), now())
    ON CONFLICT (user_id) DO UPDATE SET
        user_name = EXCLUDED.user_name,
        user_university = EXCLUDED.user_university,
        user_stage = EXCLUDED.user_stage,
        updated_at = now();

    RETURN result;

EXCEPTION
    WHEN OTHERS THEN
        RETURN jsonb_build_object(
            'success', false,
            'error', SQLERRM,
            'error_code', SQLSTATE
        );
END;
$function$;


-- ---------------------------------------------------------------------
-- Part 5: no SECURITY DEFINER function is callable without login.
--
-- Logged-in users and the service key keep exactly the access they had.
-- Triggers are not affected: Postgres does not check EXECUTE when a
-- trigger fires.
-- ---------------------------------------------------------------------
DO $do$
DECLARE
    r record;
BEGIN
    FOR r IN
        SELECT p.oid::regprocedure AS sig,
               has_function_privilege('authenticated', p.oid, 'EXECUTE') AS auth_had,
               has_function_privilege('service_role',  p.oid, 'EXECUTE') AS service_had
        FROM pg_proc p
        JOIN pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'public' AND p.prosecdef
    LOOP
        EXECUTE format('REVOKE EXECUTE ON FUNCTION %s FROM PUBLIC, anon', r.sig);
        IF r.auth_had THEN
            EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', r.sig);
        END IF;
        IF r.service_had THEN
            EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO service_role', r.sig);
        END IF;
    END LOOP;
END
$do$;

-- Test helper that inserts and deletes a user row: owner's SQL Editor only.
REVOKE EXECUTE ON FUNCTION public.test_triggers_safely() FROM PUBLIC, anon, authenticated;
