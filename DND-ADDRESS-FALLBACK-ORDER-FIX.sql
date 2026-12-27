-- DND Foodstuff: allow orders when map/geocoding cannot resolve an address.
-- Run once in Supabase SQL Editor AFTER the original DND-ROAD-DISTANCE-DELIVERY.sql.
-- Unresolved locations use a provisional ₦400 minimum; rider/DND confirms final fee.
-- DND Foodstuff: road-distance delivery pricing and ₦50 bank-transfer charge.
-- Run this migration once in Supabase SQL Editor.
ALTER TABLE public.orders
  ADD COLUMN IF NOT EXISTS transfer_fee numeric(12,2) NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS delivery_distance_km numeric(10,2);

DROP FUNCTION IF EXISTS public.submit_customer_order(text,text,text,text,jsonb,text,numeric);
DROP FUNCTION IF EXISTS public.submit_customer_order(text,text,text,text,jsonb,text,numeric,numeric);
CREATE OR REPLACE FUNCTION public.submit_customer_order(
  p_customer_name text,
  p_customer_phone text,
  p_delivery_address text,
  p_payment_method text,
  p_items jsonb,
  p_order_type text DEFAULT 'retail',
  p_transfer_fee numeric DEFAULT 50,
  p_delivery_distance_km numeric DEFAULT NULL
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
  transfer_value numeric := 0;
  priced_items jsonb := '[]'::jsonb;
  changed_rows integer;
BEGIN
  IF p_customer_name IS NULL OR char_length(trim(p_customer_name)) NOT BETWEEN 2 AND 120 THEN RAISE EXCEPTION 'Please enter a valid customer name'; END IF;
  IF p_customer_phone IS NULL OR char_length(trim(p_customer_phone)) NOT BETWEEN 7 AND 30 THEN RAISE EXCEPTION 'Please enter a valid phone number'; END IF;
  IF p_delivery_address IS NULL OR char_length(trim(p_delivery_address)) NOT BETWEEN 3 AND 1000 THEN RAISE EXCEPTION 'Please enter a delivery address or pickup preference'; END IF;
  IF p_payment_method NOT IN ('Bank transfer','Cash on delivery') THEN RAISE EXCEPTION 'Unsupported payment method'; END IF;
  IF p_order_type NOT IN ('retail','wholesale') THEN RAISE EXCEPTION 'Choose retail or wholesale order type'; END IF;
  IF p_items IS NULL OR jsonb_typeof(p_items)<>'array' OR jsonb_array_length(p_items) NOT BETWEEN 1 AND 30 THEN RAISE EXCEPTION 'Your basket is empty or invalid'; END IF;

  IF p_delivery_distance_km IS NOT NULL AND (p_delivery_distance_km < 0 OR p_delivery_distance_km > 100) THEN RAISE EXCEPTION 'Delivery distance is outside the supported automatic quote range'; END IF;
  -- If geocoding/routing fails, accept the written address and store a provisional minimum fee.
  -- DND/rider confirms the exact destination and final delivery fee before dispatch/payment confirmation.
  delivery_value := CASE WHEN p_delivery_distance_km IS NULL THEN 400 ELSE GREATEST(400, round(300 + (60 * p_delivery_distance_km), 0)) END;
  transfer_value := CASE WHEN p_payment_method='Bank transfer' THEN 50 ELSE 0 END;

  FOR item IN SELECT value FROM jsonb_array_elements(p_items) LOOP
    IF coalesce(item->>'name','')='' OR length(item->>'name')>120 THEN RAISE EXCEPTION 'One or more basket items are invalid'; END IF;
    qty := coalesce((item->>'quantity')::numeric,0);
    IF qty NOT BETWEEN 1 AND 999 OR qty<>trunc(qty) THEN RAISE EXCEPTION 'Item quantity must be a whole number between 1 and 999'; END IF;
    SELECT * INTO product_row FROM public.products WHERE lower(name)=lower(item->>'name') LIMIT 1 FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Product % is no longer available. Please refresh the catalogue.',item->>'name'; END IF;
    IF p_order_type='wholesale' THEN
      unit_price := product_row.wholesale_price;
      IF unit_price IS NULL OR unit_price<=0 THEN RAISE EXCEPTION 'Wholesale price is not yet available for %. Please choose retail or contact DND.',product_row.name; END IF;
    ELSE
      unit_price := product_row.retail_price;
      IF unit_price IS NULL OR unit_price<0 THEN RAISE EXCEPTION 'Price is not yet available for %. Please contact DND.',product_row.name; END IF;
    END IF;
    IF coalesce(product_row.stock_quantity,0)<qty THEN RAISE EXCEPTION 'Not enough stock for %. Available: %',product_row.name,coalesce(product_row.stock_quantity,0); END IF;
    UPDATE public.products SET stock_quantity=stock_quantity-qty WHERE id=product_row.id AND stock_quantity>=qty;
    GET DIAGNOSTICS changed_rows = ROW_COUNT;
    IF changed_rows<>1 THEN RAISE EXCEPTION 'Stock changed while placing your order. Please try again.'; END IF;
    subtotal_value := subtotal_value + unit_price*qty;
    priced_items := priced_items || jsonb_build_array(jsonb_build_object('product_id',product_row.id,'name',product_row.name,'quantity',qty,'unit',product_row.unit,'unit_price',unit_price,'line_total',unit_price*qty));
  END LOOP;

  INSERT INTO public.orders(customer_name,customer_phone,delivery_address,payment_method,items,order_type,subtotal,delivery_fee,transfer_fee,total_amount,delivery_distance_km)
  VALUES(trim(p_customer_name),trim(p_customer_phone),trim(p_delivery_address),p_payment_method,priced_items,p_order_type,subtotal_value,delivery_value,transfer_value,subtotal_value+delivery_value+transfer_value,p_delivery_distance_km)
  RETURNING id INTO new_order_id;
  RETURN new_order_id;
END;
$$;
REVOKE ALL ON FUNCTION public.submit_customer_order(text,text,text,text,jsonb,text,numeric,numeric) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.submit_customer_order(text,text,text,text,jsonb,text,numeric,numeric) TO anon,authenticated;
NOTIFY pgrst,'reload schema';

NOTIFY pgrst,'reload schema';
