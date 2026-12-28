-- DND FOODSTUFF HOTFIX: preserve the customer's delivery address during rider dispatch.
-- Run this ONCE in Supabase SQL Editor. Safe for existing orders and assignments.

CREATE OR REPLACE FUNCTION public.dnd_auto_dispatch_new_order()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE selected_rider uuid;
BEGIN
  IF COALESCE(to_jsonb(NEW)->>'order_status','')<>'confirmed'
     AND COALESCE(to_jsonb(NEW)->>'payment_status','')<>'verified' THEN
    RETURN NEW;
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.delivery_assignments
    WHERE order_id=NEW.id
      AND status IN ('offered','accepted','arrived_pickup','picked_up','on_the_way')
  ) THEN
    RETURN NEW;
  END IF;

  SELECT rp.user_id INTO selected_rider
  FROM public.rider_profiles rp
  WHERE rp.verification_status='approved'
    AND rp.is_online=true
    AND NOT EXISTS (
      SELECT 1 FROM public.delivery_assignments da
      WHERE da.rider_id=rp.user_id
        AND da.status IN ('offered','accepted','arrived_pickup','picked_up','on_the_way')
    )
  ORDER BY (
    SELECT max(da.assigned_at)
    FROM public.delivery_assignments da
    WHERE da.rider_id=rp.user_id
  ) NULLS FIRST, rp.created_at
  LIMIT 1;

  IF selected_rider IS NOT NULL THEN
    INSERT INTO public.delivery_assignments
      (order_id,rider_id,status,delivery_address)
    VALUES (
      NEW.id,
      selected_rider,
      'offered',
      COALESCE(NULLIF(trim(NEW.delivery_address),''),'Address to be confirmed by DND')
    );
  END IF;

  RETURN NEW;
END $$;

CREATE OR REPLACE FUNCTION public.dnd_reassign_declined_delivery()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path=public AS $$
DECLARE selected_rider uuid;
BEGIN
  IF NEW.status='cancelled' AND OLD.status='offered' THEN
    SELECT rp.user_id INTO selected_rider
    FROM public.rider_profiles rp
    WHERE rp.verification_status='approved'
      AND rp.is_online=true
      AND rp.user_id<>NEW.rider_id
      AND NOT EXISTS (
        SELECT 1 FROM public.delivery_assignments da
        WHERE da.rider_id=rp.user_id
          AND da.status IN ('offered','accepted','arrived_pickup','picked_up','on_the_way')
      )
    ORDER BY (
      SELECT max(da.assigned_at)
      FROM public.delivery_assignments da
      WHERE da.rider_id=rp.user_id
    ) NULLS FIRST
    LIMIT 1;

    IF selected_rider IS NOT NULL THEN
      INSERT INTO public.delivery_assignments
        (order_id,rider_id,status,delivery_address)
      SELECT
        NEW.order_id,
        selected_rider,
        'offered',
        COALESCE(NULLIF(trim(o.delivery_address),''),'Address to be confirmed by DND')
      FROM public.orders o
      WHERE o.id=NEW.order_id;
    END IF;
  END IF;

  RETURN NEW;
END $$;

NOTIFY pgrst,'reload schema';
