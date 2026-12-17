-- Rollback of the pricing_rules data fix applied 2026-12-16 (user approved).
-- Applied:
--   "مادة سريري" (clinical, المرحلة الرابعة): price 1000 -> 10000
--   "6 مادة"     (theory, المرحلة الرابعة):   min_required 15 -> 15000
--   "1 سريري"    (no university / stage):     is_active true -> false
-- Not changed (user's choice pending): "1 مادة" المرحلة الرابعة course_count 5.

UPDATE public.pricing_rules SET price = 1000
 WHERE id = 'edf8a601-d9c1-4525-a1ad-c01dc1d2bb63';
UPDATE public.pricing_rules SET min_required = 15
 WHERE id = '4f2eecdd-e2bf-4c31-b052-f7b5a367eb87';
UPDATE public.pricing_rules SET is_active = true
 WHERE id = '2fbee0a6-ee0c-4494-8cca-b8b2f410af63';
