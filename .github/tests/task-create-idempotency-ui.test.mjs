import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const page=readFileSync(new URL("../../app/tasks/page.js",import.meta.url),"utf8");

test("task creation reuses a stable session request ID after an ambiguous network retry",()=>{
  assert.match(page,/taskCreateRequestRef=useRef\(null\)/);
  assert.match(page,/taskSaveInFlightRef=useRef\(null\)/);
  assert.match(page,/trucksafe:task-create:/);
  assert.match(page,/window\.sessionStorage\.getItem\(storageKey\)/);
  assert.match(page,/window\.sessionStorage\.setItem\(storageKey/);
  assert.match(page,/supabase\.from\("tasks"\)\.insert\(\{\.\.\.payload,id:requestId\}\)/);
  assert.match(page,/error\.code!=="23505"/);
  assert.match(page,/created_by!==requestingUserId/);
  assert.match(page,/מפתח הבקשה נשמר כדי למנוע כפילות/);
});

test("task create retry state is cleared only after a confirmed save or tenant reset",()=>{
  assert.match(page,/window\.sessionStorage\.removeItem\(storageKey\)/);
  assert.match(page,/taskCreateRequestRef\.current=null/);
  assert.match(page,/taskSaveInFlightRef\.current=null/);
  assert.match(page,/שמירת המשימה ארכה יותר מדי/);
  assert.match(page,/המשימה נשמרה, אך הרשימה לא התרעננה/);
});

test("task workspace reads are bounded and newer requests invalidate older ones",()=>{
  assert.match(page,/loadRequestGenerationRef=useRef\(0\)/);
  assert.match(page,/requestGeneration=\+\+loadRequestGenerationRef\.current/);
  assert.match(page,/authGeneration===authGenerationRef\.current&&requestGeneration===loadRequestGenerationRef\.current/);
  assert.match(page,/טעינת סביבת הצי ארכה יותר מדי/);
  assert.match(page,/טעינת נתוני המשימות והצי ארכה יותר מדי/);
  assert.match(page,/טעינת בדיקות הרכב ארכה יותר מדי/);
});

test("task status, trip lifecycle and GPS writes have bounded waits",()=>{
  assert.match(page,/withTimeout\(supabase\.from\("tasks"\)\.update/);
  assert.match(page,/withTimeout\(supabase\.rpc\("start_trip_with_inspection"/);
  assert.match(page,/withTimeout\(supabase\.rpc\("finish_trip"/);
  assert.match(page,/withTimeout\(supabase\.from\("trip_locations"\)\.insert/);
  assert.match(page,/הנסיעה הסתיימה ונשמרה, אך הרשימה לא התרעננה/);
});

test("task create ambiguity holds the in-flight lock and checks old attempts before changed submissions",()=>{
  assert.match(page,/let requestStarted=false,preserveLock=false/);
  assert.match(page,/preserveLock=requestStarted/);
  assert.match(page,/if\(!preserveLock&&taskSaveInFlightRef\.current===taskSaveLockToken\)taskSaveInFlightRef\.current=null/);
  assert.match(page,/ageMs<30000/);
  assert.match(page,/בדיקת המשימה הקודמת ארכה יותר מדי/);
  assert.match(page,/המשימה הקודמת כבר נשמרה/);
});

test("task save lock cannot be released by a stale request from another account",()=>{
 assert.match(page,/const taskSaveLockToken=\{\};taskSaveInFlightRef\.current=taskSaveLockToken/);
 assert.match(page,/if\(!preserveLock&&taskSaveInFlightRef\.current===taskSaveLockToken\)taskSaveInFlightRef\.current=null/);
});
