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

test("legacy jobs cannot be claimed until the quarantine copy is complete", () => {
  const raceFix = fs.readFileSync(
    "supabase/migrations/20261228055424_fix_legacy_backfill_upload_claim_race.sql",
    "utf8"
  );
  assert.match(raceFix, /'pending_upload', null/);
  assert.match(backfill, /if state == "pending_upload"/);
  assert.match(backfill, /mark_file_scan_uploaded/);
});

test("normal upload expiry cannot strand an interrupted legacy backfill", () => {
  const leaseMigration = fs.readFileSync(
    "supabase/migrations/20261228055433_preserve_interrupted_legacy_pending_jobs.sql",
    "utf8"
  );
  assert.match(leaseMigration, /j\.source_type = 'upload'/);
  assert.match(leaseMigration, /j\.state = 'pending_upload'/);
  assert.match(leaseMigration, /retry_limit_exceeded/);
  assert.match(leaseMigration, /j\.attempt_count >= 5/);
});

test("legacy backfill never deletes or mutates the original final object", () => {
  assert.doesNotMatch(backfill, /delete_object/);
  assert.doesNotMatch(backfill, /storage\.remove/);
});
