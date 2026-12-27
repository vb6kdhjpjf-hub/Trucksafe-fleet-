import test from "node:test";import assert from "node:assert/strict";import {readFile} from "node:fs/promises";
test("fuel page requires verified workspace and finance-manager role",async()=>{const s=await readFile(new URL("../../app/fuel/page.js",import.meta.url),"utf8");assert.match(s,/resolveFleetWorkspace\(supabase,session\.user\.id\)/);assert.match(s,/\["owner","fleet_manager"\]/);assert.match(s,/if\(!fleet\|\|!canManage\|\|!isCurrent\(\)\|\|saving\|\|savingRef\.current\)return/);});
test("fuel UI scopes reads and inserts to active fleet and validates fields",async()=>{const s=await readFile(new URL("../../app/fuel/page.js",import.meta.url),"utf8");assert.match(s,/\.eq\("fleet_id",id\)/);assert.match(s,/fleet_id:fleetId/);assert.match(s,/liters>2000/);assert.match(s,/price>100/);assert.match(s,/odometer_km:odo/);assert.doesNotMatch(s,/service_role|SUPABASE_SERVICE_ROLE/);});
test("fuel UI does not expose receipt upload or mutation controls",async()=>{const s=await readFile(new URL("../../app/fuel/page.js",import.meta.url),"utf8");assert.doesNotMatch(s,/\.from\("fuel_entries"\)\.(update|delete)/);assert.doesNotMatch(s,/upload\(/);});

test("dashboard exposes fuel link only to finance managers",async()=>{const s=await readFile(new URL("../../app/page.js",import.meta.url),"utf8");assert.match(s,/\[\s*"owner"\s*,\s*"fleet_manager"\s*\]\.includes\(fleet\.role\).*href="\/fuel"/);});

test("datetime-local default is constructed in the browser local timezone",async()=>{const s=await readFile(new URL("../../app/fuel/page.js",import.meta.url),"utf8");assert.match(s,/d\.setMinutes\(d\.getMinutes\(\)-d\.getTimezoneOffset\(\)\)/);assert.match(s,/occurred_at:localDateTime\(\)/);});

test("save success is not reported as a failed write when refresh fails",async()=>{const s=await readFile(new URL("../../app/fuel/page.js",import.meta.url),"utf8");assert.match(s,/הרישום נשמר, אך רענון הרשימה נכשל/);assert.match(s,/async function refresh\(\)/);});

test("fuel entries use stable row IDs to make retries idempotent within a pending submission",async()=>{
 const s=await readFile(new URL("../../app/fuel/page.js",import.meta.url),"utf8");
 assert.match(s,/requestKeyRef\.current=attempt/);
 assert.match(s,/const attempt=matchingAttempt\|\|\{id:globalThis\.crypto\.randomUUID\(\),payload:requestPayload,createdAt:Date\.now\(\)\}/);
 assert.match(s,/\.insert\(\{\.\.\.payload,id:attempt\.id\}\)/);
 assert.match(s,/if\(error\.code==="23505"\)/);
 assert.match(s,/const matches=existing&&existing\.fleet_id===payload\.fleet_id/);
});
test("fuel page clears tenant data and ignores stale reads after account switches",async()=>{
 const s=await readFile(new URL("../../app/fuel/page.js",import.meta.url),"utf8");
 assert.match(s,/authGenerationRef=useRef\(0\)/);
 assert.match(s,/loadGenerationRef=useRef\(0\)/);
 assert.match(s,/onAuthStateChange/);
 assert.match(s,/clearPrivateState/);
 assert.match(s,/if\(!isCurrent\(\)\)return/);
});

test("fuel ledger authentication, workspace, data reads and idempotent writes have bounded waits",async()=>{
 const s=await readFile(new URL("../../app/fuel/page.js",import.meta.url),"utf8");
 assert.match(s,/function withTimeout\(promise,ms,message\)/);
 assert.match(s,/supabase\.auth\.getSession\(\),10000/);
 assert.match(s,/resolveFleetWorkspace\(supabase,session\.user\.id\),12000/);
 assert.match(s,/טעינת ספר הדלק ארכה יותר מדי/);
 assert.match(s,/שמירת רישום הדלק ארכה יותר מדי/);
});

test("fuel entry writes persist the idempotency attempt across page refreshes",async()=>{
 const s=await readFile(new URL("../../app/fuel/page.js",import.meta.url),"utf8");
 assert.match(s,/trucksafe:fuel-entry:/);
 assert.match(s,/window\.sessionStorage\.setItem\(storageKey,JSON\.stringify\(attempt\)\)/);
 assert.match(s,/window\.sessionStorage\.getItem\(storageKey\)/);
 assert.match(s,/ageMs<120000/);
 assert.match(s,/supabase\.from\("fuel_entries"\)\.select\("id"\)\.eq\("id",storedAttempt\.id\)/);
});

test("stale fuel submissions cannot release a newer account's save lock",async()=>{
 const s=await readFile(new URL("../../app/fuel/page.js",import.meta.url),"utf8");
 assert.match(s,/savingRef=useRef\(null\)/);
 assert.match(s,/savingRef\.current=null;requestKeyRef\.current=null/);
 assert.match(s,/const lockToken=\{\};savingRef\.current=lockToken/);
 assert.match(s,/if\(savingRef\.current===lockToken\)savingRef\.current=null/);
});

test("fuel ledger retains append-only semantics while verifying duplicate IDs by full payload",async()=>{
 const s=await readFile(new URL("../../app/fuel/page.js",import.meta.url),"utf8");
 assert.match(s,/supabase\.from\("fuel_entries"\)\.insert\(\{\.\.\.payload,id:attempt\.id\}\)/);
 assert.match(s,/existing\.vehicle_id===payload\.vehicle_id/);
 assert.match(s,/existing\.odometer_km\)===payload\.odometer_km/);
 assert.doesNotMatch(s,/supabase\.from\("fuel_entries"\)\.update\(/);
 assert.doesNotMatch(s,/supabase\.from\("fuel_entries"\)\.delete\(/);
});

test("fuel ledger exposes the full history through bounded 250-row pagination",async()=>{
 const s=await readFile(new URL("../../app/fuel/page.js",import.meta.url),"utf8");
 assert.match(s,/\.range\(0,249\)/);
 assert.match(s,/async function loadMoreFuel\(\)/);
 assert.match(s,/\.range\(offset,offset\+249\)/);
 assert.match(s,/fuelOffsetRef\.current=offset\+nextRows\.length/);
 assert.match(s,/טען 250 תדלוקים נוספים/);
 assert.doesNotMatch(s,/\\.limit\\(500\\)/);
});

test("fuel pagination pins a created-at snapshot so new rows cannot shift later pages",async()=>{
 const s=await readFile(new URL("../../app/fuel/page.js",import.meta.url),"utf8");
 assert.match(s,/snapshotAt=new Date\(\)\.toISOString\(\)/);
 assert.match(s,/\.lte\("created_at",snapshotAt\)/);
 assert.match(s,/fuelSnapshotAtRef\.current=snapshotAt/);
 assert.match(s,/\.lte\("created_at",fuelSnapshotAtRef\.current\)/);
});

test("fuel load-more responses are discarded when a refresh starts a newer page generation",async()=>{
 const s=await readFile(new URL("../../app/fuel/page.js",import.meta.url),"utf8");
 assert.match(s,/pageGeneration=loadGenerationRef\.current/);
 assert.match(s,/pageGeneration===loadGenerationRef\.current/);
 assert.match(s,/loadMoreInFlightRef\.current=null;setLoadingMoreFuel\(false\)/);
});
