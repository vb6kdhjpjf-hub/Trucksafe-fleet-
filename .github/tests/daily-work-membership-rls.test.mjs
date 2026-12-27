import assert from "node:assert/strict";
import test from "node:test";
import { readFile } from "node:fs/promises";

const migration = await readFile(
  new URL("../../supabase/migrations/20261227210000_require_active_fleet_membership_for_daily_work_reads.sql", import.meta.url),
  "utf8"
);

const policies = [
  ["daily_load_events_select_member", "daily_load_events"],
  ["daily_work_plan_tasks_select_member", "daily_work_plan_tasks"],
  ["daily_work_plans_select_member", "daily_work_plans"],
  ["daily_work_stop_shipment_stops_select_members", "daily_work_stop_shipment_stops"],
  ["daily_work_stop_status_events_select_authorized", "daily_work_stop_status_events"],
  ["daily_work_stops_select_member", "daily_work_stops"],
];

test("driver access to every daily-work read policy requires current fleet membership", () => {
  for (const [policy, table] of policies) {
    const escaped = policy.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
    const match = migration.match(new RegExp(
      "create policy " + escaped + "[\\s\\S]*?using \\(([\\s\\S]*?)\\n \\);",
      "i"
    ));
    assert.ok(match, "missing recreated policy " + policy);
    assert.match(match[1], /private\\.is_fleet_member\\(fleet_id\\)/,
      policy + " must require active fleet membership");
    assert.match(match[1], /private\\.has_fleet_role\\(fleet_id/,
      policy + " must preserve authorized manager and dispatcher roles");
    assert.match(match[1], new RegExp("public\\." + table));
  }
});

test("driver assignment alone is never treated as active fleet authorization", () => {
  for (const [policy] of policies) {
    const start = migration.indexOf("create policy " + policy);
    const next = migration.indexOf("\n\ndrop policy", start + 1);
    const body = migration.slice(start, next < 0 ? migration.length : next);
    assert.match(body, /private\\.is_fleet_member\\(fleet_id\\)[\\s\\S]*?exists/i);
    assert.match(body, /d\\.user_id=\\(select auth\\.uid\\(\\)\\)/i);
  }
  assert.equal((migration.match(/drop policy if exists/g) || []).length, 6);
});
