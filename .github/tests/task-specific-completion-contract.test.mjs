import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";

const migration = readFileSync(new URL("../../supabase/migrations/20261227130000_link_task_shipments_and_guard_trip_completion.sql", import.meta.url), "utf8");
const shipmentPage = readFileSync(new URL("../../app/shipments/page.js", import.meta.url), "utf8");
const taskPage = readFileSync(new URL("../../app/tasks/page.js", import.meta.url), "utf8");

test("shipment creation can atomically associate an eligible task without replacing legacy idempotency", () => {
  assert.match(migration, /create or replace function public\\.create_shipment_for_customer\\([\\s\\S]*p_task_id uuid/i);
  assert.match(migration, /return public\\.create_shipment_for_customer\\([\\s\\S]*p_idempotency_key\\s*\\)/i);
  assert.match(migration, /foreign key \\(fleet_id,task_id\\)[\\s\\S]*references public\\.tasks\\(fleet_id,id\\)/i);
  assert.match(migration, /for update/i);
  assert.match(shipmentPage, /p_task_id:form\\.task_id\\|\\|null/);
  assert.match(shipmentPage, /קישור למשימה/);
});

test("task-linked delivery stops use explicit stop types; pickup remains fail-closed until its document exists", () => {
  assert.match(shipmentPage, /stop_type:"delivery"/);
  assert.match(migration, /v_task\\.task_type not in \\('cargo_delivery','multi_stop_delivery'\\)/);
  assert.match(migration, /v_expected_stop_type := 'delivery'/i);
});

test("finish_trip preserves authorization and locks, and refuses incomplete delivery evidence", () => {
  assert.match(migration, /private\\.is_fleet_member\\(p_fleet_id\\)/);
  assert.match(migration, /private\\.has_fleet_role\\(p_fleet_id,array\\['owner','fleet_manager','dispatcher'\\]/);
  assert.match(migration, /for update/i);
  assert.match(migration, /public\\.delivery_proofs/);
  assert.match(migration, /public\\.delivery_notes/);
  assert.match(migration, /st\\.status not in \\('completed','partially_completed'\\)/);
  assert.match(migration, /תהליך ההשלמה לסוג משימה זה עדיין אינו פעיל/);
  assert.match(taskPage, /rpc\\("finish_trip"/);
});

test("general transport remains compatible and daily work plan completion remains intact", () => {
  assert.match(migration, /v_task_type is distinct from 'general_transport'/);
  assert.match(migration, /update public\\.daily_work_plans set status='completed'/);
  assert.match(migration, /update public\\.tasks set status='completed'/);
});
