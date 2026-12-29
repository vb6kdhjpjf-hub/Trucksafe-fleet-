#!/usr/bin/env bash
set -euo pipefail

export PGHOST="${PGHOST:-127.0.0.1}"
export PGPORT="${PGPORT:-5432}"
export PGUSER="${PGUSER:-postgres}"
export PGPASSWORD="${PGPASSWORD:-postgres}"
export PGDATABASE="${PGDATABASE:-postgres}"

root_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
migration="$root_dir/supabase/migrations/20261229230000_daily_plan_parent_lock_order.sql"

for attempt in $(seq 1 40); do
  if pg_isready -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" >/dev/null 2>&1; then break; fi
  sleep 1
done
pg_isready -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" >/dev/null
test -f "$migration"

# Dedicated disposable database: never point this fixture at a hosted project.
psql -X -v ON_ERROR_STOP=1 <<'SQL'
DROP SCHEMA IF EXISTS public CASCADE;
CREATE SCHEMA public;
CREATE SCHEMA IF NOT EXISTS private;
DO $roles$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN CREATE ROLE authenticated NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='anon') THEN CREATE ROLE anon NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='service_role') THEN CREATE ROLE service_role NOLOGIN; END IF;
END;
$roles$;

CREATE TABLE public.drivers(id uuid PRIMARY KEY, fleet_id uuid, user_id uuid, status text);
CREATE TABLE public.vehicles(id uuid PRIMARY KEY, fleet_id uuid, status text, registration_verification_status text, empty_weight_kg bigint, gross_weight_kg bigint, weight_per_axle_kg bigint);
CREATE TABLE public.daily_work_plans(id uuid PRIMARY KEY, fleet_id uuid, driver_id uuid, vehicle_id uuid, status text, tare_weight_kg bigint, registered_gross_limit_kg bigint, registered_axle_limit_kg bigint);

CREATE FUNCTION public.activate_daily_work_plan(p_fleet_id uuid, p_plan_id uuid) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
declare
  v_plan record;
  v_vehicle record;
  v_driver record;
  v_assigned_driver_id uuid;
begin
  select p.driver_id into v_assigned_driver_id from public.daily_work_plans p
  where p.id=p_plan_id and p.fleet_id=p_fleet_id;
  perform 1 from public.drivers d
  where d.id=v_assigned_driver_id and d.fleet_id=p_fleet_id
  for update;
  if not found then raise exception 'Assigned driver is unavailable'; end if;

  select p.* into v_plan from public.daily_work_plans p
  where p.id=p_plan_id and p.fleet_id=p_fleet_id for update;
  if not found or v_plan.status <> 'planned'
     or v_plan.driver_id is distinct from v_assigned_driver_id then
    raise exception 'Daily work plan is not available for activation or its assignment changed';
  end if;
  select v.* into v_vehicle from public.vehicles v
  where v.id=v_plan.vehicle_id and v.fleet_id=p_fleet_id for update;
  if not found or v_vehicle.status not in ('available','assigned')
     or v_vehicle.registration_verification_status is distinct from 'verified'
     or v_vehicle.empty_weight_kg is distinct from v_plan.tare_weight_kg
     or v_vehicle.gross_weight_kg is distinct from v_plan.registered_gross_limit_kg
     or v_vehicle.weight_per_axle_kg is distinct from v_plan.registered_axle_limit_kg then
    raise exception 'Vehicle is unavailable or its verified registration profile has changed';
  end if;
  return p_plan_id;
end;
$function$;
REVOKE ALL ON FUNCTION public.activate_daily_work_plan(uuid,uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.activate_daily_work_plan(uuid,uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.activate_daily_work_plan(uuid,uuid) TO service_role;

CREATE FUNCTION public.start_daily_work_plan_trip(p_fleet_id uuid, p_plan_id uuid, p_checklist jsonb) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
declare
  v_candidate_driver_id uuid;
  v_candidate_vehicle_id uuid;
  v_driver record;
  v_plan record;
  v_vehicle record;
begin
  select p.driver_id,p.vehicle_id into v_candidate_driver_id,v_candidate_vehicle_id
  from public.daily_work_plans p
  where p.id=p_plan_id and p.fleet_id=p_fleet_id;
  -- Match daily-plan activation lock order: driver -> plan -> vehicle.
  select d.* into v_driver from public.drivers d
  where d.id=v_candidate_driver_id and d.fleet_id=p_fleet_id
  for update;
  if not found or v_driver.status<>'active' then
    raise exception 'הנהג אינו פעיל או שאינו שייך לצי';
  end if;
  select p.* into v_plan from public.daily_work_plans p
  where p.id=p_plan_id and p.fleet_id=p_fleet_id
  for update;
  select v.* into v_vehicle from public.vehicles v
  where v.id=v_plan.vehicle_id and v.fleet_id=p_fleet_id
  for update;
  if not found or v_vehicle.status not in ('available','assigned') then
    raise exception 'הרכב אינו זמין לנסיעה או שאינו שייך לצי';
  end if;
  return p_plan_id;
end;
$function$;
REVOKE ALL ON FUNCTION public.start_daily_work_plan_trip(uuid,uuid,jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.start_daily_work_plan_trip(uuid,uuid,jsonb) TO authenticated;
GRANT EXECUTE ON FUNCTION public.start_daily_work_plan_trip(uuid,uuid,jsonb) TO service_role;

CREATE FUNCTION public.record_daily_load_operation(
  p_fleet_id uuid, p_plan_id uuid, p_stop_id uuid, p_event_key uuid,
  p_operation_kind text, p_quantity_kg bigint, p_measured_gross_weight_kg bigint,
  p_measured_heaviest_axle_kg bigint, p_measured_at timestamptz,
  p_measurement_source text, p_measurement_reference text, p_expected_revision integer
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
declare
  v_plan record;
  v_stop record;
  v_expected_gross bigint;
  v_next_revision integer;
  v_actor uuid;
  v_is_manager boolean := true;
  v_vehicle record;
  v_assigned_driver_id uuid;
begin
  select p.driver_id into v_assigned_driver_id
  from public.daily_work_plans as p
  where p.id=p_plan_id and p.fleet_id=p_fleet_id;
  if not found then raise exception 'Daily work plan not found in this fleet'; end if;

  if not v_is_manager then
    perform 1 from public.drivers d
    where d.id=v_assigned_driver_id and d.fleet_id=p_fleet_id
      and d.user_id=v_actor and d.status='active'
    for update;
    if not found then raise exception 'Only the active assigned driver or an authorized fleet manager may record this stop'; end if;
  end if;

  select * into v_plan
  from public.daily_work_plans as p
  where p.id=p_plan_id and p.fleet_id=p_fleet_id
  for update;
  if not found or v_plan.driver_id is distinct from v_assigned_driver_id then
    raise exception 'Daily work plan assignment changed; retry the operation';
  end if;
  if not v_is_manager and not private.is_active_assigned_fleet_driver(p_fleet_id,v_plan.driver_id) then
    raise exception 'Only the active assigned driver or an authorized fleet manager may record this stop';
  end if;
  select * into v_vehicle from public.vehicles as v
  where v.id=v_plan.vehicle_id and v.fleet_id=p_fleet_id
  for update;
  return '{}'::jsonb;
end;
$function$;
REVOKE ALL ON FUNCTION public.record_daily_load_operation(uuid,uuid,uuid,uuid,text,bigint,bigint,bigint,timestamptz,text,text,integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.record_daily_load_operation(uuid,uuid,uuid,uuid,text,bigint,bigint,bigint,timestamptz,text,text,integer) TO authenticated;
GRANT EXECUTE ON FUNCTION public.record_daily_load_operation(uuid,uuid,uuid,uuid,text,bigint,bigint,bigint,timestamptz,text,text,integer) TO service_role;
SQL

# Apply the exact migration under test to the disposable PostgreSQL service.
psql -X -v ON_ERROR_STOP=1 -f "$migration"

psql -X -v ON_ERROR_STOP=1 <<'SQL'
DO $assert$
DECLARE
  d text;
  driver_pos integer;
  vehicle_pos integer;
  plan_pos integer;
  sig regprocedure;
BEGIN
  FOREACH sig IN ARRAY ARRAY[
    'public.activate_daily_work_plan(uuid,uuid)'::regprocedure,
    'public.start_daily_work_plan_trip(uuid,uuid,jsonb)'::regprocedure,
    'public.record_daily_load_operation(uuid,uuid,uuid,uuid,text,bigint,bigint,bigint,timestamptz,text,text,integer)'::regprocedure
  ] LOOP
    SELECT pg_get_functiondef(sig) INTO d;
    IF position('SECURITY DEFINER' IN d)=0 THEN RAISE EXCEPTION 'SECURITY DEFINER lost for %',sig; END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_proc p WHERE p.oid=sig AND p.proconfig @> ARRAY['search_path=""']) THEN
      RAISE EXCEPTION 'Empty search_path lost for %',sig;
    END IF;
    IF NOT has_function_privilege('authenticated',sig,'EXECUTE') THEN RAISE EXCEPTION 'authenticated EXECUTE lost for %',sig; END IF;
    IF NOT has_function_privilege('service_role',sig,'EXECUTE') THEN RAISE EXCEPTION 'service_role EXECUTE lost for %',sig; END IF;
    IF has_function_privilege('anon',sig,'EXECUTE') THEN RAISE EXCEPTION 'anon can execute %',sig; END IF;
  END LOOP;

  SELECT pg_get_functiondef('public.activate_daily_work_plan(uuid,uuid)'::regprocedure) INTO d;
  driver_pos:=position('for update' IN lower(d));
  vehicle_pos:=position('from public.vehicles v' IN lower(d));
  plan_pos:=position('select p.* into v_plan' IN lower(d));
  IF NOT (driver_pos>0 AND vehicle_pos>driver_pos AND plan_pos>vehicle_pos) THEN
    RAISE EXCEPTION 'Activation is not driver -> vehicle -> plan';
  END IF;

  SELECT pg_get_functiondef('public.start_daily_work_plan_trip(uuid,uuid,jsonb)'::regprocedure) INTO d;
  driver_pos:=position('for update' IN lower(d));
  vehicle_pos:=position('from public.vehicles v' IN lower(d));
  plan_pos:=position('select p.* into v_plan' IN lower(d));
  IF NOT (driver_pos>0 AND vehicle_pos>driver_pos AND plan_pos>vehicle_pos) THEN
    RAISE EXCEPTION 'Trip start is not driver -> vehicle -> plan';
  END IF;

  SELECT pg_get_functiondef('public.record_daily_load_operation(uuid,uuid,uuid,uuid,text,bigint,bigint,bigint,timestamptz,text,text,integer)'::regprocedure) INTO d;
  driver_pos:=position('from public.drivers d' IN lower(d));
  vehicle_pos:=position('from public.vehicles v' IN lower(d));
  plan_pos:=position('select * into v_plan' IN lower(d));
  IF NOT (driver_pos>0 AND vehicle_pos>driver_pos AND plan_pos>vehicle_pos) THEN
    RAISE EXCEPTION 'Load operation is not driver -> vehicle -> plan';
  END IF;
END;
$assert$;
SQL

echo "Daily-plan migration fixture passed: actual migration applied to disposable PostgreSQL; all three lock orders, SECURITY DEFINER, empty search_path, and authenticated/service_role EXECUTE and anon denial verified."
