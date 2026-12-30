-- Enforce the shared active-assigned-driver role check in daily-run start
-- and stop-skip RPCs. Keep the existing parent locks and manager allowlist.
-- Exact source anchors are required; abort rather than patching drifted SQL.

DO $start_daily_run$
DECLARE
  v_definition text;
  v_old text := $old$  if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager','dispatcher'])
     and v_driver.user_id is distinct from v_user_id then$old$;
  v_new text := $new$  if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager','dispatcher'])
     and not private.is_active_assigned_fleet_driver(p_fleet_id,v_candidate_driver_id) then$new$;
BEGIN
  SELECT pg_get_functiondef(
    'public.start_daily_work_plan_trip(uuid,uuid,jsonb)'::regprocedure
  ) INTO v_definition;

  IF v_definition IS NULL
     OR position(v_old IN v_definition)=0
     OR length(v_definition)-length(replace(v_definition,v_old,''))<>length(v_old)
     OR position(v_new IN v_definition)>0 THEN
    RAISE EXCEPTION 'Expected daily-plan trip-start driver authorization anchor was not found exactly once; refusing to patch';
  END IF;

  v_definition:=replace(v_definition,v_old,v_new);
  EXECUTE v_definition;
END;
$start_daily_run$;

DO $skip_daily_stop$
DECLARE
  v_definition text;
  v_old text := $old$    if not found then
      raise exception 'Only the active assigned driver or an authorized fleet manager may skip this stop';
    end if;$old$;
  v_new text := $new$    if not found
       or not private.is_active_assigned_fleet_driver(p_fleet_id,v_candidate_driver_id) then
      raise exception 'Only the active assigned driver or an authorized fleet manager may skip this stop';
    end if;$new$;
BEGIN
  SELECT pg_get_functiondef(
    'public.skip_daily_work_stop(uuid,uuid,uuid,text)'::regprocedure
  ) INTO v_definition;

  IF v_definition IS NULL
     OR position(v_old IN v_definition)=0
     OR length(v_definition)-length(replace(v_definition,v_old,''))<>length(v_old)
     OR position(v_new IN v_definition)>0 THEN
    RAISE EXCEPTION 'Expected daily-stop skip driver authorization anchor was not found exactly once; refusing to patch';
  END IF;

  v_definition:=replace(v_definition,v_old,v_new);
  EXECUTE v_definition;
END;
$skip_daily_stop$;

DO $ordinary_trip_start$
DECLARE
  v_definition text;
  v_old text := $old$  IF NOT private.has_fleet_role(p_fleet_id, ARRAY['owner','fleet_manager','dispatcher'])
     AND v_driver.user_id IS DISTINCT FROM v_user_id THEN$old$;
  v_new text := $new$  IF NOT private.has_fleet_role(p_fleet_id, ARRAY['owner','fleet_manager','dispatcher'])
     AND NOT private.is_active_assigned_fleet_driver(p_fleet_id,p_driver_id) THEN$new$;
BEGIN
  SELECT pg_get_functiondef(
    'public.start_trip_with_inspection(uuid,uuid,uuid,uuid,text,text,jsonb)'::regprocedure
  ) INTO v_definition;

  IF v_definition IS NULL
     OR position(v_old IN v_definition)=0
     OR length(v_definition)-length(replace(v_definition,v_old,''))<>length(v_old)
     OR position(v_new IN v_definition)>0 THEN
    RAISE EXCEPTION 'Expected ordinary trip-start driver authorization anchor was not found exactly once; refusing to patch';
  END IF;

  v_definition:=replace(v_definition,v_old,v_new);
  EXECUTE v_definition;
END;
$ordinary_trip_start$;

DO $trip_finish$
DECLARE
  v_definition text;
  v_old text := $old$  if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager','dispatcher'])
     and v_driver.user_id is distinct from auth.uid() then$old$;
  v_new text := $new$  if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager','dispatcher'])
     and not private.is_active_assigned_fleet_driver(p_fleet_id,v_candidate_driver_id) then$new$;
BEGIN
  SELECT pg_get_functiondef(
    'public.finish_trip(uuid,uuid)'::regprocedure
  ) INTO v_definition;

  IF v_definition IS NULL
     OR position(v_old IN v_definition)=0
     OR length(v_definition)-length(replace(v_definition,v_old,''))<>length(v_old)
     OR position(v_new IN v_definition)>0 THEN
    RAISE EXCEPTION 'Expected trip-finish driver authorization anchor was not found exactly once; refusing to patch';
  END IF;

  v_definition:=replace(v_definition,v_old,v_new);
  EXECUTE v_definition;
END;
$trip_finish$;
