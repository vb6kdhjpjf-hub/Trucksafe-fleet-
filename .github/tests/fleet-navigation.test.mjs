import assert from "node:assert/strict";
import test from "node:test";
import { readFile } from "node:fs/promises";

const page = await readFile(new URL("../../app/page.js", import.meta.url), "utf8");
const ownerStart = page.indexOf('aria-label="ניווט ראשי"');
const driverStart = page.indexOf('aria-label="ניווט נהג"');
const logoutStart = page.indexOf('<button className="logout-btn"', ownerStart);
assert.ok(ownerStart >= 0 && driverStart > ownerStart && logoutStart > driverStart,
  "role-specific navigation blocks must exist before the logout action");
const ownerNav = page.slice(ownerStart, driverStart);
const driverNav = page.slice(driverStart, logoutStart);

test("owner navigation exposes five grouped destinations, not a flat link list", () => {
  assert.equal((ownerNav.match(/className="fleet-nav-group"/g) || []).length, 5);
  for (const label of ["בית", "עבודה", "צי", "כסף", "תובנות"]) {
    assert.ok(ownerNav.includes("<summary>" + label + "</summary>"), "missing owner group: " + label);
  }
});

test("driver navigation exposes only three task-oriented groups", () => {
  assert.equal((driverNav.match(/className="fleet-nav-group"/g) || []).length, 3);
  for (const label of ["המשימה שלי", "בדיקה ודיווח", "עזרה"]) {
    assert.ok(driverNav.includes("<summary>" + label + "</summary>"), "missing driver group: " + label);
  }
});

test("advanced fleet administration and routing links are not exposed in driver navigation", () => {
  for (const route of ["/imports", "/drivers", "/maintenance", "/special-equipment",
    "/routing", "/road-restrictions", "/daily-report", "/reports"]) {
    assert.ok(!driverNav.includes('href="' + route + '"'), "driver navigation must not expose " + route);
  }
});

test("owner-only routing and import links remain explicitly role-gated", () => {
  assert.match(ownerNav, /\["owner","fleet_manager"\]\.includes\(fleet\.role\)[\s\S]*?href="\/routing"/);
  assert.match(ownerNav, /\["owner","fleet_manager"\]\.includes\(fleet\.role\)[\s\S]*?href="\/imports"/);
});

test("existing operational route URLs remain reachable through grouped navigation", () => {
  for (const route of ["/daily-work", "/tasks", "/shipments", "/map", "/incidents",
    "/drivers", "/maintenance", "/special-equipment", "/daily-report", "/history", "/reports"]) {
    assert.ok(ownerNav.includes('href="' + route + '"'), "missing existing route " + route);
  }
});
