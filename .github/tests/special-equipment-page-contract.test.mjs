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
 assert.match(page,/withTimeout\(Promise\.all\(\[/);
 assert.match(page,/withTimeout\(Promise\.all\(\(e\.data\|\|\[\]\)\.map/);
});

test("special equipment uploads and review actions prevent duplicate submissions",()=>{
 assert.match(page,/saveInFlightRef=useRef\(null\)/);
 assert.match(page,/reviewInFlightRef=useRef\(null\)/);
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

test("special equipment save verifies ambiguous upsert results before cleaning uploaded files",()=>{
 const uploadIndex=page.indexOf("uploadedPaths.push(path)");
 const uploadCallIndex=page.indexOf('storage.from("vehicle-registrations").upload(path,file');
 assert.ok(uploadIndex>=0&&uploadIndex<uploadCallIndex);
 assert.match(page,/let writeError=null/);
 assert.match(page,/select\("fleet_id,vehicle_id,equipment_kind,manufacturer,model,serial_number/);
 assert.match(page,/const committed=!!stored&&Object\.entries\(payload\)\.every/);
 assert.match(page,/המסמכים הזמניים נשמרו כדי לא למחוק קובץ שאולי כבר מקושר/);
});

test("special equipment review verifies persisted decision after timeout or lost response",()=>{
 assert.match(page,/let reviewError=null/);
 assert.match(page,/select\("evidence_status,evidence_verified_by,evidence_review_note"\)/);
 assert.match(page,/current\.evidence_status===decision/);
 assert.match(page,/current\.evidence_verified_by===authUserIdRef\.current/);
 assert.match(page,/לא ניתן לוודא אם בדיקת הציוד נשמרה/);
});

test("stale special-equipment requests cannot release a newer account's save or review lock",()=>{
 assert.match(page,/const saveLockToken=\{\};saveInFlightRef\.current=saveLockToken/);
 assert.match(page,/if\(saveInFlightRef\.current===saveLockToken\)saveInFlightRef\.current=null/);
 assert.match(page,/const reviewLockToken=\{\};reviewInFlightRef\.current=reviewLockToken/);
 assert.match(page,/if\(reviewInFlightRef\.current===reviewLockToken\)reviewInFlightRef\.current=null/);
 assert.match(page,/saveInFlightRef\.current=null;reviewInFlightRef\.current=null/);
});

test("ambiguous special-equipment upserts retain uploaded evidence instead of risking dangling document paths",()=>{
 const writeErrorIndex=page.indexOf("if(writeError)");
 const preserveIndex=page.indexOf("uploadedPaths.length=0",writeErrorIndex);
 const verifyIndex=page.indexOf('select("fleet_id,vehicle_id,equipment_kind',writeErrorIndex);
 assert.ok(writeErrorIndex>=0&&preserveIndex>writeErrorIndex&&preserveIndex<verifyIndex);
 assert.match(page,/המסמכים שהועלו נשמרו מטעמי בטיחות/);
});

test("ambiguous special-equipment saves keep the submit lock until the user refreshes",()=>{
 assert.match(page,/let preserveSaveLock=false/);
 assert.match(page,/if\(!preserveSaveLock&&saveInFlightRef\.current===saveLockToken\)saveInFlightRef\.current=null/);
 assert.match(page,/if\(!preserveSaveLock&&isCurrent\(\)\)setBusy\(false\)/);
});
