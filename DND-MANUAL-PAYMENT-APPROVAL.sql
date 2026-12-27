-- DND Foodstuff: bank-transfer checkout and owner-controlled payment approval.
-- Run this single migration in the Supabase SQL Editor.
ALTER TABLE public.store_settings
  ADD COLUMN IF NOT EXISTS bank_name text NOT NULL DEFAULT '',
  ADD COLUMN IF NOT EXISTS bank_account_name text NOT NULL DEFAULT '',
  ADD COLUMN IF NOT EXISTS bank_account_number text NOT NULL DEFAULT '';

ALTER TABLE public.orders
  ADD COLUMN IF NOT EXISTS payment_status text NOT NULL DEFAULT 'pending';

ALTER TABLE public.orders
  ALTER COLUMN payment_status SET DEFAULT 'pending';

UPDATE public.orders
SET payment_status = 'pending'
WHERE payment_status IS NULL OR payment_status = 'unpaid';

NOTIFY pgrst, 'reload schema';
