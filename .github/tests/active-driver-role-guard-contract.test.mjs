import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const migration = readFileSync(new URL("../../supabase/migrations/20261230170000_enforce_active_driver_role_on_daily_run_actions.sql", import.meta.url), "utf8");
const dailyRun = readFileSync(new URL("../../supabase/migrations/20261217050827_link_distribution_runs_to_gps_trips.sql", import.meta.url), "utf8");
const stopSkip = readFileSync(new URL("../../supabase/migrations/20261217050837_add_daily_run_stop_skip_audit.sql", import.meta.url), "utf8");
const ordinaryTrips = readFileSync(new URL("../../supabase/migrations/20261227101606_link_task_shipments_and_guard_trip_completion.sql", import.meta.url), "utf8");
const helperSource = readFileSync(new URL("../../supabase/migrations/20261118190000_harden_shipment_driver_membership.sql", import.meta.url), "utf8");

test("the shared active-driver helper is defined in the clean migration chain with its security contract", () => {
  assert.match(helperSource, /create or replace function private\\.is_active_assigned_fleet_driver\\(p_fleet_id uuid,p_driver_id uuid\\)/i);
  assert.match(helperSource, /returns boolean language sql stable security definer set search_path=''/i);
  assert.match(helperSource, /d\\.user_id=\\(select auth\\.uid\\(\\)\\) and d\\.status='active'/i);
  assert.match(helperSource, /fm\\.role='driver'/i);
  assert.match(helperSource, /revoke all on function private\\.is_active_assigned_fleet_driver\\(uuid,uuid\\) from public,anon/i);
  assert.match(helperSource, /grant execute on function private\\.is_active_assigned_fleet_driver\\(uuid,uuid\\) to authenticated/i);
});

test("daily-plan trip start replaces user-link-only authorization with the shared active-driver helper", () => {
  assert.match(dailyRun, /start_daily_work_plan_trip/);
  assert.match(dailyRun, /v_driver\.user_id is distinct from v_user_id/i);
  assert.match(migration, /start_daily_work_plan_trip\(uuid,uuid,jsonb\)/i);
  assert.match(migration, /private\.is_active_assigned_fleet_driver\(p_fleet_id,v_candidate_driver_id\)/i);
  assert.match(migration, /v_definition:=replace\(v_definition,v_old,v_new\)/i);
});

test("daily-stop skip retains the driver row lock and additionally validates current driver role", () => {
  const bodyStart = stopSkip.indexOf("create or replace function public.skip_daily_work_stop");
  const bodyEnd = stopSkip.indexOf("$function$;", bodyStart);
  assert.ok(bodyStart >= 0 && bodyEnd > bodyStart);
  const body = stopSkip.slice(bodyStart, bodyEnd);
  assert.match(body, /for share/i);
  assert.match(body, /d\.user_id=v_actor and d\.status='active'/i);
  assert.match(migration, /skip_daily_work_stop\(uuid,uuid,uuid,text\)/i);
  assert.match(migration, /not private\.is_active_assigned_fleet_driver\(p_fleet_id,v_candidate_driver_id\)/i);
});

test("ordinary task trip start and trip finish also require the shared active-driver role helper", () => {
  const start = ordinaryTrips.slice(
    ordinaryTrips.indexOf("CREATE OR REPLACE FUNCTION public.start_trip_with_inspection"),
    ordinaryTrips.indexOf("$function$;", ordinaryTrips.indexOf("CREATE OR REPLACE FUNCTION public.start_trip_with_inspection"))
  );
  const finishStart = ordinaryTrips.indexOf("CREATE OR REPLACE FUNCTION public.finish_trip");
  const finish = ordinaryTrips.slice(finishStart, ordinaryTrips.indexOf("$function$;", finishStart));
  assert.match(start, /v_driver\.user_id IS DISTINCT FROM v_user_id/i);
  assert.match(finish, /v_driver\.user_id is distinct from auth\.uid\(\)/i);
  assert.match(migration, /start_trip_with_inspection\(uuid,uuid,uuid,uuid,text,text,jsonb\)/i);
  assert.match(migration, /finish_trip\(uuid,uuid\)/i);
  assert.equal((migration.match(/private\.is_active_assigned_fleet_driver\(/g) ?? []).length, 4);
});

test("patch is fail-closed on source drift and preserves the manager allowlist", () => {
  assert.equal((migration.match(/position\(v_old IN v_definition\)=0/g) ?? []).length, 4);
  assert.equal((migration.match(/length\(v_definition\)-length\(replace\(v_definition,v_old,''\)\)<>length\(v_old\)/g) ?? []).length, 4);
  assert.equal((migration.match(/array\['owner','fleet_manager','dispatcher'\]::text\[\]/g) ?? []).length, 0);
  assert.match(migration, /private\.has_fleet_role\(p_fleet_id,array\['owner','fleet_manager','dispatcher'\]\)/i);
  assert.match(migration, /array\['owner','fleet_manager','dispatcher'\]/i);
});
