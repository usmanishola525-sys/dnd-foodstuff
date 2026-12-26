-- DND Foodstuff compatibility migration
-- Preserves the existing orders table used by the delivery/rider workflow.
ALTER TABLE public.orders
  ADD COLUMN IF NOT EXISTS items jsonb NOT NULL DEFAULT '[]'::jsonb;

CREATE OR REPLACE FUNCTION public.submit_customer_order(
  p_customer_name text,
  p_customer_phone text,
  p_delivery_address text,
  p_payment_method text,
  p_items jsonb
) RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE new_order_id uuid;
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
  IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array'
     OR jsonb_array_length(p_items) NOT BETWEEN 1 AND 30 THEN
    RAISE EXCEPTION 'Your basket is empty or invalid';
  END IF;
  IF EXISTS (
    SELECT 1 FROM jsonb_array_elements(p_items) item
    WHERE coalesce(item->>'name','') = ''
       OR length(item->>'name') > 120
       OR coalesce((item->>'quantity')::integer,0) NOT BETWEEN 1 AND 999
  ) THEN
    RAISE EXCEPTION 'One or more basket items are invalid';
  END IF;

  INSERT INTO public.orders
    (customer_name, customer_phone, delivery_address, payment_method, items)
  VALUES
    (trim(p_customer_name), trim(p_customer_phone), trim(p_delivery_address), p_payment_method, p_items)
  RETURNING id INTO new_order_id;

  RETURN new_order_id;
END;
$$;

REVOKE ALL ON FUNCTION public.submit_customer_order(text,text,text,text,jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.submit_customer_order(text,text,text,text,jsonb) TO anon, authenticated;
GRANT SELECT, UPDATE ON public.orders TO authenticated;
NOTIFY pgrst, 'reload schema';
