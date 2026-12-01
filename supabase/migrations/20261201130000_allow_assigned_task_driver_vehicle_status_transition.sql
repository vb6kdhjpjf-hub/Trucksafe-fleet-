-- Allow the authenticated driver assigned to a task to perform only the
-- vehicle status transition required by the secured trip lifecycle RPCs.
-- This does not grant general vehicle-update access to drivers.
CREATE OR REPLACE FUNCTION public.guard_driver_vehicle_update()
RETURNS trigger
LANGUAGE plpgsql
SET search_path TO ''
AS $function$
BEGIN
  IF private.has_fleet_role(
    OLD.fleet_id,
    ARRAY['owner','fleet_manager','dispatcher']::text[]
  ) THEN
    RETURN NEW;
  END IF;

  -- Preserve direct vehicle-to-driver assignment support, and also recognize
  -- the task-based assignment used by start_trip_with_inspection/finish_trip.
  -- The task must be in a live work state and both records must belong to
  -- the same fleet; the driver's authenticated user id must match.
  IF NOT EXISTS (
    SELECT 1
    FROM public.drivers d
    WHERE d.id = OLD.assigned_driver_id
      AND d.fleet_id = OLD.fleet_id
      AND d.user_id = (SELECT auth.uid())
  )
  AND NOT EXISTS (
    SELECT 1
    FROM public.tasks t
    JOIN public.drivers d
      ON d.id = t.assigned_driver_id
     AND d.fleet_id = t.fleet_id
    WHERE t.fleet_id = OLD.fleet_id
      AND t.assigned_vehicle_id = OLD.id
      AND t.status IN ('pending','assigned','in_progress')
      AND d.user_id = (SELECT auth.uid())
  ) THEN
    RAISE EXCEPTION 'אין הרשאה לעדכן רכב זה';
  END IF;

  -- Drivers may change only status/timestamp, never vehicle identity,
  -- specifications, registration evidence, or fleet ownership.
  IF (to_jsonb(NEW) - ARRAY['status','updated_at'])
       IS DISTINCT FROM
     (to_jsonb(OLD) - ARRAY['status','updated_at']) THEN
    RAISE EXCEPTION 'נהג רשאי לעדכן רק את סטטוס הרכב';
  END IF;

  IF NOT (
    (OLD.status IN ('available','assigned') AND NEW.status = 'on_trip')
    OR (OLD.status = 'on_trip' AND NEW.status = 'available')
  ) THEN
    RAISE EXCEPTION 'מעבר סטטוס הרכב אינו מורשה';
  END IF;

  RETURN NEW;
END;
$function$;

-- Trigger-only function: PostgreSQL invokes it through the existing trigger.
REVOKE ALL ON FUNCTION public.guard_driver_vehicle_update()
  FROM PUBLIC, anon, authenticated;
