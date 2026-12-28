-- DND FOODSTUFF — INTEGRATED DELIVERY OPERATIONS EXTENSION
-- Adds live rider location, customer/rider delivery chat, rider earnings and payout requests.
-- Keeps existing orders, rider profiles, assignments, customer chat and payment flows.
-- Run once in Supabase SQL Editor AFTER DND-RIDER-DELIVERY-PLATFORM.sql.

CREATE TABLE IF NOT EXISTS public.rider_locations (
  rider_id uuid PRIMARY KEY REFERENCES public.rider_profiles(user_id) ON DELETE CASCADE,
  latitude double precision NOT NULL,
  longitude double precision NOT NULL,
  heading double precision,
  speed double precision,
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT dnd_rider_location_lat CHECK (latitude BETWEEN -90 AND 90),
  CONSTRAINT dnd_rider_location_lng CHECK (longitude BETWEEN -180 AND 180)
);

-- Existing installations may already have this table without the GPS metadata columns.
ALTER TABLE public.rider_locations
  ADD COLUMN IF NOT EXISTS heading double precision,
  ADD COLUMN IF NOT EXISTS speed double precision;

CREATE TABLE IF NOT EXISTS public.delivery_messages (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  assignment_id uuid NOT NULL REFERENCES public.delivery_assignments(id) ON DELETE CASCADE,
  order_id uuid NOT NULL REFERENCES public.orders(id) ON DELETE CASCADE,
  sender_id uuid REFERENCES auth.users(id) ON DELETE SET NULL,
  sender_role text NOT NULL CHECK (sender_role IN ('customer','rider','admin')),
  message text NOT NULL CHECK (length(trim(message)) BETWEEN 1 AND 2000),
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.rider_earnings (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  rider_id uuid NOT NULL REFERENCES public.rider_profiles(user_id) ON DELETE CASCADE,
  assignment_id uuid NOT NULL UNIQUE REFERENCES public.delivery_assignments(id) ON DELETE CASCADE,
  order_id uuid NOT NULL REFERENCES public.orders(id) ON DELETE CASCADE,
  delivery_fee numeric(12,2) NOT NULL DEFAULT 0,
  platform_commission numeric(12,2) NOT NULL DEFAULT 0,
  net_earning numeric(12,2) NOT NULL DEFAULT 0,
  status text NOT NULL DEFAULT 'available' CHECK (status IN ('available','requested','paid')),
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.rider_payout_requests (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  rider_id uuid NOT NULL REFERENCES public.rider_profiles(user_id) ON DELETE CASCADE,
  amount numeric(12,2) NOT NULL CHECK (amount > 0),
  bank_name text NOT NULL,
  account_name text NOT NULL,
  account_number text NOT NULL,
  status text NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','approved','rejected','paid')),
  admin_note text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS dnd_delivery_messages_assignment_time
  ON public.delivery_messages(assignment_id, created_at);
CREATE INDEX IF NOT EXISTS dnd_rider_earnings_rider_time
  ON public.rider_earnings(rider_id, created_at DESC);
CREATE INDEX IF NOT EXISTS dnd_rider_payout_status_time
  ON public.rider_payout_requests(status, created_at DESC);

ALTER TABLE public.rider_locations ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.delivery_messages ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.rider_earnings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.rider_payout_requests ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS dnd_location_rider_admin_read ON public.rider_locations;
CREATE POLICY dnd_location_rider_admin_read ON public.rider_locations
FOR SELECT TO authenticated USING (
  rider_id=auth.uid() OR EXISTS (SELECT 1 FROM public.admin_users a WHERE a.user_id=auth.uid())
);

DROP POLICY IF EXISTS dnd_messages_participant_read ON public.delivery_messages;
CREATE POLICY dnd_messages_participant_read ON public.delivery_messages
FOR SELECT TO authenticated USING (
  sender_id=auth.uid()
  OR EXISTS (SELECT 1 FROM public.delivery_assignments da WHERE da.id=assignment_id AND da.rider_id=auth.uid())
  OR EXISTS (SELECT 1 FROM public.admin_users a WHERE a.user_id=auth.uid())
);

DROP POLICY IF EXISTS dnd_earnings_owner_admin_read ON public.rider_earnings;
CREATE POLICY dnd_earnings_owner_admin_read ON public.rider_earnings
FOR SELECT TO authenticated USING (
  rider_id=auth.uid() OR EXISTS (SELECT 1 FROM public.admin_users a WHERE a.user_id=auth.uid())
);

DROP POLICY IF EXISTS dnd_payout_owner_admin_read ON public.rider_payout_requests;
CREATE POLICY dnd_payout_owner_admin_read ON public.rider_payout_requests
FOR SELECT TO authenticated USING (
  rider_id=auth.uid() OR EXISTS (SELECT 1 FROM public.admin_users a WHERE a.user_id=auth.uid())
);

GRANT SELECT ON public.rider_locations, public.delivery_messages,
  public.rider_earnings, public.rider_payout_requests TO authenticated;

-- Rider GPS updates: only the signed-in, approved rider can update their own location.
CREATE OR REPLACE FUNCTION public.dnd_rider_update_location(
  p_latitude double precision, p_longitude double precision,
  p_heading double precision DEFAULT NULL, p_speed double precision DEFAULT NULL
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Please sign in'; END IF;
  IF p_latitude NOT BETWEEN -90 AND 90 OR p_longitude NOT BETWEEN -180 AND 180 THEN
    RAISE EXCEPTION 'Invalid GPS coordinates';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.rider_profiles
    WHERE user_id=auth.uid() AND verification_status='approved' AND is_online=true) THEN
    RAISE EXCEPTION 'Go online with an approved rider account before sharing location';
  END IF;
  INSERT INTO public.rider_locations(rider_id,latitude,longitude,heading,speed,updated_at)
  VALUES(auth.uid(),p_latitude,p_longitude,p_heading,p_speed,now())
  ON CONFLICT(rider_id) DO UPDATE SET latitude=excluded.latitude,
    longitude=excluded.longitude,heading=excluded.heading,speed=excluded.speed,updated_at=now();
  RETURN jsonb_build_object('updated',true,'updated_at',now());
END $$;

-- Customer tracking uses the same private order token already issued at checkout.
CREATE OR REPLACE FUNCTION public.dnd_customer_delivery_live(p_order_id uuid,p_tracking_token text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER STABLE
SET search_path=public,extensions AS $$
DECLARE result jsonb;
BEGIN
  SELECT jsonb_build_object(
    'order_id',o.id,'order_status',to_jsonb(o)->>'order_status',
    'assignment_id',a.id,'assignment_status',a.status,
    'rider_name',rp.full_name,'rider_phone',rp.phone,
    'vehicle_type',rp.vehicle_type,'vehicle_plate',rp.vehicle_plate,
    'latitude',rl.latitude,'longitude',rl.longitude,
    'location_updated_at',rl.updated_at,'delivery_updated_at',a.updated_at
  ) INTO result
  FROM public.orders o
  LEFT JOIN LATERAL (
    SELECT * FROM public.delivery_assignments da
    WHERE da.order_id=o.id AND da.status<>'cancelled'
    ORDER BY da.assigned_at DESC LIMIT 1
  ) a ON true
  LEFT JOIN public.rider_profiles rp ON rp.user_id=a.rider_id
  LEFT JOIN public.rider_locations rl ON rl.rider_id=a.rider_id
  WHERE o.id=p_order_id AND to_jsonb(o)->>'tracking_token_hash' =
    encode(extensions.digest(COALESCE(p_tracking_token,''),'sha256'),'hex');
  IF result IS NULL THEN RAISE EXCEPTION 'Order reference or tracking key is incorrect'; END IF;
  RETURN result;
END $$;

CREATE OR REPLACE FUNCTION public.dnd_customer_delivery_messages(p_order_id uuid,p_tracking_token text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER STABLE
SET search_path=public,extensions AS $$
DECLARE result jsonb;
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.orders o WHERE o.id=p_order_id
    AND to_jsonb(o)->>'tracking_token_hash' =
      encode(extensions.digest(COALESCE(p_tracking_token,''),'sha256'),'hex')) THEN
    RAISE EXCEPTION 'Order reference or tracking key is incorrect';
  END IF;
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id',m.id,'sender_role',m.sender_role,'message',m.message,'created_at',m.created_at
  ) ORDER BY m.created_at),'[]'::jsonb) INTO result
  FROM public.delivery_messages m WHERE m.order_id=p_order_id;
  RETURN result;
END $$;

CREATE OR REPLACE FUNCTION public.dnd_customer_send_delivery_message(
  p_order_id uuid,p_tracking_token text,p_message text
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path=public,extensions AS $$
DECLARE a public.delivery_assignments%ROWTYPE; new_id uuid;
BEGIN
  IF length(trim(COALESCE(p_message,''))) NOT BETWEEN 1 AND 2000 THEN
    RAISE EXCEPTION 'Message must contain 1–2000 characters';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.orders o WHERE o.id=p_order_id
    AND to_jsonb(o)->>'tracking_token_hash' =
      encode(extensions.digest(COALESCE(p_tracking_token,''),'sha256'),'hex')) THEN
    RAISE EXCEPTION 'Order reference or tracking key is incorrect';
  END IF;
  SELECT * INTO a FROM public.delivery_assignments
    WHERE order_id=p_order_id AND status NOT IN ('cancelled','delivered')
    ORDER BY assigned_at DESC LIMIT 1;
  IF a.id IS NULL THEN RAISE EXCEPTION 'A rider has not been assigned to this order yet'; END IF;
  INSERT INTO public.delivery_messages(assignment_id,order_id,sender_role,message)
    VALUES(a.id,p_order_id,'customer',trim(p_message)) RETURNING id INTO new_id;
  RETURN jsonb_build_object('id',new_id,'sent',true);
END $$;

CREATE OR REPLACE FUNCTION public.dnd_rider_delivery_messages(p_assignment_id uuid)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER STABLE SET search_path=public AS $$
DECLARE result jsonb;
BEGIN
  IF auth.uid() IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.delivery_assignments a
    WHERE a.id=p_assignment_id AND (a.rider_id=auth.uid()
      OR EXISTS (SELECT 1 FROM public.admin_users u WHERE u.user_id=auth.uid()))
  ) THEN RAISE EXCEPTION 'You are not allowed to view this delivery chat'; END IF;
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'id',m.id,'sender_role',m.sender_role,'message',m.message,'created_at',m.created_at
  ) ORDER BY m.created_at),'[]'::jsonb) INTO result
  FROM public.delivery_messages m WHERE m.assignment_id=p_assignment_id;
  RETURN result;
END $$;

CREATE OR REPLACE FUNCTION public.dnd_rider_send_delivery_message(p_assignment_id uuid,p_message text)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE a public.delivery_assignments%ROWTYPE; new_id uuid; sender text;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Please sign in'; END IF;
  IF length(trim(COALESCE(p_message,''))) NOT BETWEEN 1 AND 2000 THEN
    RAISE EXCEPTION 'Message must contain 1–2000 characters';
  END IF;
  SELECT * INTO a FROM public.delivery_assignments WHERE id=p_assignment_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Delivery not found'; END IF;
  IF a.rider_id=auth.uid() THEN sender:='rider';
  ELSIF EXISTS(SELECT 1 FROM public.admin_users WHERE user_id=auth.uid()) THEN sender:='admin';
  ELSE RAISE EXCEPTION 'You are not allowed to message this customer'; END IF;
  INSERT INTO public.delivery_messages(assignment_id,order_id,sender_id,sender_role,message)
    VALUES(a.id,a.order_id,auth.uid(),sender,trim(p_message)) RETURNING id INTO new_id;
  RETURN jsonb_build_object('id',new_id,'sent',true);
END $$;

CREATE OR REPLACE FUNCTION public.dnd_rider_my_earnings()
RETURNS jsonb LANGUAGE sql SECURITY DEFINER STABLE SET search_path=public AS $$
  SELECT jsonb_build_object(
    'total',COALESCE(sum(net_earning),0),
    'available',COALESCE(sum(net_earning) FILTER(WHERE status='available'),0),
    'requested',COALESCE(sum(net_earning) FILTER(WHERE status='requested'),0),
    'paid',COALESCE(sum(net_earning) FILTER(WHERE status='paid'),0),
    'deliveries',count(*),
    'history',COALESCE(jsonb_agg(jsonb_build_object(
      'assignment_id',assignment_id,'order_id',order_id,'delivery_fee',delivery_fee,
      'commission',platform_commission,'net_earning',net_earning,'status',status,'created_at',created_at
    ) ORDER BY created_at DESC),'[]'::jsonb)
  ) FROM public.rider_earnings WHERE rider_id=auth.uid();
$$;

CREATE OR REPLACE FUNCTION public.dnd_rider_request_payout(
  p_amount numeric,p_bank_name text,p_account_name text,p_account_number text
) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE available_amount numeric; payout_id uuid;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Please sign in'; END IF;
  IF p_amount<=0 OR length(trim(p_bank_name))=0 OR length(trim(p_account_name))=0
    OR p_account_number !~ '^[0-9]{8,20}$' THEN RAISE EXCEPTION 'Enter a valid amount and bank details'; END IF;
  SELECT COALESCE(sum(net_earning),0) INTO available_amount
    FROM public.rider_earnings WHERE rider_id=auth.uid() AND status='available';
  IF p_amount<>available_amount THEN RAISE EXCEPTION 'For this first release, request your full available balance: %', available_amount; END IF;
  INSERT INTO public.rider_payout_requests(rider_id,amount,bank_name,account_name,account_number)
    VALUES(auth.uid(),p_amount,trim(p_bank_name),trim(p_account_name),trim(p_account_number))
    RETURNING id INTO payout_id;
  UPDATE public.rider_earnings SET status='requested'
    WHERE rider_id=auth.uid() AND status='available';
  RETURN payout_id;
END $$;

-- Create one rider earning when a delivery is marked delivered. Delivery fee is passed
-- through without an assumed platform commission; the owner can set a policy later.
CREATE OR REPLACE FUNCTION public.dnd_record_rider_earning()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE fee numeric(12,2);
BEGIN
  IF NEW.status='delivered' AND OLD.status IS DISTINCT FROM 'delivered' THEN
    SELECT COALESCE(NULLIF(to_jsonb(o)->>'delivery_fee','')::numeric,0)
      INTO fee FROM public.orders o WHERE o.id=NEW.order_id;
    INSERT INTO public.rider_earnings(rider_id,assignment_id,order_id,delivery_fee,platform_commission,net_earning)
      VALUES(NEW.rider_id,NEW.id,NEW.order_id,COALESCE(fee,0),0,COALESCE(fee,0))
      ON CONFLICT(assignment_id) DO NOTHING;
  END IF;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS dnd_record_rider_earning_after_delivery ON public.delivery_assignments;
CREATE TRIGGER dnd_record_rider_earning_after_delivery
AFTER UPDATE OF status ON public.delivery_assignments
FOR EACH ROW EXECUTE FUNCTION public.dnd_record_rider_earning();

-- Automatic dispatch to the longest-waiting approved online rider when an order arrives.
CREATE OR REPLACE FUNCTION public.dnd_auto_dispatch_new_order()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE selected_rider uuid;
BEGIN
  -- Do not dispatch unpaid or unconfirmed orders. Admin confirmation/payment verification triggers dispatch.
  IF COALESCE(to_jsonb(NEW)->>'order_status','')<>'confirmed'
     AND COALESCE(to_jsonb(NEW)->>'payment_status','')<>'verified' THEN
    RETURN NEW;
  END IF;
  IF EXISTS (SELECT 1 FROM public.delivery_assignments WHERE order_id=NEW.id
    AND status IN ('offered','accepted','arrived_pickup','picked_up','on_the_way')) THEN
    RETURN NEW;
  END IF;
  SELECT rp.user_id INTO selected_rider
  FROM public.rider_profiles rp
  WHERE rp.verification_status='approved' AND rp.is_online=true
    AND NOT EXISTS (SELECT 1 FROM public.delivery_assignments da
      WHERE da.rider_id=rp.user_id AND da.status IN ('offered','accepted','arrived_pickup','picked_up','on_the_way'))
  ORDER BY (SELECT max(da.assigned_at) FROM public.delivery_assignments da WHERE da.rider_id=rp.user_id) NULLS FIRST,
    rp.created_at
  LIMIT 1;
  IF selected_rider IS NOT NULL THEN
    INSERT INTO public.delivery_assignments(order_id,rider_id,status,delivery_address)
      VALUES(NEW.id,selected_rider,'offered',COALESCE(NULLIF(trim(NEW.delivery_address),''),'Address to be confirmed by DND'));
  END IF;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS dnd_auto_dispatch_order_insert ON public.orders;
DROP TRIGGER IF EXISTS dnd_auto_dispatch_order_confirmed ON public.orders;
CREATE TRIGGER dnd_auto_dispatch_order_confirmed
AFTER UPDATE OF order_status,payment_status ON public.orders
FOR EACH ROW EXECUTE FUNCTION public.dnd_auto_dispatch_new_order();

-- Re-offer declined jobs to another eligible online rider.
CREATE OR REPLACE FUNCTION public.dnd_reassign_declined_delivery()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE selected_rider uuid;
BEGIN
  IF NEW.status='cancelled' AND OLD.status='offered' THEN
    SELECT rp.user_id INTO selected_rider FROM public.rider_profiles rp
    WHERE rp.verification_status='approved' AND rp.is_online=true AND rp.user_id<>NEW.rider_id
      AND NOT EXISTS (SELECT 1 FROM public.delivery_assignments da
        WHERE da.rider_id=rp.user_id AND da.status IN ('offered','accepted','arrived_pickup','picked_up','on_the_way'))
    ORDER BY (SELECT max(da.assigned_at) FROM public.delivery_assignments da WHERE da.rider_id=rp.user_id) NULLS FIRST
    LIMIT 1;
    IF selected_rider IS NOT NULL THEN
      INSERT INTO public.delivery_assignments(order_id,rider_id,status,delivery_address)
        SELECT NEW.order_id,selected_rider,'offered',COALESCE(NULLIF(trim(o.delivery_address),''),'Address to be confirmed by DND')
        FROM public.orders o WHERE o.id=NEW.order_id;
    END IF;
  END IF;
  RETURN NEW;
END $$;

DROP TRIGGER IF EXISTS dnd_reassign_declined_delivery_after_update ON public.delivery_assignments;
CREATE TRIGGER dnd_reassign_declined_delivery_after_update
AFTER UPDATE OF status ON public.delivery_assignments
FOR EACH ROW EXECUTE FUNCTION public.dnd_reassign_declined_delivery();

-- Admin-only payout review functions.
CREATE OR REPLACE FUNCTION public.dnd_admin_review_payout(p_request_id uuid,p_status text,p_note text DEFAULT NULL)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE p public.rider_payout_requests%ROWTYPE;
BEGIN
  IF auth.uid() IS NULL OR NOT EXISTS(SELECT 1 FROM public.admin_users WHERE user_id=auth.uid()) THEN
    RAISE EXCEPTION 'Admin access required';
  END IF;
  IF p_status NOT IN ('approved','rejected','paid') THEN RAISE EXCEPTION 'Invalid payout status'; END IF;
  SELECT * INTO p FROM public.rider_payout_requests WHERE id=p_request_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Payout request not found'; END IF;
  UPDATE public.rider_payout_requests SET status=p_status,admin_note=p_note,updated_at=now()
    WHERE id=p_request_id;
  IF p_status='paid' THEN
    UPDATE public.rider_earnings SET status='paid'
      WHERE rider_id=p.rider_id AND status='requested';
  ELSIF p_status='rejected' THEN
    UPDATE public.rider_earnings SET status='available'
      WHERE rider_id=p.rider_id AND status='requested';
  END IF;
  RETURN jsonb_build_object('request_id',p_request_id,'status',p_status);
END $$;

REVOKE ALL ON FUNCTION public.dnd_rider_update_location(double precision,double precision,double precision,double precision) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.dnd_customer_delivery_live(uuid,text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.dnd_customer_delivery_messages(uuid,text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.dnd_customer_send_delivery_message(uuid,text,text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.dnd_rider_delivery_messages(uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.dnd_rider_send_delivery_message(uuid,text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.dnd_rider_my_earnings() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.dnd_rider_request_payout(numeric,text,text,text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.dnd_admin_review_payout(uuid,text,text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.dnd_rider_update_location(double precision,double precision,double precision,double precision) TO authenticated;
GRANT EXECUTE ON FUNCTION public.dnd_customer_delivery_live(uuid,text) TO anon,authenticated;
GRANT EXECUTE ON FUNCTION public.dnd_customer_delivery_messages(uuid,text) TO anon,authenticated;
GRANT EXECUTE ON FUNCTION public.dnd_customer_send_delivery_message(uuid,text,text) TO anon,authenticated;
GRANT EXECUTE ON FUNCTION public.dnd_rider_delivery_messages(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.dnd_rider_send_delivery_message(uuid,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.dnd_rider_my_earnings() TO authenticated;
GRANT EXECUTE ON FUNCTION public.dnd_rider_request_payout(numeric,text,text,text) TO authenticated;
GRANT EXECUTE ON FUNCTION public.dnd_admin_review_payout(uuid,text,text) TO authenticated;

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_publication WHERE pubname='supabase_realtime') THEN
    BEGIN ALTER PUBLICATION supabase_realtime ADD TABLE public.rider_locations;
    EXCEPTION WHEN duplicate_object THEN NULL; END;
    BEGIN ALTER PUBLICATION supabase_realtime ADD TABLE public.delivery_messages;
    EXCEPTION WHEN duplicate_object THEN NULL; END;
    BEGIN ALTER PUBLICATION supabase_realtime ADD TABLE public.rider_earnings;
    EXCEPTION WHEN duplicate_object THEN NULL; END;
    BEGIN ALTER PUBLICATION supabase_realtime ADD TABLE public.rider_payout_requests;
    EXCEPTION WHEN duplicate_object THEN NULL; END;
  END IF;
END $$;

NOTIFY pgrst,'reload schema';
