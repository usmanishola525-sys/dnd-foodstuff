-- DND RIDER GPS RECOVERY
-- Run this once in the Supabase project used by the live DND Foodstuff website.
-- This creates a fresh two-argument RPC so the rider page no longer depends
-- on the old four-argument RPC signature.

BEGIN;

ALTER TABLE public.rider_locations
  ADD COLUMN IF NOT EXISTS heading double precision,
  ADD COLUMN IF NOT EXISTS speed double precision;

CREATE OR REPLACE FUNCTION public.dnd_rider_update_location_v2(
  p_latitude double precision,
  p_longitude double precision
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $function$
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Please sign in';
  END IF;

  IF p_latitude IS NULL OR p_longitude IS NULL
     OR p_latitude NOT BETWEEN -90 AND 90
     OR p_longitude NOT BETWEEN -180 AND 180 THEN
    RAISE EXCEPTION 'Invalid GPS coordinates';
  END IF;

  IF NOT EXISTS (
    SELECT 1
    FROM public.rider_profiles
    WHERE user_id = auth.uid()
      AND verification_status = 'approved'
      AND is_online = true
  ) THEN
    RAISE EXCEPTION 'Your approved rider account must be online before sharing location';
  END IF;

  INSERT INTO public.rider_locations
    (rider_id, latitude, longitude, heading, speed, updated_at)
  VALUES
    (auth.uid(), p_latitude, p_longitude, NULL, NULL, now())
  ON CONFLICT (rider_id) DO UPDATE
    SET latitude = EXCLUDED.latitude,
        longitude = EXCLUDED.longitude,
        heading = NULL,
        speed = NULL,
        updated_at = now();

  RETURN jsonb_build_object(
    'success', true,
    'message', 'Rider location updated',
    'updated_at', now()
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.dnd_rider_update_location_v2(double precision, double precision) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.dnd_rider_update_location_v2(double precision, double precision) TO authenticated;

NOTIFY pgrst, 'reload schema';

COMMIT;
