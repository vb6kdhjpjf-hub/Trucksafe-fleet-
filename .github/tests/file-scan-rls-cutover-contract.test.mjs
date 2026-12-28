import assert from "node:assert/strict";
import fs from "node:fs";
import test from "node:test";

const migration = fs.readFileSync(
  "supabase/migrations/20261228070000_enforce_clean_scan_on_private_evidence.sql",
  "utf8"
);

test("final evidence SELECT policies add clean scan without adding a permissive policy", () => {
  for (const policy of [
    "vehicle_registrations_manager_read",
    "fleet_compliance_documents_read",
    "incident_photos_member_read",
    "delivery_proof_objects_read_scoped"
  ]) {
    assert.match(migration, new RegExp("alter policy " + policy));
  }
  assert.equal(migration.split("private.file_scan_is_clean(bucket_id,name)").length - 1, 4);
  assert.doesNotMatch(migration, /create policy/i);
});

test("direct authenticated final-bucket upload policies are removed", () => {
  for (const policy of [
    "vehicle_registrations_manager_upload",
    "fleet_compliance_documents_upload",
    "incident_photos_member_upload",
    "delivery_proof_objects_upload_scoped"
  ]) {
    assert.match(migration, new RegExp("drop policy if exists " + policy));
  }
});


const legacyBackfillMigration = fs.readFileSync(
  "supabase/migrations/20261228041934_retry_interrupted_legacy_backfill.sql",
  "utf8"
);

test("legacy backfill retries active jobs and excludes terminal or non-legacy jobs", () => {
  assert.match(legacyBackfillMigration, /j\.state in \('clean','infected','expired'\)/);
  assert.match(legacyBackfillMigration, /j\.source_type <> 'legacy'/);
  assert.match(legacyBackfillMigration, /grant execute on function public\.list_legacy_file_scan_objects/);
});
