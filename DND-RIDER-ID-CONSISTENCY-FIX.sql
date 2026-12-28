-- DND FOODSTUFF — RIDER ID CONSISTENCY MIGRATION
-- Canonical rule: delivery_assignments.rider_id stores rider_profiles.user_id
-- (the authenticated Supabase Auth user UUID), not rider_profiles.id.
-- This matches rider.html, admin.html, GPS, earnings, chat and existing RPC logic.
-- Preserves rider profiles, orders and assignments. Stops safely if IDs cannot be mapped.

BEGIN;

-- A. Validate the rider identity column before changing any assignments.
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema='public' AND table_name='rider_profiles' AND column_name='user_id'
  ) THEN
    RAISE EXCEPTION 'Migration stopped: public.rider_profiles.user_id is missing.';
  END IF;

  IF EXISTS (SELECT 1 FROM public.rider_profiles WHERE user_id IS NULL) THEN
    RAISE EXCEPTION 'Migration stopped: a rider profile has no user_id. Link the profile to its Auth user first.';
  END IF;

  IF EXISTS (
    SELECT user_id FROM public.rider_profiles
    GROUP BY user_id HAVING count(*) > 1
  ) THEN
    RAISE EXCEPTION 'Migration stopped: duplicate rider_profiles.user_id values exist.';
  END IF;
END
$$;

-- D. Drop the old FK BEFORE converting values. Otherwise PostgreSQL would
--    reject the update because the new user UUID is not the old referenced id.
DO $
DECLARE fk_name text;
BEGIN
  FOR fk_name IN
    SELECT conname
    FROM pg_constraint
    WHERE conrelid='public.delivery_assignments'::regclass
      AND confrelid='public.rider_profiles'::regclass
      AND contype='f'
  LOOP
    EXECUTE format('ALTER TABLE public.delivery_assignments DROP CONSTRAINT %I',fk_name);
  END LOOP;
END
$;

-- B. Convert existing assignments from the old profile primary key (id)
--    to the authenticated user UUID (user_id). If id is not present, this
--    simply leaves assignments that already use user_id unchanged.
DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema='public' AND table_name='rider_profiles' AND column_name='id'
  ) THEN
    EXECUTE '
      UPDATE public.delivery_assignments AS da
      SET rider_id = rp.user_id
      FROM public.rider_profiles AS rp
      WHERE da.rider_id = rp.id
        AND rp.user_id IS NOT NULL
        AND da.rider_id IS DISTINCT FROM rp.user_id
    ';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.delivery_assignments da
    LEFT JOIN public.rider_profiles rp ON rp.user_id=da.rider_id
    WHERE rp.user_id IS NULL
  ) THEN
    RAISE EXCEPTION 'Migration stopped: one or more delivery assignments cannot be matched to rider_profiles.user_id. No changes were committed.';
  END IF;
END
$$;

-- C. Ensure user_id is a valid unique foreign-key target.
CREATE UNIQUE INDEX IF NOT EXISTS dnd_rider_profiles_user_id_uidx
ON public.rider_profiles(user_id);

-- D. Install the correct FK after all existing assignment IDs are converted.
ALTER TABLE public.delivery_assignments
  ALTER COLUMN rider_id SET NOT NULL;

ALTER TABLE public.delivery_assignments
  ADD CONSTRAINT delivery_assignments_rider_id_fkey
  FOREIGN KEY (rider_id)
  REFERENCES public.rider_profiles(user_id)
  ON DELETE RESTRICT;

-- E. Correct row-level access: a rider can see assignments for their Auth UUID.
DROP POLICY IF EXISTS dnd_rider_assignment_read ON public.delivery_assignments;
CREATE POLICY dnd_rider_assignment_read ON public.delivery_assignments
FOR SELECT TO authenticated
USING (
  rider_id=auth.uid()
  OR EXISTS (SELECT 1 FROM public.admin_users a WHERE a.user_id=auth.uid())
);

-- F. Automatic dispatch uses user_id, which is now the FK target.
CREATE OR REPLACE FUNCTION public.dnd_auto_dispatch_new_order()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=public
AS $$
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
      COALESCE(NULLIF(trim(to_jsonb(NEW)->>'delivery_address'),''),'Address to be confirmed by DND')
    );
  END IF;

  RETURN NEW;
END
$$;

-- G. A declined offer is reissued to another available approved rider.
CREATE OR REPLACE FUNCTION public.dnd_reassign_declined_delivery()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path=public
AS $$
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
    ) NULLS FIRST, rp.created_at
    LIMIT 1;

    IF selected_rider IS NOT NULL THEN
      INSERT INTO public.delivery_assignments
        (order_id,rider_id,status,delivery_address)
      SELECT
        NEW.order_id,
        selected_rider,
        'offered',
        COALESCE(NULLIF(trim(to_jsonb(o)->>'delivery_address'),''),'Address to be confirmed by DND')
      FROM public.orders o
      WHERE o.id=NEW.order_id;
    END IF;
  END IF;
  RETURN NEW;
END
$$;

-- Recreate triggers explicitly so the corrected functions are active.
DROP TRIGGER IF EXISTS dnd_auto_dispatch_order_insert ON public.orders;
DROP TRIGGER IF EXISTS dnd_auto_dispatch_order_confirmed ON public.orders;
CREATE TRIGGER dnd_auto_dispatch_order_confirmed
AFTER UPDATE OF order_status,payment_status ON public.orders
FOR EACH ROW
EXECUTE FUNCTION public.dnd_auto_dispatch_new_order();

DROP TRIGGER IF EXISTS dnd_reassign_declined_delivery_after_update ON public.delivery_assignments;
CREATE TRIGGER dnd_reassign_declined_delivery_after_update
AFTER UPDATE OF status ON public.delivery_assignments
FOR EACH ROW
EXECUTE FUNCTION public.dnd_reassign_declined_delivery();

NOTIFY pgrst,'reload schema';

COMMIT;
