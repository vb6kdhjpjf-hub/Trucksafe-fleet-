import test from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
const root=new URL("../../",import.meta.url);
const read=async path=>readFile(new URL(path,root),"utf8");

test("shipment lines snapshot optional per-unit cargo weights for later cost allocation",async()=>{
 const migration=await read("supabase/migrations/20261217071419_add_gps_weighted_trip_cost_allocation.sql");
 assert.match(migration,/add column if not exists unit_weight_kg/);
 assert.match(migration,/add column if not exists planned_weight_kg/);
 assert.match(migration,/when v_unit='kg' then 1 when v_unit='tonne' then 1000/);
 assert.match(migration,/round\(v_quantity\*v_line_weights\[v_line_index\+1\],3\)/);
 assert.match(migration,/shipment_stop_lines_planned_weight_kg_check/);
 assert.doesNotMatch(migration,/shipment_stop_lines_fleet_weight_idx/);
 const cleanup=await read("supabase/migrations/20261217072013_remove_duplicate_shipment_stop_weight_index.sql");
 assert.ok(cleanup.includes("drop index if exists public.shipment_stop_lines_fleet_weight_idx"));
});

test("trip costs are fleet isolated and finance-manager controlled",async()=>{
 const migration=await read("supabase/migrations/20261217071419_add_gps_weighted_trip_cost_allocation.sql");
 for(const table of ["trip_cost_entries","trip_cost_allocations","trip_cost_audit_events"]){
  assert.match(migration,new RegExp("alter table public\\."+table+" enable row level security"));
  assert.match(migration,new RegExp("alter table public\\."+table+" force row level security"));
 }
 assert.match(migration,/private\.has_fleet_role\(fleet_id,array\['owner','fleet_manager'\]/);
 assert.match(migration,/revoke all on public\.trip_cost_entries,public\.trip_cost_allocations,public\.trip_cost_audit_events from anon,authenticated/);
 assert.match(migration,/grant select on public\.trip_cost_entries,public\.trip_cost_allocations,public\.trip_cost_audit_events to authenticated/);
 assert.match(migration,/foreign key \(fleet_id,customer_id\) references public\.customers\(fleet_id,id\)/);
});

test("GPS allocation uses completed stop intervals, remaining cargo weights and cent reconciliation",async()=>{
 const migration=await read("supabase/migrations/20261217071419_add_gps_weighted_trip_cost_allocation.sql");
 assert.match(migration,/create or replace function public\.allocate_trip_cost_by_route_distance/);
 assert.match(migration,/public\.trip_locations where trip_id=v_trip\.id/);
 assert.match(migration,/daily_work_stop_shipment_stops/);
 assert.match(migration,/shipment_stop_lines sl/);
 assert.match(migration,/sw\.sequence_no>=ld\.destination_sequence/);
 assert.match(migration,/ld\.is_return or sw\.sequence_no>=ld\.destination_sequence/);
 assert.match(migration,/v_cost\.amount-r\.rounded_total/);
 assert.match(migration,/allocation_status='allocated'/);
 assert.match(migration,/security definer/);
 assert.match(migration,/set search_path=''/);
});

test("automatic allocation requires complete GPS coverage and known cargo weights",async()=>{
 const allocation=await read("supabase/migrations/20261217071419_add_gps_weighted_trip_cost_allocation.sql");
 const coverage=await read("supabase/migrations/20261217071552_require_complete_gps_leg_coverage.sql");
 assert.match(allocation,/planned_weight_kg is null or sl\.planned_weight_kg<=0/);
 assert.match(coverage,/max_gap>interval '10 minutes'/);
 assert.match(coverage,/segment_count=0/);
 assert.match(coverage,/private\.trip_cost_gps_coverage_ok/);
 assert.match(coverage,/GPS coverage is incomplete/);
});

test("direct shipment expenses are customer-scoped, reasoned and auditable",async()=>{
 const direct=await read("supabase/migrations/20261217072406_add_direct_shipment_cost_allocation.sql");
 assert.match(direct,/direct_to_shipment/);
 assert.match(direct,/p_reason is null or length\(btrim\(p_reason\)\) not between 8 and 500/);
 assert.match(direct,/shipment must be a customer shipment assigned to this exact distribution trip/);
 assert.match(direct,/cost_directly_allocated/);
 assert.match(direct,/allocated_distance_km,allocation_method,details/);
 assert.match(direct,/Every delivery stop for each shipment must be linked to this run/);
 assert.match(direct,/completion time differs from physical stop time/);
});

test("trip cost creation is idempotent and direct creation is atomic",async()=>{
 const migration=await read("supabase/migrations/20261217072641_make_trip_cost_creation_idempotent.sql");
 assert.match(migration,/idempotency_key uuid not null default gen_random_uuid/);
 assert.match(migration,/unique index trip_cost_entries_fleet_actor_idempotency_uidx/);
 assert.match(migration,/Idempotency key was already used for a different trip expense/);
 assert.match(migration,/create_direct_trip_cost_entry/);
 assert.match(migration,/perform public\.allocate_trip_cost_direct_to_shipment/);
 assert.match(migration,/revoke all on function public\.create_trip_cost_entry\(uuid,uuid,text,numeric,text\) from public,anon,authenticated/);
});

test("automatic trip cost allocation rejects incomplete cargo snapshots and partial deliveries",async()=>{
 const migration=await read("supabase/migrations/20261227193728_require_cargo_lines_for_trip_cost_allocation.sql");
 assert.ok(migration.includes("Every linked customer delivery must contain at least one cargo line"));
 assert.match(migration,/not exists\([\s\S]*?from public\.shipment_stop_lines sl[\s\S]*?sl\.stop_id=a\.shipment_stop_id/);
 assert.ok(migration.includes("Automatic cost allocation is blocked for partial deliveries"));
 assert.ok(migration.includes("ss.status=''partially_completed''"));
 assert.match(migration,/pg_get_functiondef\('public\.allocate_trip_cost_by_route_distance/);
 assert.ok(migration.includes("regexp_count(v_definition,v_anchor)<>1"));
 assert.ok(migration.includes("regexp_replace(v_definition,v_anchor"));
 assert.ok(migration.includes("Could not insert cargo-line validation"));
 assert.ok(migration.includes("join public.shipment_stops ss on ss.fleet_id=a.fleet_id and ss.id=a.shipment_stop_id and ss.shipment_id=a.shipment_id"));
 assert.ok(migration.includes("where a.fleet_id=p_fleet_id and d.plan_id=v_plan.id"));
 assert.ok(migration.includes("[[:space:]]"));
 const ui=await read("app/trip-costs/page.js");
 assert.match(ui,/מסירה חלקית מחייבת בדיקה ידנית של יתרת המטען/);
 assert.match(ui,/קיימת מסירה חלקית — החלוקה האוטומטית נחסמת/);
});

test("automatic trip cost allocation fails closed when a GPS segment crosses a customer stop boundary",async()=>{
 const migration=await read("supabase/migrations/20261227195400_block_gps_segments_crossing_stop_boundaries.sql");
 assert.match(migration,/lag\(recorded_at\) over\(order by recorded_at,id\)/);
 assert.match(migration,/p\.previous_at<d\.completed_at and p\.recorded_at>d\.completed_at/);
 assert.match(migration,/GPS segment crosses a customer-stop boundary/);
 assert.match(migration,/regexp_count\(v_definition/);
 assert.match(migration,/v_anchor_count<>1/);
 const ui=await read("app/trip-costs/page.js");
 assert.match(ui,/allocationErrorMessage/);
 assert.match(ui,/נקודת GPS חצתה את זמן סיום אחת מתחנות הלקוח/);
 assert.match(ui,/מקטע GPS חוצה את זמן סיום התחנה/);
});

test("trip cost cent allocation uses largest remainders and cannot exceed or under-allocate the recorded amount",async()=>{
 const migration=await read("supabase/migrations/20261227195500_reconcile_trip_cost_allocation_cents.sql");
 assert.match(migration,/floor\(v_cost\.amount\*100\*ck\.allocated_km\/nullif\(t\.total_km,0\)\)/);
 assert.match(migration,/remaining_cents/);
 assert.match(migration,/row_number\(\) over\(order by fractional_cents desc,allocated_km desc,customer_id\)/);
 assert.match(migration,/allocated_amount>0/);
 assert.match(migration,/Could not locate the original trip-cost rounding block/);
});
