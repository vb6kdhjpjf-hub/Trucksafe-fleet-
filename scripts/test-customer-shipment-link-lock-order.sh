#!/usr/bin/env bash
set -euo pipefail

export PGHOST="${PGHOST:-127.0.0.1}"
export PGPORT="${PGPORT:-5432}"
export PGUSER="${PGUSER:-postgres}"
export PGPASSWORD="${PGPASSWORD:-postgres}"
export PGDATABASE="${PGDATABASE:-postgres}"

for attempt in $(seq 1 40); do
  if pg_isready -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" >/dev/null 2>&1; then break; fi
  sleep 1
done
pg_isready -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" >/dev/null

tmp_dir="$(mktemp -d)"
cleanup() {
  psql -X -v ON_ERROR_STOP=1 -c "DROP SCHEMA IF EXISTS auth CASCADE; DROP SCHEMA IF EXISTS private CASCADE; DROP TABLE IF EXISTS public.customer_audit_events, public.shipments, public.customers, public.vehicles, public.drivers CASCADE;" >/dev/null 2>&1 || true
  rm -rf "$tmp_dir"
}
trap cleanup EXIT

psql -X -v ON_ERROR_STOP=1 <<'SQL'
DROP SCHEMA IF EXISTS auth CASCADE;
DROP SCHEMA IF EXISTS private CASCADE;
DROP TABLE IF EXISTS public.customer_audit_events, public.shipments, public.customers, public.vehicles, public.drivers CASCADE;
CREATE SCHEMA auth;
CREATE SCHEMA private;
CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS $f$ SELECT '00000000-0000-0000-0000-000000000099'::uuid $f$;
CREATE FUNCTION private.has_fleet_role(uuid,text[]) RETURNS boolean LANGUAGE sql STABLE AS $f$ SELECT true $f$;
CREATE TABLE public.drivers(id uuid PRIMARY KEY,fleet_id uuid NOT NULL);
CREATE TABLE public.vehicles(id uuid PRIMARY KEY,fleet_id uuid NOT NULL);
CREATE TABLE public.customers(id uuid PRIMARY KEY,fleet_id uuid NOT NULL,status text NOT NULL);
CREATE TABLE public.shipments(
  id uuid PRIMARY KEY,fleet_id uuid NOT NULL,assigned_driver_id uuid,
  assigned_vehicle_id uuid,customer_id uuid,updated_at timestamptz
);
CREATE TABLE public.customer_audit_events(
  fleet_id uuid,customer_id uuid,shipment_id uuid,event_type text,
  actor_id uuid,reason text,details jsonb
);
INSERT INTO public.drivers VALUES
 ('00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000010');
INSERT INTO public.vehicles VALUES
 ('00000000-0000-0000-0000-000000000002','00000000-0000-0000-0000-000000000010');
INSERT INTO public.customers VALUES
 ('00000000-0000-0000-0000-000000000003','00000000-0000-0000-0000-000000000010','active');
INSERT INTO public.shipments VALUES
 ('00000000-0000-0000-0000-000000000004','00000000-0000-0000-0000-000000000010',
  '00000000-0000-0000-0000-000000000001','00000000-0000-0000-0000-000000000002',null,now());

CREATE FUNCTION private.lock_shipment_vehicle_before_update()
RETURNS trigger LANGUAGE plpgsql AS $f$
BEGIN
  IF NEW.assigned_vehicle_id IS NOT NULL THEN
    PERFORM 1 FROM public.vehicles v WHERE v.id=NEW.assigned_vehicle_id FOR UPDATE;
  END IF;
  RETURN NEW;
END;
$f$;
CREATE TRIGGER shipment_vehicle_lock
BEFORE UPDATE ON public.shipments
FOR EACH ROW EXECUTE FUNCTION private.lock_shipment_vehicle_before_update();
SQL

psql -X -v ON_ERROR_STOP=1 -f supabase/migrations/20261229220000_parent_first_customer_shipment_link.sql

# The competing trip-finisher owns driver -> vehicle, then requests shipment.
# The customer-link RPC must wait on the driver parent, not hold shipment while
# its UPDATE trigger waits for the vehicle (the legacy deadlock cycle).
psql -X -v ON_ERROR_STOP=1 -c "SET deadlock_timeout='100ms'; BEGIN; SELECT 1 FROM public.drivers WHERE id='00000000-0000-0000-0000-000000000001' FOR UPDATE; SELECT 1 FROM public.vehicles WHERE id='00000000-0000-0000-0000-000000000002' FOR UPDATE; SELECT pg_sleep(0.8); SELECT 1 FROM public.shipments WHERE id='00000000-0000-0000-0000-000000000004' FOR UPDATE; COMMIT;" >"$tmp_dir/finish.log" 2>&1 &
finish_pid=$!
sleep 0.2
psql -X -v ON_ERROR_STOP=1 -c "SET deadlock_timeout='100ms'; SELECT public.link_shipment_customer('00000000-0000-0000-0000-000000000010','00000000-0000-0000-0000-000000000004','00000000-0000-0000-0000-000000000003','Concurrency fixture customer link');" >"$tmp_dir/link.log" 2>&1 &
link_pid=$!
finish_status=0
link_status=0
wait "$finish_pid" || finish_status=$?
wait "$link_pid" || link_status=$?
if [[ "$finish_status" -ne 0 || "$link_status" -ne 0 ]]; then
  echo "Customer-link vs trip-finish lock-order fixture failed."
  cat "$tmp_dir/finish.log" "$tmp_dir/link.log"
  exit 1
fi

psql -X -v ON_ERROR_STOP=1 -Atc "SELECT customer_id FROM public.shipments WHERE id='00000000-0000-0000-0000-000000000004'" | grep -qx '00000000-0000-0000-0000-000000000003'
psql -X -v ON_ERROR_STOP=1 -Atc "SELECT count(*) FROM public.customer_audit_events WHERE shipment_id='00000000-0000-0000-0000-000000000004' AND event_type='shipment_customer_linked'" | grep -qx '1'
echo "Customer-link vs trip-finish PostgreSQL concurrency fixture passed."
