-- DND Foodstuff: owner-only recovery of a lost customer tracking key.
-- Safe to run more than once. A new key invalidates the previous key.

CREATE OR REPLACE FUNCTION public.dnd_admin_reset_order_tracking(p_order_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions
AS $$
DECLARE
  new_tracking_token text;
BEGIN
  IF auth.uid() IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.admin_users a WHERE a.user_id = auth.uid()
  ) THEN
    RAISE EXCEPTION 'Only an approved DND administrator can recover order tracking access';
  END IF;

  new_tracking_token := encode(extensions.gen_random_bytes(32), 'hex');

  UPDATE public.orders
  SET tracking_token_hash = encode(extensions.digest(new_tracking_token, 'sha256'), 'hex')
  WHERE id = p_order_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Order was not found';
  END IF;

  RETURN jsonb_build_object('order_id', p_order_id, 'tracking_token', new_tracking_token);
END;
$$;

REVOKE ALL ON FUNCTION public.dnd_admin_reset_order_tracking(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.dnd_admin_reset_order_tracking(uuid) TO authenticated;

NOTIFY pgrst, 'reload schema';
