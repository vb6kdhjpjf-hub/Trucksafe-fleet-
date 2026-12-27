import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";

const migration = readFileSync(new URL("../../supabase/migrations/20261217050819_link_daily_work_stops_to_customer_shipments.sql", import.meta.url), "utf8");
const page = readFileSync(new URL("../../app/daily-work/page.js", import.meta.url), "utf8");

function functionBody(source, name) {
  const start = source.toLowerCase().indexOf("create or replace function " + name.toLowerCase());
  const end = source.indexOf("$function$;", start);
  assert.ok(start >= 0 && end > start, name + " exists");
  return source.slice(start, end);
}

test("one physical daily run stop can contain multiple customer-specific shipment stops", () => {
  assert.match(migration, /create table public\.daily_work_stop_shipment_stops/i);
  assert.match(migration, /foreign key \(fleet_id,daily_work_stop_id\)[\s\S]*?references public\.daily_work_stops\(fleet_id,id\)/i);
  assert.match(migration, /foreign key \(fleet_id,shipment_id,shipment_stop_id\)[\s\S]*?references public\.shipment_stops\(fleet_id,shipment_id,id\)/i);
  assert.match(migration, /unique \(fleet_id,shipment_stop_id\)/i);
  assert.match(migration, /daily_work_stop_shipment_events/);
  assert.match(migration, /shipment_stop_attached/);
  assert.match(migration, /shipment_stop_detached/);
});

test("run shipment assignment is tenant-safe, role-checked, address-matched and idempotently protected by uniqueness", () => {
  const body = functionBody(migration, "public.attach_daily_work_stop_shipment_stops");
  assert.match(body, /security definer/i);
  assert.match(body, /set search_path = ''/i);
  assert.match(body, /auth\.uid\(\)/i);
  assert.match(body, /private\.has_fleet_role/i);
  assert.match(body, /for update/i);
  assert.match(body, /customer_id is null/i);
  assert.match(body, /assigned_driver_id is distinct from v_plan\.driver_id/i);
  assert.match(body, /assigned_vehicle_id is distinct from v_plan\.vehicle_id/i);
  assert.match(body, /v_shipment\.scheduled_at at time zone 'Asia\/Jerusalem'/i);
  assert.match(body, /regexp_replace/i);
  assert.match(body, /shipment_stop_attached/i);
  assert.match(migration, /alter table public\.daily_work_stop_shipment_stops force row level security/i);
  assert.match(migration, /revoke all on public\.daily_work_stop_shipment_stops[\s\S]*?from public,anon,authenticated/i);
  assert.doesNotMatch(migration, /grant (?:insert|update|delete|all)[\s\S]*?daily_work_stop_shipment_stops[\s\S]*?to authenticated/i);
});

test("detaching is limited to planned runs and leaves an immutable audit event", () => {
  const body = functionBody(migration, "public.detach_daily_work_stop_shipment_stop");
  assert.match(body, /security definer/i);
  assert.match(body, /set search_path = ''/i);
  assert.match(body, /private\.has_fleet_role/i);
  assert.match(body, /length\(btrim\(p_reason\)\) not between 8 and 500/i);
  assert.match(body, /v_plan\.status not in \('planned','cancelled','completed'\)/i);
  assert.match(body, /v_shipment_stop\.status not in \('pending','skipped','delivery_exception'\)/i);
  assert.match(body, /shipment_stop_detached/i);
  assert.match(migration, /daily_work_stop_shipment_events_immutable/);
  assert.match(migration, /reject_daily_work_stop_shipment_event_mutation/);
});

test("activation permits only shipments fully attached to the same run and preserves vehicle exclusivity", () => {
  const body = functionBody(migration, "private.reject_daily_plan_if_other_work_active");
  assert.match(body, /a\.shipment_id=s\.id/i);
  assert.match(body, /dws\.plan_id=new\.id/i);
  assert.match(body, /pending_stop\.status='pending'/i);
  assert.match(body, /pending_stop\.stop_type='delivery'/i);
  assert.match(body, /assigned_driver_id is distinct from new\.driver_id/i);
  assert.match(body, /tasks t/i);
  assert.match(body, /trips tr/i);
  assert.match(body, /another active daily work plan/i);
  assert.match(migration, /create trigger z_daily_work_plans_reject_other_work_active[\s\S]*?execute function private\.reject_daily_plan_if_other_work_active/i);
});

test("attached shipments can progress while the run owns the vehicle but cannot be reassigned away from it", () => {
  const body = functionBody(migration, "private.reject_shipment_if_daily_plan_active");
  assert.match(body, /shipment driver and vehicle must remain assigned to its distribution run/i);
  assert.match(body, /p\.status='active'/i);
  assert.match(body, /a\.shipment_id=new\.id/i);
  assert.match(migration, /update of fleet_id,assigned_driver_id,assigned_vehicle_id,status/i);
});

test("daily work UI supports several customer shipments at one physical run stop", () => {
  assert.match(page, /daily_work_stop_shipment_stops/);
  assert.match(page, /attach_daily_work_stop_shipment_stops/);
  assert.match(page, /detach_daily_work_stop_shipment_stop/);
  assert.match(page, /availableShipmentStops/);
  assert.match(page, /shipment\?\.customer_name/);
  assert.match(page, /href=\{\{"\/shipments#shipment-" \+ shipment\.id\}\}/);
  assert.match(page, /כל לקוח נשאר במשלוח נפרד ומקבל תעודת מסירה נפרדת/);
  assert.match(page, /normalizeAddress\(stop\.address\) === normalizeAddress\(dailyStop\.address\)/);
  assert.match(page, /israelDate\(shipment\.scheduled_at\) === plan\.work_date/);
});

test("manager can bulk-match all eligible customer stops at one exact-address physical stop in one guarded RPC", () => {
  const start = page.indexOf("async function attachAllMatchingShipmentStops");
  const end = page.indexOf("async function detachShipmentStop", start);
  assert.ok(start >= 0 && end > start, "bulk matching handler exists");
  const body = page.slice(start, end);
  assert.match(body, /availableShipmentStops\(plan, dailyStop\)/);
  assert.match(body, /candidates\.length > 60/);
  assert.match(body, /window\.confirm/);
  assert.match(body, /daily_work_stop_id: dailyStop\.id/);
  assert.match(body, /shipment_stop_id: candidate\.id/);
  assert.match(body, /attach_daily_work_stop_shipment_stops/);
  assert.match(body, /כל לקוח נשאר עם משלוח, חתימה ותעודת משלוח נפרדים/);
  assert.match(page, /שיוך כל \{candidates\.length\} תחנות המשלוח בכתובת זו/);
});
