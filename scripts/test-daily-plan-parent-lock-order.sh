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
  psql -X -v ON_ERROR_STOP=1 -c "DROP TABLE IF EXISTS public.ts_lock_plan, public.ts_lock_vehicle, public.ts_lock_driver CASCADE;" >/dev/null 2>&1 || true
  rm -rf "$tmp_dir"
}
trap cleanup EXIT

psql -X -v ON_ERROR_STOP=1 <<'SQL'
DROP TABLE IF EXISTS public.ts_lock_plan, public.ts_lock_vehicle, public.ts_lock_driver CASCADE;
CREATE TABLE public.ts_lock_driver(id integer PRIMARY KEY);
CREATE TABLE public.ts_lock_vehicle(id integer PRIMARY KEY);
CREATE TABLE public.ts_lock_plan(id integer PRIMARY KEY);
INSERT INTO public.ts_lock_driver VALUES (1);
INSERT INTO public.ts_lock_vehicle VALUES (1);
INSERT INTO public.ts_lock_plan VALUES (1);
SQL

# First prove the historical inversion: trip finish owns vehicle and waits
# for plan, while manager load owns plan and waits for vehicle.
psql -X -v ON_ERROR_STOP=1 -c "SET deadlock_timeout='100ms'; BEGIN; SELECT 1 FROM public.ts_lock_driver WHERE id=1 FOR UPDATE; SELECT 1 FROM public.ts_lock_vehicle WHERE id=1 FOR UPDATE; SELECT pg_sleep(0.7); SELECT 1 FROM public.ts_lock_plan WHERE id=1 FOR UPDATE; COMMIT;" >"$tmp_dir/legacy-trip.log" 2>&1 &
legacy_trip=$!
sleep 0.15
psql -X -v ON_ERROR_STOP=1 -c "SET deadlock_timeout='100ms'; BEGIN; SELECT 1 FROM public.ts_lock_plan WHERE id=1 FOR UPDATE; SELECT pg_sleep(0.7); SELECT 1 FROM public.ts_lock_vehicle WHERE id=1 FOR UPDATE; COMMIT;" >"$tmp_dir/legacy-load.log" 2>&1 &
legacy_load=$!
legacy_trip_status=0
legacy_load_status=0
wait "$legacy_trip" || legacy_trip_status=$?
wait "$legacy_load" || legacy_load_status=$?
if [[ "$legacy_trip_status" -eq 0 && "$legacy_load_status" -eq 0 ]]; then
  echo "Legacy lock inversion was not reproduced."
  cat "$tmp_dir/legacy-trip.log" "$tmp_dir/legacy-load.log"
  exit 1
fi
if ! grep -qi "deadlock detected" "$tmp_dir/legacy-trip.log" "$tmp_dir/legacy-load.log"; then
  echo "Legacy contention failed for a reason other than a PostgreSQL deadlock."
  cat "$tmp_dir/legacy-trip.log" "$tmp_dir/legacy-load.log"
  exit 1
fi

# Then verify the canonical order: driver -> vehicle -> plan. The second
# transaction waits on the driver before holding either child resource.
psql -X -v ON_ERROR_STOP=1 -c "BEGIN; SELECT 1 FROM public.ts_lock_driver WHERE id=1 FOR UPDATE; SELECT 1 FROM public.ts_lock_vehicle WHERE id=1 FOR UPDATE; SELECT pg_sleep(0.7); SELECT 1 FROM public.ts_lock_plan WHERE id=1 FOR UPDATE; COMMIT;" >"$tmp_dir/fixed-trip.log" 2>&1 &
fixed_trip=$!
sleep 0.15
psql -X -v ON_ERROR_STOP=1 -c "BEGIN; SELECT 1 FROM public.ts_lock_driver WHERE id=1 FOR UPDATE; SELECT 1 FROM public.ts_lock_vehicle WHERE id=1 FOR UPDATE; SELECT 1 FROM public.ts_lock_plan WHERE id=1 FOR UPDATE; COMMIT;" >"$tmp_dir/fixed-load.log" 2>&1 &
fixed_load=$!
wait "$fixed_trip"
wait "$fixed_load"

echo "Daily-plan parent lock-order fixture passed: legacy deadlock reproduced; canonical order completed both transactions."
