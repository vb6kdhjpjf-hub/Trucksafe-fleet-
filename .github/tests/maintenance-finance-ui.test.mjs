import test from "node:test";
import assert from "node:assert/strict";
import {readFile} from "node:fs/promises";
const root=new URL("../../",import.meta.url);
const read=async path=>readFile(new URL(path,root),"utf8");

test("maintenance UI never fetches or displays legacy cost on driver-visible maintenance records",async()=>{
 const page=await read("app/maintenance/page.js");
 assert.match(page,/from\("maintenance_records"\)\.select\("id,vehicle_id,incident_id,maintenance_type,description,scheduled_at,completed_at,odometer_km,status,created_at"\)/);
 assert.doesNotMatch(page,/select\([^\n]*\bcost\b[^\n]*\)\.eq\("fleet_id",id\)/);
 assert.doesNotMatch(page,/money\(r\.cost\)/);
 assert.match(page,/canManageMaintenance&&financial/);
});

test("maintenance financial records and reserve data are fetched only for fleet owners and managers",async()=>{
 const page=await read("app/maintenance/page.js");
 assert.match(page,/manager \? loadAllRows\(\(\)=>supabase\.from\("vehicle_maintenance_financials"\)/);
 assert.match(page,/manager \? loadAllRows\(\(\)=>supabase\.from\("vehicle_maintenance_reserve_view"\)/);
 assert.match(page,/\["owner","fleet_manager"\]\.includes\(current\.role\)/);
 assert.match(page,/record_vehicle_maintenance_financial/);
 assert.match(page,/void_vehicle_maintenance_financial/);
 assert.match(page,/retryFinancial/);
});

test("maintenance UI separates planned reserves from actual service and direct repair expenses",async()=>{
 const page=await read("app/maintenance/page.js");
 assert.match(page,/planned_service/);
 assert.match(page,/actual_service/);
 assert.match(page,/direct_repair/);
 assert.match(page,/עתודת תחזוקה מתוכננת/);
 assert.match(page,/הוצאות תחזוקה בפועל/);
 assert.match(page,/financialByMaintenanceId/);
});

test("maintenance refreshes invalidate older in-flight reads and account changes",async()=>{
 const page=await read("app/maintenance/page.js");
 assert.match(page,/loadRequestGenerationRef=useRef\(0\)/);
 assert.match(page,/requestGeneration=\+\+loadRequestGenerationRef\.current/);
 assert.match(page,/authGeneration===authGenerationRef\.current&&requestGeneration===loadRequestGenerationRef\.current/);
 assert.match(page,/loadRequestGenerationRef\.current\+=1/);
});

test("maintenance auth and data loads are bounded",async()=>{
 const page=await read("app/maintenance/page.js");
 assert.match(page,/function withTimeout\(promise,ms,message\)/);
 assert.match(page,/supabase\.auth\.getSession\(\),10000/);
 assert.match(page,/resolveFleetWorkspace\(supabase,data\.session\.user\.id\),12000/);
 assert.match(page,/טעינת נתוני התחזוקה ארכה יותר מדי/);
});
test("maintenance record creation uses a stable UUID and verifies ambiguous insert outcomes",async()=>{
 const page=await read("app/maintenance/page.js");
 assert.match(page,/createRequestRef=useRef\(null\)/);
 assert.match(page,/createRequestRef\.current=\{payload:requestPayload,id:globalThis\.crypto\.randomUUID\(\)\}/);
 assert.match(page,/insert\(\{\.\.\.payload,id:createRequestRef\.current\.id\}\)/);
 assert.match(page,/אימות שמירת הטיפול ארך יותר מדי/);
 assert.match(page,/לא ניתן לוודא אם רישום התחזוקה נשמר/);
 assert.match(page,/saveInFlightRef\.current===saveLockToken\)saveInFlightRef\.current=null/);
});
test("a maintenance record remains saved when its separate financial RPC fails or times out",async()=>{
 const page=await read("app/maintenance/page.js");
 assert.match(page,/רישום הטיפול נשמר, אך הנתון הכספי עדיין לא אומת/);
 assert.match(page,/key:globalThis\.crypto\.randomUUID\(\)/);
 assert.match(page,/p_idempotency_key:pending\.key/);
 assert.match(page,/אל תיצור טיפול נוסף/);
 assert.match(page,/return true;/);
});

test("maintenance save locks are owned by the session that started the write",async()=>{
 const page=await read("app/maintenance/page.js");
 assert.match(page,/saveInFlightRef=useRef\(null\)/);
 assert.match(page,/const saveLockToken=\{\};saveInFlightRef\.current=saveLockToken/);
 assert.match(page,/if\(saveInFlightRef\.current===saveLockToken\)saveInFlightRef\.current=null/);
 assert.match(page,/if\(isCurrent\(\)\)setBusy\(false\)/);
 assert.match(page,/saveInFlightRef\.current=null;createRequestRef\.current=null/);
});

test("maintenance retry, void, compliance and status writes cannot update a later account workspace",async()=>{
 const page=await read("app/maintenance/page.js");
 assert.match(page,/function actionGuard\(\)/);
 assert.match(page,/const guard=actionGuard\(\)/);
 assert.match(page,/if\(!guard\.isCurrent\(\)\)return/);
 assert.match(page,/finally\{if\(guard\.isCurrent\(\)\)setBusy\(false\);\}/);
 assert.match(page,/load\(guard\.fleetId,guard\.generation,canManageMaintenance\)/);
});
