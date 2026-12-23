import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";

const migration = readFileSync(new URL("../../supabase/migrations/20261217054156_add_customer_work_order_spine.sql", import.meta.url), "utf8");

function body(name) {
  const start = migration.toLowerCase().indexOf("create or replace function public." + name.toLowerCase());
  const end = migration.indexOf("$function$;", start);
  assert.ok(start >= 0 && end > start, name + " exists");
  return migration.slice(start, end);
}

test("work orders are customer-scoped and use tenant-composite foreign keys", () => {
  assert.match(migration, /create table public\.work_orders/i);
  assert.match(migration, /foreign key \(fleet_id,customer_id\) references public\.customers\(fleet_id,id\)/i);
  assert.match(migration, /create table public\.work_order_lines/i);
  assert.match(migration, /foreign key \(fleet_id,work_order_id\) references public\.work_orders\(fleet_id,id\)/i);
  assert.match(migration, /numeric\(14,3\)/i);
  assert.match(migration, /external_source,external_order_id/i);
  assert.match(migration, /work_orders_external_identity_key/i);
  assert.match(migration, /work_orders_customer_reference_ci_key/i);
});

test("work-order records are forced through RLS and clients have no direct write grants", () => {
  for (const table of ["work_orders","work_order_lines","work_order_line_allocations","work_order_audit_events","work_order_request_bindings"]) {
    assert.match(migration, new RegExp("alter table public\\." + table + " enable row level security", "i"));
    assert.match(migration, new RegExp("alter table public\\." + table + " force row level security", "i"));
  }
  assert.match(migration, /revoke all on public\.work_orders,public\.work_order_lines,public\.work_order_line_allocations,[\s\S]*?from public,anon,authenticated/i);
  assert.match(migration, /grant select on public\.work_orders,public\.work_order_lines,public\.work_order_line_allocations to authenticated/i);
  assert.doesNotMatch(migration, /grant (?:insert|update|delete|all)[\s\S]*?work_order_[\s\S]*?to authenticated/i);
  assert.match(migration, /work_order_audit_events_immutable/);
  assert.match(migration, /reject_work_order_audit_mutation/);
});

test("work-order creation is role-checked, payload-idempotent and customer-bound", () => {
  const fn = body("create_work_order");
  assert.match(fn, /security definer/i);
  assert.match(fn, /set search_path=''/i);
  assert.match(fn, /auth\.uid\(\)/i);
  assert.match(fn, /private\.has_fleet_role/i);
  assert.match(fn, /work_order_request_bindings/i);
  assert.match(fn, /request_payload is distinct from v_payload/i);
  assert.match(fn, /different actor or customer/i);
  assert.match(fn, /jsonb_array_length\(p_lines\)<1/i);
  assert.match(fn, /v_quantity<>round\(v_quantity,3\)/i);
});

test("confirmation and cancellation use explicit lifecycle guards and immutable audit", () => {
  const confirm = body("confirm_work_order");
  const cancel = body("cancel_work_order");
  assert.match(confirm, /v_order\.status<>'draft'/i);
  assert.match(confirm, /at least one line/i);
  assert.match(confirm, /work_order_confirmed/i);
  assert.match(cancel, /v_order\.status not in \('draft','confirmed'\)/i);
  assert.match(cancel, /active shipment allocations/i);
  assert.match(cancel, /length\(btrim\(p_reason\)\) not between 8 and 500/i);
  assert.match(cancel, /work_order_cancelled/i);
});

test("shipment allocations are same-fleet, same-customer, unit-safe and bounded on both sides", () => {
  const allocate = body("allocate_work_order_line_to_shipment_line");
  assert.match(allocate, /v_order\.status<>'confirmed'/i);
  assert.match(allocate, /v_shipment\.customer_id is distinct from v_order\.customer_id/i);
  assert.match(allocate, /v_order_line\.unit is distinct from v_shipment_line\.unit/i);
  assert.match(allocate, /item codes do not match/i);
  assert.match(allocate, /description-only matching requires a human review reason/i);
  assert.match(allocate, /for update/i);
  assert.match(allocate, /v_order_allocated\+p_allocated_quantity>v_order_line\.ordered_quantity/i);
  assert.match(allocate, /v_shipment_allocated\+p_allocated_quantity>v_shipment_line\.planned_quantity/i);
  assert.match(allocate, /daily_work_stop_shipment_stops/i);
  assert.match(allocate, /shipment_line_allocated/i);
});

test("allocation release is reasoned, pre-execution only and audited", () => {
  const release = body("release_work_order_line_allocation");
  assert.match(release, /length\(btrim\(p_reason\)\) not between 8 and 500/i);
  assert.match(release, /v_shipment\.status not in \('planned','assigned'\)/i);
  assert.match(release, /daily_work_stop_shipment_stops/i);
  assert.match(release, /status='released'/i);
  assert.match(release, /shipment_line_allocation_released/i);
  assert.match(release, /select a\.work_order_id into v_work_order_id/i);
  assert.ok(release.indexOf("select * into v_order") < release.indexOf("select * into v_allocation"), "release locks work order before allocation row");
});

test("all work-order write RPCs deny anon and grant only authenticated execution", () => {
  for (const name of [
    "create_work_order","confirm_work_order","cancel_work_order",
    "allocate_work_order_line_to_shipment_line","release_work_order_line_allocation"
  ]) {
    assert.match(migration, new RegExp("revoke all on function public\\." + name + "[\\s\\S]*?from public,anon", "i"), name + " anon/public revoke");
    assert.match(migration, new RegExp("grant execute on function public\\." + name + "[\\s\\S]*?to authenticated", "i"), name + " authenticated grant");
  }
});
