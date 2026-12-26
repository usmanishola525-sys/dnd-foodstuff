-- DND Foodstuff: wholesale pricing, stock reservation and standard delivery fee
ALTER TABLE public.products
  ADD COLUMN IF NOT EXISTS wholesale_price numeric(12,2),
  ADD COLUMN IF NOT EXISTS stock_quantity numeric(12,2) NOT NULL DEFAULT 0;
ALTER TABLE public.orders
  ADD COLUMN IF NOT EXISTS order_type text DEFAULT 'retail',
  ADD COLUMN IF NOT EXISTS subtotal numeric(12,2) DEFAULT 0,
  ADD COLUMN IF NOT EXISTS delivery_fee numeric(12,2) DEFAULT 0,
  ADD COLUMN IF NOT EXISTS total_amount numeric(12,2) DEFAULT 0,
  ADD COLUMN IF NOT EXISTS stock_restored_at timestamptz,
  ADD COLUMN IF NOT EXISTS items jsonb NOT NULL DEFAULT '[]'::jsonb;

CREATE TABLE IF NOT EXISTS public.store_settings (
  id smallint PRIMARY KEY CHECK (id=1),
  delivery_fee numeric(12,2) NOT NULL DEFAULT 0 CHECK (delivery_fee>=0),
  updated_at timestamptz NOT NULL DEFAULT now()
);
INSERT INTO public.store_settings(id,delivery_fee) VALUES(1,0)
ON CONFLICT(id) DO NOTHING;
ALTER TABLE public.store_settings ENABLE ROW LEVEL SECURITY;
GRANT SELECT ON public.store_settings TO anon, authenticated;
GRANT UPDATE ON public.store_settings TO authenticated;
DROP POLICY IF EXISTS "Public can read DND store settings" ON public.store_settings;
CREATE POLICY "Public can read DND store settings" ON public.store_settings FOR SELECT USING (true);
DROP POLICY IF EXISTS "DND admins update store settings" ON public.store_settings;
CREATE POLICY "DND admins update store settings" ON public.store_settings FOR UPDATE TO authenticated
USING (EXISTS (SELECT 1 FROM public.admin_users a WHERE a.user_id=auth.uid()))
WITH CHECK (EXISTS (SELECT 1 FROM public.admin_users a WHERE a.user_id=auth.uid()));

DROP FUNCTION IF EXISTS public.submit_customer_order(text,text,text,text,jsonb);
CREATE OR REPLACE FUNCTION public.submit_customer_order(
  p_customer_name text,
  p_customer_phone text,
  p_delivery_address text,
  p_payment_method text,
  p_items jsonb,
  p_order_type text DEFAULT 'retail'
) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE
  new_order_id uuid;
  item jsonb;
  product_row public.products%ROWTYPE;
  qty numeric;
  unit_price numeric;
  subtotal_value numeric := 0;
  delivery_value numeric := 0;
  priced_items jsonb := '[]'::jsonb;
  changed_rows integer;
BEGIN
  IF p_customer_name IS NULL OR char_length(trim(p_customer_name)) NOT BETWEEN 2 AND 120 THEN
    RAISE EXCEPTION 'Please enter a valid customer name';
  END IF;
  IF p_customer_phone IS NULL OR char_length(trim(p_customer_phone)) NOT BETWEEN 7 AND 30 THEN
    RAISE EXCEPTION 'Please enter a valid phone number';
  END IF;
  IF p_delivery_address IS NULL OR char_length(trim(p_delivery_address)) NOT BETWEEN 3 AND 1000 THEN
    RAISE EXCEPTION 'Please enter a delivery address or pickup preference';
  END IF;
  IF p_payment_method NOT IN ('Bank transfer','Cash on delivery') THEN
    RAISE EXCEPTION 'Unsupported payment method';
  END IF;
  IF p_order_type NOT IN ('retail','wholesale') THEN
    RAISE EXCEPTION 'Choose retail or wholesale order type';
  END IF;
  IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array'
     OR jsonb_array_length(p_items) NOT BETWEEN 1 AND 30 THEN
    RAISE EXCEPTION 'Your basket is empty or invalid';
  END IF;
  SELECT delivery_fee INTO delivery_value FROM public.store_settings WHERE id=1;
  delivery_value := coalesce(delivery_value,0);

  FOR item IN SELECT value FROM jsonb_array_elements(p_items)
  LOOP
    IF coalesce(item->>'name','')='' OR length(item->>'name')>120 THEN
      RAISE EXCEPTION 'One or more basket items are invalid';
    END IF;
    qty := coalesce((item->>'quantity')::numeric,0);
    IF qty NOT BETWEEN 1 AND 999 OR qty<>trunc(qty) THEN
      RAISE EXCEPTION 'Item quantity must be a whole number between 1 and 999';
    END IF;
    SELECT * INTO product_row FROM public.products
      WHERE lower(name)=lower(item->>'name') LIMIT 1 FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Product % is no longer available. Please refresh the catalogue.', item->>'name'; END IF;
    IF p_order_type='wholesale' THEN
      unit_price := product_row.wholesale_price;
      IF unit_price IS NULL OR unit_price<=0 THEN
        RAISE EXCEPTION 'Wholesale price is not yet available for %. Please choose retail or contact DND.', product_row.name;
      END IF;
    ELSE
      unit_price := product_row.retail_price;
      IF unit_price IS NULL OR unit_price<0 THEN
        RAISE EXCEPTION 'Price is not yet available for %. Please contact DND.', product_row.name;
      END IF;
    END IF;
    IF coalesce(product_row.stock_quantity,0)<qty THEN
      RAISE EXCEPTION 'Not enough stock for %. Available: %', product_row.name, coalesce(product_row.stock_quantity,0);
    END IF;
    UPDATE public.products SET stock_quantity=stock_quantity-qty WHERE id=product_row.id AND stock_quantity>=qty;
    GET DIAGNOSTICS changed_rows = ROW_COUNT;
    IF changed_rows<>1 THEN RAISE EXCEPTION 'Stock changed while placing your order. Please try again.'; END IF;
    subtotal_value := subtotal_value + unit_price*qty;
    priced_items := priced_items || jsonb_build_array(jsonb_build_object(
      'product_id',product_row.id,'name',product_row.name,'quantity',qty,
      'unit',product_row.unit,'unit_price',unit_price,'line_total',unit_price*qty
    ));
  END LOOP;

  INSERT INTO public.orders
    (customer_name,customer_phone,delivery_address,payment_method,items,order_type,subtotal,delivery_fee,total_amount)
  VALUES
    (trim(p_customer_name),trim(p_customer_phone),trim(p_delivery_address),p_payment_method,
     priced_items,p_order_type,subtotal_value,delivery_value,subtotal_value+delivery_value)
  RETURNING id INTO new_order_id;
  RETURN new_order_id;
END;
$$;
REVOKE ALL ON FUNCTION public.submit_customer_order(text,text,text,text,jsonb,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.submit_customer_order(text,text,text,text,jsonb,text) TO anon,authenticated;

CREATE OR REPLACE FUNCTION public.restore_dnd_stock_on_cancel()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE item jsonb;
BEGIN
  IF NEW.order_status='cancelled' AND OLD.order_status IS DISTINCT FROM NEW.order_status AND NEW.stock_restored_at IS NULL THEN
    FOR item IN SELECT value FROM jsonb_array_elements(coalesce(NEW.items,'[]'::jsonb))
    LOOP
      IF item ? 'product_id' AND item ? 'quantity' THEN
        UPDATE public.products
          SET stock_quantity=coalesce(stock_quantity,0)+(item->>'quantity')::numeric
          WHERE id=(item->>'product_id')::uuid;
      END IF;
    END LOOP;
    UPDATE public.orders SET stock_restored_at=now() WHERE id=NEW.id AND stock_restored_at IS NULL;
  END IF;
  RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS dnd_restore_stock_on_cancel ON public.orders;
CREATE TRIGGER dnd_restore_stock_on_cancel
AFTER UPDATE OF order_status ON public.orders
FOR EACH ROW EXECUTE FUNCTION public.restore_dnd_stock_on_cancel();

NOTIFY pgrst,'reload schema';
