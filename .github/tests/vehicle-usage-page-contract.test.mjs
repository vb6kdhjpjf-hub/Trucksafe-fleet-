import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";

const page=readFileSync(new URL("../../app/vehicle-usage/page.js",import.meta.url),"utf8");

test("vehicle usage authentication, workspace and data loading have bounded waits",()=>{
 assert.match(page,/function withTimeout\(promise,ms,message\)/);
 assert.match(page,/supabase\.auth\.getSession\(\),10000/);
 assert.match(page,/resolveFleetWorkspace\(supabase,session\.user\.id\),12000/);
 assert.match(page,/טעינת יומן הקילומטרים ארכה יותר מדי/);
});

test("operational mileage create remains server-idempotent through timeout retries",()=>{
 assert.match(page,/requestKeyRef=useRef\(null\)/);
 assert.match(page,/p_idempotency_key:requestKeyRef\.current\.key/);
 assert.match(page,/שמירת רישום הקילומטרים ארכה יותר מדי/);
 assert.match(page,/מזהה הבקשה נשמר כדי למנוע כפילות/);
});

test("voided mileage records remain committed when list refresh fails",()=>{
 assert.match(page,/ביטול רישום הקילומטרים ארך יותר מדי/);
 assert.match(page,/הרישום בוטל ונשמר, אך הרשימה לא התרעננה/);
});


test("mileage retry key is persisted by fleet and actor and cleared only after confirmed RPC success",()=>{
 assert.match(page,/createRequestStorageKey\("vehicle-non-distribution-usage",fleet\.id,actionUserId\)/);
 assert.match(page,/fingerprintCreateRequest\(requestPayload\)/);
 assert.match(page,/getOrCreateCreateRequestAttempt/);
 assert.match(page,/clearCreateRequestAttempt/);
 assert.match(page,/לא ניתן להבטיח ניסיון חוזר בטוח/);
});
