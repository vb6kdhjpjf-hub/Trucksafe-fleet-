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
 assert.match(source,/\.eq\("id",trailerId\)\.eq\("fleet_id",fleet\.id\)/);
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

test("trailer create and update writes use stable IDs and verify ambiguous commit outcomes",()=>{
 assert.match(source,/const requestPayload=JSON\.stringify\(\{\.\.\.payload,updated_at:null\}\)/);
 assert.match(source,/createRequestRef\.current=\{payload:requestPayload,id:globalThis\.crypto\.randomUUID\(\)\}/);
 assert.match(source,/const trailerId=editing\?\.id\|\|createRequestRef\.current\.id/);
 assert.match(source,/if\(!editing\)createRequestRef\.current=null/);
 assert.match(source,/\.insert\(\{\.\.\.payload,id:trailerId,fleet_id:fleet\.id\}\)\.select\("id"\)\.single\(\)/);
 assert.match(source,/\.update\(payload\).*\.select\("id"\)\.maybeSingle\(\)/);
 assert.match(source,/select\("id,updated_at,registration_number"\)/);
 assert.match(source,/Date\.parse\(existing\.updated_at\)===Date\.parse\(payload\.updated_at\)/);
 assert.match(source,/לא ניתן לוודא אם הנגרר נשמר/);
 assert.match(source,/saveInFlightRef\.current\)return/);
});

test("a stale trailer save cannot release a newer account's in-flight lock",()=>{
 assert.match(source,/const saveLockToken=\{\};saveInFlightRef\.current=saveLockToken/);
 assert.match(source,/if\(saveInFlightRef\.current===saveLockToken\)saveInFlightRef\.current=null/);
});

test("trailer and tow-vehicle lists paginate deterministically and fail closed above the safe cap",()=>{
 assert.match(source,/for\(let offset=0;offset<10000;offset\+=500\)/);
 assert.match(source,/\.order\("registration_number"\)\.order\("id"\)/);
 assert.match(source,/\.range\(offset,Math\.min\(offset\+500,10000\)-1\)/);
 assert.match(source,/\.range\(10000,10000\)/);
 assert.match(source,/לא הוצגה רשימה חלקית/);
});
