import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";

const page=readFileSync(new URL("../../app/special-equipment/page.js",import.meta.url),"utf8");

test("special equipment authentication, fleet reads and signed evidence URLs are bounded",()=>{
 assert.match(page,/function withTimeout\(promise,ms,message\)/);
 assert.match(page,/supabase\.auth\.getSession\(\),10000/);
 assert.match(page,/resolveFleetWorkspace\(supabase,userId\),12000/);
 assert.match(page,/טעינת ציוד מיוחד ארכה יותר מדי/);
 assert.match(page,/טעינת קישורי מסמכי הציוד ארכה יותר מדי/);
});

test("special equipment uploads and review actions prevent duplicate submissions",()=>{
 assert.match(page,/saveInFlightRef=useRef\(false\)/);
 assert.match(page,/reviewInFlightRef=useRef\(false\)/);
 assert.match(page,/busy\|\|saveInFlightRef\.current/);
 assert.match(page,/busy\|\|reviewInFlightRef\.current/);
 assert.match(page,/העלאת מסמך הציוד ארכה יותר מדי/);
 assert.match(page,/שמירת פרופיל הציוד ארכה יותר מדי/);
 assert.match(page,/בדיקת הציוד ארכה יותר מדי/);
});

test("special equipment save and review distinguish persisted changes from refresh failures",()=>{
 assert.match(page,/פרטי הציוד והמסמכים נשמרו, אך הרשימה לא התרעננה/);
 assert.match(page,/תוצאת בדיקת הציוד נשמרה, אך הרשימה לא התרעננה/);
 assert.match(page,/return true;/);
});
