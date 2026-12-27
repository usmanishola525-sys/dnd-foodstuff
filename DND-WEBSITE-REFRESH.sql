-- DND Foodstuff website refresh: public bank transfer instructions and payment verification status.
ALTER TABLE public.store_settings
  ADD COLUMN IF NOT EXISTS bank_name text NOT NULL DEFAULT '',
  ADD COLUMN IF NOT EXISTS bank_account_name text NOT NULL DEFAULT '',
  ADD COLUMN IF NOT EXISTS bank_account_number text NOT NULL DEFAULT '';
ALTER TABLE public.orders
  ADD COLUMN IF NOT EXISTS payment_status text NOT NULL DEFAULT 'unpaid';
UPDATE public.orders SET payment_status='unpaid' WHERE payment_status IS NULL;
NOTIFY pgrst, 'reload schema';
