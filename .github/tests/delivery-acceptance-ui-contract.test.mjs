import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";

const migration = readFileSync(new URL("../../supabase/migrations/20261217062702_require_reason_for_unaccepted_delivery_quantity.sql", import.meta.url), "utf8");
const page = readFileSync(new URL("../../app/delivery-acceptance/page.js", import.meta.url), "utf8");

test("unaccepted delivered quantity is treated as an exception requiring a reason", () => {
  assert.match(migration, /v_accepted\+v_returned<v_delivered/i);
  assert.match(migration, /Expected delivery result validation clause was not found/i);
  assert.match(migration, /pg_get_functiondef/i);
});

test("delivery acceptance workspace explicitly records all five quantity outcomes", () => {
  for (const field of ["delivered_quantity", "accepted_quantity", "damaged_quantity", "rejected_quantity", "returned_quantity"]) {
    assert.match(page, new RegExp(field));
  }
  assert.match(page, /record_shipment_stop_result/);
  assert.match(page, /p_event_key: crypto\.randomUUID\(\)/);
  assert.match(page, /accepted_quantity \+ values\.returned_quantity > values\.delivered_quantity/);
  assert.match(page, /נדרשת סיבה מתועדת/);
});

test("delivery acceptance workspace is scoped to verified fleet workspace and active assigned drivers", () => {
  assert.match(page, /resolveFleetWorkspace\(supabase, currentSession\.user\.id\)/);
  assert.match(page, /eq\("user_id", currentSession\.user\.id\)/);
  assert.match(page, /eq\("status", "active"\)/);
  assert.match(page, /eq\("assigned_driver_id", driverId\)/);
});
