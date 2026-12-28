import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const lifecycleMigration = readFileSync(new URL("../../supabase/migrations/20261228105316_serialize_customer_site_creation_and_archive.sql", import.meta.url), "utf8");
const referenceMigration = readFileSync(new URL("../../supabase/migrations/20261228110039_serialize_customer_references_against_archive.sql", import.meta.url), "utf8");
const workOrderReplayMigration = readFileSync(new URL("../../supabase/migrations/20261228110123_preserve_work_order_replay_after_customer_archive.sql", import.meta.url), "utf8");

test("customer-site creation locks the active parent customer before inserting", () => {
  const lock = lifecycleMigration.indexOf("FOR SHARE;");
  const insert = lifecycleMigration.indexOf("INSERT INTO public.customer_sites");
  assert.ok(lock >= 0 && insert > lock);
  assert.match(lifecycleMigration, /WHERE c\.id = p_customer_id\s+AND c\.fleet_id = p_fleet_id\s+AND c\.status = 'active'\s+FOR SHARE/s);
});

test("customer archival locks the parent before checking active sites", () => {
  const archiveStart = lifecycleMigration.indexOf("CREATE OR REPLACE FUNCTION public.archive_customer(");
  const archiveLock = lifecycleMigration.indexOf("FOR UPDATE;", archiveStart);
  const activeSiteCheck = lifecycleMigration.indexOf("IF EXISTS (", archiveLock);
  const archiveUpdate = lifecycleMigration.indexOf("UPDATE public.customers", activeSiteCheck);
  assert.ok(archiveStart >= 0 && archiveLock > archiveStart);
  assert.ok(activeSiteCheck > archiveLock && archiveUpdate > activeSiteCheck);
});

test("customer price-list creation locks the active customer before inserting", () => {
  const priceListStart = referenceMigration.indexOf("CREATE OR REPLACE FUNCTION public.create_price_list");
  const priceListLock = referenceMigration.toLowerCase().indexOf("for share;", priceListStart);
  const priceListInsert = referenceMigration.indexOf("insert into public.price_lists", priceListLock);
  assert.ok(priceListLock > priceListStart && priceListInsert > priceListLock);
  assert.match(referenceMigration, /WHERE c\.fleet_id=p_fleet_id and c\.id=p_customer_id and c\.status='active'\s+for share/i);
});

test("new work-order creation locks active customer after idempotent replay check", () => {
  const replay = workOrderReplayMigration.indexOf("if v_existing.work_order_id is not null then return v_existing.work_order_id; end if;");
  const customerLock = workOrderReplayMigration.indexOf("for share;", replay);
  const orderInsert = workOrderReplayMigration.indexOf("insert into public.work_orders", customerLock);
  assert.ok(replay >= 0 && customerLock > replay && orderInsert > customerLock);
  assert.equal((workOrderReplayMigration.match(/SECURITY DEFINER/g) ?? []).length, 1);
  assert.equal((workOrderReplayMigration.match(/SET search_path TO ''/g) ?? []).length, 1);
  assert.equal((workOrderReplayMigration.match(/private\\.has_fleet_role/g) ?? []).length, 1);
  assert.match(workOrderReplayMigration, /work_order_audit_events/);
});

test("shipment customer linking follows customer-before-shipment lock order", () => {
  const linkStart = referenceMigration.indexOf("CREATE OR REPLACE FUNCTION public.link_shipment_customer");
  const customerLock = referenceMigration.indexOf("for share;", linkStart);
  const shipmentLock = referenceMigration.indexOf("for update;", customerLock);
  assert.ok(customerLock > linkStart);
  assert.ok(shipmentLock > customerLock);
  assert.match(referenceMigration, /Match create_shipment_for_customer's customer-before-shipment lock order/);
});

test("all new functions preserve fleet authorization, audit trail and hardened definer settings", () => {
  assert.equal((referenceMigration.match(/SECURITY DEFINER/g) ?? []).length, 3);
  assert.equal((referenceMigration.match(/SET search_path TO ''/g) ?? []).length, 3);
  assert.equal((referenceMigration.match(/private\.has_fleet_role/g) ?? []).length, 3);
  assert.match(referenceMigration, /customer_audit_events/);
  assert.match(referenceMigration, /work_order_audit_events/);
  assert.match(referenceMigration, /price_list_audit_events/);
});
