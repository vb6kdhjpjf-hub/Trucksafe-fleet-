import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";

const page = readFileSync(new URL("../../app/tasks/page.js", import.meta.url), "utf8");
const taskWriteMigration = readFileSync(new URL("../../supabase/migrations/20261229110000_add_parent_first_task_write_rpc.sql", import.meta.url), "utf8");

test("task editing is available only to fleet managers before a trip starts", () => {
  assert.match(page, /\["pending", "assigned"\]\.includes\(task\?\.status\)/);
  assert.match(page, /async function beginEditTask\(task\)/);
  assert.match(page, /canManageTasks && \["pending", "assigned"\]\.includes\(task\.status\)/);
  assert.match(page, /\.from\("trips"\)\.select\("id,status"\)\.eq\("task_id", task\.id\)/);
  assert.match(page, /לא ניתן לערוך משימה שכבר נפתחה לה נסיעה/);
});

test("editing keeps a friendly trip preflight and delegates atomic revalidation to save_task", () => {
  assert.match(page, /\.from\("trips"\)\.select\("id"\)\.eq\("task_id", editingTaskId\)/);
  assert.match(page, /rpc\("save_task"/);
  assert.match(page, /p_task_id:\s*editingTaskId\s*\|\|\s*null/);
  assert.doesNotMatch(page, /\.from\("tasks"\)\s*\.update\(/);
  assert.match(taskWriteMigration, /FROM public\.trips tr/);
  assert.match(taskWriteMigration, /FOR UPDATE/);
  assert.match(taskWriteMigration, /Task cannot be edited after a trip record exists/);
});

test("task edits preserve creation metadata and update only editable business fields through the RPC", () => {
  const rpcBlock = page.match(/rpc\("save_task",\s*\{([\s\S]*?)\}\)/);
  assert.ok(rpcBlock, "expected a server-side save_task RPC");
  for (const field of ["p_title", "p_task_type", "p_description", "p_pickup_address", "p_delivery_address", "p_scheduled_at", "p_assigned_driver_id", "p_assigned_vehicle_id", "p_status"]) {
    assert.match(rpcBlock[1], new RegExp("\\b" + field + "\\s*:"));
  }
  assert.doesNotMatch(rpcBlock[1], /created_by|p_created_by/);
  assert.match(taskWriteMigration, /created_by\s*\)\s*VALUES/);
  assert.match(taskWriteMigration, /p_fleet_id,btrim\(p_title\)/);
  assert.doesNotMatch(taskWriteMigration, /SET[\s\S]{0,300}created_by\s*=/);
});

test("the task form clearly distinguishes creating, editing, saving, and cancelling", () => {
  assert.match(page, /editingTaskId \? "עריכת פרטי משימה" : "פרטי המשימה"/);
  assert.match(page, /editingTaskId \? "שמירת שינויים" : "שמירת משימה"/);
  assert.match(page, /function closeTaskForm\(\)/);
  assert.match(page, /onClick=\{closeTaskForm\}/);
});
