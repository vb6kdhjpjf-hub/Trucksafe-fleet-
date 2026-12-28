DO $migration$
DECLARE
  v_definition text;
  v_anchor text := $anchor$  if exists (
    select 1 from public.incidents i
    where i.fleet_id=p_fleet_id and i.vehicle_id=v_plan.vehicle_id
      and i.incident_type='ליקוי בבדיקת בטיחות לפני נסיעה'
      and i.status in ('open','investigating')
  ) then
    raise exception 'קיימת תקלה בטיחותית פתוחה לרכב. מנהל הבטיחות חייב לאשר את הטיפול לפני נסיעה חדשה';
  end if;$anchor$;
  v_guard text := $guard$  -- A daily route may only start from a current, referenced weighing record.
  -- Missing or stale evidence is unknown, never treated as a safe load.
  if v_plan.measurement_at is null
     or v_plan.measurement_at > now() + interval '5 minutes'
     or v_plan.measurement_at < now() - interval '24 hours'
     or v_plan.measurement_source is null
     or v_plan.measurement_source not in ('weighbridge_ticket','certified_onboard_scale')
     or nullif(btrim(v_plan.measurement_reference),'') is null then
    raise exception 'שקילת המשקל אינה עדכנית או שחסרה אסמכתה. יש לבצע שקילה מתועדת לפני פתיחת הנסיעה';
  end if;
  if v_plan.current_gross_weight_kg is null
     or v_plan.current_gross_weight_kg < v_plan.tare_weight_kg
     or v_plan.current_gross_weight_kg > v_plan.registered_gross_limit_kg
     or v_plan.current_heaviest_axle_kg is null
     or v_plan.current_heaviest_axle_kg <= 0
     or v_plan.current_heaviest_axle_kg > v_plan.current_gross_weight_kg
     or v_plan.current_heaviest_axle_kg > v_plan.registered_axle_limit_kg then
    raise exception 'נתוני המשקל הכולל או עומס הסרן אינם תקינים לפי מגבלות הרכב';
  end if;
  if v_vehicle.registration_verification_status is distinct from 'verified'
     or v_vehicle.empty_weight_kg is distinct from v_plan.tare_weight_kg
     or v_vehicle.gross_weight_kg is distinct from v_plan.registered_gross_limit_kg
     or v_vehicle.weight_per_axle_kg is distinct from v_plan.registered_axle_limit_kg then
    raise exception 'נתוני השקילה אינם תואמים לפרופיל המשקל המאומת ברישיון הרכב. יש לבצע אימות מחדש';
  end if;

$guard$;
BEGIN
  SELECT pg_catalog.pg_get_functiondef(
    'public.start_daily_work_plan_trip(uuid,uuid,jsonb)'::regprocedure
  ) INTO v_definition;

  IF length(v_definition) - length(replace(v_definition, v_anchor, '')) <> length(v_anchor) THEN
    RAISE EXCEPTION 'start_daily_work_plan_trip definition changed; refusing to patch an unexpected function';
  END IF;

  v_definition := replace(v_definition, v_anchor, v_guard || v_anchor);
  EXECUTE v_definition;
END
$migration$;
