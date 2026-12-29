#!/usr/bin/env bash
set -euo pipefail

export PGHOST="${PGHOST:-127.0.0.1}"
export PGPORT="${PGPORT:-5432}"
export PGUSER="${PGUSER:-postgres}"
export PGPASSWORD="${PGPASSWORD:-postgres}"
export PGDATABASE="${PGDATABASE:-postgres}"

psql -X -v ON_ERROR_STOP=1 <<'SQL'
DROP TABLE IF EXISTS public.tasks CASCADE;
DROP TABLE IF EXISTS public.drivers CASCADE;
DROP TABLE IF EXISTS public.vehicles CASCADE;
DROP TABLE IF EXISTS public.trips CASCADE;
DROP TABLE IF EXISTS public.daily_work_plan_tasks CASCADE;
DROP TABLE IF EXISTS public.daily_work_plans CASCADE;
DROP TABLE IF EXISTS public.shipments CASCADE;
DROP SCHEMA IF EXISTS private CASCADE;
DROP SCHEMA IF EXISTS auth CASCADE;

DO $roles$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='anon') THEN CREATE ROLE anon; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='authenticated') THEN CREATE ROLE authenticated; END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='service_role') THEN CREATE ROLE service_role; END IF;
END;
$roles$;

CREATE SCHEMA auth;
CREATE SCHEMA private;
CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS
  $$ SELECT '11111111-1111-1111-1111-111111111111'::uuid $$;
CREATE FUNCTION private.has_fleet_role(uuid,text[]) RETURNS boolean
  LANGUAGE sql STABLE AS $$ SELECT true $$;

CREATE TABLE public.drivers(
  id uuid PRIMARY KEY, fleet_id uuid NOT NULL, status text NOT NULL,
  license_expires_at date
);
CREATE TABLE public.vehicles(
  id uuid PRIMARY KEY, fleet_id uuid NOT NULL, status text NOT NULL, is_demo boolean NOT NULL DEFAULT false
);
CREATE TABLE public.tasks(
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  fleet_id uuid NOT NULL, title text NOT NULL, task_type text NOT NULL,
  description text, pickup_address text, delivery_address text, scheduled_at timestamptz,
  assigned_driver_id uuid, assigned_vehicle_id uuid, status text NOT NULL DEFAULT 'pending',
  created_by uuid, created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE OR REPLACE FUNCTION public.set_updated_at()
RETURNS trigger LANGUAGE plpgsql AS
  $$ BEGIN NEW.updated_at := clock_timestamp(); RETURN NEW; END $$;
CREATE TRIGGER tasks_set_updated_at
BEFORE UPDATE ON public.tasks FOR EACH ROW EXECUTE FUNCTION public.set_updated_at();

CREATE TABLE public.trips(fleet_id uuid NOT NULL, task_id uuid NOT NULL, driver_id uuid, status text);
CREATE TABLE public.daily_work_plan_tasks(fleet_id uuid NOT NULL, plan_id uuid NOT NULL, task_id uuid NOT NULL);
CREATE TABLE public.daily_work_plans(id uuid PRIMARY KEY, fleet_id uuid NOT NULL, driver_id uuid, status text NOT NULL);
CREATE TABLE public.shipments(fleet_id uuid NOT NULL, task_id uuid NOT NULL, assigned_driver_id uuid, status text NOT NULL);
SQL

psql -X -v ON_ERROR_STOP=1 -f supabase/migrations/20261229055000_add_parent_first_task_write_rpc.sql
psql -X -v ON_ERROR_STOP=1 -f supabase/migrations/20261229055101_prevent_driver_deactivation_with_reserved_work.sql
psql -X -v ON_ERROR_STOP=1 -f supabase/migrations/20261229055110_prevent_driver_licence_expiry_with_reserved_work.sql
psql -X -v ON_ERROR_STOP=1 -f supabase/migrations/20261229055119_revoke_direct_task_table_writes.sql
psql -X -v ON_ERROR_STOP=1 -f supabase/migrations/20261229055150_task_write_revision_audit_idempotency.sql

psql -X -v ON_ERROR_STOP=1 <<'SQL'
INSERT INTO public.drivers VALUES
 ('22222222-2222-2222-2222-222222222222','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','active','2099-12-31');
INSERT INTO public.vehicles VALUES
 ('33333333-3333-3333-3333-333333333333','aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','available',false);

DO $test$
DECLARE
  v_task_id uuid;
  v_result uuid;
  v_old_revision bigint;
  v_new_revision bigint;
  v_count integer;
  v_title text;
BEGIN
  v_task_id := public.save_task(
    'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',NULL,'Initial task','cargo_delivery',
    NULL,NULL,NULL,NULL,
    '22222222-2222-2222-2222-222222222222','33333333-3333-3333-3333-333333333333',
    'assigned',NULL,'44444444-4444-4444-4444-444444444444'
  );

  SELECT revision INTO v_old_revision FROM public.tasks WHERE id=v_task_id;

  -- A reserved task must block driver deactivation and licence expiry changes.
  BEGIN
    UPDATE public.drivers SET status='off_duty'
    WHERE id='22222222-2222-2222-2222-222222222222';
    RAISE EXCEPTION 'Expected driver deactivation guard to reject reserved task';
  EXCEPTION WHEN SQLSTATE '23514' THEN
    NULL;
  END;
  BEGIN
    UPDATE public.drivers SET license_expires_at='2000-01-01'
    WHERE id='22222222-2222-2222-2222-222222222222';
    RAISE EXCEPTION 'Expected driver licence guard to reject expiry with reserved task';
  EXCEPTION WHEN SQLSTATE '23514' THEN
    NULL;
  END;

  -- Same create request and same payload must replay the original task.
  v_result := public.save_task(
    'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',NULL,'Initial task','cargo_delivery',
    NULL,NULL,NULL,NULL,
    '22222222-2222-2222-2222-222222222222','33333333-3333-3333-3333-333333333333',
    'assigned',NULL,'44444444-4444-4444-4444-444444444444'
  );
  IF v_result IS DISTINCT FROM v_task_id THEN
    RAISE EXCEPTION 'Idempotent create replay returned a different task';
  END IF;

  SELECT count(*) INTO v_count FROM public.tasks;
  IF v_count<>1 THEN RAISE EXCEPTION 'Idempotent create produced % tasks',v_count; END IF;

  -- Edit with the exact loaded updated_at revision.
  v_result := public.save_task(
    'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',v_task_id,'Revised task','cargo_delivery',
    NULL,NULL,NULL,NULL,
    '22222222-2222-2222-2222-222222222222','33333333-3333-3333-3333-333333333333',
    'assigned',v_old_revision,'55555555-5555-5555-5555-555555555555'
  );
  SELECT revision,title INTO v_new_revision,v_title FROM public.tasks WHERE id=v_task_id;
  IF v_result IS DISTINCT FROM v_task_id OR v_title<>'Revised task'
     OR v_new_revision <= v_old_revision THEN
    RAISE EXCEPTION 'Revision-checked task edit did not update the expected row';
  END IF;

  -- Replaying the same edit request returns the task without a second audit event.
  v_result := public.save_task(
    'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',v_task_id,'Revised task','cargo_delivery',
    NULL,NULL,NULL,NULL,
    '22222222-2222-2222-2222-222222222222','33333333-3333-3333-3333-333333333333',
    'assigned',v_old_revision,'55555555-5555-5555-5555-555555555555'
  );
  IF v_result IS DISTINCT FROM v_task_id THEN
    RAISE EXCEPTION 'Idempotent edit replay returned a different task';
  END IF;

  -- A stale revision must fail with serialization-style conflict.
  BEGIN
    PERFORM public.save_task(
      'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',v_task_id,'Stale overwrite','cargo_delivery',
      NULL,NULL,NULL,NULL,
      '22222222-2222-2222-2222-222222222222','33333333-3333-3333-3333-333333333333',
      'assigned',v_old_revision,'66666666-6666-6666-6666-666666666666'
    );
    RAISE EXCEPTION 'Expected stale revision conflict was not raised';
  EXCEPTION WHEN SQLSTATE '40001' THEN
    NULL;
  END;

  -- Reusing a committed request ID with different payload must be rejected.
  BEGIN
    PERFORM public.save_task(
      'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',NULL,'Different task','cargo_delivery',
      NULL,NULL,NULL,NULL,
      '22222222-2222-2222-2222-222222222222','33333333-3333-3333-3333-333333333333',
      'assigned',NULL,'44444444-4444-4444-4444-444444444444'
    );
    RAISE EXCEPTION 'Expected idempotency payload mismatch was not raised';
  EXCEPTION WHEN SQLSTATE '22023' THEN
    NULL;
  END;

  SELECT count(*) INTO v_count FROM private.task_audit_events;
  IF v_count<>2 THEN
    RAISE EXCEPTION 'Expected exactly two task audit events, found %',v_count;
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM private.task_audit_events
    WHERE task_id=v_task_id AND operation='updated'
      AND before_state->>'title'='Initial task'
      AND after_state->>'title'='Revised task'
  ) THEN
    RAISE EXCEPTION 'Task audit before/after snapshots were not recorded';
  END IF;

  BEGIN
    UPDATE private.task_audit_events SET operation='created' WHERE task_id=v_task_id;
    RAISE EXCEPTION 'Expected append-only audit trigger to reject update';
  EXCEPTION WHEN SQLSTATE '55000' THEN
    NULL;
  END;

  IF NOT (SELECT relrowsecurity FROM pg_class WHERE oid='private.task_write_requests'::regclass)
     OR NOT (SELECT relrowsecurity FROM pg_class WHERE oid='private.task_audit_events'::regclass) THEN
    RAISE EXCEPTION 'Private task write tables must have RLS enabled';
  END IF;
  IF has_table_privilege('authenticated','private.task_write_requests','SELECT')
     OR has_table_privilege('authenticated','private.task_audit_events','SELECT')
     OR has_table_privilege('authenticated','private.task_write_requests','INSERT') THEN
    RAISE EXCEPTION 'Authenticated clients must not access private task write tables directly';
  END IF;

  IF has_table_privilege('authenticated','public.tasks','INSERT')
     OR has_table_privilege('authenticated','public.tasks','UPDATE')
     OR has_table_privilege('authenticated','public.tasks','DELETE')
     OR NOT has_table_privilege('authenticated','public.tasks','SELECT') THEN
    RAISE EXCEPTION 'Task direct-write privileges are not safely revoked or read access was lost';
  END IF;
  IF to_regprocedure('public.save_task(uuid,uuid,text,text,text,text,text,timestamptz,uuid,uuid,text)') IS NOT NULL THEN
    RAISE EXCEPTION 'Legacy task write RPC signature remains installed';
  END IF;
  IF NOT has_function_privilege('authenticated',
       'public.save_task(uuid,uuid,text,text,text,text,text,timestamptz,uuid,uuid,text,bigint,uuid)','EXECUTE')
     OR has_function_privilege('anon',
       'public.save_task(uuid,uuid,text,text,text,text,text,timestamptz,uuid,uuid,text,bigint,uuid)','EXECUTE')
     OR has_function_privilege('service_role',
       'public.save_task(uuid,uuid,text,text,text,text,text,timestamptz,uuid,uuid,text,bigint,uuid)','EXECUTE') THEN
    RAISE EXCEPTION 'Task write RPC execute grants are not least-privilege';
  END IF;
END;
$test$;
SQL

task_row=$(psql -X -At -F '|' -v ON_ERROR_STOP=1 -c "SELECT id,revision FROM public.tasks WHERE title='Revised task' LIMIT 1;")
task_id="${task_row%%|*}"
task_revision="${task_row#*|}"
if [[ -z "$task_id" || -z "$task_revision" ]]; then
  echo "Could not load the task revision for the concurrent CAS test." >&2
  exit 1
fi

tmp_dir=$(mktemp -d)
trap 'rm -rf "$tmp_dir"' EXIT
set +e
psql -X -v ON_ERROR_STOP=1 -c "SELECT pg_sleep(0.2); SELECT public.save_task('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','$task_id','Concurrent A','cargo_delivery',NULL,NULL,NULL,NULL,'22222222-2222-2222-2222-222222222222','33333333-3333-3333-3333-333333333333','assigned',$task_revision,'77777777-7777-7777-7777-777777777777');" >"$tmp_dir/a.log" 2>&1 &
pid_a=$!
psql -X -v ON_ERROR_STOP=1 -c "SELECT pg_sleep(0.2); SELECT public.save_task('aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa','$task_id','Concurrent B','cargo_delivery',NULL,NULL,NULL,NULL,'22222222-2222-2222-2222-222222222222','33333333-3333-3333-3333-333333333333','assigned',$task_revision,'88888888-8888-8888-8888-888888888888');" >"$tmp_dir/b.log" 2>&1 &
pid_b=$!
wait "$pid_a"; status_a=$?
wait "$pid_b"; status_b=$?
set -e

if [[ "$status_a" -eq "$status_b" ]]; then
  cat "$tmp_dir/a.log" "$tmp_dir/b.log"
  echo "Expected exactly one concurrent task edit to win the same revision." >&2
  exit 1
fi
if [[ "$status_a" -ne 0 ]] && ! grep -q "Task changed since it was loaded" "$tmp_dir/a.log"; then
  cat "$tmp_dir/a.log"
  echo "Concurrent A failed for an unexpected reason." >&2
  exit 1
fi
if [[ "$status_b" -ne 0 ]] && ! grep -q "Task changed since it was loaded" "$tmp_dir/b.log"; then
  cat "$tmp_dir/b.log"
  echo "Concurrent B failed for an unexpected reason." >&2
  exit 1
fi

psql -X -v ON_ERROR_STOP=1 <<'SQL'
DO $race_assert$
DECLARE
  v_count integer;
  v_revision bigint;
  v_title text;
BEGIN
  SELECT count(*) INTO v_count FROM private.task_audit_events;
  SELECT revision,title INTO v_revision,v_title FROM public.tasks;
  IF v_count<>3 OR v_revision<>3 OR v_title NOT IN ('Concurrent A','Concurrent B') THEN
    RAISE EXCEPTION 'Concurrent CAS outcome invalid: audit events %, revision %, title %',v_count,v_revision,v_title;
  END IF;
END;
$race_assert$;
SQL

echo "Task write revision, idempotency, append-only audit and concurrent CAS fixtures passed."
