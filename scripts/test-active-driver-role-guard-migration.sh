#!/usr/bin/env bash
set -euo pipefail

export PGHOST="${PGHOST:-127.0.0.1}"
export PGPORT="${PGPORT:-5432}"
export PGUSER="${PGUSER:-postgres}"
export PGPASSWORD="${PGPASSWORD:-postgres}"
export PGDATABASE="${PGDATABASE:-postgres}"

root_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
migration="$root_dir/supabase/migrations/20261230170000_enforce_active_driver_role_on_daily_run_actions.sql"

for attempt in $(seq 1 40); do
  if pg_isready -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" >/dev/null 2>&1; then break; fi
  sleep 1
done
pg_isready -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" >/dev/null
test -f "$migration"

# Isolated PostgreSQL service only. This fixture applies the real migration to
# minimal function stubs with exact source anchors; it never connects to hosted DB.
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

CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS $$ SELECT NULL::uuid $$;
CREATE FUNCTION private.has_fleet_role(uuid,text[]) RETURNS boolean LANGUAGE sql STABLE AS $$ SELECT false $$;
CREATE FUNCTION private.is_active_assigned_fleet_driver(uuid,uuid) RETURNS boolean LANGUAGE sql STABLE AS $$ SELECT true $$;

CREATE TABLE public.drivers(id uuid PRIMARY KEY,fleet_id uuid,user_id uuid,status text);

CREATE FUNCTION public.start_daily_work_plan_trip(p_fleet_id uuid,p_plan_id uuid,p_checklist jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_candidate_driver_id uuid;
  v_driver public.drivers%rowtype;
BEGIN
  SELECT d.id INTO v_candidate_driver_id FROM public.drivers d WHERE d.id=p_plan_id;
  SELECT d.* INTO v_driver FROM public.drivers d
  WHERE d.id=v_candidate_driver_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager','dispatcher'])
     and v_driver.user_id is distinct from v_user_id then
    raise exception 'manager or assigned driver required';
  end if;
  RETURN p_plan_id;
END;
$function$;

CREATE FUNCTION public.skip_daily_work_stop(p_fleet_id uuid,p_plan_id uuid,p_stop_id uuid,p_reason text)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $function$
DECLARE
  v_actor uuid := auth.uid();
  v_candidate_driver_id uuid;
  v_is_manager boolean := false;
BEGIN
  SELECT d.id INTO v_candidate_driver_id FROM public.drivers d WHERE d.id=p_plan_id;
  if not v_is_manager then
    perform 1 from public.drivers d
    where d.id=v_candidate_driver_id and d.fleet_id=p_fleet_id
      and d.user_id=v_actor and d.status='active'
    for share;
    if not found then
      raise exception 'Only the active assigned driver or an authorized fleet manager may skip this stop';
    end if;
  end if;
  RETURN p_stop_id;
END;
$function$;

CREATE FUNCTION public.start_trip_with_inspection(p_fleet_id uuid,p_task_id uuid,p_driver_id uuid,p_vehicle_id uuid,p_origin_address text,p_destination_address text,p_checklist jsonb)
RETURNS uuid LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $function$
DECLARE
  v_user_id uuid := auth.uid();
  v_driver public.drivers%rowtype;
BEGIN
  SELECT d.* INTO v_driver FROM public.drivers d WHERE d.id=p_driver_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  IF NOT private.has_fleet_role(p_fleet_id, ARRAY['owner','fleet_manager','dispatcher'])
     AND v_driver.user_id IS DISTINCT FROM v_user_id THEN
    RAISE EXCEPTION 'manager or assigned driver required';
  END IF;
  RETURN p_task_id;
END;
$function$;

CREATE FUNCTION public.finish_trip(p_fleet_id uuid,p_trip_id uuid)
RETURNS void LANGUAGE plpgsql SECURITY DEFINER SET search_path=''
AS $function$
DECLARE
  v_candidate_driver_id uuid;
  v_driver public.drivers%rowtype;
BEGIN
  SELECT d.id INTO v_candidate_driver_id FROM public.drivers d WHERE d.id=p_trip_id;
  SELECT d.* INTO v_driver FROM public.drivers d WHERE d.id=v_candidate_driver_id AND d.fleet_id=p_fleet_id FOR UPDATE;
  if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager','dispatcher'])
     and v_driver.user_id is distinct from auth.uid() then
    raise exception 'manager or assigned driver required';
  end if;
END;
$function$;

GRANT EXECUTE ON FUNCTION public.start_daily_work_plan_trip(uuid,uuid,jsonb) TO authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.skip_daily_work_stop(uuid,uuid,uuid,text) TO authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.start_trip_with_inspection(uuid,uuid,uuid,uuid,text,text,jsonb) TO authenticated,service_role;
GRANT EXECUTE ON FUNCTION public.finish_trip(uuid,uuid) TO authenticated,service_role;
REVOKE ALL ON FUNCTION public.start_daily_work_plan_trip(uuid,uuid,jsonb) FROM anon;
REVOKE ALL ON FUNCTION public.skip_daily_work_stop(uuid,uuid,uuid,text) FROM anon;
REVOKE ALL ON FUNCTION public.start_trip_with_inspection(uuid,uuid,uuid,uuid,text,text,jsonb) FROM anon;
REVOKE ALL ON FUNCTION public.finish_trip(uuid,uuid) FROM anon;
SQL

psql -X -v ON_ERROR_STOP=1 -f "$migration"

psql -X -v ON_ERROR_STOP=1 <<'SQL'
DO $assert$
DECLARE
  sig regprocedure;
  def text;
  signatures regprocedure[] := ARRAY[
    'public.start_daily_work_plan_trip(uuid,uuid,jsonb)'::regprocedure,
    'public.skip_daily_work_stop(uuid,uuid,uuid,text)'::regprocedure,
    'public.start_trip_with_inspection(uuid,uuid,uuid,uuid,text,text,jsonb)'::regprocedure,
    'public.finish_trip(uuid,uuid)'::regprocedure
  ];
BEGIN
  FOREACH sig IN ARRAY signatures LOOP
    SELECT pg_get_functiondef(sig) INTO def;
    IF position('private.is_active_assigned_fleet_driver' IN def)=0 THEN
      RAISE EXCEPTION 'Shared active-driver helper missing from %',sig;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_proc p WHERE p.oid=sig AND p.prosecdef AND p.proconfig @> ARRAY['search_path=""']) THEN
      RAISE EXCEPTION 'SECURITY DEFINER or empty search_path changed for %',sig;
    END IF;
    IF NOT has_function_privilege('authenticated',sig,'EXECUTE')
       OR NOT has_function_privilege('service_role',sig,'EXECUTE')
       OR has_function_privilege('anon',sig,'EXECUTE') THEN
      RAISE EXCEPTION 'Unexpected execute grants for %',sig;
    END IF;
  END LOOP;
END;
$assert$;
SQL

echo "PASS: real active-driver role migration patched all four function definitions; SECURITY DEFINER, empty search_path, authenticated/service_role grants and anon denial preserved."
