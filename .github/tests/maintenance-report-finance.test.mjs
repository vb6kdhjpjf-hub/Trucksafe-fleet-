import assert from "node:assert/strict";
import test from "node:test";
import { buildMaintenanceCostReportRows } from "../../lib/maintenance-report-finance.mjs";

const maintenance = (id, overrides = {}) => ({
  id, vehicle_id: "vehicle-1", maintenance_type: "טיפול תקופתי",
  completed_at: "2026-12-10", scheduled_at: "2026-12-09", status: "completed",
  ...overrides
});
const financial = (id, overrides = {}) => ({
  id: "financial-" + id, maintenance_record_id: id, vehicle_id: "vehicle-1",
  cost_kind: "actual_service", amount: "125.50", currency_code: "ILS", status: "active",
  maintenance_records: maintenance(id), ...overrides
});

test("report totals only active actual service and direct repair costs", () => {
  const rows = [
    financial("m1"),
    financial("m1", { id: "financial-repair", cost_kind: "direct_repair", amount: "20.25" }),
    financial("m2", { cost_kind: "planned_service" }),
    financial("m3", { status: "voided" }),
    financial("m4", { cost_kind: "historical_unclassified" })
  ];
  const result = buildMaintenanceCostReportRows(rows);
  assert.equal(result.length, 1);
  assert.equal(result[0].id, "m1");
  assert.equal(result[0].cost, 145.75);
  assert.equal(result[0].financial_count, 2);
  const fractional = buildMaintenanceCostReportRows([financial("fractional", { amount: "0.29" })]);
  assert.equal(fractional[0].cost, 0.29);
});

test("report excludes completed expenses outside the requested period", () => {
  const result = buildMaintenanceCostReportRows([
    financial("old", { maintenance_records: maintenance("old", { completed_at: "2025-12-01" }) }),
    financial("new")
  ], { sinceDate: "2026-01-01" });
  assert.deepEqual(result.map(row => row.id), ["new"]);
});

test("report refuses mixed currency, invalid amount and mismatched vehicle or maintenance links", () => {
  assert.throws(() => buildMaintenanceCostReportRows([financial("m1", { currency_code: "USD" })]), /שקלים בלבד/);
  assert.throws(() => buildMaintenanceCostReportRows([financial("m1", { amount: "0" })]), /סכום לא תקין/);
  assert.throws(() => buildMaintenanceCostReportRows([financial("m1", { vehicle_id: "vehicle-2" })]), /אינו תואם/);
  assert.throws(() => buildMaintenanceCostReportRows([financial("m1", { maintenance_records: maintenance("m1", { status: "scheduled" }) })]), /טיפול שהושלם/);
});
