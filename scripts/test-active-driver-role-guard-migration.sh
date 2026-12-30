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

CREATE FUNCTION auth.uid() RETURNS uuid LANGUAGE sql STABLE AS $body$
  SELECT nullif(current_setting('request.jwt.claim.sub',true),'')::uuid
$body$;
CREATE TABLE public.fleet_members(fleet_id uuid NOT NULL,user_id uuid NOT NULL,role text NOT NULL,PRIMARY KEY(fleet_id,user_id));
CREATE TABLE public.drivers(id uuid PRIMARY KEY,fleet_id uuid,user_id uuid,status text);
CREATE FUNCTION private.has_fleet_role(p_fleet_id uuid,p_roles text[]) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=''
AS $body$ SELECT EXISTS(SELECT 1 FROM public.fleet_members m WHERE m.fleet_id=p_fleet_id AND m.user_id=auth.uid() AND m.role=ANY(p_roles)) $body$;
CREATE FUNCTION private.is_active_assigned_fleet_driver(p_fleet_id uuid,p_driver_id uuid) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path=''
AS $body$ SELECT EXISTS(
  SELECT 1 FROM public.drivers d
  JOIN public.fleet_members m ON m.fleet_id=d.fleet_id AND m.user_id=d.user_id
  WHERE d.id=p_driver_id AND d.fleet_id=p_fleet_id AND d.status='active'
    AND d.user_id=auth.uid() AND m.role='driver'
) $body$;

INSERT INTO public.drivers(id,fleet_id,user_id,status) VALUES
 ('10000000-0000-4000-8000-000000000001','20000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000001','active'),
 ('10000000-0000-4000-8000-000000000002','20000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000002','active'),
 ('10000000-0000-4000-8000-000000000003','20000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000003','inactive'),
 ('10000000-0000-4000-8000-000000000004','20000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000004','active'),
 ('10000000-0000-4000-8000-000000000005','20000000-0000-4000-8000-000000000002','30000000-0000-4000-8000-000000000005','active'),
 ('10000000-0000-4000-8000-000000000006','20000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000006','active');
INSERT INTO public.fleet_members(fleet_id,user_id,role) VALUES
 ('20000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000001','driver'),
 ('20000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000002','safety_manager'),
 ('20000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000003','driver'),
 ('20000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000004','owner'),
 ('20000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000007','dispatcher'),
 ('20000000-0000-4000-8000-000000000001','30000000-0000-4000-8000-000000000008','fleet_manager'),
 ('20000000-0000-4000-8000-000000000002','30000000-0000-4000-8000-000000000005','driver');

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
  v_is_manager boolean := private.has_fleet_role(p_fleet_id,array['owner','fleet_manager','dispatcher']);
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

REVOKE ALL ON FUNCTION public.start_daily_work_plan_trip(uuid,uuid,jsonb) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION public.skip_daily_work_stop(uuid,uuid,uuid,text) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION public.start_trip_with_inspection(uuid,uuid,uuid,uuid,text,text,jsonb) FROM PUBLIC,anon;
REVOKE ALL ON FUNCTION public.finish_trip(uuid,uuid) FROM PUBLIC,anon;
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

CREATE FUNCTION pg_temp.assert_rejected(statement text, scenario text)
RETURNS void LANGUAGE plpgsql AS $assert_rejected$
DECLARE
  rejected boolean := false;
BEGIN
  BEGIN
    EXECUTE statement;
  EXCEPTION WHEN OTHERS THEN
    rejected := true;
  END;
  IF NOT rejected THEN RAISE EXCEPTION 'Expected rejection: %',scenario; END IF;
END;
$assert_rejected$;

DO $role_matrix$
DECLARE
  fleet uuid := '20000000-0000-4000-8000-000000000001';
  driver_ok uuid := '10000000-0000-4000-8000-000000000001';
  driver_safety uuid := '10000000-0000-4000-8000-000000000002';
  driver_inactive uuid := '10000000-0000-4000-8000-000000000003';
  driver_unmember uuid := '10000000-0000-4000-8000-000000000006';
  driver_other_fleet uuid := '10000000-0000-4000-8000-000000000005';
  user_ok uuid := '30000000-0000-4000-8000-000000000001';
  user_safety uuid := '30000000-0000-4000-8000-000000000002';
  user_inactive uuid := '30000000-0000-4000-8000-000000000003';
  user_unmember uuid := '30000000-0000-4000-8000-000000000006';
  user_manager uuid := '30000000-0000-4000-8000-000000000004';
  user_dispatcher uuid := '30000000-0000-4000-8000-000000000007';
  user_fleet_manager uuid := '30000000-0000-4000-8000-000000000008';
BEGIN
  -- The active assigned driver is accepted by all four RPCs.
  PERFORM set_config('request.jwt.claim.sub',user_ok::text,true);
  PERFORM public.start_daily_work_plan_trip(fleet,driver_ok,'{}'::jsonb);
  PERFORM public.skip_daily_work_stop(fleet,driver_ok,gen_random_uuid(),'reason long enough');
  PERFORM public.start_trip_with_inspection(fleet,gen_random_uuid(),driver_ok,gen_random_uuid(),'','', '{}'::jsonb);
  PERFORM public.finish_trip(fleet,driver_ok);

  -- A linked user whose fleet role changed to safety_manager is denied.
  PERFORM set_config('request.jwt.claim.sub',user_safety::text,true);
  PERFORM pg_temp.assert_rejected(format('SELECT public.start_daily_work_plan_trip(%L,%L,''{}''::jsonb)',fleet,driver_safety),'safety manager daily start');
  PERFORM pg_temp.assert_rejected(format('SELECT public.skip_daily_work_stop(%L,%L,%L,%L)',fleet,driver_safety,gen_random_uuid(),'reason long enough'),'safety manager stop skip');
  PERFORM pg_temp.assert_rejected(format('SELECT public.start_trip_with_inspection(%L,%L,%L,%L,%L,%L,''{}''::jsonb)',fleet,gen_random_uuid(),driver_safety,gen_random_uuid(),'',''),'safety manager ordinary start');
  PERFORM pg_temp.assert_rejected(format('SELECT public.finish_trip(%L,%L)',fleet,driver_safety),'safety manager finish');

  -- Inactive assigned driver is denied even with the driver role.
  PERFORM set_config('request.jwt.claim.sub',user_inactive::text,true);
  PERFORM pg_temp.assert_rejected(format('SELECT public.start_daily_work_plan_trip(%L,%L,''{}''::jsonb)',fleet,driver_inactive),'inactive daily start');
  PERFORM pg_temp.assert_rejected(format('SELECT public.skip_daily_work_stop(%L,%L,%L,%L)',fleet,driver_inactive,gen_random_uuid(),'reason long enough'),'inactive stop skip');
  PERFORM pg_temp.assert_rejected(format('SELECT public.start_trip_with_inspection(%L,%L,%L,%L,%L,%L,''{}''::jsonb)',fleet,gen_random_uuid(),driver_inactive,gen_random_uuid(),'',''),'inactive ordinary start');
  PERFORM pg_temp.assert_rejected(format('SELECT public.finish_trip(%L,%L)',fleet,driver_inactive),'inactive finish');

  -- A user with no membership is denied, even when linked to an active driver row.
  PERFORM set_config('request.jwt.claim.sub',user_unmember::text,true);
  PERFORM pg_temp.assert_rejected(format('SELECT public.start_daily_work_plan_trip(%L,%L,''{}''::jsonb)',fleet,driver_unmember),'nonmember daily start');
  PERFORM pg_temp.assert_rejected(format('SELECT public.skip_daily_work_stop(%L,%L,%L,%L)',fleet,driver_unmember,gen_random_uuid(),'reason long enough'),'nonmember stop skip');
  PERFORM pg_temp.assert_rejected(format('SELECT public.start_trip_with_inspection(%L,%L,%L,%L,%L,%L,''{}''::jsonb)',fleet,gen_random_uuid(),driver_unmember,gen_random_uuid(),'',''),'nonmember ordinary start');
  PERFORM pg_temp.assert_rejected(format('SELECT public.finish_trip(%L,%L)',fleet,driver_unmember),'nonmember finish');

  -- A driver from another fleet cannot be used with this fleet identifier.
  PERFORM set_config('request.jwt.claim.sub','30000000-0000-4000-8000-000000000005',true);
  PERFORM pg_temp.assert_rejected(format('SELECT public.start_daily_work_plan_trip(%L,%L,''{}''::jsonb)',fleet,driver_other_fleet),'cross-fleet daily start');
  PERFORM pg_temp.assert_rejected(format('SELECT public.skip_daily_work_stop(%L,%L,%L,%L)',fleet,driver_other_fleet,gen_random_uuid(),'reason long enough'),'cross-fleet stop skip');
  PERFORM pg_temp.assert_rejected(format('SELECT public.start_trip_with_inspection(%L,%L,%L,%L,%L,%L,''{}''::jsonb)',fleet,gen_random_uuid(),driver_other_fleet,gen_random_uuid(),'',''),'cross-fleet ordinary start');
  PERFORM pg_temp.assert_rejected(format('SELECT public.finish_trip(%L,%L)',fleet,driver_other_fleet),'cross-fleet finish');

  -- Existing manager path is preserved for owner; it does not require the
  -- manager to be linked as the assigned driver.
  PERFORM set_config('request.jwt.claim.sub',user_manager::text,true);
  PERFORM public.start_daily_work_plan_trip(fleet,driver_ok,'{}'::jsonb);
  PERFORM public.skip_daily_work_stop(fleet,driver_ok,gen_random_uuid(),'reason long enough');
  PERFORM public.start_trip_with_inspection(fleet,gen_random_uuid(),driver_ok,gen_random_uuid(),'','', '{}'::jsonb);
  PERFORM public.finish_trip(fleet,driver_ok);

  -- Fleet manager is retained on the explicit manager allowlist.
  PERFORM set_config('request.jwt.claim.sub',user_fleet_manager::text,true);
  PERFORM public.start_daily_work_plan_trip(fleet,driver_ok,'{}'::jsonb);
  PERFORM public.skip_daily_work_stop(fleet,driver_ok,gen_random_uuid(),'reason long enough');
  PERFORM public.start_trip_with_inspection(fleet,gen_random_uuid(),driver_ok,gen_random_uuid(),'','', '{}'::jsonb);
  PERFORM public.finish_trip(fleet,driver_ok);

  -- Dispatcher is also retained on the explicit manager allowlist.
  PERFORM set_config('request.jwt.claim.sub',user_dispatcher::text,true);
  PERFORM public.start_daily_work_plan_trip(fleet,driver_ok,'{}'::jsonb);
  PERFORM public.skip_daily_work_stop(fleet,driver_ok,gen_random_uuid(),'reason long enough');
  PERFORM public.start_trip_with_inspection(fleet,gen_random_uuid(),driver_ok,gen_random_uuid(),'','', '{}'::jsonb);
  PERFORM public.finish_trip(fleet,driver_ok);
END;
$role_matrix$;
SQL

echo "PASS: migration patched all four RPCs; role matrix allowed active assigned driver, owner, fleet_manager and dispatcher; rejected safety_manager, inactive driver, non-member and cross-fleet driver; SECURITY DEFINER, empty search_path and grants preserved."
