#!/usr/bin/env bash
set -euo pipefail

: "${DATABASE_URL:?DATABASE_URL is required}"

schema="trucksafe_lock_cycle"
tmp="$(mktemp -d)"
load_log="$tmp/load.log"
finish_log="$tmp/finish.log"
load_ready="$tmp/load.ready"
finish_ready="$tmp/finish.ready"
release="$tmp/release"

cleanup() {
  rm -rf "$tmp"
  psql "$DATABASE_URL" -v ON_ERROR_STOP=1 -c 'DROP SCHEMA IF EXISTS trucksafe_lock_cycle CASCADE' >/dev/null 2>&1 || true
}
trap cleanup EXIT

psql "$DATABASE_URL" -v ON_ERROR_STOP=1 <<'SQL'
DROP SCHEMA IF EXISTS trucksafe_lock_cycle CASCADE;
CREATE SCHEMA trucksafe_lock_cycle;
CREATE TABLE trucksafe_lock_cycle.daily_work_plans (id integer PRIMARY KEY);
CREATE TABLE trucksafe_lock_cycle.vehicles (id integer PRIMARY KEY);
CREATE TABLE trucksafe_lock_cycle.drivers (id integer PRIMARY KEY);
INSERT INTO trucksafe_lock_cycle.daily_work_plans VALUES (1);
INSERT INTO trucksafe_lock_cycle.vehicles VALUES (1);
INSERT INTO trucksafe_lock_cycle.drivers VALUES (1);
SQL

# Deterministic reproduction: each process takes its first row lock, signals
# readiness, and waits outside PostgreSQL while retaining the transaction lock.
# The shell releases both only after both first locks are confirmed.
set +e
psql "$DATABASE_URL" -v ON_ERROR_STOP=1 >"$load_log" 2>&1 <<SQL &
SET deadlock_timeout = '250ms';
SET lock_timeout = '5s';
BEGIN;
SELECT id FROM trucksafe_lock_cycle.daily_work_plans WHERE id=1 FOR UPDATE;
\\! touch "$load_ready"
\\! while [ ! -f "$release" ]; do sleep 0.05; done
SELECT id FROM trucksafe_lock_cycle.vehicles WHERE id=1 FOR UPDATE;
COMMIT;
SQL
load_pid=$!

psql "$DATABASE_URL" -v ON_ERROR_STOP=1 >"$finish_log" 2>&1 <<SQL &
SET deadlock_timeout = '250ms';
SET lock_timeout = '5s';
BEGIN;
SELECT id FROM trucksafe_lock_cycle.vehicles WHERE id=1 FOR UPDATE;
\\! touch "$finish_ready"
\\! while [ ! -f "$release" ]; do sleep 0.05; done
SELECT id FROM trucksafe_lock_cycle.daily_work_plans WHERE id=1 FOR UPDATE;
COMMIT;
SQL
finish_pid=$!

for _ in $(seq 1 200); do
  [[ -f "$load_ready" && -f "$finish_ready" ]] && break
  sleep 0.05
done
if [[ ! -f "$load_ready" || ! -f "$finish_ready" ]]; then
  echo "Timed out waiting for both transactions to acquire their first lock."
  touch "$release"
  wait "$load_pid"; wait "$finish_pid"
  cat "$load_log" "$finish_log"
  exit 1
fi
touch "$release"

wait "$load_pid"
load_status=$?
wait "$finish_pid"
finish_status=$?
set -e

combined="$(cat "$load_log" "$finish_log")"
if [[ "$load_status" -eq 0 && "$finish_status" -eq 0 ]] || ! grep -q 'deadlock detected' <<<"$combined"; then
  echo "Expected deterministic PostgreSQL deadlock was not observed."
  cat "$load_log" "$finish_log"
  exit 1
fi
echo "PASS: inverted plan -> vehicle and vehicle -> plan order reproducibly deadlocks."

# Corrected protocol: both writers acquire driver -> vehicle -> plan.
# The shared driver lock serializes them before either can take later resources.
set +e
psql "$DATABASE_URL" -v ON_ERROR_STOP=1 >"$load_log" 2>&1 <<'SQL' &
SET deadlock_timeout = '250ms';
SET lock_timeout = '5s';
BEGIN;
SELECT id FROM trucksafe_lock_cycle.drivers WHERE id=1 FOR UPDATE;
SELECT id FROM trucksafe_lock_cycle.vehicles WHERE id=1 FOR UPDATE;
SELECT id FROM trucksafe_lock_cycle.daily_work_plans WHERE id=1 FOR UPDATE;
COMMIT;
SQL
load_pid=$!

psql "$DATABASE_URL" -v ON_ERROR_STOP=1 >"$finish_log" 2>&1 <<'SQL' &
SET deadlock_timeout = '250ms';
SET lock_timeout = '5s';
BEGIN;
SELECT id FROM trucksafe_lock_cycle.drivers WHERE id=1 FOR UPDATE;
SELECT id FROM trucksafe_lock_cycle.vehicles WHERE id=1 FOR UPDATE;
SELECT id FROM trucksafe_lock_cycle.daily_work_plans WHERE id=1 FOR UPDATE;
COMMIT;
SQL
finish_pid=$!

wait "$load_pid"; load_status=$?
wait "$finish_pid"; finish_status=$?
set -e
if [[ "$load_status" -ne 0 || "$finish_status" -ne 0 ]]; then
  echo "Canonical parent-first order unexpectedly failed."
  cat "$load_log" "$finish_log"
  exit 1
fi

echo "PASS: canonical driver -> vehicle -> plan order lets both transactions commit."
echo "Scope: protocol-level PostgreSQL fixture only; production RPC bodies are not executed."
