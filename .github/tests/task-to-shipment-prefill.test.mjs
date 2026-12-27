import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";

const tasksPage = readFileSync(new URL("../../app/tasks/page.js", import.meta.url), "utf8");
const shipmentsPage = readFileSync(new URL("../../app/shipments/page.js", import.meta.url), "utf8");

test("assigned cargo tasks expose a direct shipment-completion link only when fully assigned", () => {
  assert.match(tasksPage, /canManageTasks && \["cargo_delivery","multi_stop_delivery"\]\.includes\(task\.task_type\) && task\.status === "assigned" && task\.assigned_driver_id && task\.assigned_vehicle_id/);
  assert.match(tasksPage, /\/shipments\?taskId=/);
  assert.match(tasksPage, /השלמת פרטי משלוח/);
  assert.doesNotMatch(tasksPage, /לפני פתיחת הנסיעה יש ליצור משלוח ולקשר אותו למשימה/);
});

test("shipment page loads only assigned tasks in the current fleet for prefill", () => {
  assert.match(shipmentsPage, /\.from\("tasks"\)\.select\("id,title,task_type,status,assigned_driver_id,assigned_vehicle_id"\)\.eq\("fleet_id",currentFleet\.id\)\.eq\("status","assigned"\)/);
  assert.match(shipmentsPage, /new URLSearchParams\(window\.location\.search\)\.get\("taskId"\)/);
  assert.match(shipmentsPage, /task\.id===requestedTaskId/);
  assert.match(shipmentsPage, /\["cargo_delivery","multi_stop_delivery"\]\.includes\(requestedTask\.task_type\)/);
});

test("prefill links task, driver and vehicle without inventing customer or cargo data", () => {
  assert.match(shipmentsPage, /setForm\(\{\.\.\.emptyForm\(\),task_id:requestedTask\.id,assigned_driver_id:requestedTask\.assigned_driver_id,assigned_vehicle_id:requestedTask\.assigned_vehicle_id\}\)/);
  assert.match(shipmentsPage, /יש להשלים לקוח, פריטי מטען ותחנות מסירה/);
  assert.match(shipmentsPage, /המשימה אינה משויכת לנהג ולרכב או שאינה זמינה למשלוח/);
  assert.ok(shipmentsPage.includes('selectedTask.status!=="assigned"||!["cargo_delivery","multi_stop_delivery"].includes(selectedTask.task_type)'));
  assert.ok(shipmentsPage.includes('selectedTask.assigned_driver_id!==form.assigned_driver_id||selectedTask.assigned_vehicle_id!==form.assigned_vehicle_id'));
  assert.match(shipmentsPage, /selectedTask\.status!==\"assigned\"\|\|!\[\\\"cargo_delivery\\\",\\\"multi_stop_delivery\\\"\]/);
  assert.match(shipmentsPage, /selectedTask\.assigned_driver_id!==form\.assigned_driver_id\|\|selectedTask\.assigned_vehicle_id!==form\.assigned_vehicle_id/);
});

test("prefill is handled once per authenticated workspace lifecycle and resets on account changes", () => {
  assert.match(shipmentsPage, /if\(!shipmentPrefillHandledRef\.current&&typeof window!=="undefined"\)/);
  assert.match(shipmentsPage, /shipmentPrefillHandledRef\.current=false/);
  assert.match(shipmentsPage, /shipmentPrefillHandledRef\.current=true/);
});
