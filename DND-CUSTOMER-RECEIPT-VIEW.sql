-- DND Foodstuff: secure customer access to their own uploaded receipt.
-- Run AFTER DND-ORDER-TRACKING-RECEIPTS.sql in Supabase SQL Editor.
-- The private file is accessible only when the caller supplies the matching order ID + secret tracking token.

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

CREATE OR REPLACE FUNCTION public.get_customer_order(p_order_id uuid,p_tracking_token text)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=public,extensions AS $$
DECLARE result jsonb;
BEGIN
  SELECT jsonb_build_object(
    'id',o.id,
    'customer_name',o.customer_name,
    'delivery_address',o.delivery_address,
    'items',o.items,
    'order_type',o.order_type,
    'subtotal',o.subtotal,
    'delivery_fee',o.delivery_fee,
    'transfer_fee',o.transfer_fee,
    'total_amount',o.total_amount,
    'payment_method',o.payment_method,
    'payment_status',o.payment_status,
    'order_status',o.order_status,
    'created_at',o.created_at,
    'delivery_distance_km',o.delivery_distance_km,
    'receipt_status',r.review_status,
    'receipt_storage_path',r.storage_path
  ) INTO result
  FROM public.orders o
  LEFT JOIN LATERAL (
    SELECT review_status,storage_path
    FROM public.order_receipts
    WHERE order_id=o.id
    ORDER BY created_at DESC
    LIMIT 1
  ) r ON true
  WHERE o.id=p_order_id
    AND o.tracking_token_hash=encode(
      extensions.digest(coalesce(p_tracking_token,''),'sha256'),'hex'
    );

  IF result IS NULL THEN
    RAISE EXCEPTION 'Order reference or tracking key is incorrect';
  END IF;
  RETURN result;
END;
$$;

REVOKE ALL ON FUNCTION public.get_customer_order(uuid,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_customer_order(uuid,text) TO anon,authenticated;
NOTIFY pgrst,'reload schema';
