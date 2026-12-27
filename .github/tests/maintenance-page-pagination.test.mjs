import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";

const page=readFileSync(new URL("../../app/maintenance/page.js",import.meta.url),"utf8");

test("maintenance datasets use deterministic bounded pagination",()=>{
 assert.match(page,/async function loadAllRows\(buildQuery/);
 assert.match(page,/pageSize=500,maxRows=10000/);
 assert.match(page,/buildQuery\(\)\.range\(offset,Math\.min\(offset\+pageSize,maxRows\)-1\)/);
 assert.match(page,/buildQuery\(\)\.range\(maxRows,maxRows\)/);
 assert.match(page,/לא הוצגה רשימה חלקית/);
 for(const table of ["vehicles","maintenance_records","incidents","vehicle_maintenance_financials","vehicle_maintenance_reserve_view"]){
  const escaped=table.replace(/[.*+?^${}()|[\]\\]/g,"\\$&");
  assert.match(page,new RegExp('loadAllRows\\(\\(\\)=>supabase\\.from\\("'+escaped+'"'));
 }
});

test("maintenance pagination has deterministic tie breakers and extended overall timeout",()=>{
 assert.match(page,/order\("registration_number"\)\.order\("id"\)/);
 assert.match(page,/order\("scheduled_at",\{ascending:true\}\)\.order\("id"\)/);
 assert.match(page,/order\("reported_at",\{ascending:false\}\)\.order\("id"\)/);
 assert.match(page,/order\("created_at",\{ascending:false\}\)\.order\("id"\)/);
 assert.match(page,/\]\),60000,"טעינת נתוני התחזוקה ארכה יותר מדי/);
});
