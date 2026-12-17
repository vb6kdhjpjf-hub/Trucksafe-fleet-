import test from "node:test";
import assert from "node:assert/strict";
import {readFile} from "node:fs/promises";
const root=new URL("../../",import.meta.url);
const read=async path=>readFile(new URL(path,root),"utf8");

test("maintenance financial ledger isolates costs and preserves legacy values without guessing their type",async()=>{
 const migration=await read("supabase/migrations/20261217120000_add_manager_only_vehicle_maintenance_reserve_model.sql");
 assert.match(migration,/create table public\.vehicle_maintenance_financials/);
 assert.match(migration,/historical_unclassified/);
 assert.match(migration,/insert into public\.vehicle_maintenance_financials[\s\S]*from public\.maintenance_records[\s\S]*where cost is not null/);
 assert.match(migration,/update public\.maintenance_records set cost=null/);
 assert.match(migration,/maintenance_records_legacy_cost_must_be_null check\(cost is null\)/);
 assert.match(migration,/clear_legacy_maintenance_cost/);
 assert.match(migration,/force row level security/);
 assert.match(migration,/private\.has_fleet_role\(fleet_id,array\['owner','fleet_manager'\]/);
 assert.match(migration,/vehicle_maintenance_financial_audit/);
});

test("planned maintenance reserve uses an explicit odometer interval and does not post to customer costs",async()=>{
 const migration=await read("supabase/migrations/20261217120000_add_manager_only_vehicle_maintenance_reserve_model.sql");
 assert.match(migration,/cost_kind='planned_service'/);
 assert.match(migration,/target_odometer_km>basis_odometer_km/);
 assert.match(migration,/round\(f\.amount\/\(f\.target_odometer_km-f\.basis_odometer_km\),4\)/);
 assert.match(migration,/accrued_reserve_ils/);
 assert.match(migration,/service_target_reached/);
 assert.match(migration,/with \(security_invoker=true\)/);
 assert.match(migration,/Not an actual expense or customer allocation/);
 assert.doesNotMatch(migration,/insert into public\.trip_cost_allocations/i);
});

test("actual service and repairs are separate from planned reserves and can be voided only with an audit reason",async()=>{
 const migration=await read("supabase/migrations/20261217120000_add_manager_only_vehicle_maintenance_reserve_model.sql");
 assert.match(migration,/actual_service/);
 assert.match(migration,/direct_repair/);
 assert.match(migration,/void_vehicle_maintenance_financial/);
 assert.match(migration,/length\(btrim\(p_reason\)\) not between 8 and 500/);
 assert.match(migration,/financial_voided/);
});

test("maintenance finance retry migration serializes idempotency keys",async()=>{
 const migration=await read("supabase/migrations/20261217120500_harden_maintenance_financial_idempotency.sql");
 assert.match(migration,/pg_advisory_xact_lock/);
 assert.match(migration,/revoke all on function private\.clear_legacy_maintenance_cost\(\)/);
});

test("public maintenance finance RPCs are invoker wrappers over private guarded functions",async()=>{
 const migration=await read("supabase/migrations/20261217121000_move_maintenance_financial_rpcs_private.sql");
 assert.match(migration,/private\.record_vehicle_maintenance_financial_internal/);
 assert.match(migration,/private\.void_vehicle_maintenance_financial_internal/);
 assert.match(migration,/security invoker/gi);
 assert.match(migration,/grant usage on schema private to authenticated/);
 assert.match(migration,/private\.has_fleet_role/);
});
