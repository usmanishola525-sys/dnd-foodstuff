CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA extensions;

-- Ensure columns used by checkout and tracking exist before defining the RPCs.
-- This assumes the site's existing public.orders and public.products tables are present.
ALTER TABLE public.products
  ADD COLUMN IF NOT EXISTS wholesale_price numeric(12,2),
  ADD COLUMN IF NOT EXISTS stock_quantity numeric(12,2) NOT NULL DEFAULT 0;

ALTER TABLE public.orders
  ADD COLUMN IF NOT EXISTS items jsonb NOT NULL DEFAULT '[]'::jsonb,
  ADD COLUMN IF NOT EXISTS order_type text NOT NULL DEFAULT 'retail',
  ADD COLUMN IF NOT EXISTS subtotal numeric(12,2) NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS delivery_fee numeric(12,2) NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS total_amount numeric(12,2) NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS payment_status text NOT NULL DEFAULT 'pending',
  ADD COLUMN IF NOT EXISTS order_status text NOT NULL DEFAULT 'pending',
  ADD COLUMN IF NOT EXISTS created_at timestamptz NOT NULL DEFAULT now();

-- DND Foodstuff: secure customer order tracking and private payment-receipt uploads.
-- Run once in Supabase SQL Editor after the existing DND order/delivery migrations.
-- Receipt screening is limited to file checks and admin review; only Moniepoint confirms payment.

ALTER TABLE public.orders
  ALTER COLUMN customer_phone DROP NOT NULL,
  ADD COLUMN IF NOT EXISTS transfer_fee numeric(12,2) NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS delivery_distance_km numeric(10,2),
  ADD COLUMN IF NOT EXISTS tracking_token_hash text;

CREATE TABLE IF NOT EXISTS public.order_receipts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id uuid NOT NULL REFERENCES public.orders(id) ON DELETE CASCADE,
  storage_path text NOT NULL UNIQUE,
  review_status text NOT NULL DEFAULT 'pending_review'
    CHECK (review_status IN ('pending_review','flagged','accepted','rejected')),
  screening_note text NOT NULL DEFAULT 'Uploaded successfully. Manual Moniepoint verification required.',
  created_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.order_receipts ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "DND admins can read order receipts" ON public.order_receipts;
CREATE POLICY "DND admins can read order receipts"
ON public.order_receipts FOR SELECT TO authenticated
USING (EXISTS (SELECT 1 FROM public.admin_users a WHERE a.user_id = auth.uid()));

INSERT INTO storage.buckets (id,name,public,file_size_limit,allowed_mime_types)
VALUES ('order-receipts','order-receipts',false,5242880,ARRAY['image/jpeg','image/png','image/webp','application/pdf'])
ON CONFLICT (id) DO UPDATE SET public=false,file_size_limit=5242880,allowed_mime_types=ARRAY['image/jpeg','image/png','image/webp','application/pdf'];

DROP POLICY IF EXISTS "Customers upload receipt with order tracking token" ON storage.objects;
CREATE POLICY "Customers upload receipt with order tracking token"
ON storage.objects FOR INSERT TO anon,authenticated
WITH CHECK (
  bucket_id='order-receipts'
  AND array_length(storage.foldername(name),1)=2
  AND EXISTS (
    SELECT 1 FROM public.orders o
    WHERE o.id::text=(storage.foldername(name))[1]
      AND o.tracking_token_hash=encode(extensions.digest((storage.foldername(name))[2],'sha256'),'hex')
  )
);

DROP POLICY IF EXISTS "DND admins can read order receipt files" ON storage.objects;
CREATE POLICY "DND admins can read order receipt files"
ON storage.objects FOR SELECT TO authenticated
USING (
  bucket_id='order-receipts'
  AND EXISTS (SELECT 1 FROM public.admin_users a WHERE a.user_id=auth.uid())
);

-- Allow a customer to read only the receipt whose folder contains their valid private tracking token.
CREATE OR REPLACE FUNCTION public.can_view_order_receipt(p_order_id uuid,p_tracking_token text)
RETURNS boolean
LANGUAGE sql
SECURITY DEFINER
STABLE
SET search_path=public,extensions
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.orders o
    WHERE o.id=p_order_id
      AND o.tracking_token_hash=encode(
        extensions.digest(coalesce(p_tracking_token,''),'sha256'),'hex'
      )
  );
$$;
REVOKE ALL ON FUNCTION public.can_view_order_receipt(uuid,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.can_view_order_receipt(uuid,text) TO anon,authenticated;

DROP POLICY IF EXISTS "Customers can view own order receipt with tracking token" ON storage.objects;
CREATE POLICY "Customers can view own order receipt with tracking token"
ON storage.objects FOR SELECT TO anon,authenticated
USING (
  bucket_id='order-receipts'
  AND array_length(storage.foldername(name),1)=2
  AND public.can_view_order_receipt(
    (storage.foldername(name))[1]::uuid,
    (storage.foldername(name))[2]
  )
);

CREATE OR REPLACE FUNCTION public.submit_customer_order_v2(
  p_customer_name text,
  p_delivery_address text,
  p_payment_method text,
  p_items jsonb,
  p_order_type text DEFAULT 'retail',
  p_transfer_fee numeric DEFAULT 50,
  p_delivery_distance_km numeric DEFAULT NULL
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE
  new_order_id uuid;
  tracking_token text := encode(extensions.gen_random_bytes(32),'hex');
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
  IF p_delivery_address IS NULL OR char_length(trim(p_delivery_address)) NOT BETWEEN 3 AND 1000 THEN RAISE EXCEPTION 'Please enter a delivery address or nearby landmark'; END IF;
  IF p_payment_method NOT IN ('Bank transfer','Cash on delivery') THEN RAISE EXCEPTION 'Unsupported payment method'; END IF;
  IF p_order_type NOT IN ('retail','wholesale') THEN RAISE EXCEPTION 'Choose retail or wholesale order type'; END IF;
  IF p_items IS NULL OR jsonb_typeof(p_items)<>'array' OR jsonb_array_length(p_items) NOT BETWEEN 1 AND 30 THEN RAISE EXCEPTION 'Your basket is empty or invalid'; END IF;
  IF p_delivery_distance_km IS NOT NULL AND (p_delivery_distance_km < 0 OR p_delivery_distance_km > 100) THEN RAISE EXCEPTION 'Delivery distance is outside the supported automatic quote range'; END IF;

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

  INSERT INTO public.orders(customer_name,customer_phone,delivery_address,payment_method,items,order_type,subtotal,delivery_fee,transfer_fee,total_amount,delivery_distance_km,tracking_token_hash)
  VALUES(trim(p_customer_name),NULL,trim(p_delivery_address),p_payment_method,priced_items,p_order_type,subtotal_value,delivery_value,transfer_value,subtotal_value+delivery_value+transfer_value,p_delivery_distance_km,encode(extensions.digest(tracking_token,'sha256'),'hex'))
  RETURNING id INTO new_order_id;
  RETURN jsonb_build_object('order_id',new_order_id,'tracking_token',tracking_token);
END;
$$;

CREATE OR REPLACE FUNCTION public.get_customer_order(p_order_id uuid,p_tracking_token text)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE result jsonb;
BEGIN
  SELECT jsonb_build_object(
    'id',o.id,'customer_name',o.customer_name,'delivery_address',o.delivery_address,
    'items',o.items,'order_type',o.order_type,'subtotal',o.subtotal,'delivery_fee',o.delivery_fee,
    'transfer_fee',o.transfer_fee,'total_amount',o.total_amount,'payment_method',o.payment_method,
    'payment_status',o.payment_status,'order_status',o.order_status,'created_at',o.created_at,
    'delivery_distance_km',o.delivery_distance_km,
    'receipt_status',(SELECT r.review_status FROM public.order_receipts r WHERE r.order_id=o.id ORDER BY r.created_at DESC LIMIT 1),
    'receipt_storage_path',(SELECT r.storage_path FROM public.order_receipts r WHERE r.order_id=o.id ORDER BY r.created_at DESC LIMIT 1)
  ) INTO result
  FROM public.orders o
  WHERE o.id=p_order_id
    AND o.tracking_token_hash=encode(extensions.digest(coalesce(p_tracking_token,''),'sha256'),'hex');
  IF result IS NULL THEN RAISE EXCEPTION 'Order reference or tracking key is incorrect'; END IF;
  RETURN result;
END;
$$;

CREATE OR REPLACE FUNCTION public.record_order_receipt(p_order_id uuid,p_tracking_token text,p_storage_path text)
RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE receipt_id uuid;
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM public.orders o
    WHERE o.id=p_order_id
      AND o.tracking_token_hash=encode(extensions.digest(coalesce(p_tracking_token,''),'sha256'),'hex')
  ) THEN RAISE EXCEPTION 'Order reference or tracking key is incorrect'; END IF;
  IF split_part(p_storage_path,'/',1)<>p_order_id::text
     OR split_part(p_storage_path,'/',2)<>p_tracking_token
     OR split_part(p_storage_path,'/',3)='' THEN RAISE EXCEPTION 'Receipt file path is invalid'; END IF;
  IF NOT EXISTS (SELECT 1 FROM storage.objects WHERE bucket_id='order-receipts' AND name=p_storage_path) THEN RAISE EXCEPTION 'Receipt file was not found in secure storage'; END IF;
  INSERT INTO public.order_receipts(order_id,storage_path,review_status,screening_note)
  VALUES(p_order_id,p_storage_path,'pending_review','File type and size accepted. Authenticity must be confirmed against the Moniepoint transaction.')
  RETURNING id INTO receipt_id;
  RETURN receipt_id;
END;
$$;

REVOKE ALL ON FUNCTION public.submit_customer_order_v2(text,text,text,jsonb,text,numeric,numeric) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.get_customer_order(uuid,text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.record_order_receipt(uuid,text,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.submit_customer_order_v2(text,text,text,jsonb,text,numeric,numeric) TO anon,authenticated;
GRANT EXECUTE ON FUNCTION public.get_customer_order(uuid,text) TO anon,authenticated;
GRANT EXECUTE ON FUNCTION public.record_order_receipt(uuid,text,text) TO anon,authenticated;

NOTIFY pgrst,'reload schema';
