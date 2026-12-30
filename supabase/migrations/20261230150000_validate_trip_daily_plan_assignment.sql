-- Fail closed when a trip references a daily plan with a different driver or vehicle.
-- The trip and plan share the same fleet, but the existing FK does not enforce
-- that their driver/vehicle assignments match. Check the binding while locking
-- the plan row, before any task, shipment, stop or evidence locks are acquired.

DO $migration$
DECLARE
  v_definition text;
  v_old_block text := $old$  if v_candidate_plan_id is not null then
    perform 1 from public.daily_work_plans
    where id=v_candidate_plan_id and fleet_id=p_fleet_id for update;
    if not found then raise exception 'תוכנית החלוקה של הנסיעה לא נמצאה בצי'; end if;
  end if;$old$;
  v_new_block text := $new$  if v_candidate_plan_id is not null then
    perform 1 from public.daily_work_plans p
    where p.id=v_candidate_plan_id
      and p.fleet_id=p_fleet_id
      and p.driver_id=v_candidate_driver_id
      and p.vehicle_id=v_candidate_vehicle_id
    for update;
    if not found then
      raise exception 'שיוך הנהג והרכב בנסיעה אינו תואם לתוכנית החלוקה';
    end if;
  end if;$new$;
BEGIN
  SELECT pg_get_functiondef('public.finish_trip(uuid,uuid)'::regprocedure)
    INTO v_definition;

  IF v_definition IS NULL
     OR position(v_old_block IN v_definition)=0
     OR length(v_definition)-length(replace(v_definition,v_old_block,''))<>length(v_old_block) THEN
    RAISE EXCEPTION 'Expected finish_trip daily-plan lock block was not found exactly once; refusing to patch';
  END IF;

  v_definition:=replace(v_definition,v_old_block,v_new_block);
  EXECUTE v_definition;
END;
$migration$;
