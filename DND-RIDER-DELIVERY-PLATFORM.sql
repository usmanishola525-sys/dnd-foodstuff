-- DND Foodstuff: rider operations foundation
-- Run in Supabase SQL Editor after the existing DND order migrations.
CREATE TABLE IF NOT EXISTS public.rider_profiles (
  user_id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
  full_name text NOT NULL CHECK (char_length(trim(full_name)) BETWEEN 2 AND 120),
  phone text NOT NULL CHECK (char_length(trim(phone)) BETWEEN 7 AND 30),
  vehicle_type text NOT NULL CHECK (vehicle_type IN ('motorcycle','bicycle','car','van')),
  vehicle_plate text,
  verification_status text NOT NULL DEFAULT 'pending'
    CHECK (verification_status IN ('pending','approved','rejected','suspended')),
  is_online boolean NOT NULL DEFAULT false,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

-- Backward-compatible repair: add this field if rider_profiles existed from an earlier setup.
ALTER TABLE public.rider_profiles
  ADD COLUMN IF NOT EXISTS verification_status text NOT NULL DEFAULT 'pending';

CREATE TABLE IF NOT EXISTS public.delivery_assignments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id uuid NOT NULL REFERENCES public.orders(id) ON DELETE CASCADE,
  rider_id uuid NOT NULL REFERENCES public.rider_profiles(user_id) ON DELETE RESTRICT,
  assigned_by uuid REFERENCES auth.users(id),
  status text NOT NULL DEFAULT 'offered'
    CHECK (status IN ('offered','accepted','arrived_pickup','picked_up','on_the_way','delivered','cancelled')),
  assigned_at timestamptz NOT NULL DEFAULT now(),
  accepted_at timestamptz,
  picked_up_at timestamptz,
  delivered_at timestamptz,
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS delivery_assignments_rider_recent
  ON public.delivery_assignments(rider_id, assigned_at DESC);
CREATE INDEX IF NOT EXISTS delivery_assignments_order_recent
  ON public.delivery_assignments(order_id, assigned_at DESC);
CREATE UNIQUE INDEX IF NOT EXISTS delivery_assignments_one_active_per_order
  ON public.delivery_assignments(order_id)
  WHERE status IN ('offered','accepted','arrived_pickup','picked_up','on_the_way');

ALTER TABLE public.rider_profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.delivery_assignments ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Riders read own profile and admins read all" ON public.rider_profiles;
CREATE POLICY "Riders read own profile and admins read all"
ON public.rider_profiles FOR SELECT TO authenticated
USING (user_id=auth.uid() OR EXISTS (SELECT 1 FROM public.admin_users a WHERE a.user_id=auth.uid()));

DROP POLICY IF EXISTS "Riders submit own pending profile" ON public.rider_profiles;
CREATE POLICY "Riders submit own pending profile"
ON public.rider_profiles FOR INSERT TO authenticated
WITH CHECK (user_id=auth.uid() AND verification_status='pending' AND is_online=false);

DROP POLICY IF EXISTS "Admins manage rider profiles" ON public.rider_profiles;
CREATE POLICY "Admins manage rider profiles"
ON public.rider_profiles FOR ALL TO authenticated
USING (EXISTS (SELECT 1 FROM public.admin_users a WHERE a.user_id=auth.uid()))
WITH CHECK (EXISTS (SELECT 1 FROM public.admin_users a WHERE a.user_id=auth.uid()));

DROP POLICY IF EXISTS "Riders and admins read delivery assignments" ON public.delivery_assignments;
CREATE POLICY "Riders and admins read delivery assignments"
ON public.delivery_assignments FOR SELECT TO authenticated
USING (rider_id=auth.uid() OR EXISTS (SELECT 1 FROM public.admin_users a WHERE a.user_id=auth.uid()));

DROP POLICY IF EXISTS "Admins manage delivery assignments" ON public.delivery_assignments;
CREATE POLICY "Admins manage delivery assignments"
ON public.delivery_assignments FOR ALL TO authenticated
USING (EXISTS (SELECT 1 FROM public.admin_users a WHERE a.user_id=auth.uid()))
WITH CHECK (EXISTS (SELECT 1 FROM public.admin_users a WHERE a.user_id=auth.uid()));

GRANT SELECT, INSERT ON public.rider_profiles TO authenticated;
GRANT SELECT ON public.delivery_assignments TO authenticated;
GRANT INSERT, UPDATE, DELETE ON public.delivery_assignments TO authenticated;

CREATE OR REPLACE FUNCTION public.dnd_rider_set_presence(p_online boolean)
RETURNS boolean LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Please sign in'; END IF;
  UPDATE public.rider_profiles
  SET is_online=p_online, updated_at=now()
  WHERE user_id=auth.uid() AND verification_status='approved';
  IF NOT FOUND THEN RAISE EXCEPTION 'Your rider account is not approved yet'; END IF;
  RETURN p_online;
END;
$$;

CREATE OR REPLACE FUNCTION public.dnd_rider_update_delivery(p_assignment_id uuid,p_status text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE a public.delivery_assignments%ROWTYPE;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Please sign in'; END IF;
  IF p_status NOT IN ('accepted','arrived_pickup','picked_up','on_the_way','delivered','cancelled') THEN
    RAISE EXCEPTION 'Invalid delivery status';
  END IF;
  SELECT * INTO a FROM public.delivery_assignments
  WHERE id=p_assignment_id AND rider_id=auth.uid() FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Delivery not found'; END IF;
  IF (a.status='offered' AND p_status NOT IN ('accepted','cancelled'))
    OR (a.status='accepted' AND p_status NOT IN ('arrived_pickup','cancelled'))
    OR (a.status='arrived_pickup' AND p_status NOT IN ('picked_up','cancelled'))
    OR (a.status='picked_up' AND p_status NOT IN ('on_the_way','cancelled'))
    OR (a.status='on_the_way' AND p_status NOT IN ('delivered','cancelled'))
  THEN RAISE EXCEPTION 'That delivery step is not allowed'; END IF;

  UPDATE public.delivery_assignments SET
    status=p_status,
    accepted_at=CASE WHEN p_status='accepted' THEN now() ELSE accepted_at END,
    picked_up_at=CASE WHEN p_status='picked_up' THEN now() ELSE picked_up_at END,
    delivered_at=CASE WHEN p_status='delivered' THEN now() ELSE delivered_at END,
    updated_at=now()
  WHERE id=p_assignment_id;

  IF p_status='delivered' THEN
    UPDATE public.orders SET order_status='completed' WHERE id=a.order_id;
  ELSIF p_status='picked_up' OR p_status='on_the_way' THEN
    UPDATE public.orders SET order_status='processing' WHERE id=a.order_id;
  ELSIF p_status='cancelled' THEN
    UPDATE public.orders SET order_status='confirmed' WHERE id=a.order_id;
  END IF;
  RETURN jsonb_build_object('assignment_id',p_assignment_id,'status',p_status,'order_id',a.order_id);
END;
$$;

CREATE OR REPLACE FUNCTION public.dnd_rider_my_deliveries()
RETURNS jsonb LANGUAGE sql SECURITY DEFINER STABLE SET search_path=public AS $$
  SELECT coalesce(jsonb_agg(jsonb_build_object(
    'assignment_id',a.id,'order_id',o.id,'status',a.status,
    'assigned_at',a.assigned_at,'customer_name',o.customer_name,
    'customer_phone',o.customer_phone,'delivery_address',o.delivery_address,
    'items',o.items,'total_amount',o.total_amount,'order_status',o.order_status
  ) ORDER BY a.assigned_at DESC),'[]'::jsonb)
  FROM public.delivery_assignments a
  JOIN public.orders o ON o.id=a.order_id
  WHERE a.rider_id=auth.uid()
    AND a.status NOT IN ('delivered','cancelled')
$$;

CREATE OR REPLACE FUNCTION public.dnd_customer_delivery_status(p_order_id uuid,p_tracking_token text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER STABLE SET search_path=public AS $$
DECLARE result jsonb;
BEGIN
  SELECT jsonb_build_object(
    'order_id',o.id,'order_status',o.order_status,
    'assignment_status',a.status,
    'rider_name',rp.full_name,'rider_phone',rp.phone,
    'vehicle_type',rp.vehicle_type,'vehicle_plate',rp.vehicle_plate,
    'updated_at',a.updated_at
  ) INTO result
  FROM public.orders o
  LEFT JOIN LATERAL (
    SELECT * FROM public.delivery_assignments da
    WHERE da.order_id=o.id AND da.status NOT IN ('cancelled')
    ORDER BY da.assigned_at DESC LIMIT 1
  ) a ON true
  LEFT JOIN public.rider_profiles rp ON rp.user_id=a.rider_id
  WHERE o.id=p_order_id
    AND o.tracking_token_hash=encode(extensions.digest(coalesce(p_tracking_token,''),'sha256'),'hex');
  IF result IS NULL THEN RAISE EXCEPTION 'Order reference or tracking key is incorrect'; END IF;
  RETURN result;
END;
$$;

REVOKE ALL ON FUNCTION public.dnd_rider_set_presence(boolean) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.dnd_rider_update_delivery(uuid,text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.dnd_rider_my_deliveries() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.dnd_customer_delivery_status(uuid,text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.dnd_rider_set_presence(boolean) TO authenticated;
GRANT EXECUTE ON FUNCTION public.dnd_rider_update_delivery(uuid,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.dnd_rider_my_deliveries() TO authenticated;
GRANT EXECUTE ON FUNCTION public.dnd_customer_delivery_status(uuid,text) TO anon,authenticated;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_publication WHERE pubname='supabase_realtime') THEN
    BEGIN ALTER PUBLICATION supabase_realtime ADD TABLE public.delivery_assignments; EXCEPTION WHEN duplicate_object THEN NULL; END;
    BEGIN ALTER PUBLICATION supabase_realtime ADD TABLE public.rider_profiles; EXCEPTION WHEN duplicate_object THEN NULL; END;
  END IF;
END $$;
NOTIFY pgrst,'reload schema';
