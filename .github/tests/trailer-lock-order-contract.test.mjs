import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

const migration = readFileSync(
  new URL("../../supabase/migrations/20261228123000_serialize_trailer_writes_with_vehicle_lifecycle.sql", import.meta.url),
  "utf8"
);
const page = readFileSync(new URL("../../app/trailers/page.js", import.meta.url), "utf8");
const complianceLockMigration = readFileSync(
  new URL("../../supabase/migrations/20261228131000_lock_vehicle_and_trailers_in_trip_compliance_gate.sql", import.meta.url),
  "utf8"
);
const assignmentTriggerMigration = readFileSync(
  new URL("../../supabase/migrations/20261228125500_limit_trailer_count_sync_to_assignment_changes.sql", import.meta.url),
  "utf8"
);
const wrapperMigration = readFileSync(
  new URL("../../supabase/migrations/20261228124500_hide_trailer_write_implementation.sql", import.meta.url),
  "utf8"
);

test("trailer save RPC locks all affected vehicles in stable order before locking the trailer", () => {
  const parentLoop = migration.indexOf("for v_vehicle_id in");
  const parentLock = migration.indexOf("for update;", parentLoop);
  const childLock = migration.indexOf("where t.id=p_trailer_id and t.fleet_id=p_fleet_id\n  for update", parentLock);
  assert.ok(parentLoop >= 0 && parentLock > parentLoop && childLock > parentLock);
  assert.match(migration, /order by x\.vehicle_id/);
  assert.match(migration, /v_current\.assigned_vehicle_id is distinct from v_old_vehicle_id/);
});

test("trailer writes require authenticated fleet management and cannot set in-use state manually", () => {
  assert.match(migration, /private\.has_fleet_role\([\s\S]*owner','fleet_manager/);
  assert.match(migration, /revoke all on function public\.save_trailer\(uuid,uuid,jsonb\) from public,anon/);
  assert.match(migration, /grant execute on function public\.save_trailer\(uuid,uuid,jsonb\) to authenticated/);
  assert.match(migration, /revoke insert,update on public\.trailers from authenticated/);
  assert.match(migration, /Trailer in-use status is managed by trip lifecycle/);
  assert.match(migration, /An in-use trailer cannot have its assignment, status, or physical\/compliance profile changed/);
});

test("trailer UI uses the serialized RPC and no longer writes directly to the table", () => {
  assert.match(page, /supabase\.rpc\("save_trailer"/);
  assert.doesNotMatch(page, /supabase\.from\("trailers"\)\.insert\(/);
  assert.doesNotMatch(page, /supabase\.from\("trailers"\)\.update\(/);
  assert.match(page, /updated_at,registration_number/);
  assert.match(page, /בשימוש — מנוהל אוטומטית/);
});

test("public trailer RPC is invoker-only and delegates to the private guarded implementation", () => {
  assert.match(wrapperMigration, /alter function public\.save_trailer\(uuid,uuid,jsonb\) set schema private/);
  assert.match(wrapperMigration, /create or replace function public\.save_trailer\([\s\S]*?security invoker[\s\S]*?select private\.save_trailer/);
  assert.match(wrapperMigration, /grant usage on schema private to authenticated/);
});

test("trailer count trigger only updates parent locks when the assignment changes", () => {
  assert.match(assignmentTriggerMigration, /after insert or delete or update of fleet_id,assigned_vehicle_id/i);
  assert.doesNotMatch(assignmentTriggerMigration, /after insert or delete or update on/i);
});

test("trip compliance gate locks the vehicle before its assigned trailers", () => {
  assert.ok(complianceLockMigration.toLowerCase().includes(String.raw\`where v.id=new.vehicle_id and v.fleet_id=new.fleet_id\n  for update;\`));
  assert.match(complianceLockMigration, /order by t\.id for update/i);
  assert.match(complianceLockMigration, /refusing an unsafe lock-order patch/);
});
