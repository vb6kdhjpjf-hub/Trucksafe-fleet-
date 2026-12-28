import assert from "node:assert/strict";
import fs from "node:fs";
import test from "node:test";

const migration = fs.readFileSync(
  "supabase/migrations/20261228041934_retry_interrupted_legacy_backfill.sql",
  "utf8"
);
const backfill = fs.readFileSync("security-scanner/backfill.py", "utf8");

test("interrupted legacy quarantine uploads remain eligible for idempotent retry", () => {
  assert.match(migration, /j\.state in \('clean','infected','expired'\)/);
  assert.match(migration, /j\.source_type <> 'legacy'/);
  assert.match(backfill, /deterministic_request_id/);
  assert.match(backfill, /create_legacy_file_scan_job/);
  assert.match(backfill, /upload_quarantine/);
});

test("legacy backfill never deletes or mutates the original final object", () => {
  assert.doesNotMatch(backfill, /delete_object/);
  assert.doesNotMatch(backfill, /storage\.remove/);
});
