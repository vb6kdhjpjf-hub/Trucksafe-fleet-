import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";

const migration = readFileSync(new URL("../../supabase/migrations/20261227120431_add_multi_task_daily_route.sql", import.meta.url), "utf8");
const dailyWorkPage = readFileSync(new URL("../../app/daily-work/page.js", import.meta.url), "utf8");
const tasksPage = readFileSync(new URL("../../app/tasks/page.js", import.meta.url), "utf8");

const shipmentsPage = readFileSync(new URL("../../app/shipments/page.js", import.meta.url), "utf8");

test("route-task membership is explicit, fleet-scoped, unique, and read through RLS", () => {
  assert.ok(migration.includes("create table if not exists public.daily_work_plan_tasks"));
  assert.ok(migration.includes("foreign key(fleet_id,plan_id)"));
  assert.ok(migration.includes("foreign key(fleet_id,task_id)"));
  assert.ok(migration.includes("unique(fleet_id,plan_id,task_id)"));
  assert.ok(migration.includes("alter table public.daily_work_plan_tasks enable row level security"));
  assert.ok(migration.includes("revoke all on public.daily_work_plan_tasks from anon,authenticated"));
  assert.ok(migration.includes("grant select on public.daily_work_plan_tasks to authenticated"));
  assert.ok(migration.includes("d.user_id=(select auth.uid())"));
});

test("dispatcher attachment validates task, shipment, assignment, and physical-stop membership", () => {
  assert.ok(migration.includes("function public.attach_daily_work_plan_tasks"));
  assert.ok(migration.includes("Only an authorized dispatcher may add tasks to a daily route"));
  assert.ok(migration.includes("v_plan.status<>'planned'"));
  assert.ok(migration.includes("cardinality(p_task_ids) not between 1 and 30"));
  assert.ok(migration.includes("v_task.task_type not in ('cargo_delivery','multi_stop_delivery')"));
  assert.ok(migration.includes("v_task.assigned_driver_id is distinct from v_plan.driver_id"));
  assert.ok(migration.includes("v_task.assigned_vehicle_id is distinct from v_plan.vehicle_id"));
  assert.ok(migration.includes("Attach every customer delivery stop to a physical stop on this route before adding the task"));
  assert.ok(migration.includes("p_task_ids uuid[]"));
  assert.ok(dailyWorkPage.includes('rpc("attach_daily_work_plan_tasks"'));
  assert.ok(dailyWorkPage.includes("daily_work_plan_tasks"));
});

test("route activation and start permit only explicitly attached tasks", () => {
  assert.ok(migration.includes("private.reject_daily_plan_if_other_work_active"));
  assert.ok(migration.includes("not exists (\n        select 1 from public.daily_work_plan_tasks rpt"));
  assert.ok(migration.includes("Cannot activate daily work plan while the driver or vehicle has unrelated assigned or in-progress work"));
  assert.ok(migration.includes("update public.tasks t set status='in_progress'"));
  assert.ok(migration.includes("from public.daily_work_plan_tasks rpt"));
});

test("route completion validates every linked delivery and every physical stop before atomic closure", () => {
  assert.ok(migration.includes("join public.daily_work_plan_tasks rpt on rpt.fleet_id=s.fleet_id and rpt.task_id=s.task_id"));
  assert.ok(migration.includes("public.delivery_proofs"));
  assert.ok(migration.includes("public.delivery_notes"));
  assert.ok(migration.includes("not exists (\n                select 1 from public.daily_work_stop_shipment_stops"));
  assert.ok(migration.includes("dws.status not in ('completed','skipped')"));
  assert.ok(migration.includes("nullif(btrim(dws.skipped_reason),'') is null"));
  assert.ok(migration.includes("update public.tasks t set status='completed'"));
  assert.ok(migration.includes("update public.daily_work_plans set status='completed'"));
});

test("active trip UI displays the route's attached tasks and their live task status", () => {
  assert.ok(tasksPage.includes('supabase.from("daily_work_plan_tasks").select("id,plan_id,task_id")'));
  assert.ok(tasksPage.includes("routeTasks.filter(link => link.plan_id === trip.daily_work_plan_id)"));
  assert.ok(tasksPage.includes("labels[task.status] || task.status"));
  assert.ok(tasksPage.includes("setRouteTasks(routeTaskResult.data || [])"));
  assert.ok(tasksPage.includes("setRouteTasks([])"));
});

test("driver can open the exact customer shipment from an active multi-task route", () => {
  assert.ok(tasksPage.includes('supabase.from("shipments")'));
  assert.ok(tasksPage.includes('.select("id,task_id,customer_name,delivery_reference,status,assigned_driver_id,assigned_vehicle_id")'));
  assert.ok(tasksPage.includes("routeShipments.filter(shipment => shipment.task_id === task.id)"));
  assert.ok(tasksPage.includes('href={"/shipments#shipment-" + shipment.id}'));
  assert.ok(tasksPage.includes("activeRouteTaskIds = [...new Set("));
  assert.ok(tasksPage.includes('.in("task_id", activeRouteTaskIds)'));
  assert.ok(tasksPage.includes("setRouteShipments(routeShipmentRows || [])"));
  assert.ok(tasksPage.includes("setRouteShipments([])"));
  assert.ok(shipmentsPage.includes('id={"shipment-" + shipment.id}'));
  assert.ok(shipmentsPage.includes("<DeliveryProofPanel"));
});


test("active route driver view presents ordered physical stops and focuses the next pending stop", () => {
  assert.ok(tasksPage.includes('supabase.from("daily_work_stops")'));
  assert.ok(tasksPage.includes('.in("plan_id", [...activePlanIds]).order("sequence_no")'));
  assert.ok(tasksPage.includes('stop.status === "pending"'));
  assert.ok(tasksPage.includes('className="task-route-next-stop"'));
  assert.ok(tasksPage.includes('a.sequence_no - b.sequence_no'));
  assert.ok(tasksPage.includes('setRouteStops([])'));
});

test("driver next-stop action opens the exact existing load-ledger stop workflow", () => {
  assert.ok(tasksPage.includes('href={"/daily-work#daily-stop-" + stop.id}'));
  assert.ok(tasksPage.includes('className="task-route-stop-action"'));
  assert.ok(dailyWorkPage.includes('id={"daily-stop-" + stop.id}'));
  assert.ok(dailyWorkPage.includes('onClick={() => completeStop(plan, stop)}'));
  assert.ok(dailyWorkPage.includes('record_daily_load_operation'));
});


test("dispatcher can explicitly multi-select eligible customer shipment stops for one physical route stop", () => {
  assert.ok(dailyWorkPage.includes("selectedShipmentStopIdsByDailyStop"));
  assert.ok(dailyWorkPage.includes("function attachSelectedShipmentStops(plan, dailyStop)"));
  assert.ok(dailyWorkPage.includes("const selected = candidates.filter(candidate => selectedIds.includes(candidate.id))"));
  assert.ok(dailyWorkPage.includes("p_assignments: selected.map(candidate => ({"));
  assert.ok(dailyWorkPage.includes("selected.length > 60"));
  assert.ok(dailyWorkPage.includes("שיוך הבחירות ("));
  assert.ok(dailyWorkPage.includes('type="checkbox"'));
  assert.ok(dailyWorkPage.includes("selectedIds.includes(candidate.id)"));
  assert.ok(dailyWorkPage.includes("attachAllMatchingShipmentStops"));
});
