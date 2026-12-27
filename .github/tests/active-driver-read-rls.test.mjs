import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";

const migration = await readFile(
  new URL("../../supabase/migrations/20261227213000_require_active_driver_for_assigned_data_reads.sql", import.meta.url),
  "utf8"
);

const protectedPolicies = [
  "daily_load_events_select_member",
  "daily_work_plan_tasks_select_member",
  "daily_work_plans_select_member",
  "daily_work_stop_shipment_stops_select_members",
  "daily_work_stop_status_events_select_authorized",
  "daily_work_stops_select_member",
  "fleet_documents_read_scoped",
  "incidents_select_member",
  "inspections_select_member",
  "maintenance_select_member",
  "tasks_select_member",
  "trip_locations_select_member",
  "trips_select_member",
  "vehicles_select_member"
];

test("all assigned-data driver read policies require an active assigned driver", () => {
  for (const policy of protectedPolicies) {
    const match = migration.match(new RegExp("create\\s+policy\\s+" + policy + "\\b", "i"));
    assert.ok(match, "missing recreated policy: " + policy);
    const start = match.index;
    const next = migration.indexOf("drop policy if exists", start);
    const block = migration.slice(start, next < 0 ? migration.length : next);
    assert.match(block, /private\\.is_active_assigned_fleet_driver\\s*\\(/i, policy + " must check active driver membership");
    assert.match(block, /private\\.has_fleet_role\\s*\\(/i, policy + " must preserve authorized manager access");
  }
});

test("the migration covers all 14 driver-scoped read policies without weakening the active-driver helper", () => {
  const created = [...migration.matchAll(/create\\s+policy\\s+([a-z0-9_]+)/gi)].map(match => match[1]);
  assert.deepEqual([...created].sort(), [...protectedPolicies].sort());
  assert.doesNotMatch(migration, /set\\s+row_security\\s*=\\s*off/i);
  assert.doesNotMatch(migration, /grant\\s+execute\\s+on\\s+function/i);
});

test("incident history is not readable by a deactivated driver solely because they created the incident", () => {
  const start = migration.indexOf("create policy incidents_select_member");
  const next = migration.indexOf("drop policy if exists inspections_select_member", start);
  const block = migration.slice(start, next);
  assert.match(block, /private\\.is_active_assigned_fleet_driver\\s*\\([\\s\\S]*?incidents\\.created_by/i);
});
