-- Activation tables: only the dashboard functions write them.
-- All writers (dashboard_activate_*, dashboard_settle_*, course_sale_book)
-- are SECURITY DEFINER, so they are not affected by these policies.
--
-- 1. Any signed-in user (a student too) could insert an activation log
--    with activated_by = himself. No client inserts logs directly.
drop policy if exists "Admins can insert activation logs" on public.activation_logs;

-- 2. Admins could update / delete partner earnings directly. Reading stays
--    allowed by "Admins and owners can view contributor earnings".
drop policy if exists "Admins and owners can manage contributor earnings"
  on public.activation_contributor_earnings;
