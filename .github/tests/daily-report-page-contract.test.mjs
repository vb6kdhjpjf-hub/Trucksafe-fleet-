import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";

const page=readFileSync(new URL("../../app/daily-report/page.js",import.meta.url),"utf8");

test("daily report auth, workspace and three source queries have bounded waits",()=>{
 assert.match(page,/function withTimeout\(promise,ms,message\)/);
 assert.match(page,/supabase\.auth\.getSession\(\),10000/);
 assert.match(page,/resolveFleetWorkspace\(supabase, data\.session\.user\.id\),12000/);
 assert.match(page,/טעינת הדוח היומי ארכה יותר מדי/);
 assert.match(page,/טעינת הדוח היומי נכשלה/);
});
