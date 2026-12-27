import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";

const migration = await readFile(
  new URL("../../supabase/migrations/20261227220000_require_active_driver_for_private_evidence_storage.sql", import.meta.url),
  "utf8"
);

const policies = [
  "fleet_compliance_documents_read",
  "incident_photos_member_upload",
  "incident_photos_member_delete_own"
];

function policyBlock(name) {
  const match = migration.match(new RegExp("(?:create\\\\s+policy\\\\s+)" + name + "\\\\b", "i"));
  assert.ok(match, "missing storage policy: " + name);
  const start = match.index;
  const next = migration.indexOf("drop policy if exists", start);
  return migration.slice(start, next < 0 ? migration.length : next);
}

test("private compliance documents require an active driver for driver-scoped reads", () => {
  const block = policyBlock("fleet_compliance_documents_read");
  assert.match(block, /bucket_id\\s*=\\s*'fleet-compliance-documents'/i);
  assert.match(block, /private\\.is_active_assigned_fleet_driver\\s*\\(/i);
  assert.match(block, /private\\.has_fleet_role\\s*\\(/i);
  assert.match(block, /archived_at\\s+is\\s+null/i);
});

test("incident evidence upload and delete require an authorized manager or active assigned driver", () => {
  for (const name of ["incident_photos_member_upload", "incident_photos_member_delete_own"]) {
    const block = policyBlock(name);
    assert.match(block, /private\\.is_active_assigned_fleet_driver\\s*\\(/i, name);
    assert.match(block, /private\\.has_fleet_role\\s*\\(/i, name);
    assert.match(block, /incident-photos/i);
    assert.match(block, /else\\s+false/i);
  }
});

test("incident evidence deletion remains owner-only and cannot remove referenced evidence", () => {
  const block = policyBlock("incident_photos_member_delete_own");
  assert.match(block, /owner\\s*=\\s*\\(select\\s+auth\\.uid\\(\\)\\)/i);
  assert.match(block, /not\\s+private\\.storage_object_is_referenced\\s*\\(/i);
});

test("storage policy changes are limited to three scoped policies", () => {
  const created = [...migration.matchAll(/create\\s+policy\\s+([a-z0-9_]+)/gi)].map(match => match[1]);
  assert.deepEqual([...created].sort(), [...policies].sort());
  assert.doesNotMatch(migration, /to\\s+anon/i);
  assert.doesNotMatch(migration, /public\\s*=\\s*true/i);
});
