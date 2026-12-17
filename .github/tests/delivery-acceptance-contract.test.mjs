import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";

const migration = readFileSync(new URL("../../supabase/migrations/20261217062255_add_delivery_acceptance_quantity.sql", import.meta.url), "utf8");

function functionBody(name) {
  const start = migration.toLowerCase().indexOf("create or replace function public." + name.toLowerCase());
  const end = migration.indexOf("$function$;", start);
  assert.ok(start >= 0 && end > start, name + " exists");
  return migration.slice(start, end);
}

test("customer accepted quantity is stored separately with bounded precision and safe defaults", () => {
  assert.match(migration, /add column if not exists accepted_quantity numeric\(14,3\) not null default 0/i);
  assert.match(migration, /accepted_quantity >= 0[\s\S]*?accepted_quantity <= delivered_quantity[\s\S]*?accepted_quantity \+ returned_quantity <= delivered_quantity/i);
});

test("stop-result RPC supports explicit acceptance and backwards-compatible clients", () => {
  const fn = functionBody("record_shipment_stop_result");
  assert.match(fn, /v_accepted numeric\(14,3\)/i);
  assert.match(fn, /when v_result \? 'accepted_quantity'/i);
  assert.match(fn, /else greatest\(v_delivered-v_returned,0\)/i);
  assert.match(fn, /accepted_quantity=v_accepted/i);
});

test("accepted, delivered and returned quantities cannot exceed their physical relationship", () => {
  const fn = functionBody("record_shipment_stop_result");
  assert.match(fn, /v_accepted\+v_returned>v_delivered/i);
  assert.match(fn, /v_delivered\+v_damaged\+v_rejected>v_line\.planned_quantity/i);
  assert.match(fn, /round\(greatest\(v_delivered,v_accepted,v_damaged,v_rejected,v_returned\),3\)/i);
});

test("existing fleet role gate, immutable event key and shipment lifecycle are preserved", () => {
  const fn = functionBody("record_shipment_stop_result");
  assert.match(fn, /private\.has_fleet_role\(p_fleet_id,array\['owner','fleet_manager','dispatcher'\]/i);
  assert.match(fn, /private\.is_active_assigned_fleet_driver/i);
  assert.match(fn, /shipment_stop_events/i);
  assert.match(fn, /v_stop\.status not in \('pending','in_progress'\)/i);
  assert.match(fn, /update public\.shipments/i);
  assert.match(migration, /security definer[\s\S]*?set search_path = ''/i);
});
