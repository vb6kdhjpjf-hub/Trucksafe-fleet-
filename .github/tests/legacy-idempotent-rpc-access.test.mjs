import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const migration=readFileSync(new URL("../../supabase/migrations/20261227130000_revoke_legacy_non_idempotent_create_rpcs.sql",import.meta.url),"utf8");
const dailyWork=readFileSync(new URL("../../app/daily-work/page.js",import.meta.url),"utf8");
const shipments=readFileSync(new URL("../../app/shipments/page.js",import.meta.url),"utf8");
const tripCosts=readFileSync(new URL("../../app/trip-costs/page.js",import.meta.url),"utf8");

test("legacy non-idempotent create RPC overloads are not directly executable by clients",()=>{
  assert.match(migration,/revoke all on function public\.create_daily_work_plan\([^;]+\) from public,anon,authenticated/);
  assert.match(migration,/revoke all on function public\.create_shipment\([^;]+\) from public,anon,authenticated/);
  assert.match(migration,/revoke all on function public\.create_direct_trip_cost_entry\([^;]+\) from public,anon,authenticated/);
  assert.match(migration,/revoke all on function public\.create_trip_cost_entry\([^;]+\) from public,anon,authenticated/);
});

test("active UI uses idempotent write paths for daily plans, shipments and trip costs",()=>{
  assert.match(dailyWork,/rpc\("create_daily_work_plan"/);
  assert.match(dailyWork,/p_idempotency_key/);
  assert.match(shipments,/rpc\("create_shipment_for_customer"/);
  assert.match(shipments,/p_idempotency_key/);
  assert.match(tripCosts,/rpc\("create_trip_cost_entry"/);
  assert.match(tripCosts,/p_idempotency_key/);
  assert.match(tripCosts,/rpc\("create_direct_trip_cost_entry"/);
  assert.match(tripCosts,/p_idempotency_key/);
});
