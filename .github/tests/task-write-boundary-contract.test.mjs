import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const migration = readFileSync(new URL("../../supabase/migrations/20261229110000_add_parent_first_task_write_rpc.sql", import.meta.url), "utf8");
const taskPage = readFileSync(new URL("../../app/tasks/page.js", import.meta.url), "utf8");
const ordinaryTripStartMigration = readFileSync(new URL("../../supabase/migrations/20261229120000_parent_first_ordinary_trip_start.sql", import.meta.url), "utf8");
const taskWriteCutoverMigration = readFileSync(new URL("../../supabase/migrations/20261229210000_revoke_direct_task_table_writes.sql", import.meta.url), "utf8");

test("task page routes create, edit and manual status writes through save_task", () => {
  assert.equal((taskPage.match(/rpc\(["']save_task["']/g) ?? []).length, 2);
  assert.doesNotMatch(taskPage, /from\(["']tasks["']\)\s*\.(?:insert|update|upsert|delete)\s*\(/);
  assert.match(taskPage, /p_task_id:\s*editingTaskId\s*\|\|\s*null/);
  assert.match(taskPage, /p_task_id:\s*task\.id/);
});

test("task assignment parent locks are sorted and acquired before the task row", () => {
  const helper = migration.slice(
    migration.indexOf("CREATE OR REPLACE FUNCTION private.lock_task_assignment_resources"),
    migration.indexOf("REVOKE ALL ON FUNCTION private.lock_task_assignment_resources")
  );
  const driverLock = helper.indexOf("FROM public.drivers d");
  const vehicleLock = helper.indexOf("FROM public.vehicles v");
  const taskLock = helper.indexOf("FROM public.tasks t", helper.indexOf("-- Only after parent locks"));
  assert.ok(driverLock >= 0 && vehicleLock > driverLock && taskLock > vehicleLock);
  assert.match(helper, /ORDER BY resource_id/);
  assert.match(helper, /FOR UPDATE/);
  assert.match(helper, /assignment changed concurrently/);
});

test("save_task validates manager role, active driver, licence expiry and vehicle eligibility", () => {
  assert.match(migration, /private\.has_fleet_role/);
  assert.match(migration, /ARRAY\['owner','fleet_manager','dispatcher'\]/);
  assert.match(migration, /v_driver\.status IS DISTINCT FROM 'active'/);
  assert.match(migration, /license_expires_at < \(now\(\) AT TIME ZONE 'Asia\/Jerusalem'\)::date/);
  assert.match(migration, /v_vehicle\.is_demo IS DISTINCT FROM false/);
  assert.match(migration, /v_vehicle\.status IS DISTINCT FROM 'available'/);
  assert.match(migration, /v_vehicle\.status IS DISTINCT FROM 'assigned'/);
});

test("task edits fail closed for plan reservations, trips and linked shipment changes", () => {
  assert.match(migration, /p\.status <> 'cancelled'/);
  assert.match(migration, /FROM public\.trips tr/);
  assert.match(migration, /FROM public\.shipments s/);
  assert.match(migration, /s\.status <> 'cancelled'/);
  assert.match(migration, /v_non_title_change :=/);
  assert.match(migration, /v_task\.task_type IS DISTINCT FROM p_task_type/);
  assert.match(migration, /v_task\.pickup_address IS DISTINCT FROM/);
  assert.match(migration, /Task assignment or status cannot change while linked shipments remain/);
});

test("ordinary trip start locks driver and vehicle parents before the task row", () => {
  const newLock = ordinaryTripStartMigration.slice(
    ordinaryTripStartMigration.indexOf("v_new_lock text"),
    ordinaryTripStartMigration.indexOf("BEGIN", ordinaryTripStartMigration.indexOf("v_new_lock text"))
  );
  const driverLock = newLock.indexOf("FROM public.drivers");
  const vehicleLock = newLock.indexOf("FROM public.vehicles");
  const taskLock = newLock.indexOf("FROM public.tasks");
  assert.ok(driverLock >= 0 && vehicleLock > driverLock && taskLock > vehicleLock);
  assert.match(newLock, /FOR UPDATE/);
  assert.match(ordinaryTripStartMigration, /position\('v_candidate_driver_id' IN v_definition\) > 0/);
});

test("task table privilege revocation remains deferred until every writer is parent-first", () => {
  assert.match(migration, /REVOKE ALL ON FUNCTION public\.save_task/);
  assert.match(migration, /Direct table-write privileges are revoked only in the final cutover migration/);
  assert.doesNotMatch(migration, /REVOKE INSERT, UPDATE, DELETE ON TABLE public\.tasks/);
  assert.match(taskWriteCutoverMigration, /REVOKE INSERT, UPDATE, DELETE ON TABLE public\.tasks FROM PUBLIC, anon, authenticated/);
  assert.match(taskWriteCutoverMigration, /GRANT SELECT ON TABLE public\.tasks TO authenticated/);
});
