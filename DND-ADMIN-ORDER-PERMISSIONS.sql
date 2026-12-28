-- DND Foodstuff: allow verified dashboard admins to manage order status and receipt review.
-- Customer checkout/tracking remains through the SECURITY DEFINER RPCs.
-- This migration does not grant customers direct access to order records or receipts.

ALTER TABLE public.orders ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.order_receipts ENABLE ROW LEVEL SECURITY;

GRANT SELECT, UPDATE ON TABLE public.orders, public.order_receipts TO authenticated;

DROP POLICY IF EXISTS "DND admins can read orders" ON public.orders;
CREATE POLICY "DND admins can read orders"
ON public.orders FOR SELECT TO authenticated
USING (
  EXISTS (
    SELECT 1 FROM public.admin_users a
    WHERE a.user_id = auth.uid()
  )
);

DROP POLICY IF EXISTS "DND admins can update orders" ON public.orders;
CREATE POLICY "DND admins can update orders"
ON public.orders FOR UPDATE TO authenticated
USING (
  EXISTS (
    SELECT 1 FROM public.admin_users a
    WHERE a.user_id = auth.uid()
  )
)
WITH CHECK (
  EXISTS (
    SELECT 1 FROM public.admin_users a
    WHERE a.user_id = auth.uid()
  )
);

DROP POLICY IF EXISTS "DND admins can read order receipts" ON public.order_receipts;
CREATE POLICY "DND admins can read order receipts"
ON public.order_receipts FOR SELECT TO authenticated
USING (
  EXISTS (
    SELECT 1 FROM public.admin_users a
    WHERE a.user_id = auth.uid()
  )
);

DROP POLICY IF EXISTS "DND admins can update order receipts" ON public.order_receipts;
CREATE POLICY "DND admins can update order receipts"
ON public.order_receipts FOR UPDATE TO authenticated
USING (
  EXISTS (
    SELECT 1 FROM public.admin_users a
    WHERE a.user_id = auth.uid()
  )
)
WITH CHECK (
  EXISTS (
    SELECT 1 FROM public.admin_users a
    WHERE a.user_id = auth.uid()
  )
);

NOTIFY pgrst, 'reload schema';
