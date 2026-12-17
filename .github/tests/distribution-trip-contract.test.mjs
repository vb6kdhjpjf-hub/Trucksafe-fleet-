import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";

const migration = readFileSync(new URL("../../supabase/migrations/20261217050827_link_distribution_runs_to_gps_trips.sql", import.meta.url), "utf8");
const dailyPage = readFileSync(new URL("../../app/daily-work/page.js", import.meta.url), "utf8");
const tasksPage = readFileSync(new URL("../../app/tasks/page.js", import.meta.url), "utf8");

function bodyFor(source, signature) {
  const start = source.toLowerCase().indexOf("create or replace function " + signature.toLowerCase());
  const end = source.indexOf("$function$;", start);
  assert.ok(start >= 0 && end > start, signature + " exists");
  return source.slice(start, end);
}

test("GPS trips can reference one daily distribution plan without changing legacy task trips", () => {
  assert.match(migration, /alter table public\.trips[\s\S]*?add column if not exists daily_work_plan_id uuid/i);
  assert.match(migration, /foreign key \(fleet_id,daily_work_plan_id\)[\s\S]*?references public\.daily_work_plans\(fleet_id,id\)/i);
  assert.match(migration, /check \(not \(task_id is not null and daily_work_plan_id is not null\)\)/i);
  assert.match(migration, /trips_one_active_per_daily_work_plan/);
  assert.match(migration, /tr\.daily_work_plan_id is distinct from new\.id/i);
});

test("daily run trip start enforces pre-trip, driver, vehicle, registration and incident gates", () => {
  const body = bodyFor(migration, "public.start_daily_work_plan_trip");
  assert.match(body, /security definer/i);
  assert.match(body, /set search_path = ''/i);
  assert.match(body, /private\.is_fleet_member/i);
  assert.match(body, /v_plan\.status<>'active'/i);
  assert.match(body, /v_driver\.license_expires_at::date<v_today/i);
  assert.match(body, /v_vehicle\.assigned_driver_id is distinct from v_plan\.driver_id/i);
  assert.match(body, /v_vehicle\.test_due_at<v_today/i);
  assert.match(body, /registration_verification_status is distinct from 'verified'/i);
  assert.match(body, /storage\.objects/i);
  assert.match(body, /public\.incidents/i);
  assert.match(body, /v_failed_items is not null/i);
  assert.match(body, /insert into public\.trips[\s\S]*?daily_work_plan_id/i);
  assert.match(body, /insert into public\.inspections/i);
});

test("trip completion closes the linked daily plan and preserves legacy task completion", () => {
  const body = bodyFor(migration, "public.finish_trip");
  assert.match(body, /v_candidate_plan_id uuid/i);
  assert.match(body, /v_trip\.daily_work_plan_id is distinct from v_candidate_plan_id/i);
  assert.match(body, /update public\.daily_work_plans set status='completed'/i);
  assert.match(body, /if v_trip\.task_id is not null then[\s\S]*?update public\.tasks/i);
});

test("assigned driver can make only the existing safe vehicle status transition for an active daily run", () => {
  const body = bodyFor(migration, "public.guard_driver_vehicle_update");
  assert.match(body, /p\.status='active'/i);
  assert.match(body, /d\.user_id=\(select auth\.uid\(\)\)/i);
  assert.match(body, /to_jsonb\(new\)-array\['status','updated_at'\]/i);
  assert.match(body, /new\.status='on_trip'/i);
  assert.match(body, /new\.status='available'/i);
});

test("daily-work UI starts a GPS trip only after the seven-item pre-trip checklist and links to tracking", () => {
  assert.match(dailyPage, /buildPreTripChecklist/);
  assert.match(dailyPage, /start_daily_work_plan_trip/);
  assert.match(dailyPage, /פתיחת נסיעה ובדיקת בטיחות/);
  assert.match(dailyPage, /מעקב GPS וסיום נסיעה/);
  assert.match(dailyPage, /preTripItems\.every/);
});

test("GPS workspace displays daily distribution trips and uses the shared location tracker", () => {
  assert.match(tasksPage, /daily_work_plan_id/);
  assert.match(tasksPage, /קו חלוקה מרובה לקוחות/);
  assert.match(tasksPage, /startTracking\(trip\)/);
  assert.match(tasksPage, /from\("trip_locations"\)/);
  assert.match(tasksPage, /trip_id: trip\.id/);
  assert.match(tasksPage, /finish_trip/);
});
