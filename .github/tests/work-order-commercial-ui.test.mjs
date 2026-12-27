import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";

const page=readFileSync(new URL("../../app/work-orders/page.js",import.meta.url),"utf8");
const home=readFileSync(new URL("../../app/page.js",import.meta.url),"utf8");
const customers=readFileSync(new URL("../../app/customers/page.js",import.meta.url),"utf8");
const shipments=readFileSync(new URL("../../app/shipments/page.js",import.meta.url),"utf8");

test("work-order workspace resolves a verified fleet and restricts access to commercial roles",()=>{
  assert.match(page,/resolveFleetWorkspace\(supabase,session\.user\.id\)/);
  assert.match(page,/const managerRoles = \["owner","fleet_manager","dispatcher"\]/);
  assert.match(page,/if\(!managerRoles\.includes\(data\.fleet\.role\)\)/);
  assert.match(page,/authUserIdRef\.current&&session\.user\.id!==authUserIdRef\.current/);
});

test("work-order UI reads customer-scoped records and uses only server RPCs for writes",()=>{
  assert.match(page,/from\("work_orders"\)/);
  assert.match(page,/from\("work_order_lines"\)/);
  assert.match(page,/from\("work_order_line_allocations"\)/);
  for(const rpc of ["create_work_order","allocate_work_order_line_to_shipment_line","release_work_order_line_allocation"]){
    assert.ok(page.includes(`rpc("${rpc}"`));
  }
  // Confirm/cancel intentionally share one role-checked RPC dispatcher.
  assert.match(page,/supabase\.rpc\(action,args\)/);
  assert.match(page,/action==="confirm_work_order"/);
  assert.match(page,/runOrderAction\("cancel_work_order"/);
  assert.doesNotMatch(page,/\.from\("(?:work_orders|work_order_lines|work_order_line_allocations)"\)\s*\.insert/);
  assert.doesNotMatch(page,/\.from\("(?:work_orders|work_order_lines|work_order_line_allocations)"\)\s*\.update/);
});

test("allocation UI filters shipment candidates to the same customer and pre-execution statuses",()=>{
  assert.match(page,/s\.customer_id===selected\?\.customer_id/);
  assert.match(page,/\["planned","assigned"\]\.includes\(s\.status\)/);
  assert.match(page,/p_work_order_id:selected\.id/);
  assert.match(page,/p_review_reason:allocationForm\.review_reason\.trim\(\)\|\|null/);
  assert.match(page,/שחרור ההקצאה נכשל/);
});

test("ambiguous create retries retain an idempotency key instead of silently creating a duplicate",()=>{
  assert.match(page,/createAttemptRef/);
  assert.match(page,/fingerprint/);
  assert.match(page,/createRequestStorageKey\("create_work_order",fleet\.id,authUserIdRef\.current\)/);
  assert.match(page,/fingerprintCreateRequest\(payload\)/);
  assert.match(page,/getOrCreateCreateRequestAttempt\(\{storage,storageKey,fingerprint\}\)/);
  assert.match(page,/p_idempotency_key:attempt\.key/);
  assert.match(page,/clearCreateRequestAttempt\(\{storage,storageKey:attempt\.storageKey,key:attempt\.key\}\)/);
  assert.match(page,/מפתח הבקשה נשמר כדי למנוע כפילות/);
});

test("successful writes are not reported as failed when the subsequent refresh fails",()=>{
  assert.match(page,/הזמנת העבודה נשמרה כטיוטה/);
  assert.match(page,/ההזמנה נשמרה בהצלחה, אך רענון הרשימה נכשל/);
  assert.match(page,/הפעולה נשמרה, אך רענון הרשימה נכשל/);
  assert.match(page,/השיוך נשמר, אך רענון הרשימה נכשל/);
  assert.match(page,/השחרור נשמר, אך רענון הרשימה נכשל/);
});

test("work orders are discoverable from the main commercial workspace navigation",()=>{
  assert.match(home,/href="\/work-orders">הזמנות עבודה/);
  assert.match(customers,/href="\/work-orders"/);
  assert.match(shipments,/href="\/work-orders"/);
});

test("work-order reads and mutations are guarded against stale tenant state",()=>{
  assert.match(page,/authGenerationRef=useRef\(0\)/);
  assert.match(page,/loadGenerationRef=useRef\(0\)/);
  assert.match(page,/captureAuthContext/);
  assert.match(page,/clearPrivateState/);
  assert.match(page,/if\(!authContext\.isCurrent\(\)\)return/);
});

test("work-order pending create keys are cleared when tenant identity changes",()=>{
  assert.match(page,/createAttemptRef\.current=null/);
});
