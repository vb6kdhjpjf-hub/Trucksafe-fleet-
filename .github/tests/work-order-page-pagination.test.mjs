import test from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";

const root = new URL("../../", import.meta.url);

test("work order datasets use bounded pagination with explicit overflow and timeout handling", async () => {
  const source = await readFile(new URL("app/work-orders/page.js", root), "utf8");
  assert.match(source, /async function loadAllRows\(buildQuery,message\)/);
  assert.match(source, /const pageSize=500,maxRows=10000/);
  assert.match(source, /buildQuery\(\)\.range\(offset,offset\+pageSize-1\)/);
  assert.match(source, /buildQuery\(\)\.range\(maxRows,maxRows\)/);
  assert.match(source, /לא הוצגה רשימה חלקית/);
  assert.match(source, /60000,"טעינת הזמנות העבודה ארכה יותר מדי/);
  for (const table of ["customers", "work_orders", "shipments", "work_order_lines", "work_order_line_allocations", "shipment_lines"]) {
    assert.match(source, new RegExp('loadAllRows\\(\\(\\)=>supabase\\.from\\("' + table + '"\\)'));
  }
});

test("work order and shipment child queries are fleet-scoped and deterministically ordered", async () => {
  const source = await readFile(new URL("app/work-orders/page.js", root), "utf8");
  assert.match(source, /from\("work_orders"\).*\.eq\("fleet_id",fleetId\).*\.order\("created_at",\{ascending:false\}\)\.order\("id"\)/);
  assert.match(source, /from\("shipments"\).*\.eq\("fleet_id",fleetId\).*\.order\("scheduled_at"\)\.order\("id"\)/);
  assert.match(source, /from\("work_order_lines"\).*\.eq\("fleet_id",fleetId\).*\.order\("work_order_id"\)\.order\("line_no"\)\.order\("id"\)/);
  assert.match(source, /from\("work_order_line_allocations"\).*\.eq\("fleet_id",fleetId\).*\.order\("created_at",\{ascending:false\}\)\.order\("id"\)/);
  assert.match(source, /from\("shipment_lines"\).*\.eq\("fleet_id",fleetId\).*\.order\("shipment_id"\)\.order\("id"\)/);
  assert.doesNotMatch(source, /\.limit\(1000\)/);
  assert.doesNotMatch(source, /\.in\("work_order_id",orderIds\)/);
  assert.ok(source.includes("const [visibleOrderCount,setVisibleOrderCount]=useState(100)"));
  assert.ok(source.includes("const visibleOrders=orders.slice(0,visibleOrderCount)"));
  assert.ok(source.includes("visibleOrders.map(order"));
  assert.ok(source.includes("setVisibleOrderCount(count=>Math.min(count+100,orders.length))"));
  assert.ok(!source.includes("orders.map(order"));
  assert.doesNotMatch(source, /orders\.map\(order/);
});
