#!/usr/bin/env bash
set -euo pipefail

export PGHOST="${PGHOST:-127.0.0.1}"
export PGPORT="${PGPORT:-5432}"
export PGUSER="${PGUSER:-postgres}"
export PGPASSWORD="${PGPASSWORD:-postgres}"
export PGDATABASE="${PGDATABASE:-postgres}"

root_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
migration="$root_dir/supabase/migrations/20261230150000_validate_trip_daily_plan_assignment.sql"

for attempt in $(seq 1 40); do
  if pg_isready -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" >/dev/null 2>&1; then break; fi
  sleep 1
done
pg_isready -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" >/dev/null
test -f "$migration"

# Dedicated disposable PostgreSQL service only; never use hosted Supabase.
psql -X -v ON_ERROR_STOP=1 <<'SQL'
DROP SCHEMA IF EXISTS public CASCADE;
CREATE SCHEMA public;
DO $roles$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN CREATE ROLE authenticated NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='anon') THEN CREATE ROLE anon NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='service_role') THEN CREATE ROLE service_role NOLOGIN; END IF;
END;
$roles$;

CREATE TABLE public.drivers(id uuid PRIMARY KEY,fleet_id uuid NOT NULL);
CREATE TABLE public.vehicles(id uuid PRIMARY KEY,fleet_id uuid NOT NULL);
CREATE TABLE public.daily_work_plans(
  id uuid PRIMARY KEY,fleet_id uuid NOT NULL,driver_id uuid NOT NULL,vehicle_id uuid NOT NULL
);
CREATE TABLE public.trips(
  id uuid PRIMARY KEY,fleet_id uuid NOT NULL,driver_id uuid NOT NULL,
  vehicle_id uuid NOT NULL,daily_work_plan_id uuid
);

CREATE FUNCTION public.finish_trip(p_fleet_id uuid,p_trip_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_candidate_driver_id uuid;
  v_candidate_vehicle_id uuid;
  v_candidate_plan_id uuid;
BEGIN
  SELECT driver_id,vehicle_id,daily_work_plan_id
    INTO v_candidate_driver_id,v_candidate_vehicle_id,v_candidate_plan_id
  FROM public.trips WHERE id=p_trip_id AND fleet_id=p_fleet_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Trip not found'; END IF;

  PERFORM 1 FROM public.drivers
  WHERE id=v_candidate_driver_id AND fleet_id=p_fleet_id FOR UPDATE;
  PERFORM 1 FROM public.vehicles
  WHERE id=v_candidate_vehicle_id AND fleet_id=p_fleet_id FOR UPDATE;

  if v_candidate_plan_id is not null then
    perform 1 from public.daily_work_plans
    where id=v_candidate_plan_id and fleet_id=p_fleet_id for update;
    if not found then raise exception 'תוכנית החלוקה של הנסיעה לא נמצאה בצי'; end if;
  end if;
END;
$function$;

REVOKE ALL ON FUNCTION public.finish_trip(uuid,uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.finish_trip(uuid,uuid) TO authenticated,service_role;

CREATE FUNCTION public.start_daily_work_plan_trip(p_fleet_id uuid,p_plan_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $function$
DECLARE
  v_driver_id uuid;
  v_vehicle_id uuid;
BEGIN
  SELECT driver_id,vehicle_id INTO v_driver_id,v_vehicle_id
  FROM public.daily_work_plans WHERE id=p_plan_id AND fleet_id=p_fleet_id;
  PERFORM 1 FROM public.drivers WHERE id=v_driver_id AND fleet_id=p_fleet_id FOR UPDATE;
  PERFORM 1 FROM public.vehicles WHERE id=v_vehicle_id AND fleet_id=p_fleet_id FOR UPDATE;
  PERFORM 1 FROM public.daily_work_plans
  WHERE id=p_plan_id AND fleet_id=p_fleet_id
    AND driver_id=v_driver_id AND vehicle_id=v_vehicle_id
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Daily plan assignment changed'; END IF;
END;
$function$;

INSERT INTO public.drivers VALUES
 ('00000000-0000-0000-0000-000000000001','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'),
 ('00000000-0000-0000-0000-000000000002','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa');
INSERT INTO public.vehicles VALUES
 ('00000000-0000-0000-0000-000000000011','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa'),
 ('00000000-0000-0000-0000-000000000012','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa');
INSERT INTO public.daily_work_plans VALUES
 ('00000000-0000-0000-0000-000000000021','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
  '00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000011');
INSERT INTO public.trips VALUES
 ('00000000-0000-0000-0000-000000000031','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
  '00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000011',
  '00000000-0000-0000-0000-000000000021'),
 ('00000000-0000-0000-0000-000000000032','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
  '00000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-000000000011',
  '00000000-0000-0000-0000-000000000021'),
 ('00000000-0000-0000-0000-000000000033','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
  '00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000012',
  '00000000-0000-0000-0000-000000000021'),
 ('00000000-0000-0000-0000-000000000034','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
  '00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000011',null);
SQL

# Apply the exact migration under test to the disposable PostgreSQL service.
psql -X -v ON_ERROR_STOP=1 -f "$migration"

psql -X -v ON_ERROR_STOP=1 <<'SQL'
DO $assert$
DECLARE
  v_signature regprocedure := 'public.finish_trip(uuid,uuid)'::regprocedure;
  v_definition text;
BEGIN
  SELECT pg_get_functiondef(v_signature) INTO v_definition;
  IF position('p.driver_id=v_candidate_driver_id' IN v_definition)=0
     OR position('p.vehicle_id=v_candidate_vehicle_id' IN v_definition)=0 THEN
    RAISE EXCEPTION 'Trip-to-plan assignment guard missing from finish_trip';
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_proc p
    WHERE p.oid=v_signature AND p.prosecdef
      AND p.proconfig @> ARRAY['search_path=""']
  ) THEN
    RAISE EXCEPTION 'SECURITY DEFINER or empty search_path was not preserved';
  END IF;
  IF NOT has_function_privilege('authenticated',v_signature,'EXECUTE')
     OR NOT has_function_privilege('service_role',v_signature,'EXECUTE')
     OR has_function_privilege('anon',v_signature,'EXECUTE') THEN
    RAISE EXCEPTION 'finish_trip execute grants changed unexpectedly';
  END IF;
END;
$assert$;

-- A valid trip/plan binding remains completable.
SELECT public.finish_trip(
 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
 '00000000-0000-0000-0000-000000000031'
);

-- A trip whose driver differs from its referenced plan must fail closed.
DO $driver_mismatch$
BEGIN
  BEGIN
    PERFORM public.finish_trip(
      'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
      '00000000-0000-0000-0000-000000000032'
    );
    RAISE EXCEPTION 'Expected driver/plan mismatch rejection';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'שיוך הנהג והרכב בנסיעה אינו תואם לתוכנית החלוקה' THEN RAISE; END IF;
  END;
END;
$driver_mismatch$;

-- A trip whose vehicle differs from its referenced plan must fail closed.
DO $vehicle_mismatch$
BEGIN
  BEGIN
    PERFORM public.finish_trip(
      'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
      '00000000-0000-0000-0000-000000000033'
    );
    RAISE EXCEPTION 'Expected vehicle/plan mismatch rejection';
  EXCEPTION WHEN raise_exception THEN
    IF SQLERRM <> 'שיוך הנהג והרכב בנסיעה אינו תואם לתוכנית החלוקה' THEN RAISE; END IF;
  END;
END;
$vehicle_mismatch$;

-- Standalone trips without a daily plan retain their existing path.
SELECT public.finish_trip(
 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
 '00000000-0000-0000-0000-000000000034'
);
SQL

# Deterministic same-driver start/finish interleaving.
# Hold the finish transaction open after it has acquired driver -> vehicle -> plan.
# Then prove the start transaction is actually blocked by that backend on a lock;
# merely observing that both sessions eventually succeed is not a concurrency assertion.
rm -f /tmp/trip-finish-lock.log /tmp/trip-start-lock.log
psql -X -q -v ON_ERROR_STOP=1 -At -c "BEGIN; SELECT pg_backend_pid(); SELECT public.finish_trip('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','00000000-0000-0000-0000-000000000031'); SELECT pg_sleep(6); COMMIT;" > /tmp/trip-finish-lock.log 2>&1 &
finish_pid=$!

for attempt in $(seq 1 40); do
  if [ -s /tmp/trip-finish-lock.log ]; then break; fi
  sleep 0.05
done
test -s /tmp/trip-finish-lock.log
finish_backend_pid="$(head -n 1 /tmp/trip-finish-lock.log)"
[[ "$finish_backend_pid" =~ ^[0-9]+$ ]]

psql -X -q -v ON_ERROR_STOP=1 -At -c "BEGIN; SELECT pg_backend_pid(); SELECT public.start_daily_work_plan_trip('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','00000000-0000-0000-0000-000000000021'); COMMIT;" > /tmp/trip-start-lock.log 2>&1 &
start_pid=$!

blocked=0
for attempt in $(seq 1 50); do
  if psql -X -q -v ON_ERROR_STOP=1 -At -c "SELECT count(*) FROM pg_stat_activity a WHERE a.wait_event_type='Lock' AND a.query LIKE '%start_daily_work_plan_trip%' AND $finish_backend_pid = ANY(pg_blocking_pids(a.pid));" | grep -qx '1'; then
    blocked=1
    break
  fi
  sleep 0.1
done

if [ "$blocked" -ne 1 ]; then
  echo "Expected start_daily_work_plan_trip to wait on the finish transaction's parent lock, but no blocking relationship was observed." >&2
  kill "$start_pid" "$finish_pid" 2>/dev/null || true
  wait "$start_pid" 2>/dev/null || true
  wait "$finish_pid" 2>/dev/null || true
  exit 1
fi

wait "$finish_pid"
wait "$start_pid"

echo "Trip/daily-plan binding fixture passed: valid binding accepted; driver/vehicle mismatches rejected; standalone trip preserved; concurrent start was observed blocked by finish transaction on a PostgreSQL lock; SECURITY DEFINER, empty search_path and grants preserved."
