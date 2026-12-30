import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";

const page=readFileSync(new URL("../../app/daily-work/page.js",import.meta.url),"utf8");

test("daily work authentication, workspace and data bundles are bounded",()=>{
 assert.match(page,/function withTimeout\(promise,ms,message\)/);
 assert.match(page,/supabase\.auth\.getSession\(\),10000/);
 assert.match(page,/resolveFleetWorkspace\(supabase, user\.id\),12000/);
 assert.match(page,/טעינת נתוני קווי החלוקה ארכה יותר מדי/);
 assert.match(page,/טעינת תחנות ונסיעות קווי החלוקה ארכה יותר מדי/);
});

test("daily-work plan creation keeps a persistent idempotency key and has a bounded RPC",()=>{
 assert.match(page,/createPlanInFlightRef\.current/);
 assert.match(page,/createRequestStorageKey\("create_daily_work_plan"/);
 assert.match(page,/p_idempotency_key: attempt\.key/);
 assert.match(page,/יצירת תוכנית העבודה ארכה יותר מדי/);
 assert.match(page,/תוכנית העבודה נשמרה, אך הרשימה לא התרעננה/);
});

test("daily-work mutations have bounded server calls and truthful refresh feedback",()=>{
 for(const msg of ["שיוך משלוחי הלקוחות שנבחרו ארך יותר מדי","שיוך קבוצת תחנות המשלוח ארך יותר מדי","הסרת תחנת המשלוח ארכה יותר מדי","פתיחת נסיעת קו החלוקה ארכה יותר מדי","דילוג על התחנה ארך יותר מדי","הפעלת קו החלוקה ארכה יותר מדי","שמירת נתוני השקילה ארכה יותר מדי"])assert.ok(page.includes(msg),msg);
 assert.match(page,/השיוך נשמר, אך הרשימה לא התרעננה/);
 assert.match(page,/תחנת הלקוח הוסרה, אך הרשימה לא התרעננה/);
 assert.match(page,/נסיעת החלוקה נפתחה ונשמרה, אך הרשימה לא התרעננה/);
 assert.match(page,/התחנה הושלמה והמשקלים נשמרו, אך הרשימה לא התרעננה/);
});


test("daily route planning lookup datasets use deterministic bounded pagination",()=>{
 assert.match(page,/async function loadAllRows\(buildQuery/);
 assert.match(page,/pageSize=500,maxRows=10000/);
 assert.match(page,/buildQuery\(\)\.range\(offset,Math\.min\(offset\+pageSize,maxRows\)-1\)/);
 assert.match(page,/לא הוצגה רשימה חלקית/);
 for(const table of ["drivers","vehicles","daily_work_plans","shipments","shipment_stops","daily_work_stop_shipment_stops","tasks","daily_work_plan_tasks","daily_work_stops","trips"]){
  assert.ok(page.includes('from("'+table+'")'),"missing query for "+table);
 }
 assert.match(page,/loadAllRows\(\(\)=>supabase\.from\("daily_work_plans"\)/);
 assert.match(page,/טעינת תוכניות קווי החלוקה נכשלה/);
 assert.match(page,/loadAllRows\(\(\)=>supabase\.from\("daily_work_stops"\)/);
 assert.match(page,/loadAllRows\(\(\)=>supabase\.from\("trips"\)/);
 assert.match(page,/טעינת נתוני קווי החלוקה ארכה יותר מדי/);
});


test("daily load operation retries reuse a durable event key and original measurement metadata",()=>{
 assert.match(page,/createRequestStorageKey\("daily-load-stop:" \+ plan\.id \+ ":" \+ stop\.id/);
 assert.match(page,/fingerprintCreateRequest\(stablePayload\)/);
 assert.match(page,/getOrCreateCreateRequestAttempt/);
 assert.match(page,/p_event_key: attempt\.key/);
 assert.match(page,/p_measured_at: attempt\.metadata\.measuredAt/);
 assert.match(page,/p_expected_revision: attempt\.metadata\.expectedRevision/);
 assert.match(page,/clearCreateRequestAttempt/);
});
