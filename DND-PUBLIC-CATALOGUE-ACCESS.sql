-- DND Foodstuff: allow customers to view the public product catalogue.
-- Product names, prices, stock availability and photos are storefront information.
GRANT SELECT ON TABLE public.products TO anon, authenticated;

DROP POLICY IF EXISTS "Public can view DND products" ON public.products;
CREATE POLICY "Public can view DND products"
ON public.products
FOR SELECT
TO anon, authenticated
USING (true);

NOTIFY pgrst, 'reload schema';
