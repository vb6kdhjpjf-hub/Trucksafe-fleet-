import test from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
const root = new URL("../../", import.meta.url);

test("fuel UI requires explicit full or partial classification for liquid fuel", async () => {
 const s = await readFile(new URL("app/fuel/page.js", root), "utf8");
 assert.match(s,/tank_fill_status/);
 assert.match(s,/יש לסמן אם מכל הדלק מולא במלואו או באופן חלקי/);
 assert.match(s,/מילוי מלא – המכל מלא/);
 assert.match(s,/תדלוק חלקי/);
 assert.match(s,/tank_fill_status:\["diesel","gasoline"\]\.includes\(form\.fuel_type\)\?form\.tank_fill_status:null/);
});

test("fuel UI reads verified full-to-full intervals and never labels historical unknowns as zero", async () => {
 const s = await readFile(new URL("app/fuel/page.js", root), "utf8");
 assert.match(s,/from\("vehicle_fuel_efficiency"\)/);
 assert.match(s,/period\.data_quality==="verified"/);
 assert.match(s,/רישומים היסטוריים שלא סומנו כמילוי מלא או חלקי/);
 assert.match(s,/עלות דלק לק״מ/);
});


test("fuel efficiency history uses bounded deterministic pagination instead of a silent 500-row cap", async () => {
 const s = await readFile(new URL("app/fuel/page.js", root), "utf8");
 assert.match(s,/async function loadAllRows\(buildQuery/);
 assert.match(s,/pageSize=500,maxRows=10000/);
 assert.match(s,/buildQuery\(\)\.range\(offset,Math\.min\(offset\+pageSize,maxRows\)-1\)/);
 assert.match(s,/לא הוצגה רשימה חלקית/);
 assert.match(s,/loadAllRows\(\(\)=>supabase\.from\("vehicles"\)/);
 assert.match(s,/loadAllRows\(\(\)=>supabase\.from\("drivers"\)/);
 assert.match(s,/loadAllRows\(\(\)=>supabase\.from\("vehicle_fuel_efficiency"\)/);
 assert.match(s,/order\("period_end_at",\{ascending:false\}\)\.order\("closing_full_fill_id"\)/);
 assert.match(s,/order\("occurred_at",\{ascending:false\}\)\.order\("id"\)\.range\(0,249\)/);
 assert.match(s,/order\("occurred_at",\{ascending:false\}\)\.order\("id"\)\.range\(offset,offset\+249\)/);
 assert.match(s,/fuelEfficiency\.slice\(0,500\)\.map\(period/);
 assert.doesNotMatch(s,/vehicle_fuel_efficiency"\).*\.limit\(500\)/);
 assert.match(s,/\]\),60000,"טעינת ספר הדלק ארכה יותר מדי/);
});
