import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const page=readFileSync(new URL("../../app/road-restrictions/page.js",import.meta.url),"utf8");

test("manual road restriction creation uses a stable ID and read-back after ambiguous insert",()=>{
  assert.match(page,/restrictionCreateRequestRef=useRef\(null\)/);
  assert.match(page,/restrictionSaveInFlightRef=useRef\(null\)/);
  assert.match(page,/trucksafe:road-restriction-create:/);
  assert.match(page,/window\.sessionStorage\.getItem\(storageKey\)/);
  assert.match(page,/supabase\.from\("road_restrictions"\)\.insert\(\{\.\.\.payload,id:pending\.id\}\)/);
  assert.match(page,/supabase\.from\("road_restrictions"\)\.select\("id,fleet_id,created_by"\)/);
  assert.match(page,/מפתח הבקשה נשמר כדי למנוע כפילות/);
});

test("road restriction reads and review writes are bounded and tenant-generation guarded",()=>{
  assert.match(page,/loadGenerationRef=useRef\(0\)/);
  assert.match(page,/requestGeneration=\+\+loadGenerationRef\.current/);
  assert.match(page,/withTimeout\(supabase\.from\("road_restrictions"\)\.select/);
  assert.match(page,/withTimeout\(supabase\.from\("road_restrictions"\)\.update/);
  assert.match(page,/שמירת החלטת האימות ארכה יותר מדי/);
  assert.match(page,/סטטוס המגבלה עודכן, אך הרשימה לא התרעננה/);
});

test("road restriction ambiguous writes hold the lock and delay changed retries",()=>{
  assert.match(page,/let requestStarted=false,preserveLock=false/);
  assert.match(page,/preserveLock=requestStarted/);
  assert.match(page,/if(!preserveLock&&restrictionSaveInFlightRef.current===restrictionLockToken)restrictionSaveInFlightRef.current=null/);
  assert.match(page,/ageMs<30000/);
  assert.match(page,/ניסיון שמירה קודם עדיין עשוי להסתיים/);
});

test("road restriction save lock cannot be released by a stale request from another account",()=>{
 assert.match(page,/const restrictionLockToken=\{\};restrictionSaveInFlightRef\.current=restrictionLockToken/);
 assert.match(page,/if\(!preserveLock&&restrictionSaveInFlightRef\.current===restrictionLockToken\)restrictionSaveInFlightRef\.current=null/);
});
