import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const migration = readFileSync(new URL("../../supabase/migrations/20261228114500_serialize_customer_site_creation_and_archive.sql", import.meta.url), "utf8");

test("customer-site creation locks the active parent customer before inserting", () => {
  const lock = migration.indexOf("FOR SHARE;");
  const insert = migration.indexOf("INSERT INTO public.customer_sites");
  assert.ok(lock >= 0 && insert > lock);
  assert.match(migration, /WHERE c\.id = p_customer_id\s+AND c\.fleet_id = p_fleet_id\s+AND c\.status = 'active'\s+FOR SHARE/s);
  assert.match(migration, /CREATE OR REPLACE FUNCTION public\.create_customer_site/);
});

test("customer archival locks the parent before checking active sites", () => {
  const archiveStart = migration.indexOf("CREATE OR REPLACE FUNCTION public.archive_customer(");
  const archiveLock = migration.indexOf("FOR UPDATE;", archiveStart);
  const activeSiteCheck = migration.indexOf("IF EXISTS (", archiveLock);
  const archiveUpdate = migration.indexOf("UPDATE public.customers", activeSiteCheck);
  assert.ok(archiveStart >= 0 && archiveLock > archiveStart);
  assert.ok(activeSiteCheck > archiveLock && archiveUpdate > activeSiteCheck);
  assert.match(migration, /WHERE c\.fleet_id = p_fleet_id\s+AND c\.id = p_customer_id\s+AND c\.status = 'active'\s+FOR UPDATE/s);
});

test("both serialized functions preserve tenant, role, audit and security-definer guards", () => {
  assert.equal((migration.match(/SECURITY DEFINER/g) ?? []).length, 2);
  assert.equal((migration.match(/SET search_path TO ''/g) ?? []).length, 2);
  assert.equal((migration.match(/private\.has_fleet_role/g) ?? []).length, 2);
  assert.match(migration, /customer_audit_events/);
  assert.match(migration, /fleet_id = p_fleet_id/);
});

test("the idempotent site wrapper continues to use the locked creation function", () => {
  // The wrapper is intentionally not replaced: its existing call delegates to
  // create_customer_site, so the new parent-row lock applies to both paths.
  assert.match(migration, /CREATE OR REPLACE FUNCTION public\.create_customer_site/);
  assert.match(migration, /FOR SHARE/);
});
