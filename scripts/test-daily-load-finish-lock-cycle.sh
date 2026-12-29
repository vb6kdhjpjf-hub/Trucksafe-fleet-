#!/usr/bin/env bash
set -euo pipefail

: "${DATABASE_URL:?DATABASE_URL is required}"

schema="trucksafe_lock_cycle"
psql "$DATABASE_URL" -v ON_ERROR_STOP=1 <<'SQL'
DROP SCHEMA IF EXISTS trucksafe_lock_cycle CASCADE;
CREATE SCHEMA trucksafe_lock_cycle;
CREATE TABLE trucksafe_lock_cycle.daily_work_plans (id integer PRIMARY KEY);
CREATE TABLE trucksafe_lock_cycle.vehicles (id integer PRIMARY KEY);
INSERT INTO trucksafe_lock_cycle.daily_work_plans VALUES (1);
INSERT INTO trucksafe_lock_cycle.vehicles VALUES (1);
SQL

load_log="$(mktemp)"
finish_log="$(mktemp)"
cleanup() {
  rm -f "$load_log" "$finish_log"
  psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -c 'DROP SCHEMA IF EXISTS trucksafe_lock_cycle CASCADE' >/dev/null
}
trap cleanup EXIT

# Mirrors the current manager branch in record_daily_load_operation:
# plan FOR UPDATE, then vehicle FOR UPDATE.
set +e
psql "$DATABASE_URL" -v ON_ERROR_STOP=1 >"$load_log" 2>&1 <<'SQL' &
SET deadlock_timeout = '250ms';
SET lock_timeout = '5s';
BEGIN;
SELECT id FROM trucksafe_lock_cycle.daily_work_plans WHERE id=1 FOR UPDATE;
SELECT pg_sleep(1);
SELECT id FROM trucksafe_lock_cycle.vehicles WHERE id=1 FOR UPDATE;
COMMIT;
SQL
load_pid=$!

# Mirrors finish_trip's relevant parent order:
# vehicle FOR UPDATE, then daily plan FOR UPDATE.
psql "$DATABASE_URL" -v ON_ERROR_STOP=1 >"$finish_log" 2>&1 <<'SQL' &
SET deadlock_timeout = '250ms';
SET lock_timeout = '5s';
BEGIN;
SELECT id FROM trucksafe_lock_cycle.vehicles WHERE id=1 FOR UPDATE;
SELECT pg_sleep(1);
SELECT id FROM trucksafe_lock_cycle.daily_work_plans WHERE id=1 FOR UPDATE;
COMMIT;
SQL
finish_pid=$!

wait "$load_pid"
load_status=$?
wait "$finish_pid"
finish_status=$?
set -e

if [[ "$load_status" -eq 0 && "$finish_status" -eq 0 ]]; then
  echo "Expected a deadlock from the intentionally inverted lock order, but both sessions committed."
  exit 1
fi

combined="$(cat "$load_log" "$finish_log")"
if ! grep -q 'deadlock detected' <<<"$combined"; then
  echo "A session failed, but PostgreSQL did not report the expected deadlock."
  cat "$load_log" "$finish_log"
  exit 1
fi

echo "PASS: PostgreSQL reproduced the expected lock-order deadlock (one transaction aborted)."
echo "This is a lock-protocol fixture, not execution of the production RPC bodies."
