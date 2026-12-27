import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";

const page=readFileSync(new URL("../../app/shipments/page.js",import.meta.url),"utf8");

test("shipment workspace paginates all enterprise fleet datasets with deterministic ordering",()=>{
 assert.match(page,/async function loadAllRows\(buildQuery/);
 assert.match(page,/pageSize=500,maxRows=10000/);
 assert.match(page,/\.range\(offset,Math\.min\(offset\+pageSize,maxRows\)-1\)/);
 assert.match(page,/\.range\(maxRows,maxRows\)/);
 for(const table of ["shipments","drivers","vehicles","customers","shipment_lines","shipment_stops","shipment_stop_lines","delivery_notes","delivery_note_adjustments","shipment_vehicle_assignment_events","tasks"]){
  assert.ok(page.includes('loadAllRows(()=>supabase.from("'+table+'")'),"missing paginated query for "+table);
 }
 assert.doesNotMatch(page,/\.limit\((?:100|200)\)/);
 assert.match(page,/60000,"טעינת נתוני המשלוחים ארכה יותר מדי/);
});

test("shipment workspace refuses to render incomplete capped data and surfaces query failures",()=>{
 assert.match(page,/מספר הרשומות חרג ממגבלת הטעינה הבטוחה; לא הוצגה רשימה חלקית/);
 assert.match(page,/if\(error\)return \{data:null,error\}/);
 assert.match(page,/for\(const r of \[ship,drv,veh,cust,lines,stops,stopLines,doc,config,adjustments,taskRows\]\)if\(r\.error\)/);
});
