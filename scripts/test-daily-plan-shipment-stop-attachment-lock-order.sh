#!/usr/bin/env bash
set -euo pipefail
export PGHOST="${PGHOST:-127.0.0.1}"
export PGPORT="${PGPORT:-5432}"
export PGUSER="${PGUSER:-postgres}"
export PGPASSWORD="${PGPASSWORD:-postgres}"
export PGDATABASE="${PGDATABASE:-postgres}"
root_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
migration="$root_dir/supabase/migrations/20261229240000_parent_first_shipment_stop_attachment.sql"
for attempt in $(seq 1 40); do
  if pg_isready -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" >/dev/null 2>&1; then break; fi
  sleep 1
done
pg_isready -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" >/dev/null
test -f "$migration"

# Disposable PostgreSQL fixture only; never point this script at hosted Supabase.
psql -X -v ON_ERROR_STOP=1 <<'SQL'
DROP SCHEMA IF EXISTS public CASCADE;
DROP SCHEMA IF EXISTS private CASCADE;
DROP SCHEMA IF EXISTS auth CASCADE;
CREATE SCHEMA public;
CREATE SCHEMA private;
CREATE SCHEMA auth;
DO $roles$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN CREATE ROLE authenticated NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='anon') THEN CREATE ROLE anon NOLOGIN; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='service_role') THEN CREATE ROLE service_role NOLOGIN; END IF;
END;
$roles$;
CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS $$ SELECT '11111111-1111-1111-1111-111111111111'::uuid $$;
CREATE FUNCTION private.has_fleet_role(uuid,text[]) RETURNS boolean LANGUAGE sql STABLE AS $$ SELECT true $$;
CREATE TABLE public.drivers(id uuid PRIMARY KEY, fleet_id uuid NOT NULL, status text NOT NULL);
CREATE TABLE public.vehicles(id uuid PRIMARY KEY, fleet_id uuid NOT NULL, status text NOT NULL);
CREATE TABLE public.daily_work_plans(id uuid PRIMARY KEY, fleet_id uuid NOT NULL, driver_id uuid NOT NULL, vehicle_id uuid NOT NULL, status text NOT NULL, work_date date NOT NULL);
CREATE TABLE public.daily_work_stops(id uuid PRIMARY KEY, fleet_id uuid NOT NULL, plan_id uuid NOT NULL, operation_kind text NOT NULL, status text NOT NULL, address text NOT NULL, sequence_no integer NOT NULL);
CREATE TABLE public.shipments(id uuid PRIMARY KEY, fleet_id uuid NOT NULL, customer_id uuid, status text NOT NULL, assigned_driver_id uuid, assigned_vehicle_id uuid, scheduled_at timestamptz, customer_name text);
CREATE TABLE public.shipment_stops(id uuid PRIMARY KEY, fleet_id uuid NOT NULL, shipment_id uuid NOT NULL, stop_type text NOT NULL, status text NOT NULL, address text NOT NULL);
CREATE TABLE public.daily_work_stop_shipment_stops(id uuid PRIMARY KEY DEFAULT gen_random_uuid(), fleet_id uuid NOT NULL, daily_work_stop_id uuid NOT NULL, shipment_id uuid NOT NULL, shipment_stop_id uuid NOT NULL, created_by uuid NOT NULL);
CREATE TABLE public.daily_work_stop_shipment_events(id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY, fleet_id uuid NOT NULL, daily_work_stop_id uuid NOT NULL, shipment_id uuid NOT NULL, shipment_stop_id uuid NOT NULL, event_type text NOT NULL, actor_id uuid NOT NULL, details jsonb NOT NULL);

CREATE FUNCTION public.record_daily_load_operation(
  p_fleet_id uuid,p_plan_id uuid,p_stop_id uuid,p_event_key uuid,
  p_operation_kind text,p_quantity_kg bigint,p_measured_gross_weight_kg bigint,
  p_measured_heaviest_axle_kg bigint,p_measured_at timestamptz,
  p_measurement_source text,p_measurement_reference text,p_expected_revision integer
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
DECLARE v_plan record;
BEGIN
  PERFORM 1 FROM public.drivers d WHERE d.id='22222222-2222-2222-2222-222222222222'::uuid FOR UPDATE;
  PERFORM 1 FROM public.vehicles v WHERE v.id='33333333-3333-3333-3333-333333333333'::uuid FOR UPDATE;
  SELECT * INTO v_plan FROM public.daily_work_plans p WHERE p.id=p_plan_id AND p.fleet_id=p_fleet_id FOR UPDATE;
  RETURN '{}'::jsonb;
END;
$function$;

CREATE FUNCTION public.attach_daily_work_stop_shipment_stops(p_fleet_id uuid,p_plan_id uuid,p_assignments jsonb)
RETURNS integer LANGUAGE plpgsql SECURITY DEFINER SET search_path = ''
AS $function$
declare
  v_actor uuid := auth.uid();
  v_plan public.daily_work_plans%rowtype;
  v_daily_stop public.daily_work_stops%rowtype;
  v_shipment public.shipments%rowtype;
  v_shipment_stop public.shipment_stops%rowtype;
  v_assignment jsonb;
  v_daily_work_stop_id uuid;
  v_shipment_stop_id uuid;
  v_count integer := 0;
  v_seen uuid[] := array[]::uuid[];
begin
  if v_actor is null then raise exception 'Authentication required'; end if;
  if p_fleet_id is null or not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager','dispatcher']::text[]) then
    raise exception 'Only an authorized dispatcher may attach customer shipments to a daily run';
  end if;
  if p_assignments is null or jsonb_typeof(p_assignments)<>'array'
     or jsonb_array_length(p_assignments)<1 or jsonb_array_length(p_assignments)>60 then
    raise exception 'Provide between 1 and 60 shipment-stop assignments';
  end if;
  select p.* into v_plan
  from public.daily_work_plans p
  where p.id=p_plan_id and p.fleet_id=p_fleet_id
  for update;
  if not found or v_plan.status<>'planned' then
    raise exception 'Only a planned daily work run can be edited';
  end if;
  for v_assignment in select value from jsonb_array_elements(p_assignments)
  loop
    v_daily_work_stop_id := (v_assignment->>'daily_work_stop_id')::uuid;
    v_shipment_stop_id := (v_assignment->>'shipment_stop_id')::uuid;
    select dws.* into v_daily_stop
    from public.daily_work_stops dws
    where dws.id=v_daily_work_stop_id and dws.fleet_id=p_fleet_id and dws.plan_id=p_plan_id
    for update;
    if not found or v_daily_stop.operation_kind<>'unload' or v_daily_stop.status<>'pending' then
      raise exception 'The selected daily stop must be a pending unload stop in this run';
    end if;
    select st.* into v_shipment_stop
    from public.shipment_stops st
    where st.id=v_shipment_stop_id and st.fleet_id=p_fleet_id
    for update;
    if not found or v_shipment_stop.stop_type<>'delivery' or v_shipment_stop.status<>'pending' then
      raise exception 'The selected customer shipment stop is not a pending delivery stop in this fleet';
    end if;
    select s.* into v_shipment
    from public.shipments s
    where s.id=v_shipment_stop.shipment_id and s.fleet_id=p_fleet_id
    for update;
    if not found or v_shipment.customer_id is null
       or v_shipment.status not in ('planned','assigned')
       or v_shipment.assigned_driver_id is distinct from v_plan.driver_id
       or v_shipment.assigned_vehicle_id is distinct from v_plan.vehicle_id then
      raise exception 'Shipment must belong to a customer and be assigned to this run driver and vehicle';
    end if;
    if v_shipment.scheduled_at is not null
       and (v_shipment.scheduled_at at time zone 'Asia/Jerusalem')::date is distinct from v_plan.work_date then
      raise exception 'Customer shipment scheduled date must match the daily run date';
    end if;
    if lower(regexp_replace(btrim(v_shipment_stop.address),'\s+',' ','g'))
       is distinct from lower(regexp_replace(btrim(v_daily_stop.address),'\s+',' ','g')) then
      raise exception 'Customer shipment stop address must match the selected physical run stop';
    end if;
    insert into public.daily_work_stop_shipment_stops(fleet_id,daily_work_stop_id,shipment_id,shipment_stop_id,created_by)
    values(p_fleet_id,v_daily_work_stop_id,v_shipment.id,v_shipment_stop.id,v_actor);
    insert into public.daily_work_stop_shipment_events(fleet_id,daily_work_stop_id,shipment_id,shipment_stop_id,event_type,actor_id,details)
    values(p_fleet_id,v_daily_work_stop_id,v_shipment.id,v_shipment_stop.id,'shipment_stop_attached',v_actor,
      jsonb_build_object('customer_id',v_shipment.customer_id,'customer_name_snapshot',v_shipment.customer_name,
        'plan_id',p_plan_id,'sequence_no',v_daily_stop.sequence_no));
    v_count := v_count+1;
  end loop;
  return v_count;
end;
$function$;
REVOKE ALL ON FUNCTION public.attach_daily_work_stop_shipment_stops(uuid,uuid,jsonb) FROM PUBLIC,anon,service_role;
GRANT EXECUTE ON FUNCTION public.attach_daily_work_stop_shipment_stops(uuid,uuid,jsonb) TO authenticated;
SQL

psql -X -v ON_ERROR_STOP=1 -f "$migration"
psql -X -v ON_ERROR_STOP=1 <<'SQL'
DO $assert$
DECLARE d text; driver_pos integer; vehicle_pos integer; plan_pos integer; daily_stop_pos integer; shipment_pos integer; shipment_stop_pos integer; sig regprocedure;
BEGIN
  sig := 'public.attach_daily_work_stop_shipment_stops(uuid,uuid,jsonb)'::regprocedure;
  SELECT pg_get_functiondef(sig) INTO d;
  IF position('SECURITY DEFINER' IN d)=0
     OR NOT EXISTS (SELECT 1 FROM pg_proc p WHERE p.oid=sig AND p.proconfig @> ARRAY['search_path=""']) THEN
    RAISE EXCEPTION 'SECURITY DEFINER or empty search_path was not preserved';
  END IF;
  IF NOT has_function_privilege('authenticated',sig,'EXECUTE')
     OR has_function_privilege('anon',sig,'EXECUTE')
     OR has_function_privilege('service_role',sig,'EXECUTE') THEN
    RAISE EXCEPTION 'Attachment RPC grants are not least-privilege';
  END IF;
  driver_pos:=position('from public.drivers d' IN lower(d));
  vehicle_pos:=position('from public.vehicles v' IN lower(d));
  plan_pos:=position('select p.* into v_plan' IN lower(d));
  daily_stop_pos:=position('select dws.* into v_daily_stop' IN lower(d));
  shipment_pos:=position('select s.* into v_shipment' IN lower(d));
  shipment_stop_pos:=position('select st.* into v_shipment_stop' IN lower(d));
  IF NOT (driver_pos>0 AND vehicle_pos>driver_pos AND plan_pos>vehicle_pos
          AND daily_stop_pos>plan_pos AND shipment_pos>daily_stop_pos
          AND shipment_stop_pos>shipment_pos) THEN
    RAISE EXCEPTION 'Attachment lock order is not driver -> vehicle -> plan -> daily stop -> shipment -> shipment stop';
  END IF;
  IF position('shipment_id is distinct from v_candidate_shipment_id' IN lower(d))=0 THEN
    RAISE EXCEPTION 'Shipment-stop parent snapshot is not revalidated after locking';
  END IF;
END;
$assert$;

INSERT INTO public.drivers VALUES ('22222222-2222-2222-2222-222222222222','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','active');
INSERT INTO public.vehicles VALUES ('33333333-3333-3333-3333-333333333333','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','assigned');
INSERT INTO public.daily_work_plans VALUES ('44444444-4444-4444-4444-444444444444','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','22222222-2222-2222-2222-222222222222','33333333-3333-3333-3333-333333333333','planned','2026-12-29');
INSERT INTO public.daily_work_stops VALUES ('55555555-5555-5555-5555-555555555555','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','44444444-4444-4444-4444-444444444444','unload','pending','Main Street 1',1);
INSERT INTO public.shipments VALUES ('66666666-6666-6666-6666-666666666666','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','77777777-7777-7777-7777-777777777777','assigned','22222222-2222-2222-2222-222222222222','33333333-3333-3333-3333-333333333333','2026-12-29T08:00:00Z','Customer A');
INSERT INTO public.shipment_stops VALUES ('88888888-8888-8888-8888-888888888888','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','66666666-6666-6666-6666-666666666666','delivery','pending','Main Street 1');
DO $execute$
DECLARE v_count integer;
BEGIN
  v_count := public.attach_daily_work_stop_shipment_stops('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','44444444-4444-4444-4444-444444444444','[{"daily_work_stop_id":"55555555-5555-5555-5555-555555555555","shipment_stop_id":"88888888-8888-8888-8888-888888888888"}]'::jsonb);
  IF v_count<>1 OR (SELECT count(*) FROM public.daily_work_stop_shipment_stops)<>1
     OR (SELECT count(*) FROM public.daily_work_stop_shipment_events)<>1 THEN
    RAISE EXCEPTION 'Patched attachment RPC did not create its mapping and audit event';
  END IF;
END;
$execute$;

CREATE TABLE public.ts_lock_driver(id integer PRIMARY KEY);
CREATE TABLE public.ts_lock_vehicle(id integer PRIMARY KEY);
CREATE TABLE public.ts_lock_plan(id integer PRIMARY KEY);
CREATE TABLE public.ts_lock_daily_stop(id integer PRIMARY KEY);
CREATE TABLE public.ts_lock_shipment(id integer PRIMARY KEY);
CREATE TABLE public.ts_lock_shipment_stop(id integer PRIMARY KEY);
INSERT INTO public.ts_lock_driver VALUES (1);
INSERT INTO public.ts_lock_vehicle VALUES (1);
INSERT INTO public.ts_lock_plan VALUES (1);
INSERT INTO public.ts_lock_daily_stop VALUES (1);
INSERT INTO public.ts_lock_shipment VALUES (1);
INSERT INTO public.ts_lock_shipment_stop VALUES (1);
SQL

tmp_dir="$(mktemp -d)"
cleanup() {
  psql -X -v ON_ERROR_STOP=1 -c "DROP TABLE IF EXISTS public.ts_lock_driver,public.ts_lock_vehicle,public.ts_lock_plan,public.ts_lock_daily_stop,public.ts_lock_shipment,public.ts_lock_shipment_stop CASCADE;" >/dev/null 2>&1 || true
  rm -rf "$tmp_dir"
}
trap cleanup EXIT

psql -X -v ON_ERROR_STOP=1 -c "SET deadlock_timeout='100ms'; BEGIN; SELECT 1 FROM public.ts_lock_plan WHERE id=1 FOR UPDATE; SELECT 1 FROM public.ts_lock_daily_stop WHERE id=1 FOR UPDATE; SELECT 1 FROM public.ts_lock_shipment_stop WHERE id=1 FOR UPDATE; SELECT pg_sleep(0.7); SELECT 1 FROM public.ts_lock_shipment WHERE id=1 FOR UPDATE; COMMIT;" >"$tmp_dir/legacy-attach.log" 2>&1 &
legacy_attach=$!
sleep 0.15
psql -X -v ON_ERROR_STOP=1 -c "SET deadlock_timeout='100ms'; BEGIN; SELECT 1 FROM public.ts_lock_driver WHERE id=1 FOR UPDATE; SELECT 1 FROM public.ts_lock_vehicle WHERE id=1 FOR UPDATE; SELECT 1 FROM public.ts_lock_shipment WHERE id=1 FOR UPDATE; SELECT pg_sleep(0.7); SELECT 1 FROM public.ts_lock_shipment_stop WHERE id=1 FOR UPDATE; COMMIT;" >"$tmp_dir/legacy-result.log" 2>&1 &
legacy_result=$!
legacy_attach_status=0; legacy_result_status=0
wait "$legacy_attach" || legacy_attach_status=$?
wait "$legacy_result" || legacy_result_status=$?
if [[ "$legacy_attach_status" -eq 0 && "$legacy_result_status" -eq 0 ]] ||
   ! grep -qi "deadlock detected" "$tmp_dir/legacy-attach.log" "$tmp_dir/legacy-result.log"; then
  echo "Legacy shipment-stop lock inversion was not reproduced as a PostgreSQL deadlock." >&2
  cat "$tmp_dir/legacy-attach.log" "$tmp_dir/legacy-result.log"
  exit 1
fi

psql -X -v ON_ERROR_STOP=1 -c "BEGIN; SELECT 1 FROM public.ts_lock_driver WHERE id=1 FOR UPDATE; SELECT 1 FROM public.ts_lock_vehicle WHERE id=1 FOR UPDATE; SELECT 1 FROM public.ts_lock_plan WHERE id=1 FOR UPDATE; SELECT 1 FROM public.ts_lock_daily_stop WHERE id=1 FOR UPDATE; SELECT 1 FROM public.ts_lock_shipment WHERE id=1 FOR UPDATE; SELECT pg_sleep(0.7); SELECT 1 FROM public.ts_lock_shipment_stop WHERE id=1 FOR UPDATE; COMMIT;" >"$tmp_dir/fixed-attach.log" 2>&1 &
fixed_attach=$!
sleep 0.15
psql -X -v ON_ERROR_STOP=1 -c "BEGIN; SELECT 1 FROM public.ts_lock_driver WHERE id=1 FOR UPDATE; SELECT 1 FROM public.ts_lock_vehicle WHERE id=1 FOR UPDATE; SELECT 1 FROM public.ts_lock_shipment WHERE id=1 FOR UPDATE; SELECT 1 FROM public.ts_lock_shipment_stop WHERE id=1 FOR UPDATE; COMMIT;" >"$tmp_dir/fixed-result.log" 2>&1 &
fixed_result=$!
wait "$fixed_attach"
wait "$fixed_result"
echo "Daily-plan shipment-stop attachment fixture passed: migration applied, RPC order/security verified, attachment executed, legacy deadlock reproduced, fixed order completed both transactions."
