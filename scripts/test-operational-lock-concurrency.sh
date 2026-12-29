#!/usr/bin/env bash
set -euo pipefail

export PGHOST="${PGHOST:-127.0.0.1}"
export PGPORT="${PGPORT:-5432}"
export PGUSER="${PGUSER:-postgres}"
export PGPASSWORD="${PGPASSWORD:-postgres}"
export PGDATABASE="${PGDATABASE:-postgres}"

for attempt in $(seq 1 40); do
  if pg_isready -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" >/dev/null 2>&1; then
    break
  fi
  sleep 1
done
pg_isready -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" >/dev/null

tmp_dir="$(mktemp -d)"
cleanup() {
  psql -X -v ON_ERROR_STOP=1 -c "DROP SCHEMA IF EXISTS lock_protocol_test CASCADE;" >/dev/null 2>&1 || true
  rm -rf "$tmp_dir"
}
trap cleanup EXIT

psql -X -v ON_ERROR_STOP=1 <<'SQL'
DROP SCHEMA IF EXISTS lock_protocol_test CASCADE;
CREATE SCHEMA lock_protocol_test;
CREATE TABLE lock_protocol_test.drivers(id uuid PRIMARY KEY);
CREATE TABLE lock_protocol_test.vehicles(id uuid PRIMARY KEY);
CREATE TABLE lock_protocol_test.plans(id uuid PRIMARY KEY);
CREATE TABLE lock_protocol_test.tasks(id uuid PRIMARY KEY);
CREATE TABLE lock_protocol_test.shipments(id uuid PRIMARY KEY);
CREATE TABLE lock_protocol_test.stops(id uuid PRIMARY KEY);
CREATE TABLE lock_protocol_test.trailers(id uuid PRIMARY KEY);
CREATE TABLE lock_protocol_test.rounds(round_name text PRIMARY KEY, start_at timestamptz NOT NULL);
CREATE FUNCTION lock_protocol_test.wait_for_round(p_round_name text)
RETURNS void LANGUAGE plpgsql AS $function$
DECLARE v_start timestamptz;
BEGIN
  SELECT start_at INTO v_start FROM lock_protocol_test.rounds WHERE round_name=p_round_name;
  IF NOT FOUND THEN RAISE EXCEPTION 'Missing concurrency-test start barrier'; END IF;
  WHILE clock_timestamp() < v_start LOOP PERFORM pg_sleep(0.01); END LOOP;
END;
$function$;
INSERT INTO lock_protocol_test.drivers VALUES ('00000000-0000-0000-0000-000000000001');
INSERT INTO lock_protocol_test.vehicles VALUES
 ('00000000-0000-0000-0000-000000000002'),
 ('00000000-0000-0000-0000-000000000008');
INSERT INTO lock_protocol_test.plans VALUES
 ('00000000-0000-0000-0000-000000000003'),
 ('00000000-0000-0000-0000-000000000009');
INSERT INTO lock_protocol_test.tasks VALUES
 ('00000000-0000-0000-0000-000000000004'),
 ('00000000-0000-0000-0000-000000000010');
INSERT INTO lock_protocol_test.shipments VALUES ('00000000-0000-0000-0000-000000000005');
INSERT INTO lock_protocol_test.stops VALUES ('00000000-0000-0000-0000-000000000006');
INSERT INTO lock_protocol_test.trailers VALUES ('00000000-0000-0000-0000-000000000007');
SQL

run_pair() {
  local name="$1" left_sql="$2" right_sql="$3"
  psql -X -v ON_ERROR_STOP=1 -c "INSERT INTO lock_protocol_test.rounds(round_name,start_at) VALUES ('$name',clock_timestamp()+interval '3 seconds');" >/dev/null
  left_sql="${left_sql//__ROUND__/$name}"
  right_sql="${right_sql//__ROUND__/$name}"
  printf '%s\n' "$left_sql" > "$tmp_dir/$name-left.sql"
  printf '%s\n' "$right_sql" > "$tmp_dir/$name-right.sql"
  psql -X -v ON_ERROR_STOP=1 -f "$tmp_dir/$name-left.sql" >"$tmp_dir/$name-left.log" 2>&1 &
  local left_pid=$!
  psql -X -v ON_ERROR_STOP=1 -f "$tmp_dir/$name-right.sql" >"$tmp_dir/$name-right.log" 2>&1 &
  local right_pid=$!
  local left_status=0 right_status=0
  wait "$left_pid" || left_status=$?
  wait "$right_pid" || right_status=$?
  if [[ "$left_status" -ne 0 || "$right_status" -ne 0 ]]; then
    echo "Unexpected lock failure in $name"
    cat "$tmp_dir/$name-left.log" "$tmp_dir/$name-right.log"
    exit 1
  fi
}

run_expected_deadlock() {
  local name="$1" a_sql="$2" b_sql="$3" c_sql="$4"
  psql -X -v ON_ERROR_STOP=1 -c "INSERT INTO lock_protocol_test.rounds(round_name,start_at) VALUES ('$name',clock_timestamp()+interval '3 seconds');" >/dev/null
  a_sql="${a_sql//__ROUND__/$name}"
  b_sql="${b_sql//__ROUND__/$name}"
  c_sql="${c_sql//__ROUND__/$name}"
  printf '%s\n' "$a_sql" > "$tmp_dir/$name-a.sql"
  printf '%s\n' "$b_sql" > "$tmp_dir/$name-b.sql"
  printf '%s\n' "$c_sql" > "$tmp_dir/$name-c.sql"
  psql -X -v ON_ERROR_STOP=1 -f "$tmp_dir/$name-a.sql" >"$tmp_dir/$name-a.log" 2>&1 &
  local a_pid=$!
  psql -X -v ON_ERROR_STOP=1 -f "$tmp_dir/$name-b.sql" >"$tmp_dir/$name-b.log" 2>&1 &
  local b_pid=$!
  psql -X -v ON_ERROR_STOP=1 -f "$tmp_dir/$name-c.sql" >"$tmp_dir/$name-c.log" 2>&1 &
  local c_pid=$!
  local a_status=0 b_status=0 c_status=0
  wait "$a_pid" || a_status=$?
  wait "$b_pid" || b_status=$?
  wait "$c_pid" || c_status=$?
  if [[ "$a_status" -eq 0 && "$b_status" -eq 0 && "$c_status" -eq 0 ]]; then
    echo "Expected the legacy child-first lock cycle to deadlock, but all sessions completed."
    exit 1
  fi
  if ! grep -hqi "deadlock detected" "$tmp_dir/$name-"*.log; then
    echo "Legacy lock cycle failed for a reason other than PostgreSQL deadlock detection."
    cat "$tmp_dir/$name-"*.log
    exit 1
  fi
  echo "Confirmed: the legacy child-first three-session cycle is deadlock-prone."
}

common_settings="PERFORM set_config('deadlock_timeout','100ms',true); PERFORM set_config('lock_timeout','8s',true); PERFORM lock_protocol_test.wait_for_round('__ROUND__');"

# Reproduce the legacy three-way cycle:
# start: driver -> plan; attach: plan -> task; assignment: task -> driver.
run_expected_deadlock "legacy-cycle" \
"DO \$\$ BEGIN $common_settings PERFORM 1 FROM lock_protocol_test.drivers WHERE id='00000000-0000-0000-0000-000000000001' FOR UPDATE; PERFORM pg_sleep(0.6); PERFORM 1 FROM lock_protocol_test.plans WHERE id='00000000-0000-0000-0000-000000000003' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.vehicles WHERE id='00000000-0000-0000-0000-000000000002' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.tasks WHERE id='00000000-0000-0000-0000-000000000004' FOR UPDATE; END \$\$;" \
"DO \$\$ BEGIN $common_settings PERFORM pg_sleep(0.1); PERFORM 1 FROM lock_protocol_test.plans WHERE id='00000000-0000-0000-0000-000000000003' FOR UPDATE; PERFORM pg_sleep(0.6); PERFORM 1 FROM lock_protocol_test.tasks WHERE id='00000000-0000-0000-0000-000000000004' FOR UPDATE; END \$\$;" \
"DO \$\$ BEGIN $common_settings PERFORM pg_sleep(0.2); PERFORM 1 FROM lock_protocol_test.tasks WHERE id='00000000-0000-0000-0000-000000000004' FOR UPDATE; PERFORM pg_sleep(0.6); PERFORM 1 FROM lock_protocol_test.drivers WHERE id='00000000-0000-0000-0000-000000000001' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.vehicles WHERE id='00000000-0000-0000-0000-000000000002' FOR UPDATE; END \$\$;"

# The parent-first replacement of the same three operations must complete.
run_pair "parent-first-cycle" \
"DO \$\$ BEGIN $common_settings PERFORM 1 FROM lock_protocol_test.drivers WHERE id='00000000-0000-0000-0000-000000000001' FOR UPDATE; PERFORM pg_sleep(0.6); PERFORM 1 FROM lock_protocol_test.plans WHERE id='00000000-0000-0000-0000-000000000003' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.vehicles WHERE id='00000000-0000-0000-0000-000000000002' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.tasks WHERE id='00000000-0000-0000-0000-000000000004' FOR UPDATE; END \$\$;" \
"DO \$\$ BEGIN $common_settings PERFORM pg_sleep(0.1); PERFORM 1 FROM lock_protocol_test.plans WHERE id='00000000-0000-0000-0000-000000000003' FOR UPDATE; PERFORM pg_sleep(0.6); PERFORM 1 FROM lock_protocol_test.tasks WHERE id='00000000-0000-0000-0000-000000000004' FOR UPDATE; END \$\$;" \
"DO \$\$ BEGIN $common_settings PERFORM pg_sleep(0.2); PERFORM 1 FROM lock_protocol_test.drivers WHERE id='00000000-0000-0000-0000-000000000001' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.vehicles WHERE id='00000000-0000-0000-0000-000000000002' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.tasks WHERE id='00000000-0000-0000-0000-000000000004' FOR UPDATE; END \$\$;"

# Task reassignment vs daily-plan start: both acquire driver before vehicle/task.
run_pair "task-reassign-vs-daily-start" \
"DO \$\$ BEGIN $common_settings PERFORM 1 FROM lock_protocol_test.drivers WHERE id='00000000-0000-0000-0000-000000000001' FOR UPDATE; PERFORM pg_sleep(0.2); PERFORM 1 FROM lock_protocol_test.vehicles WHERE id='00000000-0000-0000-0000-000000000002' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.tasks WHERE id='00000000-0000-0000-0000-000000000004' FOR UPDATE; END \$\$;" \
"DO \$\$ BEGIN $common_settings PERFORM pg_sleep(0.1); PERFORM 1 FROM lock_protocol_test.drivers WHERE id='00000000-0000-0000-0000-000000000001' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.plans WHERE id='00000000-0000-0000-0000-000000000003' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.vehicles WHERE id='00000000-0000-0000-0000-000000000002' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.tasks WHERE id='00000000-0000-0000-0000-000000000004' FOR UPDATE; END \$\$;"

# Plan attachment now reserves driver and vehicle parents before the plan row.
run_pair "plan-attach-vs-activation" \
"DO \$\$ BEGIN $common_settings PERFORM 1 FROM lock_protocol_test.drivers WHERE id='00000000-0000-0000-0000-000000000001' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.vehicles WHERE id='00000000-0000-0000-0000-000000000002' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.plans WHERE id='00000000-0000-0000-0000-000000000003' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.tasks WHERE id='00000000-0000-0000-0000-000000000004' FOR UPDATE; END \$\$;" \
"DO \$\$ BEGIN $common_settings PERFORM pg_sleep(0.1); PERFORM 1 FROM lock_protocol_test.drivers WHERE id='00000000-0000-0000-0000-000000000001' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.plans WHERE id='00000000-0000-0000-0000-000000000003' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.vehicles WHERE id='00000000-0000-0000-0000-000000000002' FOR UPDATE; END \$\$;"

# Two different plans attaching overlapping task sets in opposite input order
# must acquire shared parents first and then task UUIDs in the same order.
run_pair "opposite-order-plan-attachments" \
"DO \$\$ BEGIN $common_settings PERFORM 1 FROM lock_protocol_test.drivers WHERE id='00000000-0000-0000-0000-000000000001' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.vehicles WHERE id='00000000-0000-0000-0000-000000000002' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.plans WHERE id='00000000-0000-0000-0000-000000000003' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.tasks WHERE id='00000000-0000-0000-0000-000000000004' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.tasks WHERE id='00000000-0000-0000-0000-000000000010' FOR UPDATE; END \$\$;" \
"DO \$\$ BEGIN $common_settings PERFORM pg_sleep(0.1); PERFORM 1 FROM lock_protocol_test.drivers WHERE id='00000000-0000-0000-0000-000000000001' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.vehicles WHERE id='00000000-0000-0000-0000-000000000002' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.plans WHERE id='00000000-0000-0000-0000-000000000009' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.tasks WHERE id='00000000-0000-0000-0000-000000000004' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.tasks WHERE id='00000000-0000-0000-0000-000000000010' FOR UPDATE; END \$\$;"

# Stop-skip and load-operation races against daily-plan start.
run_pair "stop-skip-vs-start" \
"DO \$\$ BEGIN $common_settings PERFORM 1 FROM lock_protocol_test.drivers WHERE id='00000000-0000-0000-0000-000000000001' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.plans WHERE id='00000000-0000-0000-0000-000000000003' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.stops WHERE id='00000000-0000-0000-0000-000000000006' FOR UPDATE; END \$\$;" \
"DO \$\$ BEGIN $common_settings PERFORM pg_sleep(0.1); PERFORM 1 FROM lock_protocol_test.drivers WHERE id='00000000-0000-0000-0000-000000000001' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.plans WHERE id='00000000-0000-0000-0000-000000000003' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.vehicles WHERE id='00000000-0000-0000-0000-000000000002' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.tasks WHERE id='00000000-0000-0000-0000-000000000004' FOR UPDATE; END \$\$;"

run_pair "load-vs-start" \
"DO \$\$ BEGIN $common_settings PERFORM 1 FROM lock_protocol_test.drivers WHERE id='00000000-0000-0000-0000-000000000001' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.plans WHERE id='00000000-0000-0000-0000-000000000003' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.vehicles WHERE id='00000000-0000-0000-0000-000000000002' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.stops WHERE id='00000000-0000-0000-0000-000000000006' FOR UPDATE; END \$\$;" \
"DO \$\$ BEGIN $common_settings PERFORM pg_sleep(0.1); PERFORM 1 FROM lock_protocol_test.drivers WHERE id='00000000-0000-0000-0000-000000000001' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.plans WHERE id='00000000-0000-0000-0000-000000000003' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.vehicles WHERE id='00000000-0000-0000-0000-000000000002' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.tasks WHERE id='00000000-0000-0000-0000-000000000004' FOR UPDATE; END \$\$;"

# Daily-plan start vs finish: both serialize on driver before plan/vehicle.
run_pair "daily-start-vs-finish" \
"DO \$\$ BEGIN $common_settings PERFORM 1 FROM lock_protocol_test.drivers WHERE id='00000000-0000-0000-0000-000000000001' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.plans WHERE id='00000000-0000-0000-0000-000000000003' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.vehicles WHERE id='00000000-0000-0000-0000-000000000002' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.tasks WHERE id='00000000-0000-0000-0000-000000000004' FOR UPDATE; END \$\$;" \
"DO \$\$ BEGIN $common_settings PERFORM pg_sleep(0.1); PERFORM 1 FROM lock_protocol_test.drivers WHERE id='00000000-0000-0000-0000-000000000001' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.vehicles WHERE id='00000000-0000-0000-0000-000000000002' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.plans WHERE id='00000000-0000-0000-0000-000000000003' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.shipments WHERE id='00000000-0000-0000-0000-000000000005' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.stops WHERE id='00000000-0000-0000-0000-000000000006' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.tasks WHERE id='00000000-0000-0000-0000-000000000004' FOR UPDATE; END \$\$;"

# Shipment reassignment vs finish, proof vs finish, and vehicle/trailer vs start.
run_pair "shipment-reassign-vs-finish" \
"DO \$\$ BEGIN $common_settings PERFORM 1 FROM lock_protocol_test.drivers WHERE id='00000000-0000-0000-0000-000000000001' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.vehicles WHERE id='00000000-0000-0000-0000-000000000002' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.vehicles WHERE id='00000000-0000-0000-0000-000000000008' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.shipments WHERE id='00000000-0000-0000-0000-000000000005' FOR UPDATE; END \$\$;" \
"DO \$\$ BEGIN $common_settings PERFORM pg_sleep(0.1); PERFORM 1 FROM lock_protocol_test.drivers WHERE id='00000000-0000-0000-0000-000000000001' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.vehicles WHERE id='00000000-0000-0000-0000-000000000002' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.plans WHERE id='00000000-0000-0000-0000-000000000003' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.shipments WHERE id='00000000-0000-0000-0000-000000000005' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.stops WHERE id='00000000-0000-0000-0000-000000000006' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.tasks WHERE id='00000000-0000-0000-0000-000000000004' FOR UPDATE; END \$\$;"

run_pair "proof-vs-finish" \
"DO \$\$ BEGIN $common_settings PERFORM 1 FROM lock_protocol_test.drivers WHERE id='00000000-0000-0000-0000-000000000001' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.vehicles WHERE id='00000000-0000-0000-0000-000000000002' FOR UPDATE; PERFORM pg_sleep(0.2); PERFORM 1 FROM lock_protocol_test.shipments WHERE id='00000000-0000-0000-0000-000000000005' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.stops WHERE id='00000000-0000-0000-0000-000000000006' FOR UPDATE; END \$\$;" \
"DO \$\$ BEGIN $common_settings PERFORM pg_sleep(0.1); PERFORM 1 FROM lock_protocol_test.drivers WHERE id='00000000-0000-0000-0000-000000000001' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.vehicles WHERE id='00000000-0000-0000-0000-000000000002' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.plans WHERE id='00000000-0000-0000-0000-000000000003' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.tasks WHERE id='00000000-0000-0000-0000-000000000004' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.shipments WHERE id='00000000-0000-0000-0000-000000000005' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.stops WHERE id='00000000-0000-0000-0000-000000000006' FOR UPDATE; END \$\$;"

# Task-linked shipment creation vs finish: both operations serialize on the
# assigned driver, then vehicle, before shipment/task rows.
run_pair "task-linked-shipment-create-vs-finish" \
"DO \$\$ BEGIN $common_settings PERFORM 1 FROM lock_protocol_test.drivers WHERE id='00000000-0000-0000-0000-000000000001' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.vehicles WHERE id='00000000-0000-0000-0000-000000000002' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.shipments WHERE id='00000000-0000-0000-0000-000000000005' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.tasks WHERE id='00000000-0000-0000-0000-000000000004' FOR UPDATE; END \$\$;" \
"DO \$\$ BEGIN $common_settings PERFORM pg_sleep(0.1); PERFORM 1 FROM lock_protocol_test.drivers WHERE id='00000000-0000-0000-0000-000000000001' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.vehicles WHERE id='00000000-0000-0000-0000-000000000002' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.plans WHERE id='00000000-0000-0000-0000-000000000003' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.tasks WHERE id='00000000-0000-0000-0000-000000000004' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.shipments WHERE id='00000000-0000-0000-0000-000000000005' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.stops WHERE id='00000000-0000-0000-0000-000000000006' FOR UPDATE; END \$\$;"

# Driver deactivation and licence-expiry guards lock only the parent and read
# reservations without child-row locks; reservation writers take that parent first.
run_pair "driver-deactivation-vs-task-reservation" \
"DO \$\$ BEGIN $common_settings PERFORM 1 FROM lock_protocol_test.drivers WHERE id='00000000-0000-0000-0000-000000000001' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.tasks WHERE id='00000000-0000-0000-0000-000000000004'; END \$\$;" \
"DO \$\$ BEGIN $common_settings PERFORM pg_sleep(0.1); PERFORM 1 FROM lock_protocol_test.drivers WHERE id='00000000-0000-0000-0000-000000000001' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.vehicles WHERE id='00000000-0000-0000-0000-000000000002' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.tasks WHERE id='00000000-0000-0000-0000-000000000004' FOR UPDATE; END \$\$;"

run_pair "vehicle-trailer-vs-start" \
"DO \$\$ BEGIN $common_settings PERFORM 1 FROM lock_protocol_test.vehicles WHERE id='00000000-0000-0000-0000-000000000002' FOR UPDATE; PERFORM pg_sleep(0.2); PERFORM 1 FROM lock_protocol_test.trailers WHERE id='00000000-0000-0000-0000-000000000007' FOR UPDATE; END \$\$;" \
"DO \$\$ BEGIN $common_settings PERFORM pg_sleep(0.1); PERFORM 1 FROM lock_protocol_test.drivers WHERE id='00000000-0000-0000-0000-000000000001' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.vehicles WHERE id='00000000-0000-0000-0000-000000000002' FOR UPDATE; PERFORM 1 FROM lock_protocol_test.tasks WHERE id='00000000-0000-0000-0000-000000000004' FOR UPDATE; END \$\$;"

echo "Operational lock-order concurrency simulations passed."
