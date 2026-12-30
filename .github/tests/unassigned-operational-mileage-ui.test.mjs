import test from "node:test";
import assert from "node:assert/strict";
import {readFile} from "node:fs/promises";
const root=new URL("../../",import.meta.url);
const read=async path=>readFile(new URL(path,root),"utf8");

test("operational mileage page uses verified fleet workspace and manager-only RPCs",async()=>{
 const page=await read("app/vehicle-usage/page.js");
 assert.match(page,/resolveFleetWorkspace/);
 assert.match(page,/\["owner","fleet_manager"\]/);
 assert.match(page,/create_vehicle_non_distribution_usage/);
 assert.match(page,/void_vehicle_non_distribution_usage/);
 assert.match(page,/vehicle_unassigned_operational_costs/);
 assert.doesNotMatch(page,/\.insert\(|\.update\(|\.upsert\(/);
 assert.match(page,/לא שויכו ללקוחות/);
 assert.match(page,/טווחי קילומטרים חופפים/);
});

test("dashboard exposes the non-distribution mileage ledger only in the finance area",async()=>{
 const page=await read("app/page.js");
 assert.match(page,/href="\/vehicle-usage"/);
});

test("operational mileage submissions reuse idempotency keys and ignore stale tenant requests",async()=>{
 const page=await read("app/vehicle-usage/page.js");
 assert.match(page,/authGenerationRef=useRef\(0\)/);
 assert.match(page,/loadGenerationRef=useRef\(0\)/);
 assert.match(page,/onAuthStateChange/);
 assert.match(page,/clearPrivateState/);
 assert.match(page,/createRequestStorageKey\("vehicle-non-distribution-usage",fleet\.id,actionUserId\)/);
 assert.match(page,/fingerprintCreateRequest\(requestPayload\)/);
 assert.match(page,/getOrCreateCreateRequestAttempt/);
 assert.match(page,/clearCreateRequestAttempt/);
 assert.match(page,/לא ניתן להבטיח ניסיון חוזר בטוח/);
 assert.match(page,/p_idempotency_key:requestKeyRef\.current\.key/);
 assert.match(page,/if\(!isCurrent\(\)\)return/);
});

test("operational mileage, vehicle and cost lists paginate fully and fail closed",async()=>{
 const page=await read("app/vehicle-usage/page.js");
 assert.match(page,/for\(let offset=0;offset<10000;offset\+=500\)/);
 assert.match(page,/\.order\("started_at",\{ascending:false\}\)\.order\("id"\)/);
 assert.match(page,/\.range\(offset,Math\.min\(offset\+500,10000\)-1\)/);
 assert.match(page,/\.range\(10000,10000\)/);
 assert.match(page,/לא הוצגה רשימה חלקית/);
 assert.doesNotMatch(page,/vehicle_non_distribution_usage".*\.limit\(300\)/);
});
