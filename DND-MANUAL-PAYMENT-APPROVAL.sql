-- DND Foodstuff: pending-by-default payments with owner-controlled approval.
-- Customers never approve their own payments. The owner checks Moniepoint and approves in admin.html.
ALTER TABLE public.orders
  ALTER COLUMN payment_status SET DEFAULT 'pending';

UPDATE public.orders
SET payment_status = 'pending'
WHERE payment_status IS NULL OR payment_status = 'unpaid';

NOTIFY pgrst, 'reload schema';
