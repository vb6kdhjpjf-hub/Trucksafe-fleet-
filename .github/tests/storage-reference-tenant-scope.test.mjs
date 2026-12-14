import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const migration = readFileSync(new URL("../../supabase/migrations/20261214094100_scope_private_storage_reference_oracle.sql", import.meta.url), "utf8");

test("storage reference lookup rejects malformed paths and unsupported buckets", () => {
  assert.match(migration, /p_bucket_id not in \('vehicle-registrations', 'incident-photos'\)/);
  assert.match(migration, /v_folder\[1\] !~\*/);
});

test("storage reference lookup is scoped to the authenticated fleet before returning a reference bit", () => {
  assert.match(migration, /if not private\.is_fleet_member\(v_fleet_id\) then\s+return false;/i);
  assert.match(migration, /v\.fleet_id = v_fleet_id and v\.registration_document_path = p_name/);
  assert.match(migration, /e\.fleet_id = v_fleet_id and e\.lifting_chart_document_path = p_name/);
  assert.match(migration, /e\.fleet_id = v_fleet_id and e\.operating_manual_document_path = p_name/);
  assert.match(migration, /i\.fleet_id = v_fleet_id and i\.photo_path = p_name/);
  assert.match(migration, /set search_path = ''/i);
});
