-- Align trip completion with trip start: task -> driver -> vehicle -> trip.
-- Locking the trip before the vehicle can deadlock against start_trip_with_inspection,
-- which locks the vehicle before inserting an active trip subject to a unique index.
CREATE OR REPLACE FUNCTION public.finish_trip(p_fleet_id uuid, p_trip_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
DECLARE
  v_trip public.trips%rowtype;
  v_driver public.drivers%rowtype;
  v_candidate_driver_id uuid;
  v_candidate_task_id uuid;
  v_candidate_vehicle_id uuid;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'יש להתחבר כדי לסיים נסיעה';
  END IF;
  IF NOT private.is_fleet_member(p_fleet_id) THEN
    RAISE EXCEPTION 'רק חבר צי פעיל יכול לסיים נסיעה';
  END IF;

  -- Read identifiers without locking the trip row. Parent locks are acquired
  -- in the same order used by start_trip_with_inspection.
  SELECT driver_id, task_id, vehicle_id
    INTO v_candidate_driver_id, v_candidate_task_id, v_candidate_vehicle_id
  FROM public.trips
  WHERE id = p_trip_id AND fleet_id = p_fleet_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'הנסיעה לא נמצאה בצי';
  END IF;

  IF v_candidate_task_id IS NOT NULL THEN
    PERFORM 1
    FROM public.tasks
    WHERE id = v_candidate_task_id AND fleet_id = p_fleet_id
    FOR UPDATE;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'המשימה של הנסיעה לא נמצאה בצי';
    END IF;
  END IF;

  SELECT * INTO v_driver
  FROM public.drivers
  WHERE id = v_candidate_driver_id AND fleet_id = p_fleet_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'הנהג של הנסיעה לא נמצא בצי';
  END IF;

  -- Match start_trip_with_inspection: vehicle is locked before trip-row work.
  PERFORM 1
  FROM public.vehicles
  WHERE id = v_candidate_vehicle_id AND fleet_id = p_fleet_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'הרכב של הנסיעה לא נמצא בצי';
  END IF;

  -- Parent locks are held. Now lock and revalidate the trip row.
  SELECT * INTO v_trip
  FROM public.trips
  WHERE id = p_trip_id AND fleet_id = p_fleet_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'הנסיעה לא נמצאה בצי';
  END IF;
  IF v_trip.driver_id IS DISTINCT FROM v_candidate_driver_id
     OR v_trip.task_id IS DISTINCT FROM v_candidate_task_id
     OR v_trip.vehicle_id IS DISTINCT FROM v_candidate_vehicle_id THEN
    RAISE EXCEPTION 'שיוך הנסיעה השתנה במקביל; יש לנסות שוב';
  END IF;
  IF v_trip.status <> 'active' THEN
    RAISE EXCEPTION 'הנסיעה אינה פעילה או שכבר הסתיימה';
  END IF;

  IF NOT private.has_fleet_role(p_fleet_id, array['owner','fleet_manager','dispatcher'])
     AND v_driver.user_id IS DISTINCT FROM auth.uid() THEN
    RAISE EXCEPTION 'רק מנהל הצי או הנהג המשויך לנסיעה יכולים לסיים אותה';
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.trips
    WHERE fleet_id = p_fleet_id
      AND vehicle_id = v_trip.vehicle_id
      AND status = 'active'
      AND id <> p_trip_id
  ) THEN
    UPDATE public.vehicles
    SET status = 'available', updated_at = now()
    WHERE id = v_trip.vehicle_id
      AND fleet_id = p_fleet_id
      AND status = 'on_trip';
  END IF;

  UPDATE public.trips
  SET status = 'completed', ended_at = now(), updated_at = now()
  WHERE id = p_trip_id AND fleet_id = p_fleet_id;

  IF v_trip.task_id IS NOT NULL THEN
    UPDATE public.tasks
    SET status = 'completed', updated_at = now()
    WHERE id = v_trip.task_id AND fleet_id = p_fleet_id;
  END IF;
END;
$function$;
