import assert from "node:assert/strict";
import fs from "node:fs";
import test from "node:test";

const migration = fs.readFileSync(
  "supabase/migrations/20261228093000_add_server_validated_trip_gps_evidence.sql",
  "utf8"
);
const tasks = fs.readFileSync("app/tasks/page.js", "utf8");

test("trip GPS writes persist the device fix timestamp and reported accuracy", () => {
  const insertBlock = tasks.split('supabase.from("trip_locations").insert({')[1]?.split("});")[0] || "";
  assert.match(insertBlock, /gps_fix_at:\s*new Date\(position\.timestamp\)\.toISOString\(\)/);
  assert.match(insertBlock, /gps_accuracy_m:\s*Number\(accuracy\.toFixed\(3\)\)/);
});

test("database INSERT policy enforces the same freshness and accuracy bounds as the client", () => {
  assert.match(migration, /gps_fix_at >= statement_timestamp\(\) - interval '60 seconds'/);
  assert.match(migration, /gps_fix_at <= statement_timestamp\(\) \+ interval '30 seconds'/);
  assert.match(migration, /trip_locations\.latitude between 29 and 34/);
  assert.match(migration, /trip_locations\.longitude between 34 and 36/);
  assert.match(migration, /gps_accuracy_m > 0/);
  assert.match(migration, /gps_accuracy_m <= 500/);
  assert.match(migration, /private\.is_fleet_member\(t\.fleet_id\)/);
  assert.match(migration, /d\.user_id = \(select auth\.uid\(\)\)/);
});

test("server stamps receipt time and never labels device GPS as independently verified", () => {
  assert.match(migration, /new\.recorded_at := v_received_at/);
  assert.match(migration, /new\.gps_received_at := v_received_at/);
  assert.match(migration, /new\.gps_evidence_status := 'reported_unverified'/);
  assert.match(migration, /device_reported_metadata_not_independently_verified/);
});

test("legacy trip points remain explicitly unverified and new evidence fields are narrowly writable", () => {
  assert.match(migration, /default 'legacy_unverified'/);
  assert.match(migration, /grant insert \(gps_fix_at, gps_accuracy_m\)/);
  assert.match(migration, /revoke all on function private\.stamp_trip_location_gps_evidence\(\)/);
});

test("local GPS RBAC integration fixtures use valid metadata so negative cases test tenant isolation", () => {
  const source = fs.readFileSync(".github/tests/local-trip-map-rbac.e2e.mjs", "utf8");
  const inserts = source.split('INSERT INTO public.trip_locations').slice(1);
  assert.ok(inserts.length >= 3);
  for (const insert of inserts) {
    const statement = insert.split(');')[0];
    assert.match(statement, /gps_fix_at/);
    assert.match(statement, /gps_accuracy_m/);
  }
  assert.match(source, /stale_fix/);
  assert.match(source, /future_fix/);
  assert.match(source, /poor_accuracy/);
  assert.match(source, /outside_israel/);
  assert.match(source, /server-stamped GPS evidence/);
});
