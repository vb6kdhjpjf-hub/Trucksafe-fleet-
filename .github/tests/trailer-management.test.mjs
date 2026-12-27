import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

const source=readFileSync(new URL("../../app/trailers/page.js",import.meta.url),"utf8");
test("trailer form validates registration, weights and nonnegative dimensions",()=>{
 assert.match(source,/יש להזין מספר רישוי לנגרר/);
 assert.match(source,/המשקל העצמי אינו יכול לעלות על המשקל הכולל המותר/);
 assert.match(source,/Number\(form\[key\]\)<0/);
 assert.match(source,/Number\.isInteger\(Number\(form\.year\)\)/);
 assert.match(source,/Number\.isInteger\(Number\(form\.axle_count\)\)/);
 assert.match(source,/Number\(form\[key\]\)<=0/);
});
test("trailer updates are fleet scoped and status changes are explicit",()=>{
 assert.match(source,/\.eq\("id",editing\.id\)\.eq\("fleet_id",fleet\.id\)/);
 assert.match(source,/value="inactive"/);
 assert.match(source,/לא פעיל/);
});

test("trailer workspace clears tenant data and guards stale reads and writes after account changes",()=>{
 assert.match(source,/authGenerationRef=useRef\(0\)/);
 assert.match(source,/authUserIdRef=useRef\(null\)/);
 assert.match(source,/onAuthStateChange/);
 assert.match(source,/clearPrivateState/);
 assert.match(source,/window\.location\.reload\(\)/);
 assert.match(source,/if\(!isCurrent\(\)\)return/);
});

test("trailer page bounds session workspace and list loading on slow mobile networks",()=>{
 assert.match(source,/function withTimeout\(promise,ms,message\)/);
 assert.match(source,/טעינת הנגררים ארכה יותר מדי/);
 assert.match(source,/בדיקת ההתחברות ארכה יותר מדי/);
 assert.match(source,/טעינת סביבת החברה ארכה יותר מדי/);
});
