import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

const source=readFileSync(new URL("../../app/trailers/page.js",import.meta.url),"utf8");
test("trailer form validates registration, weights and nonnegative dimensions",()=>{
 assert.match(source,/יש להזין מספר רישוי לנגרר/);
 assert.match(source,/המשקל העצמי אינו יכול לעלות על המשקל הכולל המותר/);
 assert.match(source,/Number\(form\[key\]\)<0/);
});
test("trailer updates are fleet scoped and status changes are explicit",()=>{
 assert.match(source,/\.eq\("id",editing\.id\)\.eq\("fleet_id",fleet\.id\)/);
 assert.match(source,/status:"inactive"/);
 assert.match(source,/לא פעיל/);
});
