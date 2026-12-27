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
  assert.match(page, /p_event_key: pendingRequest\.key/);
  assert.match(page, /accepted_quantity \+ values\.returned_quantity > values\.delivered_quantity/);
  assert.match(page, /נדרשת סיבה מתועדת/);
});

test("delivery acceptance workspace is scoped to verified fleet workspace and active assigned drivers", () => {
  assert.match(page, /resolveFleetWorkspace\(supabase, currentSession\.user\.id\)/);
  assert.match(page, /eq\("user_id", currentSession\.user\.id\)/);
  assert.match(page, /eq\("status", "active"\)/);
  assert.match(page, /eq\("assigned_driver_id", driverId\)/);
});

test("delivery acceptance reuses event keys for retries and isolates account changes",()=>{
  assert.match(page,/authGenerationRef=useRef\(0\)/);
  assert.match(page,/loadGenerationRef=useRef\(0\)/);
  assert.match(page,/onAuthStateChange/);
  assert.match(page,/clearPrivateState/);
  assert.match(page,/window\.location\.reload\(\)/);
  assert.match(page,/submitKeysRef\.current\.get\(stop\.id\)/);
  assert.match(page,/submitKeysRef\.current\.set\(stop\.id,pendingRequest\)/);
  assert.match(page,/p_event_key: pendingRequest\.key/);
  assert.match(page,/if\(!isCurrent\(\)\)return/);
});
test("delivery acceptance removes draft values for stops no longer open",()=>{
  assert.match(page,/validLineIds=new Set\(built\.flatMap/);
  assert.match(page,/validStopIds=new Set\(built\.map/);
  assert.match(page,/Object\.fromEntries\(Object\.entries\(old\)\.filter\(\(\[id\]\)=>validLineIds\.has\(id\)\)\)/);
});

test("delivery acceptance data loading has bounded timeouts for slow driver networks",()=>{
  assert.match(page,/function withTimeout\(promise,ms,message\)/);
  assert.match(page,/בדיקת ההתחברות ארכה יותר מדי/);
  assert.match(page,/טעינת סביבת החברה ארכה יותר מדי/);
  assert.match(page,/טעינת המשלוחים ארכה יותר מדי/);
  assert.match(page,/טעינת פרטי התחנות והמטען ארכה יותר מדי/);
});
