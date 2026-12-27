import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const customerPage = readFileSync(new URL("../../app/customers/page.js", import.meta.url), "utf8");
const shipmentPage = readFileSync(new URL("../../app/shipments/page.js", import.meta.url), "utf8");
const dashboard = readFileSync(new URL("../../app/page.js", import.meta.url), "utf8");

test("customer workspace authenticates fleet membership and limits commercial master visibility by role", () => {
  assert.match(customerPage,/resolveFleetWorkspace\(supabase,session\.user\.id\)/);
  assert.match(customerPage,/const viewRoles = \["owner","fleet_manager","dispatcher"\]/);
  assert.match(customerPage,/const managerRoles = \["owner","fleet_manager","dispatcher"\]/);
  assert.match(customerPage,/supabase\.from\("customers"\)[\s\S]*?eq\("fleet_id",fleetId\)[\s\S]*?eq\("status","active"\)/);
  assert.match(customerPage,/supabase\.from\("customer_sites"\)[\s\S]*?eq\("fleet_id",fleetId\)[\s\S]*?eq\("is_active",true\)/);
  assert.match(customerPage,/supabase\.rpc\("create_customer"/);
  assert.match(customerPage,/p_customer_code:customerForm\.customer_code/);
  assert.match(customerPage,/supabase\.rpc\("create_customer_site"/);
  assert.doesNotMatch(customerPage,/from\("customers"\)\.(?:insert|update|delete)/);
  assert.doesNotMatch(customerPage,/from\("customer_sites"\)\.(?:insert|update|delete)/);
});

test("new shipments require a selected customer and use the customer-aware idempotent RPC", () => {
  assert.match(shipmentPage,/select\("id,display_name"\)[\s\S]*?eq\("status","active"\)/);
  assert.match(shipmentPage,/form\.customer_id/);
  assert.match(shipmentPage,/p_customer_id:form\.customer_id/);
  assert.match(shipmentPage,/rpc\("create_shipment_for_customer"/);
  assert.doesNotMatch(shipmentPage,/rpc\("create_shipment",/);
  assert.match(shipmentPage,/createRequestStorageKey\("create_shipment_for_customer"/);
});

test("customer navigation is visible only to authorized commercial roles", () => {
  assert.match(dashboard,/\["owner","fleet_manager","dispatcher"\]\.includes\(fleet\.role\)&&<>[\s\S]*?<a href="\/customers">/);
});

test("customer workspace clears tenant data and ignores stale responses after account switches",()=>{
  assert.match(customerPage,/authGenerationRef\s*=\s*useRef\(0\)/);
  assert.match(customerPage,/loadGenerationRef\s*=\s*useRef\(0\)/);
  assert.match(customerPage,/onAuthStateChange/);
  assert.match(customerPage,/clearPrivateState/);
  assert.match(customerPage,/if\(!isCurrent\(\)\)return/);
});

test("customer create and site workflows guard stale account requests",()=>{
  assert.match(customerPage,/savingRef\s*=\s*useRef\(false\)/);
  assert.match(customerPage,/captureAuthContext|authGenerationRef/);
  assert.match(customerPage,/if\(!isCurrent\(\)\)return/);
});
