import test from "node:test";
import assert from "node:assert/strict";
import {readFile} from "node:fs/promises";
const root=new URL("../../",import.meta.url);
const read=async path=>readFile(new URL(path,root),"utf8");

test("non-distribution mileage ledger is fleet-scoped, audited and overlap-protected",async()=>{
 const migration=await read("supabase/migrations/20261217100000_add_unassigned_operational_mileage_ledger.sql");
 assert.match(migration,/create table public\.vehicle_non_distribution_usage/);
 assert.match(migration,/generated always as \(odometer_end_km-odometer_start_km\) stored/);
 assert.match(migration,/prevent_overlapping_non_distribution_odometer/);
 assert.match(migration,/pg_advisory_xact_lock/);
 assert.match(migration,/odometer range overlaps another active non-distribution usage record/i);
 assert.match(migration,/create table public\.vehicle_non_distribution_usage_audit/);
 assert.match(migration,/force row level security/);
 assert.match(migration,/private\.has_fleet_role\(fleet_id,array\['owner','fleet_manager'\]/);
 assert.match(migration,/revoke all on public\.vehicle_non_distribution_usage,public\.vehicle_non_distribution_usage_audit from anon,authenticated/);
 assert.match(migration,/void_vehicle_non_distribution_usage/);
 const hardening=await read("supabase/migrations/20261217122000_harden_operational_mileage_idempotency.sql");
 const lockAt=hardening.indexOf("perform pg_advisory_xact_lock");
 const lookupAt=hardening.indexOf("select * into v_existing");
 assert.ok(lockAt>=0 && lookupAt>lockAt,"idempotency lock must be acquired before lookup");
 assert.ok(hardening.includes("p_fleet_id::text||':'||v_actor::text||':'||p_idempotency_key::text"));
});

test("unassigned fuel estimate requires exactly one verified full-to-full period and never allocates to customers",async()=>{
 const migration=await read("supabase/migrations/20261217100000_add_unassigned_operational_mileage_ledger.sql");
 assert.match(migration,/vehicle_unassigned_operational_costs/);
 assert.match(migration,/count\(e\.closing_full_fill_id\)=1 and min\(e\.data_quality\)='verified'/);
 assert.match(migration,/no_matching_fuel_period/);
 assert.match(migration,/ambiguous_fuel_period/);
 assert.match(migration,/Never allocated to customer shipments/);
 assert.doesNotMatch(migration,/insert into public\.trip_cost_allocations/i);
});
