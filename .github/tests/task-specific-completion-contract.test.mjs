import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";

const migration = readFileSync(new URL("../../supabase/migrations/20261227101606_link_task_shipments_and_guard_trip_completion.sql", import.meta.url), "utf8");
const shipmentPage = readFileSync(new URL("../../app/shipments/page.js", import.meta.url), "utf8");
const taskPage = readFileSync(new URL("../../app/tasks/page.js", import.meta.url), "utf8");

test("shipment creation can atomically associate an eligible task without replacing legacy idempotency", () => {
  assert.ok(migration.includes("create or replace function public.create_shipment_for_customer("));
  assert.ok(migration.includes("p_task_id uuid"));
  assert.ok(migration.includes("return public.create_shipment_for_customer("));
  assert.ok(migration.includes("p_idempotency_key"));
  assert.ok(migration.includes("if v_task.status<>'assigned' and not exists"));
  assert.ok(migration.includes("s.id=v_shipment_id and s.task_id=p_task_id"));
  assert.ok(migration.includes("foreign key (fleet_id,task_id)"));
  assert.ok(migration.includes("references public.tasks(fleet_id,id)"));
  assert.ok(migration.includes("for update"));
  assert.ok(shipmentPage.includes("p_task_id:form.task_id||null"));
  assert.ok(shipmentPage.includes("קישור למשימה"));
});

test("task-linked delivery stops use explicit stop types; pickup remains fail-closed until its document exists", () => {
  assert.ok(shipmentPage.includes('stop_type:"delivery"'));
  assert.ok(migration.includes("v_task.task_type not in ('cargo_delivery','multi_stop_delivery')"));
  assert.ok(migration.includes("v_expected_stop_type := 'delivery'"));
});

test("driver UI prevents starting unsupported tasks or deliveries without linked shipments", () => {
  assert.ok(taskPage.includes('if (!["general_transport","cargo_delivery","multi_stop_delivery"].includes(task.task_type))'));
  assert.ok(taskPage.includes('if (!linkedShipments?.length)'));
  assert.ok(taskPage.includes('new Set(linkedShipments.map(shipment => shipment.customer_id)).size < 2'));
  assert.ok(taskPage.includes('shipment_stops'));
  assert.ok(taskPage.includes("תהליך ההשלמה לסוג משימה זה עדיין אינו פעיל"));
  assert.ok(taskPage.includes('disabled={busy||!["general_transport","cargo_delivery","multi_stop_delivery"].includes(task.task_type||"general_transport")}'));

  assert.ok(shipmentPage.includes('tasks.filter(t=>t.status==="assigned"&&["cargo_delivery","multi_stop_delivery"].includes(t.task_type)'));
});

test("delivery trips cannot start before shipment links and assignment evidence exist", () => {
  assert.ok(migration.includes("יש ליצור ולקשר משלוח למשימת ההובלה לפני פתיחת הנסיעה"));
  assert.ok(migration.includes("v_vehicle.registration_verification_status IS DISTINCT FROM 'verified'"));
  assert.ok(migration.includes("vehicle-registrations"));
  assert.ok(migration.includes("v_task.task_type IN ('cargo_delivery','multi_stop_delivery')"));
  assert.ok(migration.includes("חלוקה למספר לקוחות מחייבת משלוחים לשני לקוחות שונים לפחות לפני היציאה"));
});

test("finish_trip preserves authorization and locks, and refuses incomplete delivery evidence", () => {
  assert.ok(migration.includes("private.is_fleet_member(p_fleet_id)"));
  assert.ok(migration.includes("private.has_fleet_role(p_fleet_id,array['owner','fleet_manager','dispatcher']"));
  assert.ok(migration.includes("perform 1 from public.shipments s"));
  assert.ok(migration.includes("for update of st"));
  assert.ok(migration.includes("for update"));
  assert.ok(migration.includes("public.delivery_proofs"));
  assert.ok(migration.includes("public.delivery_notes"));
  assert.ok(migration.includes("st.status not in ('completed','partially_completed')"));
  assert.ok(migration.includes("s.status not in ('delivered','partially_delivered')"));
  assert.ok(migration.includes("or s.customer_id is null"));
  assert.ok(migration.includes("תהליך ההשלמה לסוג משימה זה עדיין אינו פעיל"));
  assert.ok(taskPage.includes('rpc("finish_trip"'));
});

test("general transport remains compatible and daily work plan completion remains intact", () => {
  assert.ok(migration.includes("v_task_type is distinct from 'general_transport'"));
  assert.ok(migration.includes("update public.daily_work_plans set status='completed'"));
  assert.ok(migration.includes("update public.tasks set status='completed'"));
});
