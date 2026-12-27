import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";

const page = readFileSync(new URL("../../app/drivers/page.js", import.meta.url), "utf8");

test("driver authentication, workspace and list loading are bounded", () => {
  assert.match(page, /function withTimeout\(promise,ms,message\)/);
  assert.match(page, /supabase\.auth\.getSession\(\),10000/);
  assert.match(page, /resolveFleetWorkspace\(supabase, user\.id\),12000/);
  assert.match(page, /טעינת רשימת הנהגים ארכה יותר מדי/);
});

test("driver creation keeps a stable UUID across uncertain retries and verifies the committed row", () => {
  assert.match(page, /createRequestRef = useRef\(null\)/);
  assert.match(page, /createRequestRef\.current=\{payload:requestPayload,id:globalThis\.crypto\.randomUUID\(\)\}/);
  assert.match(page, /const driverId=wasEditing\?editing\.id:createRequestRef\.current\.id/);
  assert.match(page, /\.eq\("id",driverId\)\.eq\("fleet_id",fleet\.id\)\.maybeSingle\(\)/);
  assert.match(page, /לא ניתן לוודא אם פרטי הנהג נשמרו/);
  assert.match(page, /if\(saveInFlightRef\.current===saveLockToken\)saveInFlightRef\.current=null/);
});

test("driver off-duty changes check trips, tasks, daily plans and shipments with bounded waits", () => {
  assert.match(page, /בדיקת נסיעות משויכות ארכה יותר מדי/);
  assert.match(page, /בדיקת משימות משויכות ארכה יותר מדי/);
  assert.match(page, /בדיקת תוכניות עבודה משויכות ארכה יותר מדי/);
  assert.match(page, /בדיקת משלוחים פתוחים ארכה יותר מדי/);
  assert.match(page, /statusInFlightRef\.current/);
});

test("driver invite and recovery use bounded requests and recovery returns to the current host", () => {
  assert.match(page, /שליחת ההזמנה ארכה יותר מדי/);
  assert.match(page, /שליחת קישור איפוס הסיסמה ארכה יותר מדי/);
  assert.match(page, /new URL\("\/\?reset=1",window\.location\.origin\)/);
  assert.doesNotMatch(page, /https:\/\/trucksafe-fleet-v1\.vercel\.app\/\?reset=1/);
  assert.match(page, /if\(recoveryInFlightRef\.current===recoveryLockToken\)recoveryInFlightRef\.current=null/);
});

test("a successful driver save or status update is not reported as failed when refresh fails", () => {
  assert.match(page, /פרטי הנהג נשמרו, אך הרשימה לא התרעננה/);
  assert.match(page, /סטטוס הנהג עודכן, אך הרשימה לא התרעננה/);
});

test("driver write locks belong to the initiating auth session",()=>{
 assert.match(page,/const saveLockToken=\{\};saveInFlightRef\.current=saveLockToken/);
 assert.match(page,/if\(saveInFlightRef\.current===saveLockToken\)saveInFlightRef\.current=null/);
 assert.match(page,/const statusLockToken=\{\};statusInFlightRef\.current=statusLockToken/);
 assert.match(page,/if\(statusInFlightRef\.current===statusLockToken\)statusInFlightRef\.current=null/);
 assert.match(page,/const inviteLockToken=\{\};inviteInFlightRef\.current=inviteLockToken/);
 assert.match(page,/if\(inviteInFlightRef\.current===inviteLockToken\)inviteInFlightRef\.current=null/);
 assert.match(page,/const recoveryLockToken=\{\};recoveryInFlightRef\.current=recoveryLockToken/);
 assert.match(page,/if\(recoveryInFlightRef\.current===recoveryLockToken\)recoveryInFlightRef\.current=null/);
});

test("malformed licence dates are flagged without formatting an invalid Date",()=>{
 assert.match(page,/driver\.invalid\?"תאריך תוקף לא תקין"/);
 assert.match(page,/!driver\.invalid\s*&&\s*<span><CalendarDays size=\{13\}\/>תוקף עד/);
});


test("driver list paginates deterministically and fails closed instead of silently truncating large fleets", () => {
  assert.match(page, /for \(let offset = 0; offset < 10000; offset \+= 500\)/);
  assert.match(page, /\.order\("created_at", \{ ascending: false \}\)\.order\("id", \{ ascending: true \}\)/);
  assert.match(page, /\.range\(offset, Math\.min\(offset \+ 500, 10000\) - 1\)/);
  assert.match(page, /\.range\(10000, 10000\)/);
  assert.match(page, /צי הנהגים חורג ממגבלת הטעינה הבטוחה; לא הוצגה רשימה חלקית/);
});
