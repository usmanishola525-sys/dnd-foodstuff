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


-- Product catalogue: customers may read products; only registered DND admins may change them.
ALTER TABLE public.products ENABLE ROW LEVEL SECURITY;
GRANT SELECT ON TABLE public.products TO anon, authenticated;
GRANT INSERT, UPDATE, DELETE ON TABLE public.products TO authenticated;

DROP POLICY IF EXISTS "DND admins manage products" ON public.products;
CREATE POLICY "DND admins manage products"
ON public.products FOR ALL TO authenticated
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

-- Let a signed-in user verify only their own admin registration.
ALTER TABLE public.admin_users ENABLE ROW LEVEL SECURITY;
GRANT SELECT ON TABLE public.admin_users TO authenticated;

DROP POLICY IF EXISTS "DND users can verify own admin access" ON public.admin_users;
CREATE POLICY "DND users can verify own admin access"
ON public.admin_users FOR SELECT TO authenticated
USING (user_id = auth.uid());



-- Bank details are saved with an UPSERT, which also requires INSERT permission.
-- Only registered DND administrators may create the singleton settings row.
GRANT INSERT ON TABLE public.store_settings TO authenticated;
DROP POLICY IF EXISTS "DND admins can insert store settings" ON public.store_settings;
CREATE POLICY "DND admins can insert store settings"
ON public.store_settings FOR INSERT TO authenticated
WITH CHECK (
  EXISTS (
    SELECT 1 FROM public.admin_users a
    WHERE a.user_id = auth.uid()
  )
);

NOTIFY pgrst, 'reload schema';
