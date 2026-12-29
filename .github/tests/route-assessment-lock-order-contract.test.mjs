import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

const dailyRouteMigration = readFileSync(
  new URL("../../supabase/migrations/20261227120431_add_multi_task_daily_route.sql", import.meta.url),
  "utf8"
);
const tripLifecycleMigration = readFileSync(
  new URL("../../supabase/migrations/20261227101606_link_task_shipments_and_guard_trip_completion.sql", import.meta.url),
  "utf8"
);
const trailerSyncMigration = readFileSync(
  new URL("../../supabase/migrations/20261224130000_sync_vehicle_trailer_count.sql", import.meta.url),
  "utf8"
);
const taskAssignmentMigration = readFileSync(
  new URL("../../supabase/migrations/20261118194500_guard_task_assignment_eligibility.sql", import.meta.url),
  "utf8"
);
const standaloneTaskPlanGuardMigration = readFileSync(
  new URL("../../supabase/migrations/20261229100000_block_standalone_start_for_daily_plan_tasks.sql", import.meta.url),
  "utf8"
);
const dailyLoadMigration = readFileSync(
  new URL("../../supabase/migrations/20261112140000_add_daily_work_and_load_ledger.sql", import.meta.url),
  "utf8"
);
const shipmentStopMappingMigration = readFileSync(
  new URL("../../supabase/migrations/20261217050819_link_daily_work_stops_to_customer_shipments.sql", import.meta.url),
  "utf8"
);
const stopSkipMigration = readFileSync(
  new URL("../../supabase/migrations/20261217050837_add_daily_run_stop_skip_audit.sql", import.meta.url),
  "utf8"
);
const lockAudit = readFileSync(
  new URL("../../docs/safety/route-assessment-lock-order-audit-2026-12-28.md", import.meta.url),
  "utf8"
);

function section(source, start, end) {
  const startAt = source.toLowerCase().indexOf(start.toLowerCase());
  assert.notEqual(startAt, -1, `missing section start: ${start}`);
  const endAt = source.toLowerCase().indexOf(end.toLowerCase(), startAt);
  assert.notEqual(endAt, -1, `missing section end: ${end}`);
  return source.slice(startAt, endAt);
}

function assertInOrder(source, fragments) {
  let previous = -1;
  for (const fragment of fragments) {
    const next = source.toLowerCase().indexOf(fragment.toLowerCase(), previous + 1);
    assert.ok(next > previous, `expected lock fragment in order: ${fragment}`);
    previous = next;
  }
}

test("daily-plan trip start preserves driver -> plan -> vehicle row-lock order", () => {
  const start = section(
    dailyRouteMigration,
    "create or replace function public.start_daily_work_plan_trip",
    "revoke all on function public.start_daily_work_plan_trip"
  );
  assertInOrder(start, [
    "from public.drivers d",
    "for update;",
    "select p.* into v_plan from public.daily_work_plans p",
    "for update;",
    "from public.vehicles v",
    "for update;"
  ]);
});

test("ordinary task trip start and daily-plan trip start remain separate ungated RPC entry points", () => {
  assert.match(tripLifecycleMigration, /start_trip_with_inspection\s*\(\s*p_fleet_id uuid\s*,\s*p_task_id uuid/i);
  assert.match(dailyRouteMigration, /start_daily_work_plan_trip\s*\(\s*p_fleet_id uuid\s*,\s*p_plan_id uuid\s*,\s*p_checklist jsonb/i);
  assert.doesNotMatch(
    section(dailyRouteMigration, "create or replace function public.start_daily_work_plan_trip", "revoke all on function public.start_daily_work_plan_trip"),
    /assessment_id|route_assessment/i
  );
  assert.doesNotMatch(
    section(tripLifecycleMigration, "CREATE OR REPLACE FUNCTION public.start_trip_with_inspection", "CREATE OR REPLACE FUNCTION public.finish_trip"),
    /assessment_id|route_assessment/i
  );
});

test("trip completion locks parent records and linked operational rows before the trip row", () => {
  const finish = section(
    dailyRouteMigration,
    "CREATE OR REPLACE FUNCTION public.finish_trip",
    "revoke all on function public.finish_trip"
  );
  assertInOrder(finish, [
    "from public.tasks",
    "from public.drivers",
    "from public.daily_work_plans",
    "from public.vehicles",
    "from public.shipments s",
    "from public.shipment_stops st",
    "from public.daily_work_stops dws",
    "where id=p_trip_id and fleet_id=p_fleet_id for update;"
  ]);
});

test("trailer synchronization still updates the parent vehicle from a trailer trigger", () => {
  assert.match(trailerSyncMigration, /after insert or update or delete on public\.trailers/i);
  assert.match(trailerSyncMigration, /update public\.vehicles v/i);
  assert.match(lockAudit, /trailer -> vehicle/i);
  assert.match(lockAudit, /potential lock-order cycle/i);
});

test("lock audit documents the second trip-start path and missing assessment consumption", () => {
  assert.match(lockAudit, /start_daily_work_plan_trip/i);
  assert.match(lockAudit, /does not accept a route-assessment ID/i);
  assert.match(lockAudit, /complete ordered physical stop set/i);
});


test("daily load operation serializes on the plan before vehicle and physical stop", () => {
  const load = section(
    dailyLoadMigration,
    "create or replace function public.record_daily_load_operation",
    "revoke all on function public.record_daily_load_operation"
  );
  assertInOrder(load, [
    "from public.daily_work_plans as p",
    "for update;",
    "from public.vehicles as v",
    "for update;",
    "from public.daily_work_stops as s",
    "for update;"
  ]);
});

test("daily stop mapping attach and detach serialize on the plan before subordinate rows", () => {
  const attach = section(
    shipmentStopMappingMigration,
    "create or replace function public.attach_daily_work_stop_shipment_stops",
    "create or replace function public.detach_daily_work_stop_shipment_stop"
  );
  assertInOrder(attach, [
    "from public.daily_work_plans p",
    "for update;",
    "from public.daily_work_stops dws",
    "for update;",
    "from public.shipment_stops st",
    "for update;",
    "from public.shipments s",
    "for update;"
  ]);

  const detach = section(
    shipmentStopMappingMigration,
    "create or replace function public.detach_daily_work_stop_shipment_stop",
    "create or replace function private.reject_daily_plan_if_other_work_active"
  );
  assertInOrder(detach, [
    "from public.daily_work_plans p",
    "for update;",
    "from public.daily_work_stop_shipment_stops a",
    "for update;",
    "from public.daily_work_stops dws",
    "for update;",
    "from public.shipments s",
    "for update;",
    "from public.shipment_stops st",
    "for update;"
  ]);
});

test("driver stop-skip path takes driver share before plan and physical stop locks", () => {
  const skip = section(
    stopSkipMigration,
    "create or replace function public.skip_daily_work_stop",
    "revoke all on function public.skip_daily_work_stop"
  );
  assertInOrder(skip, [
    "for share;",
    "for update;",
    "from public.daily_work_stops s",
    "for update;"
  ]);
});

test("lock audit records the plan-row serialization boundary and snapshot invalidation inputs", () => {
  assert.match(lockAudit, /record_daily_load_operation/i);
  assert.match(lockAudit, /attach_daily_work_stop_shipment_stops/i);
  assert.match(lockAudit, /detach_daily_work_stop_shipment_stop/i);
  assert.match(lockAudit, /skip_daily_work_stop/i);
  assert.match(lockAudit, /load_revision/i);
  assert.match(lockAudit, /shipment-stop mappings/i);
});


test("task assignment trigger takes driver then vehicle after the task write has begun", () => {
  const assignment = section(
    taskAssignmentMigration,
    "CREATE OR REPLACE FUNCTION private.validate_task_assignment",
    "REVOKE ALL ON FUNCTION private.validate_task_assignment"
  );
  assertInOrder(assignment, [
    "FROM public.drivers",
    "FOR UPDATE;",
    "FROM public.vehicles",
    "FOR UPDATE;"
  ]);
});

test("audit records the Test-schema open-shipment trigger conflict with daily task promotion", () => {
  const start = section(
    dailyRouteMigration,
    "create or replace function public.start_daily_work_plan_trip",
    "revoke all on function public.start_daily_work_plan_trip"
  );
  assert.match(start, /update public\.tasks t set status='in_progress'/i);
  assert.match(lockAudit, /zz_tasks_reject_open_shipment_vehicle/i);
  assert.match(lockAudit, /same active daily plan/i);
  assert.match(lockAudit, /no exemption for the task's own shipment/i);
});

test("daily-plan trip start audit detects its task-row UPDATE after driver, plan and vehicle locks", () => {
  const start = section(
    dailyRouteMigration,
    "create or replace function public.start_daily_work_plan_trip",
    "revoke all on function public.start_daily_work_plan_trip"
  );
  assertInOrder(start, [
    "from public.drivers d",
    "for update;",
    "from public.daily_work_plans p",
    "for update;",
    "from public.vehicles v",
    "for update;",
    "update public.tasks t set status='in_progress'"
  ]);
  assert.match(lockAudit, /concrete lock-order inversion/i);
  assert.match(lockAudit, /PostgreSQL acquires a row lock for each task updated/i);
  assert.match(lockAudit, /Candidate remediation sequence — withdrawn pending global lock-order redesign/i);
  assert.match(lockAudit, /Do not implement the earlier pre-lock proposal/i);
});

test("task assignment and daily-plan start source expose the task-driver-vehicle lock inversion", () => {
  const assignment = section(
    taskAssignmentMigration,
    "CREATE OR REPLACE FUNCTION private.validate_task_assignment",
    "REVOKE ALL ON FUNCTION private.validate_task_assignment"
  );
  const start = section(
    dailyRouteMigration,
    "create or replace function public.start_daily_work_plan_trip",
    "revoke all on function public.start_daily_work_plan_trip"
  );
  assertInOrder(assignment, [
    "FROM public.drivers",
    "FOR UPDATE;",
    "FROM public.vehicles",
    "FOR UPDATE;"
  ]);
  assertInOrder(start, [
    "FROM public.drivers d",
    "FOR UPDATE;",
    "FROM public.daily_work_plans p",
    "FOR UPDATE;",
    "FROM public.vehicles v",
    "FOR UPDATE;",
    "UPDATE public.tasks t SET status='in_progress'"
  ]);
  assert.match(lockAudit, /assignment is task -> driver -> vehicle/i);
  assert.match(lockAudit, /daily-plan start is driver -> plan -> vehicle -> task UPDATE/i);
});

test("multi-task attach lock order warning matches caller-ordered task iteration", () => {
  const attach = section(
    dailyRouteMigration,
    "create or replace function public.attach_daily_work_plan_tasks",
    "revoke all on function public.attach_daily_work_plan_tasks"
  );
  assert.match(attach, /foreach v_task_id in array p_task_ids/i);
  assert.match(lockAudit, /caller-provided array order/i);
  assert.match(lockAudit, /canonicalize task IDs/i);
});


test("audit captures the three-transaction daily-start, task-assignment and task-attachment cycle", () => {
  const attach = section(
    dailyRouteMigration,
    "create or replace function public.attach_daily_work_plan_tasks",
    "revoke all on function public.attach_daily_work_plan_tasks"
  );
  const assignment = section(
    taskAssignmentMigration,
    "CREATE OR REPLACE FUNCTION private.validate_task_assignment",
    "REVOKE ALL ON FUNCTION private.validate_task_assignment"
  );
  const start = section(
    dailyRouteMigration,
    "create or replace function public.start_daily_work_plan_trip",
    "revoke all on function public.start_daily_work_plan_trip"
  );

  assertInOrder(attach, [
    "from public.daily_work_plans p",
    "for update;",
    "foreach v_task_id in array p_task_ids",
    "from public.tasks t",
    "for update;"
  ]);
  assertInOrder(assignment, [
    "FROM public.drivers",
    "FOR UPDATE;",
    "FROM public.vehicles",
    "FOR UPDATE;"
  ]);
  assertInOrder(start, [
    "FROM public.drivers d",
    "FOR UPDATE;",
    "FROM public.daily_work_plans p",
    "FOR UPDATE;",
    "FROM public.vehicles v",
    "FOR UPDATE;",
    "UPDATE public.tasks t SET status='in_progress'"
  ]);
  assert.match(lockAudit, /three-transaction daily-start deadlock cycle/i);
  assert.match(lockAudit, /T1 holds the driver and waits for the plan held by T3/i);
  assert.match(lockAudit, /T3 holds the plan and waits for a task row held by T2/i);
  assert.match(lockAudit, /T2 holds that task row and waits for the driver held by T1/i);
});

test("ordinary task trip start preserves task -> driver -> vehicle lock order", () => {
  const start = section(
    tripLifecycleMigration,
    "CREATE OR REPLACE FUNCTION public.start_trip_with_inspection",
    "CREATE OR REPLACE FUNCTION public.finish_trip"
  );
  assertInOrder(start, [
    "FROM public.tasks",
    "FOR UPDATE;",
    "FROM public.drivers",
    "FOR UPDATE;",
    "FROM public.vehicles",
    "FOR UPDATE;"
  ]);
  assert.match(start, /UPDATE public\.vehicles SET status = 'on_trip'/i);
  assert.match(start, /INSERT INTO public\.trips/i);
  assert.match(start, /UPDATE public\.tasks SET status = 'in_progress'/i);
});


test("standalone task start is blocked for tasks reserved by planned or active daily plans", () => {
  assert.match(standaloneTaskPlanGuardMigration, /start_trip_with_inspection\\(uuid,uuid,uuid,uuid,text,text,jsonb\\)/);
  assert.match(standaloneTaskPlanGuardMigration, /public\\.daily_work_plan_tasks/);
  assert.match(standaloneTaskPlanGuardMigration, /p\\.status IN \\('planned', 'active'\\)/);
  assert.match(standaloneTaskPlanGuardMigration, /יש להתחיל את הנסיעה דרך קו החלוקה/);
  assert.match(standaloneTaskPlanGuardMigration, /position\\(v_old_match IN v_definition\\) = 0/);
  assert.match(standaloneTaskPlanGuardMigration, /length\\(v_definition\\) - length\\(replace\\(v_definition, v_old_match, ''\\)\\) <> length\\(v_old_match\\)/);
  assert.match(standaloneTaskPlanGuardMigration, /position\\('daily_work_plan_tasks' IN lower\\(v_definition\\)\\) > 0/);
  const guardBody = standaloneTaskPlanGuardMigration.slice(
    standaloneTaskPlanGuardMigration.indexOf("IF EXISTS ("),
    standaloneTaskPlanGuardMigration.indexOf("END IF;", standaloneTaskPlanGuardMigration.indexOf("IF EXISTS ("))
  );
  assert.doesNotMatch(guardBody, /FOR UPDATE|FOR SHARE/i);
  assert.match(lockAudit, /Ordinary task-start bypass of active daily-plan controls/i);
});
