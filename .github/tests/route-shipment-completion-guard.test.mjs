import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";

const migration = readFileSync(new URL("../../supabase/migrations/20261227174835_require_route_shipment_delivery_evidence.sql", import.meta.url), "utf8");

test("route completion validates every directly attached shipment, not only tasks on the route", () => {
  assert.match(migration, /create or replace function private\.require_route_shipments_delivered_before_trip_completion/i);
  assert.match(migration, /security definer/i);
  assert.match(migration, /set search_path = ''/i);
  assert.match(migration, /new\.daily_work_plan_id is null/i);
  assert.match(migration, /old\.status is distinct from 'active'/i);
  assert.match(migration, /new\.status is distinct from 'completed'/i);
  assert.match(migration, /daily_work_stop_shipment_stops/i);
  assert.match(migration, /join public\.daily_work_stops dws/i);
  assert.match(migration, /for update of s/i);
  assert.match(migration, /for update of st/i);
  assert.match(migration, /for update of dp/i);
  assert.match(migration, /for update of dn/i);
  assert.match(migration, /s\.customer_id is null/i);
  assert.match(migration, /s\.assigned_driver_id is distinct from new\.driver_id/i);
  assert.match(migration, /s\.assigned_vehicle_id is distinct from new\.vehicle_id/i);
  assert.match(migration, /s\.status not in \('delivered','partially_delivered'\)/i);
  assert.match(migration, /and st\.stop_type='delivery'/i);
  assert.doesNotMatch(migration, /st\.stop_type is distinct from 'delivery'/i);
  assert.match(migration, /st\.status not in \('completed','partially_completed'\)/i);
  assert.match(migration, /dp\.id is null/i);
  assert.match(migration, /dn\.id is null/i);
  assert.match(migration, /physical\.plan_id=new\.daily_work_plan_id/i);
  assert.match(migration, /before update of status on public\.trips/i);
  assert.match(migration, /new\.daily_work_plan_id is not null/i);
  assert.match(migration, /revoke all on function private\.require_route_shipments_delivered_before_trip_completion\(\) from public,anon,authenticated/i);
});

test("guard is additive and does not alter the existing finish_trip RPC signature", () => {
  assert.doesNotMatch(migration, /create or replace function public\.finish_trip/i);
  assert.match(migration, /drop trigger if exists trips_require_route_shipment_delivery_evidence/i);
  assert.match(migration, /create trigger trips_require_route_shipment_delivery_evidence/i);
  assert.match(migration, /commit;/i);
});
