-- =====================================================================
-- 20261212_security_hardening_ROLLBACK.sql
--
-- Undoes supabase/migrations/20261212_security_hardening.sql.
-- Restores every function body and every EXECUTE grant exactly as
-- they were read from the database on 2026-12-12, before the change.
--
-- WARNING: running this re-opens the holes the migration closed.
-- Run it only if the migration broke something, and only until fixed.
-- =====================================================================

DROP TRIGGER IF EXISTS trigger_protect_user_fields_insert ON public.users;

-- Original function bodies.
CREATE OR REPLACE FUNCTION public.is_owner()
 RETURNS boolean
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
    SELECT (
        current_user IN ('postgres', 'supabase_admin', 'service_role')
        OR (NULLIF(current_setting('request.jwt.claim.role', true), '') = 'service_role')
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
        current_user IN ('postgres', 'supabase_admin', 'service_role')
        OR (NULLIF(current_setting('request.jwt.claim.role', true), '') = 'service_role')
        OR EXISTS (
            SELECT 1 FROM users 
            WHERE id = auth.uid() AND role IN ('admin', 'owner')
        )
    );
$function$;

CREATE OR REPLACE FUNCTION public.protect_user_fields()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
    IF auth.uid() IS NULL
       OR current_user IN ('postgres', 'supabase_admin', 'service_role')
       OR (NULLIF(current_setting('request.jwt.claim.role', true), '') = 'service_role') THEN
        RETURN NEW;
    END IF;

    IF NEW.role IS DISTINCT FROM OLD.role THEN
        IF NOT is_owner() THEN
            RAISE EXCEPTION 'غير مصرح: تعديل رتب المشرفين وصلاحية الأدمن مخصصة لمالك المنصة (Owner) فقط';
        END IF;
    END IF;

    IF NEW.status IS DISTINCT FROM OLD.status THEN
        IF NOT is_admin_or_owner() THEN
            RAISE EXCEPTION 'غير مصرح: ليس لديك صلاحية تعديل حالة المستخدم';
        END IF;
    END IF;

    IF NEW.email IS DISTINCT FROM OLD.email THEN
        IF NOT is_owner() THEN
            RAISE EXCEPTION 'غير مصرح: تعديل البريد الإلكتروني مخصص للمالك فقط';
        END IF;
    END IF;

    -- [تغيير الجامعة university]: مسموح فقط للمالك، ومن لوحة التحكم فقط
    -- استثناء: إذا كانت الجامعة فارغة يُسمح للطالب بتعبئتها مرة واحدة فقط
    IF NEW.university IS DISTINCT FROM OLD.university THEN
        IF NOT is_owner() AND COALESCE(BTRIM(OLD.university), '') <> '' THEN
            RAISE EXCEPTION 'غير مصرح: تعديل الجامعة مخصص لمالك المنصة فقط';
        END IF;
    END IF;

    RETURN NEW;
END;
$function$;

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
  GROUP BY ce.contributor_email
  ORDER BY unsettled_amount DESC, total_earned DESC;
$function$;

CREATE OR REPLACE FUNCTION public.update_leaderboard_visibility(p_user_id uuid, p_is_visible boolean)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
AS $function$
BEGIN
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

-- Original EXECUTE grants on SECURITY DEFINER functions.
GRANT EXECUTE ON FUNCTION public.add_task_session_member(uuid,text,boolean,boolean,boolean) TO PUBLIC;
GRANT EXECUTE ON FUNCTION public.archive_task(uuid) TO PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.calculate_leaderboard_accuracy() TO PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.cleanup_user_progress_on_question_delete() TO PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.complete_task(uuid) TO PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_leaderboard_entry() TO PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_task_session(text,text,text[]) TO PUBLIC;
GRANT EXECUTE ON FUNCTION public.create_user_progress(uuid) TO PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_user_safely(uuid,text,text,text,text) TO PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.dashboard_activate_subscription(uuid,integer[],integer[],numeric,numeric,numeric,integer,text) TO PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.dashboard_calc_pricing(text,integer,numeric,text,text) TO PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.dashboard_calc_pricing(text,integer,numeric,text) TO PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.dashboard_calc_pricing(text,integer,numeric) TO PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.dashboard_get_admin_balances() TO PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.dashboard_get_analytics(text) TO PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.dashboard_get_contributor_balances() TO PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.dashboard_get_my_earnings() TO PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.dashboard_get_platform_debts() TO PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.dashboard_search_student(text) TO PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.dashboard_settle_admin(uuid,text) TO PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.dashboard_settle_contributor(text,text) TO PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.dashboard_settle_platform_debt(uuid,text) TO PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.dashboard_toggle_admin_can_activate(uuid,boolean) TO PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.dashboard_toggle_course_subscription(uuid,integer,boolean,boolean) TO PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.dashboard_update_admin_scope(uuid,text) TO PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_user_accessible_subjects(uuid) TO PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_visible_leaders(integer) TO PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.handle_new_user() TO PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.has_task_permission(uuid,text) TO PUBLIC;
GRANT EXECUTE ON FUNCTION public.is_admin() TO PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_admin_or_owner() TO PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_owner() TO PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_task_session_member(uuid) TO PUBLIC;
GRANT EXECUTE ON FUNCTION public.is_task_session_owner(uuid) TO PUBLIC;
GRANT EXECUTE ON FUNCTION public.protect_user_fields() TO PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.rebuild_subject_stage_counts(text) TO PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.reset_task(uuid) TO PUBLIC;
GRANT EXECUTE ON FUNCTION public.restore_task(uuid) TO PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.soft_delete_question_on_delete() TO PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.start_task(uuid) TO PUBLIC;
GRANT EXECUTE ON FUNCTION public.sync_titles_with_questions() TO PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.task_files_fill_session() TO PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.task_sessions_add_owner_member() TO PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.task_storage_session_member(text) TO PUBLIC;
GRANT EXECUTE ON FUNCTION public.test_triggers_safely() TO PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.trg_sync_subject_stage_counts() TO PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.update_leaderboard_user_info() TO PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.update_leaderboard_visibility(uuid,boolean) TO PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.update_question_explanation_format(integer,text,jsonb) TO PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.update_question_stats_trigger() TO PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.update_subject_question_count() TO PUBLIC, anon;
