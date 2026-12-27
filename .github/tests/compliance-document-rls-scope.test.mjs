import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";

const migration = readFileSync(new URL("../../supabase/migrations/20261227090000_fix_compliance_document_driver_rls_scope.sql", import.meta.url), "utf8");

test("driver self-read RLS explicitly matches the document fleet", () => {
  assert.match(migration, /driver_row\.fleet_id\s*=\s*fleet_compliance_documents\.fleet_id/);
  assert.match(migration, /driver_row\.id\s*=\s*fleet_compliance_documents\.driver_id/);
  assert.match(migration, /driver_row\.user_id\s*=\s*\(select auth\.uid\(\)\)/);
  assert.match(migration, /private\.has_fleet_role\(\s*fleet_compliance_documents\.fleet_id/);
  assert.doesNotMatch(migration, /d\.fleet_id\s*=\s*d\.fleet_id/);
});
