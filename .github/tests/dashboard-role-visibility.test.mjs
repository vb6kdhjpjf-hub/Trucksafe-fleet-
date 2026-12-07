import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";

test("dashboard only exposes vehicle creation controls to fleet owners and managers", async () => {
  const source = await readFile("app/page.js", "utf8");
  assert.match(source, /const canManageFleetVehicles = \["owner","fleet_manager"\]\.includes\(fleet\?\.role\)/);
  assert.match(source, /\{canManageFleetVehicles&&<button className="primary-btn" onClick=\{\(\)=>setShowVehicle\(!showVehicle\)\}>/);
  assert.match(source, /\{showVehicle&&canManageFleetVehicles&&<form className="vehicle-form" onSubmit=\{addVehicle\}>/);
  assert.match(source, /if\(!fleet\?\.id\|\|!isSupportedFleetRole\(fleet\.role\)\|\|!\["owner","fleet_manager"\]\.includes\(fleet\.role\)\)/);
});
