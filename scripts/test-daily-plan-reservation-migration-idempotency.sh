#!/usr/bin/env bash
set -euo pipefail

export PGHOST="${PGHOST:-127.0.0.1}"
export PGPORT="${PGPORT:-5432}"
export PGUSER="${PGUSER:-postgres}"
export PGPASSWORD="${PGPASSWORD:-postgres}"
export PGDATABASE="${PGDATABASE:-postgres}"

root_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
migration="$root_dir/supabase/migrations/20261229055052_parent_first_daily_plan_reservations.sql"

for attempt in $(seq 1 40); do
  if pg_isready -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" >/dev/null 2>&1; then break; fi
  sleep 1
done
pg_isready -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" >/dev/null
test -f "$migration"

# Disposable PostgreSQL fixture only. It proves this migration can be safely
# encountered after the equivalent migration version from a parallel branch.
psql -X -v ON_ERROR_STOP=1 <<'SQL'
DROP SCHEMA IF EXISTS public CASCADE;
CREATE SCHEMA public;
CREATE SCHEMA IF NOT EXISTS private;
CREATE TABLE public.drivers(id uuid PRIMARY KEY,fleet_id uuid,user_id uuid,status text,license_expires_at date);
CREATE TABLE public.vehicles(id uuid PRIMARY KEY,fleet_id uuid,status text,is_demo boolean);
CREATE FUNCTION private.is_fleet_member(uuid) RETURNS boolean LANGUAGE sql STABLE AS $fn$ SELECT true $fn$;
CREATE FUNCTION private.has_fleet_role(uuid,text[]) RETURNS boolean LANGUAGE sql STABLE AS $fn$ SELECT true $fn$;

CREATE FUNCTION public.create_daily_work_plan(
  p_fleet_id uuid,p_work_date date,p_driver_id uuid,p_vehicle_id uuid,
  p_tare_weight_kg bigint,p_registered_gross_limit_kg bigint,
  p_registered_axle_limit_kg bigint,p_initial_gross_weight_kg bigint,
  p_initial_heaviest_axle_kg bigint,p_measurement_at timestamptz,
  p_measurement_source text,p_measurement_reference text,p_stops jsonb
) RETURNS uuid
LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_driver record;
  v_vehicle record;
BEGIN
  select d.* into v_driver from public.drivers d
  where d.id=p_driver_id and d.fleet_id=p_fleet_id;
  if not found or v_driver.status <> 'active' then
    raise exception 'The assigned driver is not active in this fleet';
  end if;
  select v.* into v_vehicle from public.vehicles v
  where v.id=p_vehicle_id and v.fleet_id=p_fleet_id;
  if not found or v_vehicle.status not in ('available','assigned') then
    raise exception 'The selected vehicle is not available in this fleet';
  end if;
  return null;
END;
$function$;

CREATE FUNCTION public.activate_daily_work_plan(p_fleet_id uuid,p_plan_id uuid)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_assigned_driver_id uuid;
  v_driver record;
BEGIN
  perform 1 from public.drivers d
  where d.id=v_assigned_driver_id and d.fleet_id=p_fleet_id
  for share;
  select d.* into v_driver from public.drivers d
  where d.id=v_assigned_driver_id and d.fleet_id=p_fleet_id;
  if not found or v_driver.status <> 'active' then
    raise exception 'Assigned driver is no longer active';
  end if;
  return p_plan_id;
END;
$function$;

CREATE FUNCTION public.record_daily_load_operation(
  p_fleet_id uuid,p_plan_id uuid,p_stop_id uuid,p_event_key uuid,
  p_operation_kind text,p_quantity_kg bigint,p_measured_gross_weight_kg bigint,
  p_measured_heaviest_axle_kg bigint,p_measured_at timestamptz,
  p_measurement_source text,p_measurement_reference text,p_expected_revision integer
) RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_assigned_driver_id uuid;
  v_actor uuid;
  v_is_manager boolean := false;
BEGIN
  if not v_is_manager then
    perform 1 from public.drivers d
    where d.id=v_assigned_driver_id and d.fleet_id=p_fleet_id
      and d.user_id=v_actor and d.status='active'
    for share;
  end if;
  return '{}'::jsonb;
END;
$function$;

CREATE FUNCTION public.skip_daily_work_stop(
  p_fleet_id uuid,p_plan_id uuid,p_stop_id uuid,p_reason text
) RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path TO ''
AS $function$
DECLARE
  v_candidate_driver_id uuid;
  v_actor uuid;
BEGIN
  if not private.is_fleet_member(p_fleet_id) then
    raise exception 'Not a fleet member';
  end if;
  if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager','dispatcher']::text[]) then
    perform 1 from public.drivers d
    where d.id=v_candidate_driver_id and d.fleet_id=p_fleet_id
      and d.user_id=v_actor and d.status='active'
    for share;
  end if;
  return p_stop_id;
END;
$function$;
SQL

# Apply the exact same migration twice, modelling the two stacked branch
# histories that previously carried duplicate migration versions.
psql -X -v ON_ERROR_STOP=1 -f "$migration"
psql -X -v ON_ERROR_STOP=1 -f "$migration"

psql -X -v ON_ERROR_STOP=1 <<'SQL'
DO $assert$
DECLARE
  d text;
  sig regprocedure;
BEGIN
  FOREACH sig IN ARRAY ARRAY[
    'public.create_daily_work_plan(uuid,date,uuid,uuid,bigint,bigint,bigint,bigint,bigint,timestamptz,text,text,jsonb)'::regprocedure,
    'public.activate_daily_work_plan(uuid,uuid)'::regprocedure,
    'public.record_daily_load_operation(uuid,uuid,uuid,uuid,text,bigint,bigint,bigint,timestamptz,text,text,integer)'::regprocedure,
    'public.skip_daily_work_stop(uuid,uuid,uuid,text)'::regprocedure
  ] LOOP
    SELECT pg_get_functiondef(sig) INTO d;
    IF position('SECURITY DEFINER' IN d)=0 THEN
      RAISE EXCEPTION 'SECURITY DEFINER lost for %',sig;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_proc p WHERE p.oid=sig AND p.proconfig @> ARRAY['search_path=""']) THEN
      RAISE EXCEPTION 'Empty search_path lost for %',sig;
    END IF;
  END LOOP;

  SELECT pg_get_functiondef('public.create_daily_work_plan(uuid,date,uuid,uuid,bigint,bigint,bigint,bigint,bigint,timestamptz,text,text,jsonb)'::regprocedure) INTO d;
  IF position('where d.id=p_driver_id and d.fleet_id=p_fleet_id' IN lower(d))=0
     OR position('for update' IN lower(d))=0
     OR position('where v.id=p_vehicle_id and v.fleet_id=p_fleet_id' IN lower(d))=0
     OR length(lower(d))-length(replace(lower(d),'license_expires_at',''))<>2*length('license_expires_at') THEN
    RAISE EXCEPTION 'Daily-plan creation locks or licence guard were not preserved exactly once';
  END IF;

  SELECT pg_get_functiondef('public.activate_daily_work_plan(uuid,uuid)'::regprocedure) INTO d;
  IF position('for update' IN lower(d))=0 OR position('license_expires_at' IN lower(d))=0
     OR length(lower(d))-length(replace(lower(d),'license_expires_at',''))<>2*length('license_expires_at') THEN
    RAISE EXCEPTION 'Activation driver lock is missing or licence guard was duplicated';
  END IF;

  SELECT pg_get_functiondef('public.record_daily_load_operation(uuid,uuid,uuid,uuid,text,bigint,bigint,bigint,timestamptz,text,text,integer)'::regprocedure) INTO d;
  IF position('for update' IN lower(d))=0 THEN
    RAISE EXCEPTION 'Daily-load driver lock was not preserved';
  END IF;

  SELECT pg_get_functiondef('public.skip_daily_work_stop(uuid,uuid,uuid,text)'::regprocedure) INTO d;
  IF position('for update' IN lower(d))=0 THEN
    RAISE EXCEPTION 'Daily-stop driver lock was not preserved';
  END IF;
END;
$assert$;
SQL

echo "Daily reservation migration idempotency fixture passed: first application hardened the RPCs; second application safely recognized the already-hardened state."
