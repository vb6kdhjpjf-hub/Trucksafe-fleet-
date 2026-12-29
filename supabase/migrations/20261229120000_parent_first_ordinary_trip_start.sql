-- Lock driver and vehicle parents before the task row in ordinary trip start.
-- The later task membership guard remains after the task status check and uses
-- MVCC only, so a task reserved by a daily plan cannot bypass plan-start gates.

DO $migration$
DECLARE
  v_definition text;
  v_old_declaration text := '  v_task public.tasks%rowtype;';
  v_new_declaration text := '  v_task public.tasks%rowtype;' || E'\n' ||
    '  v_candidate_driver_id uuid;' || E'\n' ||
    '  v_candidate_vehicle_id uuid;';
  v_old_lock text := $old$  SELECT * INTO v_task
  FROM public.tasks
  WHERE id = p_task_id AND fleet_id = p_fleet_id
    AND assigned_driver_id = p_driver_id AND assigned_vehicle_id = p_vehicle_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'המשימה, הנהג או הרכב אינם משויכים כראוי';
  END IF;
  IF v_task.status NOT IN ('pending', 'assigned') THEN
    RAISE EXCEPTION 'המשימה אינה זמינה לפתיחת נסיעה';
  END IF;$old$;
  v_new_lock text := $new$  -- Snapshot the assignment without locking the task row.
  SELECT assigned_driver_id, assigned_vehicle_id
    INTO v_candidate_driver_id, v_candidate_vehicle_id
  FROM public.tasks
  WHERE id = p_task_id AND fleet_id = p_fleet_id;

  IF NOT FOUND
     OR v_candidate_driver_id IS DISTINCT FROM p_driver_id
     OR v_candidate_vehicle_id IS DISTINCT FROM p_vehicle_id THEN
    RAISE EXCEPTION 'המשימה, הנהג או הרכב אינם משויכים כראוי';
  END IF;

  -- Parent locks precede the task row. Later validation SELECTs re-lock these
  -- same rows re-entrantly, so no new lock edge is introduced after task lock.
  PERFORM 1
  FROM public.drivers
  WHERE id = p_driver_id AND fleet_id = p_fleet_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'הנהג אינו פעיל או שאינו שייך לצי';
  END IF;

  PERFORM 1
  FROM public.vehicles
  WHERE id = p_vehicle_id AND fleet_id = p_fleet_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'הרכב אינו זמין לנסיעה או שאינו שייך לצי';
  END IF;

  SELECT * INTO v_task
  FROM public.tasks
  WHERE id = p_task_id AND fleet_id = p_fleet_id
    AND assigned_driver_id = p_driver_id AND assigned_vehicle_id = p_vehicle_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'שיוך המשימה השתנה בזמן פתיחת הנסיעה. יש לרענן ולנסות שוב';
  END IF;
  IF v_task.status NOT IN ('pending', 'assigned') THEN
    RAISE EXCEPTION 'המשימה אינה זמינה לפתיחת נסיעה';
  END IF;$new$;
BEGIN
  SELECT pg_get_functiondef(
    'public.start_trip_with_inspection(uuid,uuid,uuid,uuid,text,text,jsonb)'::regprocedure
  ) INTO v_definition;

  IF v_definition IS NULL
     OR position(v_old_declaration IN v_definition) = 0
     OR length(v_definition) - length(replace(v_definition,v_old_declaration,'')) <> length(v_old_declaration)
     OR position('v_candidate_driver_id' IN v_definition) > 0
     OR position(v_old_lock IN v_definition) = 0
     OR length(v_definition) - length(replace(v_definition,v_old_lock,'')) <> length(v_old_lock) THEN
    RAISE EXCEPTION 'Expected ordinary trip-start lock block was not found exactly once; refusing to patch';
  END IF;

  v_definition := replace(v_definition,v_old_declaration,v_new_declaration);
  v_definition := replace(v_definition,v_old_lock,v_new_lock);
  EXECUTE v_definition;
END;
$migration$;
