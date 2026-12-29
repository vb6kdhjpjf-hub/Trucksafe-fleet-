import assert from "node:assert/strict";
import { readFileSync, readdirSync } from "node:fs";
import { join } from "node:path";
import test from "node:test";

const migration = readFileSync(new URL("../../supabase/migrations/20261229055000_add_parent_first_task_write_rpc.sql", import.meta.url), "utf8");
const taskPage = readFileSync(new URL("../../app/tasks/page.js", import.meta.url), "utf8");
const ordinaryTripStartMigration = readFileSync(new URL("../../supabase/migrations/20261229055010_parent_first_ordinary_trip_start.sql", import.meta.url), "utf8");
const taskWriteCutoverMigration = readFileSync(new URL("../../supabase/migrations/20261229055119_revoke_direct_task_table_writes.sql", import.meta.url), "utf8");
const tripFinishMigration = readFileSync(new URL("../../supabase/migrations/20261229055019_parent_first_trip_finish.sql", import.meta.url), "utf8");
const taskShipmentMigration = readFileSync(new URL("../../supabase/migrations/20261229055030_parent_first_task_shipment_creation.sql", import.meta.url), "utf8");
const shipmentStopMigration = readFileSync(new URL("../../supabase/migrations/20261229055040_parent_first_shipment_stop_result.sql", import.meta.url), "utf8");
const dailyPlanMigration = readFileSync(new URL("../../supabase/migrations/20261229055052_parent_first_daily_plan_reservations.sql", import.meta.url), "utf8");
const driverOffDutyMigration = readFileSync(new URL("../../supabase/migrations/20261229055101_prevent_driver_deactivation_with_reserved_work.sql", import.meta.url), "utf8");
const driverLicenceMigration = readFileSync(new URL("../../supabase/migrations/20261229055110_prevent_driver_licence_expiry_with_reserved_work.sql", import.meta.url), "utf8");
const driverPage = readFileSync(new URL("../../app/drivers/page.js", import.meta.url), "utf8");
const shipmentStopAttachmentLockMigration = readFileSync(new URL("../../supabase/migrations/20261229240000_parent_first_shipment_stop_attachment.sql", import.meta.url), "utf8");
const shipmentReassignMigration = readFileSync(new URL("../../supabase/migrations/20261229055129_parent_first_shipment_vehicle_reassignment.sql", import.meta.url), "utf8");
const dailyPlanTaskAttachMigration = readFileSync(new URL("../../supabase/migrations/20261229055140_parent_first_daily_plan_task_attachment.sql", import.meta.url), "utf8");
const taskWriteIntegrityMigration = readFileSync(new URL("../../supabase/migrations/20261229055150_task_write_revision_audit_idempotency.sql", import.meta.url), "utf8");

function collectAppSourceFiles(directory) {
  return readdirSync(directory, { withFileTypes: true }).flatMap((entry) => {
    const fullPath = join(directory, entry.name);
    if (entry.isDirectory()) return collectAppSourceFiles(fullPath);
    return /\.(?:js|jsx|ts|tsx)$/.test(entry.name) ? [fullPath] : [];
  });
}

test("no application screen writes directly to the tasks table", () => {
  const appRoot = new URL("../../app/", import.meta.url).pathname;
  const files = collectAppSourceFiles(appRoot);
  const directWrite = /from\(\s*["']tasks["']\s*\)\s*\.\s*(?:insert|update|upsert|delete)\s*\(/s;
  const violations = files.filter((file) => directWrite.test(readFileSync(file, "utf8")));
  assert.deepEqual(violations, [], "All task writes must use the controlled save_task RPC.");
});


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
  assert.match(helper, /FOR UPDATE/i);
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
  const taskLock = newLock.indexOf("SELECT * INTO v_task");
  assert.ok(driverLock >= 0 && vehicleLock > driverLock && taskLock > vehicleLock);
  assert.match(newLock, /FOR UPDATE/i);
  assert.match(ordinaryTripStartMigration, /position\('v_candidate_driver_id' IN v_definition\) > 0/);
});

test("task table privilege revocation remains deferred until every writer is parent-first", () => {
  assert.match(migration, /REVOKE ALL ON FUNCTION public\.save_task/);
  assert.match(migration, /Direct table-write privileges are revoked only in the final cutover migration/);
  assert.doesNotMatch(migration, /REVOKE INSERT, UPDATE, DELETE ON TABLE public\.tasks/);
  assert.match(taskWriteCutoverMigration, /REVOKE INSERT, UPDATE, DELETE ON TABLE public\.tasks FROM PUBLIC, anon, authenticated/);
  assert.match(taskWriteCutoverMigration, /GRANT SELECT ON TABLE public\.tasks TO authenticated/);
});


test("trip finish acquires driver and vehicle parents before plan/task and shipment children", () => {
  const lockBlock = tripFinishMigration.slice(
    tripFinishMigration.indexOf("v_new_block text"),
    tripFinishMigration.indexOf("BEGIN", tripFinishMigration.indexOf("v_new_block text"))
  );
  const driver = lockBlock.indexOf("from public.drivers");
  const vehicle = lockBlock.indexOf("from public.vehicles");
  const plan = lockBlock.indexOf("from public.daily_work_plans");
  const task = lockBlock.indexOf("from public.tasks");
  assert.ok(driver >= 0 && vehicle > driver && plan > vehicle && task > plan);
});

test("shipment creation locks driver then vehicle and task-linked creation locks task last", () => {
  const driverBlock = taskShipmentMigration.slice(
    taskShipmentMigration.indexOf("v_new_driver text"),
    taskShipmentMigration.indexOf("$new$;", taskShipmentMigration.indexOf("v_new_driver text")) + 6
  );
  const vehicleBlock = taskShipmentMigration.slice(
    taskShipmentMigration.indexOf("v_new_vehicle text"),
    taskShipmentMigration.indexOf("$new$;", taskShipmentMigration.indexOf("v_new_vehicle text")) + 6
  );
  assert.match(driverBlock, /FOR UPDATE/i);
  assert.match(driverBlock, /license_expires_at/);
  assert.match(vehicleBlock, /FOR UPDATE/i);
  assert.match(vehicleBlock, /is_demo is distinct from false/i);

  const taskBlock = taskShipmentMigration.slice(
    taskShipmentMigration.indexOf("v_new_retry text"),
    taskShipmentMigration.indexOf("$new$;", taskShipmentMigration.indexOf("v_new_retry text"))
  );
  assert.ok(taskBlock.indexOf("base customer/idempotency call has locked the shipment row") < taskBlock.indexOf("for update"));
  assert.match(taskBlock, /p\.status<>'cancelled'/);
  assert.match(taskBlock, /lost-response retries/);
});

test("shipment stop-result locks driver and vehicle before the shipment row", () => {
  const lockBlock = shipmentStopMigration.slice(
    shipmentStopMigration.indexOf("v_new_lock text"),
    shipmentStopMigration.indexOf("BEGIN", shipmentStopMigration.indexOf("v_new_lock text"))
  );
  const driver = lockBlock.indexOf("public.drivers");
  const vehicle = lockBlock.indexOf("public.vehicles");
  const shipment = lockBlock.indexOf("select s.* into v_shipment");
  assert.ok(driver >= 0 && vehicle > driver && shipment > vehicle);
  assert.match(lockBlock, /for update;/i);
  assert.match(lockBlock, /assignment changed concurrently/);
});

test("daily-plan creation and activation lock the driver before vehicle/plan and recheck licence", () => {
  const createDriver = dailyPlanMigration.slice(
    dailyPlanMigration.indexOf("v_new_driver text"),
    dailyPlanMigration.indexOf("$new$;", dailyPlanMigration.indexOf("v_new_driver text")) + 6
  );
  const createVehicle = dailyPlanMigration.slice(
    dailyPlanMigration.indexOf("v_new_vehicle text"),
    dailyPlanMigration.indexOf("$new$;", dailyPlanMigration.indexOf("v_new_vehicle text")) + 6
  );
  assert.match(createDriver, /for update/i);
  assert.match(createDriver, /license_expires_at/);
  assert.match(createVehicle, /for update/i);
  assert.match(createVehicle, /is_demo is distinct from false/i);
  assert.match(dailyPlanMigration, /for update;\$new\$;/);
  assert.match(dailyPlanMigration, /license_expires_at/);
  assert.match(dailyPlanMigration, /record_daily_load_operation/);
  assert.match(dailyPlanMigration, /skip_daily_work_stop/);
});

test("daily-plan task attachment locks driver and vehicle before plan and sorts task rows", () => {
  const planBlock = dailyPlanTaskAttachMigration.slice(
    dailyPlanTaskAttachMigration.indexOf("v_new_plan_lock text"),
    dailyPlanTaskAttachMigration.indexOf("$new$;", dailyPlanTaskAttachMigration.indexOf("v_new_plan_lock text"))
  );
  const driver = planBlock.indexOf("public.drivers");
  const vehicle = planBlock.indexOf("public.vehicles");
  const plan = planBlock.lastIndexOf("from public.daily_work_plans");
  assert.ok(driver >= 0 && vehicle > driver && plan > vehicle);
  assert.match(planBlock, /FOR UPDATE/i);
  assert.match(planBlock, /assignment changed concurrently/);
  assert.match(dailyPlanTaskAttachMigration, /order by input\.task_id/i);
  assert.match(dailyPlanTaskAttachMigration, /v_new_loop text/);
});

test("task writes use optimistic revisions, stable request keys and append-only audit events", () => {
  assert.match(taskPage, /const \[newTaskDraftId, setNewTaskDraftId\] = useState\(null\)/);
  assert.match(taskPage, /function taskWriteRequestScope\(taskId, action, revision = "new", draftId = null\)/);
  assert.match(taskPage, /create-\$\{draftId \|\| "missing-draft"\}/);
  assert.match(taskPage, /editingTaskRevision \|\| "new",\s*newTaskDraftId/);
  assert.match(taskPage, /function taskWriteDraftScope\(\)/);
  assert.match(taskPage, /function getTaskWriteDraftId\(\)/);
  assert.match(taskPage, /setNewTaskDraftId\(getTaskWriteDraftId\(\)\)/);
  assert.match(taskPage, /function clearTaskWriteDraftId\(\)/);
  assert.match(taskPage, /error\.message\?\.includes\("already been used with different data"\)/);
  assert.match(taskPage, /if \(error\.message\?\.includes\("already been used with different data"\)\)/);
  const conflictStart = taskPage.indexOf('if (error.message?.includes("already been used with different data"))');
  const conflictEnd = taskPage.indexOf('setMessage("לא הצלחנו לשמור את המשימה:', conflictStart);
  const conflictHandler = taskPage.slice(conflictStart, conflictEnd);
  assert.ok(taskPage.includes("const [taskWriteRecoveryRequired, setTaskWriteRecoveryRequired] = useState(false);"));
  assert.ok(conflictHandler.includes("setTaskWriteRecoveryRequired(true);"));
  assert.doesNotMatch(conflictHandler, /clearTaskWriteRequestId|setForm\(emptyForm\)|setShowForm\(false\)/);
  assert.ok(taskPage.includes("disabled={busy || taskWriteRecoveryRequired}"));
  assert.ok(taskPage.includes("clearTaskWriteDraftId();\n    setTaskWriteRecoveryRequired(false);\n    setShowForm(false);"));
  assert.match(taskPage, /setShowForm\(false\);\s*setEditingTaskId\(null\);\s*setEditingTaskRevision\(null\);\s*setNewTaskDraftId\(null\);/);
  assert.match(taskPage, /שמרתי את הטיוטה פתוחה לקריאה בלבד/);
  assert.match(taskPage, /בדוק אם המשימה כבר נוצרה לפני שתסגור את הטיוטה/);
  assert.match(taskPage, /p_expected_revision:\s*editingTaskId\s*\?\s*editingTaskRevision\s*:\s*null/);
  assert.match(taskPage, /p_expected_revision:\s*task\.revision/);
  assert.match(taskPage, /p_request_id:\s*requestId/);
  assert.match(taskPage, /created_at,updated_at,revision/);
  assert.match(taskWriteIntegrityMigration, /v_task\.revision IS DISTINCT FROM p_expected_revision/);
  assert.match(taskWriteIntegrityMigration, /NEW\.revision := OLD\.revision \+ 1/);
  assert.match(taskWriteIntegrityMigration, /ON CONFLICT \(fleet_id, actor_id, request_id\) DO NOTHING/);
  assert.match(taskWriteIntegrityMigration, /v_existing_payload IS DISTINCT FROM v_request_payload/);
  assert.match(taskWriteIntegrityMigration, /RETURN v_existing_task_id/);
  assert.match(taskWriteIntegrityMigration, /INSERT INTO private\.task_audit_events/);
  assert.match(taskWriteIntegrityMigration, /BEFORE UPDATE OR DELETE ON private\.task_audit_events/);
  assert.match(taskWriteIntegrityMigration, /Task audit events are append-only/);
  assert.match(taskWriteIntegrityMigration, /DROP FUNCTION public\.save_task/);
  assert.match(taskWriteIntegrityMigration, /GRANT EXECUTE ON FUNCTION public\.save_task/);
});

test("driver off-duty and licence-expiry guards inspect reserved work without child-row locks", () => {
  assert.match(driverOffDutyMigration, /NEW\.status IS DISTINCT FROM 'active'/);
  assert.match(driverOffDutyMigration, /t\.status IN \('pending', 'assigned', 'in_progress'\)/);
  assert.match(driverLicenceMigration, /NEW\.license_expires_at IS NULL/);
  assert.match(driverLicenceMigration, /t\.status IN \('pending', 'assigned', 'in_progress'\)/);
  for (const source of [driverOffDutyMigration, driverLicenceMigration]) {
    assert.match(source, /public\.trips/);
    assert.match(source, /public\.tasks/);
    assert.match(source, /public\.daily_work_plans/);
    assert.match(source, /public\.shipments/);
    assert.doesNotMatch(source, /FOR UPDATE|FOR SHARE/i);
  }
});


test("driver deactivation preflight includes pending tasks that still hold a driver assignment", () => {
  assert.match(driverPage, /eq\("assigned_driver_id", driver\.id\)\.in\("status", \["pending", "assigned", "in_progress"\]\)/);
  assert.match(driverOffDutyMigration, /t\.status IN \('pending', 'assigned', 'in_progress'\)/);
  assert.match(driverLicenceMigration, /t\.status IN \('pending', 'assigned', 'in_progress'\)/);
});


test("shipment vehicle reassignment locks driver and sorted old/new vehicles before shipment", () => {
  const lockBlock = shipmentReassignMigration.slice(
    shipmentReassignMigration.indexOf("v_new_lock text"),
    shipmentReassignMigration.indexOf("$new$;", shipmentReassignMigration.indexOf("v_new_lock text"))
  );
  const driver = lockBlock.indexOf("FOR UPDATE");
  const vehicleLoop = lockBlock.indexOf("ORDER BY resource_id");
  const lockEnd = shipmentReassignMigration.indexOf("$new$;", shipmentReassignMigration.indexOf("v_new_lock text"));
  const shipment = shipmentReassignMigration.indexOf("v_new_shipment_lock text");
  assert.ok(driver >= 0 && vehicleLoop > driver && shipment > lockEnd);
  assert.match(lockBlock, /FROM public\.vehicles/);
  assert.match(lockBlock, /assert_shipment_vehicle_eligible/);
  assert.match(lockBlock, /license_expires_at/);
});

test("shipment vehicle reassignment refuses task-linked, route-mapped or active-trip shipments", () => {
  assert.match(shipmentReassignMigration, /Task-linked shipments must be reassigned together with their task/);
  assert.match(shipmentReassignMigration, /daily_work_stop_shipment_stops/);
  assert.match(shipmentReassignMigration, /p\.status IN \('planned','active'\)/);
  assert.match(shipmentReassignMigration, /tr\.status IN \('planned','active'\)/);
  assert.match(shipmentReassignMigration, /t\.status IN \('pending','assigned','in_progress'\)/);
});

test("daily-plan shipment-stop attachment locks shipment before shipment stop and revalidates its parent snapshot", () => {
  assert.ok(shipmentStopAttachmentLockMigration.includes("v_candidate_driver_id uuid"));
  assert.ok(shipmentStopAttachmentLockMigration.includes("v_candidate_vehicle_id uuid"));
  assert.ok(shipmentStopAttachmentLockMigration.includes("v_candidate_shipment_id uuid"));
  const driverLock = shipmentStopAttachmentLockMigration.indexOf("public.drivers d");
  const driverUpdate = shipmentStopAttachmentLockMigration.indexOf("for update", driverLock);
  const vehicleLock = shipmentStopAttachmentLockMigration.indexOf("public.vehicles v", driverUpdate);
  const vehicleUpdate = shipmentStopAttachmentLockMigration.indexOf("for update", vehicleLock);
  const planLock = shipmentStopAttachmentLockMigration.indexOf("select p.* into v_plan", vehicleUpdate);
  const planUpdate = shipmentStopAttachmentLockMigration.indexOf("for update", planLock);
  const shipmentLock = shipmentStopAttachmentLockMigration.indexOf("select s.* into v_shipment");
  const shipmentUpdate = shipmentStopAttachmentLockMigration.indexOf("for update", shipmentLock);
  const stopLock = shipmentStopAttachmentLockMigration.indexOf("select st.* into v_shipment_stop", shipmentUpdate);
  const stopUpdate = shipmentStopAttachmentLockMigration.indexOf("for update", stopLock);
  assert.ok(driverLock >= 0 && driverUpdate > driverLock && vehicleLock > driverUpdate
    && vehicleUpdate > vehicleLock && planLock > vehicleUpdate && planUpdate > planLock);
  assert.ok(shipmentLock > planUpdate && shipmentUpdate > shipmentLock
    && stopLock > shipmentUpdate && stopUpdate > stopLock);
  assert.ok(shipmentStopAttachmentLockMigration.includes("shipment_id is distinct from v_candidate_shipment_id"));
  assert.ok(shipmentStopAttachmentLockMigration.includes("Expected shipment-stop attachment lock blocks were not found exactly once"));
  assert.ok(shipmentStopAttachmentLockMigration.includes("record_daily_load_operation(uuid,uuid,uuid,uuid,text,bigint,bigint,bigint,timestamptz,text,text,integer)"));
  assert.ok(shipmentStopAttachmentLockMigration.includes("Apply 20261229230000_daily_plan_parent_lock_order.sql before shipment-stop attachment lock hardening"));
});
