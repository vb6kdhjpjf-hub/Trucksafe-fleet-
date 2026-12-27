import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const customerPage = readFileSync(new URL("../../app/customers/page.js", import.meta.url), "utf8");
const shipmentPage = readFileSync(new URL("../../app/shipments/page.js", import.meta.url), "utf8");
const dashboard = readFileSync(new URL("../../app/page.js", import.meta.url), "utf8");
const customerIdempotencyMigration = readFileSync(new URL("../../supabase/migrations/20261227090101_customer_write_idempotency.sql", import.meta.url), "utf8");

test("customer workspace authenticates fleet membership and limits commercial master visibility by role", () => {
  assert.match(customerPage,/resolveFleetWorkspace\(supabase,session\.user\.id\)/);
  assert.match(customerPage,/const viewRoles = \["owner","fleet_manager","dispatcher"\]/);
  assert.match(customerPage,/const managerRoles = \["owner","fleet_manager","dispatcher"\]/);
  assert.match(customerPage,/supabase\.from\("customers"\)[\s\S]*?eq\("fleet_id",fleetId\)[\s\S]*?eq\("status","active"\)/);
  assert.match(customerPage,/supabase\.from\("customer_sites"\)[\s\S]*?eq\("fleet_id",fleetId\)[\s\S]*?eq\("is_active",true\)/);
  assert.match(customerPage,/supabase\.rpc\("create_customer_idempotent"/);
  assert.match(customerPage,/p_customer_code:customerForm\.customer_code/);
  assert.match(customerPage,/supabase\.rpc\("create_customer_site_idempotent"/);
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

test("customer and site creation use stable server-side idempotency keys",()=>{
  assert.match(customerPage,/create_customer_idempotent/);
  assert.match(customerPage,/create_customer_site_idempotent/);
  assert.match(customerPage,/customerRequestRef\s*=\s*useRef\(null\)/);
  assert.match(customerPage,/siteRequestRef\s*=\s*useRef\(null\)/);
  assert.match(customerPage,/customerRequestRef\.current\.payload!==requestPayload/);
  assert.match(customerPage,/siteRequestRef\.current\.payload!==requestPayload/);
  assert.match(customerPage,/p_request_id:customerRequestRef\.current\.id/);
  assert.match(customerPage,/p_request_id:siteRequestRef\.current\.id/);
});
test("customer master authentication, workspace and list loads are bounded",()=>{
  assert.match(customerPage,/function withTimeout\(promise,ms,message\)/);
  assert.match(customerPage,/supabase\.auth\.getSession\(\),10000/);
  assert.match(customerPage,/resolveFleetWorkspace\(supabase,session\.user\.id\),12000/);
  assert.match(customerPage,/טעינת מאגר הלקוחות ואתרי האספקה ארכה יותר מדי/);
});
test("committed customer and site writes are not reported as failed when refresh fails",()=>{
  assert.match(customerPage,/הלקוח נשמר, אך הרשימה לא התרעננה/);
  assert.match(customerPage,/אתר האספקה נשמר, אך הרשימה לא התרעננה/);
  assert.match(customerPage,/מזהה הבקשה נשמר כדי למנוע כפילות/);
});

test("shipment workspace and core lists use bounded waits",()=>{
  assert.match(shipmentPage,/function withTimeout\(promise,ms,message\)/);
  assert.match(shipmentPage,/resolveFleetWorkspace\(supabase,currentUser\.id\),12000/);
  assert.match(shipmentPage,/טעינת נתוני המשלוחים ארכה יותר מדי/);
  assert.match(shipmentPage,/supabase\.auth\.getSession\(\),10000/);
  assert.match(shipmentPage,/יצירת המשלוח ארכה יותר מדי/);
  assert.match(shipmentPage,/המשלוח נשמר, אך הרשימה לא התרעננה/);
});

test("customer idempotency migration prevents bypass through legacy direct RPCs",()=>{
  assert.match(customerIdempotencyMigration,/create table if not exists private\.customer_write_idempotency/);
  assert.match(customerIdempotencyMigration,/create or replace function public\.create_customer_idempotent/);
  assert.match(customerIdempotencyMigration,/create or replace function public\.create_customer_site_idempotent/);
  assert.match(customerIdempotencyMigration,/v_existing\.actor_id is distinct from v_actor or v_existing\.payload_hash is distinct from v_hash/);
  assert.match(customerIdempotencyMigration,/revoke all on function public\.create_customer\(uuid,text,text,text,text,text,text,text\) from public,anon,authenticated/);
  assert.match(customerIdempotencyMigration,/revoke all on function public\.create_customer_site\(uuid,uuid,text,text,text,text,text,text,text\) from public,anon,authenticated/);
  assert.match(customerIdempotencyMigration,/grant execute on function public\.create_customer_idempotent/);
  assert.match(customerIdempotencyMigration,/grant execute on function public\.create_customer_site_idempotent/);
});

test("enterprise customer and delivery-site catalogues paginate fully and fail closed at the safety cap",()=>{
  assert.match(customerPage,/async function loadAllRows\(buildQuery,\{pageSize=500,maxRows=10000/);
  assert.match(customerPage,/\.range\(offset,offset\+pageSize-1\)/);
  assert.match(customerPage,/if\(page\.length<pageSize\)return rows/);
  assert.match(customerPage,/המאגר חרג ממגבלת הטעינה הבטוחה; לא הוצגה רשימה חלקית/);
  assert.match(customerPage,/\.order\("display_name"\)\.order\("id"\)/);
  assert.match(customerPage,/\.order\("site_name"\)\.order\("id"\)/);
});

test("customer and delivery-site editing uses audited role-restricted RPCs only",()=>{
  assert.match(customerPage,/const masterDataRoles = \["owner","fleet_manager"\]/);
  assert.match(customerPage,/const canEditMasterData = masterDataRoles\.includes\(fleet\?\.role\)/);
  assert.match(customerPage,/rpc\("update_customer",\{[\s\S]*?p_fleet_id:fleet\.id[\s\S]*?p_customer_id:editingCustomerId/);
  assert.match(customerPage,/rpc\("update_customer_site",\{[\s\S]*?p_customer_id:selectedCustomer\.id[\s\S]*?p_site_id:editingSiteId/);
  assert.match(customerPage,/beginEditCustomer\(customer\)/);
  assert.match(customerPage,/beginEditSite\(site\)/);
  assert.doesNotMatch(customerPage,/from\("customers"\)\.(?:insert|update|delete)/);
  assert.doesNotMatch(customerPage,/from\("customer_sites"\)\.(?:insert|update|delete)/);
});
test("customer and site archiving is confirmed, audited through RPCs, and preserves history",()=>{
  assert.match(customerPage,/window\.confirm\("לארכב את "\+customer\.display_name/);
  assert.match(customerPage,/rpc\("archive_customer",\{p_fleet_id:fleet\.id,p_customer_id:customer\.id\}\)/);
  assert.match(customerPage,/window\.confirm\("לארכב את אתר האספקה "\+site\.site_name/);
  assert.match(customerPage,/rpc\("archive_customer_site",\{p_fleet_id:fleet\.id,p_customer_id:site\.customer_id,p_site_id:site\.id\}\)/);
  assert.match(customerPage,/היסטוריית המשלוחים תישמר/);
  assert.match(customerPage,/canEditMasterData&&/);
});
test("customer edit and site edit forms are distinct from create flows and reset safely on cancel",()=>{
  assert.match(customerPage,/onSubmit=\{editingCustomerId\?saveCustomerEdit:createCustomer\}/);
  assert.match(customerPage,/onSubmit=\{editingSiteId\?saveSiteEdit:createSite\}/);
  assert.match(customerPage,/setEditingCustomerId\("?"\)/);
  assert.match(customerPage,/setEditingSiteId\("?"\)/);
});
