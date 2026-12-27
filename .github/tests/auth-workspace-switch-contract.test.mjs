import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";

const files = {
  customers: "app/customers/page.js",
  priceLists: "app/price-lists/page.js",
  tripCosts: "app/trip-costs/page.js",
  vehicleUsage: "app/vehicle-usage/page.js",
  workOrders: "app/work-orders/page.js",
  fuel: "app/fuel/page.js",
  dailyWork: "app/daily-work/page.js"
};
const source = Object.fromEntries(Object.entries(files).map(([key,path]) => [
  key, readFileSync(new URL("../../" + path, import.meta.url), "utf8")
]));

test("tenant-specific operational pages reset their visible data on account changes", () => {
  for (const key of Object.keys(source)) {
    assert.match(source[key], /(?:session\.user\.id|nextUserId)\s*!==\s*authUserIdRef\.current/);
    assert.match(source[key], /window\.location\.(?:replace\("\/"\)|reload\(\))/);
  }
  assert.match(source.customers, /setCustomers\(\[\]\);setSites\(\[\]\)/);
  assert.match(source.priceLists, /setCustomers\(\[\]\);setItems\(\[\]\);setLists\(\[\]\);setEntries\(\[\]\)/);
  assert.match(source.tripCosts, /setTrips\(\[\]\);setEntries\(\[\]\);setAllocations\(\[\]\);setCustomers\(\[\]\)/);
  assert.match(source.vehicleUsage, /setVehicles\(\[\]\);setRows\(\[\]\);setCosts\(\[\]\)/);
  assert.match(source.workOrders, /setCustomers\(\[\]\);setOrders\(\[\]\);setLines\(\[\]\);setAllocations\(\[\]\);setShipments\(\[\]\)/);
  assert.match(source.fuel, /setVehicles\(\[\]\);setDrivers\(\[\]\);setRows\(\[\]\);setFuelEfficiency\(\[\]\)/);
});

test("tenant switch invalidates stale price-list requests and actions", () => {
  assert.match(source.priceLists, /authGeneration===authGenerationRef\.current&&userId===authUserIdRef\.current/);
  assert.match(source.priceLists, /if\(!isCurrent\(\)\)return/);
});

test("daily-work plan loads are invalidated when a newer request or account switch occurs",()=>{
  assert.match(source.dailyWork,/loadRequestGenerationRef\s*=\s*useRef\(0\)/);
  assert.match(source.dailyWork,/requestGeneration=\+\+loadRequestGenerationRef\.current/);
  assert.match(source.dailyWork,/authGeneration===authGenerationRef\.current&&requestGeneration===loadRequestGenerationRef\.current/);
  assert.match(source.dailyWork,/loadRequestGenerationRef\.current\s*\+=\s*1/);
});
