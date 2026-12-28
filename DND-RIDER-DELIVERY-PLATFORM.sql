-- DND FOODSTUFF — RIDER PLATFORM DATABASE SETUP
-- Complete, repeatable setup. Safe to run over an earlier partial rider setup.
-- Does not drop tables or delete existing rider/order data.

CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA extensions;

-- 1. Rider profiles: create the table, then independently ensure EVERY column exists.
CREATE TABLE IF NOT EXISTS public.rider_profiles (
  user_id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE
);

ALTER TABLE public.rider_profiles
  ADD COLUMN IF NOT EXISTS full_name text,
  ADD COLUMN IF NOT EXISTS phone text,
  ADD COLUMN IF NOT EXISTS vehicle_type text,
  ADD COLUMN IF NOT EXISTS vehicle_plate text,
  ADD COLUMN IF NOT EXISTS verification_status text DEFAULT 'pending',
  ADD COLUMN IF NOT EXISTS is_online boolean DEFAULT false,
  ADD COLUMN IF NOT EXISTS created_at timestamptz DEFAULT now(),
  ADD COLUMN IF NOT EXISTS updated_at timestamptz DEFAULT now();

UPDATE public.rider_profiles
SET verification_status = COALESCE(NULLIF(verification_status,''),'pending'),
    is_online = COALESCE(is_online,false),
    created_at = COALESCE(created_at,now()),
    updated_at = COALESCE(updated_at,now());

ALTER TABLE public.rider_profiles
  ALTER COLUMN verification_status SET DEFAULT 'pending',
  ALTER COLUMN verification_status SET NOT NULL,
  ALTER COLUMN is_online SET DEFAULT false,
  ALTER COLUMN is_online SET NOT NULL;

-- 2. Delivery assignments.
CREATE TABLE IF NOT EXISTS public.delivery_assignments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id uuid NOT NULL REFERENCES public.orders(id) ON DELETE CASCADE,
  rider_id uuid NOT NULL REFERENCES public.rider_profiles(user_id) ON DELETE RESTRICT,
  assigned_by uuid REFERENCES auth.users(id),
  status text NOT NULL DEFAULT 'offered',
  assigned_at timestamptz NOT NULL DEFAULT now(),
  accepted_at timestamptz,
  picked_up_at timestamptz,
  delivered_at timestamptz,
  updated_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.delivery_assignments
  ADD COLUMN IF NOT EXISTS assigned_by uuid REFERENCES auth.users(id),
  ADD COLUMN IF NOT EXISTS status text DEFAULT 'offered',
  ADD COLUMN IF NOT EXISTS assigned_at timestamptz DEFAULT now(),
  ADD COLUMN IF NOT EXISTS accepted_at timestamptz,
  ADD COLUMN IF NOT EXISTS picked_up_at timestamptz,
  ADD COLUMN IF NOT EXISTS delivered_at timestamptz,
  ADD COLUMN IF NOT EXISTS updated_at timestamptz DEFAULT now();

UPDATE public.delivery_assignments
SET status=COALESCE(NULLIF(status,''),'offered'),
    assigned_at=COALESCE(assigned_at,now()),
    updated_at=COALESCE(updated_at,now());

CREATE INDEX IF NOT EXISTS dnd_delivery_rider_recent
  ON public.delivery_assignments(rider_id,assigned_at DESC);
CREATE INDEX IF NOT EXISTS dnd_delivery_order_recent
  ON public.delivery_assignments(order_id,assigned_at DESC);
CREATE UNIQUE INDEX IF NOT EXISTS dnd_delivery_one_active_per_order
  ON public.delivery_assignments(order_id)
  WHERE status IN ('offered','accepted','arrived_pickup','picked_up','on_the_way');

-- 3. Row security. Riders see only their own profile and assignments.
ALTER TABLE public.rider_profiles ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.delivery_assignments ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS dnd_rider_profile_read ON public.rider_profiles;
CREATE POLICY dnd_rider_profile_read ON public.rider_profiles
FOR SELECT TO authenticated
USING (
  user_id=auth.uid()
  OR EXISTS (SELECT 1 FROM public.admin_users a WHERE a.user_id=auth.uid())
);

DROP POLICY IF EXISTS dnd_rider_profile_apply ON public.rider_profiles;
CREATE POLICY dnd_rider_profile_apply ON public.rider_profiles
FOR INSERT TO authenticated
WITH CHECK (user_id=auth.uid() AND verification_status='pending' AND COALESCE(is_online,false)=false);

DROP POLICY IF EXISTS dnd_admin_rider_profile_manage ON public.rider_profiles;
CREATE POLICY dnd_admin_rider_profile_manage ON public.rider_profiles
FOR ALL TO authenticated
USING (EXISTS (SELECT 1 FROM public.admin_users a WHERE a.user_id=auth.uid()))
WITH CHECK (EXISTS (SELECT 1 FROM public.admin_users a WHERE a.user_id=auth.uid()));

DROP POLICY IF EXISTS dnd_rider_assignment_read ON public.delivery_assignments;
CREATE POLICY dnd_rider_assignment_read ON public.delivery_assignments
FOR SELECT TO authenticated
USING (
  rider_id=auth.uid()
  OR EXISTS (SELECT 1 FROM public.admin_users a WHERE a.user_id=auth.uid())
);

DROP POLICY IF EXISTS dnd_admin_assignment_manage ON public.delivery_assignments;
CREATE POLICY dnd_admin_assignment_manage ON public.delivery_assignments
FOR ALL TO authenticated
USING (EXISTS (SELECT 1 FROM public.admin_users a WHERE a.user_id=auth.uid()))
WITH CHECK (EXISTS (SELECT 1 FROM public.admin_users a WHERE a.user_id=auth.uid()));

GRANT SELECT,INSERT ON public.rider_profiles TO authenticated;
GRANT SELECT,INSERT,UPDATE,DELETE ON public.delivery_assignments TO authenticated;

-- 4. Rider availability. Only approved riders can go online.
CREATE OR REPLACE FUNCTION public.dnd_rider_set_presence(p_online boolean)
RETURNS boolean
LANGUAGE plpgsql SECURITY DEFINER
SET search_path=public
AS $$
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Please sign in'; END IF;
  UPDATE public.rider_profiles
  SET is_online=COALESCE(p_online,false),updated_at=now()
  WHERE user_id=auth.uid() AND verification_status='approved';
  IF NOT FOUND THEN RAISE EXCEPTION 'Your rider account is not approved yet'; END IF;
  RETURN COALESCE(p_online,false);
END;
$$;

-- 5. Rider delivery status progression.
CREATE OR REPLACE FUNCTION public.dnd_rider_update_delivery(p_assignment_id uuid,p_status text)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER
SET search_path=public
AS $$
DECLARE a public.delivery_assignments%ROWTYPE;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Please sign in'; END IF;
  IF p_status NOT IN ('accepted','arrived_pickup','picked_up','on_the_way','delivered','cancelled') THEN
    RAISE EXCEPTION 'Invalid delivery status';
  END IF;

  SELECT * INTO a FROM public.delivery_assignments
  WHERE id=p_assignment_id AND rider_id=auth.uid()
  FOR UPDATE;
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

  -- Update the order status only when the existing orders table has that column.
  IF EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema='public' AND table_name='orders' AND column_name='order_status'
  ) THEN
    IF p_status='delivered' THEN
      EXECUTE 'UPDATE public.orders SET order_status=''completed'' WHERE id=$1' USING a.order_id;
    ELSIF p_status IN ('picked_up','on_the_way') THEN
      EXECUTE 'UPDATE public.orders SET order_status=''processing'' WHERE id=$1' USING a.order_id;
    ELSIF p_status='cancelled' THEN
      EXECUTE 'UPDATE public.orders SET order_status=''confirmed'' WHERE id=$1' USING a.order_id;
    END IF;
  END IF;

  RETURN jsonb_build_object('assignment_id',p_assignment_id,'status',p_status,'order_id',a.order_id);
END;
$$;

-- 6. Rider's active jobs. JSON extraction keeps this compatible with existing order schemas.
CREATE OR REPLACE FUNCTION public.dnd_rider_my_deliveries()
RETURNS jsonb
LANGUAGE sql SECURITY DEFINER STABLE
SET search_path=public
AS $$
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'assignment_id',a.id,
    'order_id',o.id,
    'status',a.status,
    'assigned_at',a.assigned_at,
    'customer_name',to_jsonb(o)->>'customer_name',
    'customer_phone',to_jsonb(o)->>'customer_phone',
    'delivery_address',to_jsonb(o)->>'delivery_address',
    'items',COALESCE(to_jsonb(o)->'items','[]'::jsonb),
    'total_amount',to_jsonb(o)->'total_amount',
    'order_status',to_jsonb(o)->>'order_status'
  ) ORDER BY a.assigned_at DESC),'[]'::jsonb)
  FROM public.delivery_assignments a
  JOIN public.orders o ON o.id=a.order_id
  WHERE a.rider_id=auth.uid()
    AND a.status NOT IN ('delivered','cancelled');
$$;

-- 7. Customer tracking, validated against the private token hash on the order.
CREATE OR REPLACE FUNCTION public.dnd_customer_delivery_status(p_order_id uuid,p_tracking_token text)
RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER STABLE
SET search_path=public,extensions
AS $$
DECLARE result jsonb;
BEGIN
  SELECT jsonb_build_object(
    'order_id',o.id,
    'order_status',to_jsonb(o)->>'order_status',
    'assignment_status',a.status,
    'rider_name',rp.full_name,
    'rider_phone',rp.phone,
    'vehicle_type',rp.vehicle_type,
    'vehicle_plate',rp.vehicle_plate,
    'updated_at',a.updated_at
  ) INTO result
  FROM public.orders o
  LEFT JOIN LATERAL (
    SELECT * FROM public.delivery_assignments da
    WHERE da.order_id=o.id AND da.status<>'cancelled'
    ORDER BY da.assigned_at DESC LIMIT 1
  ) a ON true
  LEFT JOIN public.rider_profiles rp ON rp.user_id=a.rider_id
  WHERE o.id=p_order_id
    AND to_jsonb(o)->>'tracking_token_hash' =
      encode(extensions.digest(COALESCE(p_tracking_token,''),'sha256'),'hex');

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

-- 8. Realtime updates for the rider portal and owner dashboard.
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_publication WHERE pubname='supabase_realtime') THEN
    BEGIN
      ALTER PUBLICATION supabase_realtime ADD TABLE public.delivery_assignments;
    EXCEPTION WHEN duplicate_object THEN NULL;
    END;
    BEGIN
      ALTER PUBLICATION supabase_realtime ADD TABLE public.rider_profiles;
    EXCEPTION WHEN duplicate_object THEN NULL;
    END;
  END IF;
END $$;

NOTIFY pgrst,'reload schema';
