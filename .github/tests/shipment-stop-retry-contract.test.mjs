import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const migration = readFileSync(new URL("../../supabase/migrations/20261228072810_idempotent_shipment_stop_result_replay.sql", import.meta.url), "utf8");
const page = readFileSync(new URL("../../app/shipments/page.js", import.meta.url), "utf8");

test("stop-result replay is authorized and checked before terminal shipment rejection", () => {
  const replay = migration.indexOf("select e.* into v_existing_event");
  const terminal = migration.indexOf("if v_shipment.status in ('cancelled','delivered')");
  assert.ok(replay >= 0 && terminal > replay);
  assert.match(migration, /v_existing_event\.performed_by=v_actor/);
  assert.match(migration, /v_existing_event\.stop_id=p_stop_id/);
  assert.match(migration, /v_existing_event\.payload->'results'=p_results/);
  assert.match(migration, /v_existing_event\.payload->>'exception_reason' is not distinct from/);
  assert.match(migration, /'replayed',true/);
  assert.doesNotMatch(migration, /raise exception 'Duplicate shipment stop event'/);
});

test("retry migration preserves accepted, returned, damaged and rejected quantity checks", () => {
  assert.match(migration, /v_accepted\+v_returned>v_delivered/);
  assert.match(migration, /v_delivered\+v_damaged\+v_rejected>v_line\.planned_quantity/);
  assert.match(migration, /v_accepted\+v_returned<v_delivered/);
  assert.match(migration, /v_damaged>0 or v_rejected>0/);
  assert.match(migration, /A reason is required for a short, damaged or rejected delivery/);
});

test("shipment UI retries the exact saved attempt instead of generating a new event key", () => {
  assert.match(page, /getOrCreateShipmentStopAttempt/);
  assert.match(page, /p_event_key:attempt\.eventKey/);
  assert.match(page, /p_results:attempt\.payload/);
  assert.match(page, /clearShipmentStopAttempt\(window\.sessionStorage,storageKey,attempt\.eventKey\)/);
  assert.match(page, /setResults\(current=>\(\{\.\.\.current,\[stop\.id\]:\{\.\.\.restored/);
  assert.match(page, /המסירה נשמרה בהצלחה, אך רענון הרשימה נכשל/);
  assert.match(page, /אין לשלוח שוב את המסירה/);
});
