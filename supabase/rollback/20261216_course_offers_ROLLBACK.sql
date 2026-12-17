-- =====================================================================
-- ROLLBACK of 20261216_course_offers.sql
--
-- Removes course discounts (every discount set is lost; course prices,
-- subscriptions and everything else stay) and puts back the phase 1
-- field protection.
-- =====================================================================

BEGIN;

DROP FUNCTION IF EXISTS public.set_course_offer(uuid, numeric, timestamptz);

-- Phase 1 definition, unchanged.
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

ALTER TABLE public.courses DROP CONSTRAINT IF EXISTS courses_offer_valid;
ALTER TABLE public.courses DROP COLUMN IF EXISTS offer_ends_at;
ALTER TABLE public.courses DROP COLUMN IF EXISTS offer_price;

COMMIT;
