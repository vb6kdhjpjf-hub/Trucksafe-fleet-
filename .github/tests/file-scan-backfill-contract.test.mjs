import assert from "node:assert/strict";
import fs from "node:fs";
import test from "node:test";

const migration = fs.readFileSync(
  "supabase/migrations/20261228041542_relist_pending_legacy_scan_jobs.sql",
  "utf8"
);
const backfill = fs.readFileSync("security-scanner/backfill.py", "utf8");

test("interrupted legacy quarantine uploads remain eligible for idempotent retry", () => {
  assert.match(migration, /j\.state\s*<>\s*'pending_upload'/);
  assert.match(backfill, /deterministic_request_id/);
  assert.match(backfill, /create_file_scan_job/);
  assert.match(backfill, /upload_quarantine/);
});

test("legacy backfill never deletes or mutates the original final object", () => {
  assert.doesNotMatch(backfill, /delete_object/);
  assert.doesNotMatch(backfill, /storage\.remove/);
});
