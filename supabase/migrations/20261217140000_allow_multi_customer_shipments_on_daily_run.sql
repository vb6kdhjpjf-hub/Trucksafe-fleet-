-- A planned daily distribution run may contain multiple customer-specific shipments
-- for the same driver and vehicle. The run is the shared operational reservation;
-- every shipment remains independently linked to its customer and delivery stops.

CREATE OR REPLACE FUNCTION private.reject_shipment_vehicle_if_other_work_active()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF NEW.assigned_vehicle_id IS NULL
     OR NEW.status NOT IN ('planned','assigned','in_transit','partially_delivered','delivery_exception') THEN
    RETURN NEW;
  END IF;

  PERFORM 1
  FROM public.vehicles v
  WHERE v.fleet_id = NEW.fleet_id
    AND v.id = NEW.assigned_vehicle_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Assigned vehicle does not belong to this fleet';
  END IF;

  -- Multiple open shipments may share a vehicle only when they are for the
  -- same driver and Israel-local work date of an existing planned daily run.
  -- Activation later requires every open shipment and every pending delivery
  -- stop to be attached to that exact run before dispatch can begin.
  IF EXISTS (
    SELECT 1
    FROM public.shipments s
    WHERE s.fleet_id = NEW.fleet_id
      AND s.assigned_vehicle_id = NEW.assigned_vehicle_id
      AND s.id IS DISTINCT FROM NEW.id
      AND s.status IN ('planned','assigned','in_transit','partially_delivered','delivery_exception')
      AND (
        s.assigned_driver_id IS DISTINCT FROM NEW.assigned_driver_id
        OR s.scheduled_at IS NULL
        OR NEW.scheduled_at IS NULL
        OR (s.scheduled_at AT TIME ZONE 'Asia/Jerusalem')::date
             IS DISTINCT FROM (NEW.scheduled_at AT TIME ZONE 'Asia/Jerusalem')::date
        OR NOT EXISTS (
          SELECT 1
          FROM public.daily_work_plans p
          WHERE p.fleet_id = NEW.fleet_id
            AND p.vehicle_id = NEW.assigned_vehicle_id
            AND p.driver_id = NEW.assigned_driver_id
            AND p.work_date = (NEW.scheduled_at AT TIME ZONE 'Asia/Jerusalem')::date
            AND p.status = 'planned'
        )
      )
  ) THEN
    RAISE EXCEPTION 'Vehicle is already assigned to another open shipment outside the same planned daily run';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.tasks t
    WHERE t.fleet_id = NEW.fleet_id
      AND t.assigned_vehicle_id = NEW.assigned_vehicle_id
      AND t.status IN ('assigned','in_progress')
  ) THEN
    RAISE EXCEPTION 'Vehicle is reserved by an assigned or in-progress task';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.trips tr
    WHERE tr.fleet_id = NEW.fleet_id
      AND tr.vehicle_id = NEW.assigned_vehicle_id
      AND tr.status IN ('planned','active')
  ) THEN
    RAISE EXCEPTION 'Vehicle is reserved by a planned or active trip';
  END IF;

  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.reject_trip_if_daily_plan_active()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF NEW.vehicle_id IS NOT NULL
     AND NEW.status IN ('planned','active')
     AND NEW.daily_work_plan_id IS NOT NULL
     AND EXISTS (
       SELECT 1
       FROM public.daily_work_plans p
       WHERE p.id = NEW.daily_work_plan_id
         AND p.fleet_id = NEW.fleet_id
         AND p.vehicle_id = NEW.vehicle_id
         AND p.driver_id = NEW.driver_id
         AND p.status = 'active'
     ) THEN
    -- This trip is the authorized GPS trip for the active daily run that owns
    -- the vehicle reservation; unrelated trips remain blocked below.
    RETURN NEW;
  END IF;

  IF NEW.vehicle_id IS NOT NULL
     AND NEW.status IN ('planned','active') THEN
    PERFORM private.assert_vehicle_not_reserved_by_active_daily_work_plan(
      NEW.fleet_id, NEW.vehicle_id
    );
  END IF;
  RETURN NEW;
END;
$function$;

CREATE OR REPLACE FUNCTION private.reject_trip_vehicle_if_open_shipment()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $function$
BEGIN
  IF NEW.vehicle_id IS NULL
     OR NEW.status NOT IN ('planned','active') THEN
    RETURN NEW;
  END IF;

  PERFORM 1
  FROM public.vehicles v
  WHERE v.fleet_id = NEW.fleet_id
    AND v.id = NEW.vehicle_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Trip vehicle does not belong to this fleet';
  END IF;

  -- A trip may carry the open shipments only when it is the GPS trip for the
  -- active daily plan and every shipment/physical delivery stop belongs to it.
  IF EXISTS (
    SELECT 1
    FROM public.shipments s
    WHERE s.fleet_id = NEW.fleet_id
      AND s.assigned_vehicle_id = NEW.vehicle_id
      AND s.status IN ('planned','assigned','in_transit','partially_delivered','delivery_exception')
      AND (
        NEW.daily_work_plan_id IS NULL
        OR s.assigned_driver_id IS DISTINCT FROM NEW.driver_id
        OR NOT EXISTS (
          SELECT 1
          FROM public.daily_work_plans p
          WHERE p.id = NEW.daily_work_plan_id
            AND p.fleet_id = NEW.fleet_id
            AND p.vehicle_id = NEW.vehicle_id
            AND p.driver_id = NEW.driver_id
            AND p.status = 'active'
        )
        OR NOT EXISTS (
          SELECT 1
          FROM public.daily_work_stop_shipment_stops a
          JOIN public.daily_work_stops dws
            ON dws.id = a.daily_work_stop_id
           AND dws.fleet_id = a.fleet_id
          WHERE a.fleet_id = s.fleet_id
            AND a.shipment_id = s.id
            AND dws.plan_id = NEW.daily_work_plan_id
        )
        OR EXISTS (
          SELECT 1
          FROM public.shipment_stops pending_stop
          WHERE pending_stop.fleet_id = s.fleet_id
            AND pending_stop.shipment_id = s.id
            AND pending_stop.stop_type = 'delivery'
            AND pending_stop.status = 'pending'
            AND NOT EXISTS (
              SELECT 1
              FROM public.daily_work_stop_shipment_stops a
              JOIN public.daily_work_stops dws
                ON dws.id = a.daily_work_stop_id
               AND dws.fleet_id = a.fleet_id
              WHERE a.fleet_id = pending_stop.fleet_id
                AND a.shipment_id = pending_stop.shipment_id
                AND a.shipment_stop_id = pending_stop.id
                AND dws.plan_id = NEW.daily_work_plan_id
            )
        )
      )
  ) THEN
    RAISE EXCEPTION 'Vehicle is already reserved by an open shipment outside this active daily run';
  END IF;

  RETURN NEW;
END;
$function$;

REVOKE ALL ON FUNCTION private.reject_shipment_vehicle_if_other_work_active()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.reject_trip_if_daily_plan_active()
  FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION private.reject_trip_vehicle_if_open_shipment()
  FROM PUBLIC, anon, authenticated;
