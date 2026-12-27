import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const page=readFileSync(new URL("../../app/incidents/page.js",import.meta.url),"utf8");

test("incident and photo submissions reuse one stable request ID across ambiguous retries",()=>{
  assert.match(page,/incidentCreateRequestRef=useRef\(null\)/);
  assert.match(page,/incidentSubmitInFlightRef=useRef\(null\)/);
  assert.match(page,/trucksafe:incident-create:/);
  assert.match(page,/fingerprintIncidentPhoto\(photoFile\)/);
  assert.match(page,/fleetId\+"\/incidents\/"+requestId/);
  assert.match(page,/upload\(photoPath,photoFile,\{contentType:photoFile\.type,upsert:false\}\)/);
  assert.match(page,/duplicateUpload/);
  assert.match(page,/supabase\.from\("incidents"\)\.insert\(payload\)/);
  assert.match(page,/supabase\.from\("incidents"\)\.select\("id,fleet_id,created_by,photo_path"\)/);
  assert.match(page,/existing\.created_by!==requestingUserId/);
});

test("incident save failures retain the retry key and do not delete a possibly referenced photo",()=>{
  assert.match(page,/מפתח הבקשה נשמר כדי למנוע כפילות/);
  assert.match(page,/window\.sessionStorage\.removeItem\(storageKey\)/);
  assert.match(page,/incidentSubmitInFlightRef\.current===incidentLockToken\)incidentSubmitInFlightRef\.current=null/);
  assert.match(page,/האירוע נשמר, אך הרשימה לא התרעננה/);
  assert.doesNotMatch(page,/storage\.from\("incident-photos"\)\.remove\(\[photoPath\]\)/);
});

test("incident resolution is bounded and reports committed updates separately from refresh failures",()=>{
  assert.match(page,/withTimeout\(supabase\.from\("incidents"\)\.update/);
  assert.match(page,/האירוע סומן כטופל, אך הרשימה לא התרעננה/);
});

test("ambiguous incident writes keep the submit lock until a safe reload retry",()=>{
  assert.match(page,/let requestStarted=false,preserveLock=false/);
  assert.match(page,/preserveLock=requestStarted/);
  assert.match(page,/if\(!preserveLock&&incidentSubmitInFlightRef\.current===incidentLockToken\)incidentSubmitInFlightRef\.current=null/);
  assert.match(page,/רענן את המסך לפני ניסיון חוזר עם אותם פרטים/);
});

test("incident changed submissions wait for the previous request to settle before using a new ID",()=>{
  assert.match(page,/ageMs<30000/);
  assert.match(page,/createdAt:stored\?\.createdAt\|\|Date\.now\(\)/);
  assert.match(page,/דיווח קודם עדיין עשוי להישמר/);
});

test("incident submission lock cannot be released by a stale request from another account",()=>{
 assert.match(page,/const incidentLockToken=\{\};incidentSubmitInFlightRef\.current=incidentLockToken/);
 assert.match(page,/if\(!preserveLock&&incidentSubmitInFlightRef\.current===incidentLockToken\)incidentSubmitInFlightRef\.current=null/);
});
