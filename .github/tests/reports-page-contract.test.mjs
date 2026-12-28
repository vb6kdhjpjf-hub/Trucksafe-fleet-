import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";

const page=readFileSync(new URL("../../app/reports/page.js",import.meta.url),"utf8");

test("reports authentication, workspace and source queries have bounded waits",()=>{
 assert.match(page,/function withTimeout\(promise,ms,message\)/);
 assert.match(page,/supabase\.auth\.getSession\(\),10000/);
 assert.match(page,/resolveFleetWorkspace\(supabase, data\.session\.user\.id\),12000/);
 assert.match(page,/טעינת הנסיעות לדוחות ארכה יותר מדי/);
 assert.match(page,/טעינת הוצאות התחזוקה ארכה יותר מדי/);
 assert.match(page,/טעינת אירועי הבטיחות ארכה יותר מדי/);
});

test("reports use one fleet-scoped distance summary RPC instead of one GPS query per trip",()=>{
 assert.match(page,/rpc\("get_trip_distance_summaries",\{p_fleet_id:id,p_trip_ids:/);
 assert.match(page,/row\.trip_id/);
 assert.match(page,/summary\?\.gps_distance_km/);
 assert.match(page,/summary\?\.point_count/);
 assert.doesNotMatch(page,/\.map\(async trip/);
 assert.doesNotMatch(page,/from\("trip_locations"\)/);
 assert.match(page,/t\.pointCount/);
});

test("report distances are explicitly labeled as GPS estimates, not road or odometer distance",()=>{
 assert.match(page,/מרחק GPS מצטבר משוער/);
 assert.match(page,/לא לפי כבישים או מד-אוץ/);
 assert.match(page,/אין להשתמש בו כמרחק חשבונאי או משפטי/);
});

test("enterprise reports paginate trips, maintenance and incidents instead of silently truncating at 500",()=>{
 assert.match(page,/async function loadAllReportRows\(buildQuery,\{pageSize=500,maxRows=10000/);
 assert.match(page,/\.range\(offset,Math\.min\(offset\+pageSize,maxRows\)-1\)/);
 assert.match(page,/\.range\(maxRows,maxRows\)/);
 assert.match(page,/מספר הרשומות חרג ממגבלת הטעינה הבטוחה; לא הוצג דוח חלקי/);
 assert.match(page,/\.order\("started_at",\{ascending:false\}\)\.order\("id",\{ascending:true\}\)/);
 assert.match(page,/\.order\("created_at",\{ascending:false\}\)\.order\("id",\{ascending:true\}\)/);
 assert.match(page,/\.order\("reported_at",\{ascending:false\}\)\.order\("id",\{ascending:true\}\)/);
 assert.doesNotMatch(page,/\.limit\(500\)/);
});

test("reports read maintenance expenses from the active financial ledger, not the cleared legacy cost column",()=>{
 assert.match(page,/from\("vehicle_maintenance_financials"\)/);
 assert.match(page,/maintenance_records!inner\(id,vehicle_id,maintenance_type,completed_at,scheduled_at,status\)/);
 assert.match(page,/\.eq\("status","active"\)\.in\("cost_kind",\["actual_service","direct_repair"\]\)/);
 assert.match(page,/buildMaintenanceCostReportRows\(maintenanceFinancialRows/);
 assert.match(page,/עתודות מתוכננות, היסטוריה לא מסווגת ורישומים שבוטלו אינם נכללים/);
 assert.doesNotMatch(page,/from\("maintenance_records"\)/);
 assert.doesNotMatch(page,/\.not\("cost","is",null\)/);
});
