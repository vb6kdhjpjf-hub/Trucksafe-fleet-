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
