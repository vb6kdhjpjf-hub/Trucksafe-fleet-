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
 assert.match(page,/manager \? supabase\.from\("vehicle_maintenance_financials"\)/);
 assert.match(page,/manager \? supabase\.from\("vehicle_maintenance_reserve_view"\)/);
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
