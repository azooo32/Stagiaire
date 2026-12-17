-- =====================================================================
-- ROLLBACK of 20261216_course_bundles.sql
--
-- Removes the bundle functions, the bundles and their course lists, and the
-- user_subscriptions.bundle_id column.
--
-- Course subscriptions given by a bundle are NOT removed: the students keep
-- those courses until they expire. Only the note "this came from bundle X"
-- is lost (the bundle_id column), so run this before any bundle is sold if
-- that history matters.
-- =====================================================================

BEGIN;

DROP FUNCTION IF EXISTS public.explore_bundle_cards();
DROP FUNCTION IF EXISTS public.dashboard_delete_bundle(uuid);
DROP FUNCTION IF EXISTS public.dashboard_save_bundle(uuid, text, text, numeric, uuid[], text);
DROP FUNCTION IF EXISTS public.bundle_price_problem(uuid);

DROP INDEX IF EXISTS public.user_subscriptions_bundle_idx;
ALTER TABLE public.user_subscriptions DROP CONSTRAINT IF EXISTS chk_bundle_needs_course;
ALTER TABLE public.user_subscriptions DROP COLUMN IF EXISTS bundle_id;

DROP TABLE IF EXISTS public.course_bundle_items;
DROP TABLE IF EXISTS public.course_bundles;

COMMIT;
