import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";

const page = readFileSync(new URL("../../app/tasks/page.js", import.meta.url), "utf8");
const dashboard = readFileSync(new URL("../../app/page.js", import.meta.url), "utf8");

test("task editing is available only to fleet managers before a trip starts", () => {
  assert.match(page, /\["pending", "assigned"\]\.includes\(task\?\.status\)/);
  assert.match(page, /async function beginEditTask\(task\)/);
  assert.match(page, /canManageTasks && \["pending", "assigned"\]\.includes\(task\.status\)/);
  assert.match(page, /\.from\("trips"\)\.select\("id,status"\)\.eq\("task_id", task\.id\)/);
  assert.match(page, /לא ניתן לערוך משימה שכבר נפתחה לה נסיעה/);
});

test("editing revalidates the task and linked trips immediately before saving", () => {
  assert.match(page, /\.from\("tasks"\)\.select\("id,status"\)\.eq\("id", editingTaskId\)/);
  assert.match(page, /\.from\("trips"\)\.select\("id"\)\.eq\("task_id", editingTaskId\)/);
  assert.match(page, /\.in\("status", \["pending", "assigned"\]\)\s*\.select\("id"\)\.maybeSingle\(\)/);
  assert.match(page, /if \(!updatedTask\)/);
  assert.match(page, /לא נשמרו שינויים/);
});

test("task edits preserve creation metadata and update only editable business fields", () => {
  const updateBlock = page.match(/\.from\("tasks"\)\s*\.update\(\{([\s\S]*?)\}\)\s*\.eq\("id", editingTaskId\)/);
  assert.ok(updateBlock, "expected a guarded task update");
  for (const field of ["title", "description", "pickup_address", "delivery_address", "scheduled_at", "assigned_driver_id", "assigned_vehicle_id", "status"]) {
    assert.match(updateBlock[1], new RegExp("\\b" + field + "\\s*:"));
  }
  assert.doesNotMatch(updateBlock[1], /created_by|fleet_id\s*:/);
});

test("the task form clearly distinguishes creating, editing, saving, and cancelling", () => {
  assert.match(page, /editingTaskId \? "עריכת פרטי משימה" : "פרטי המשימה"/);
  assert.match(page, /editingTaskId \? "שמירת שינויים" : "שמירת משימה"/);
  assert.match(page, /function closeTaskForm\(\)/);
  assert.match(page, /onClick=\{closeTaskForm\}/);
});

test("task create and edit operations prevent rapid duplicate submits", () => {
  assert.match(page, /saveTaskInFlightRef = useRef\(false\)/);
  assert.match(page, /saveTaskInFlightRef\.current\) return/);
  assert.match(page, /saveTaskInFlightRef\.current = true/);
  assert.match(page, /saveTaskInFlightRef\.current = false/);
});

test("a committed task save is not reported as failed when list refresh fails", () => {
  assert.match(page, /השינויים במשימה נשמרו, אך הרשימה לא התרעננה/);
  assert.match(page, /המשימה נשמרה, אך הרשימה לא התרעננה/);
  assert.match(page, /לפני ניסיון נוסף כדי למנוע יצירת משימה כפולה/);
});

test("task screen authentication and workspace reads have bounded waits", () => {
  assert.match(page, /function withTimeout\(promise, timeoutMs, message\)/);
  assert.match(page, /supabase\.auth\.getSession\(\), 10000/);
  assert.match(page, /resolveFleetWorkspace\(supabase, user\.id\), 12000/);
  assert.match(page, /טעינת נתוני המשימות ארכה יותר מדי/);
  assert.match(page, /טעינת היסטוריית בדיקות הרכב ארכה יותר מדי/);
});

test("dashboard live locations use the fleet-scoped latest-location RPC instead of N+1 queries", () => {
  assert.match(dashboard, /rpc\("get_latest_trip_locations",\{p_fleet_id:current\.id\}\)/);
  assert.match(dashboard, /rpc\("get_latest_trip_locations",\{p_fleet_id:currentFleetId\}\)/);
  assert.match(dashboard, /location\.trip_id/);
  assert.match(dashboard, /location\.driver_name/);
  assert.doesNotMatch(dashboard, /active\.data\.map\(async trip/);
  assert.doesNotMatch(dashboard, /trips\.map\(async trip/);
});
