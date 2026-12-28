import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

const migration = readFileSync(new URL("../../supabase/migrations/20261228150000_require_fresh_daily_load_measurement_before_trip.sql", import.meta.url), "utf8");

test("daily-plan trip start fails closed without a recent referenced weighing record", () => {
  assert.match(migration, /v_plan\.measurement_at is null/);
  assert.match(migration, /measurement_at > now\(\) \+ interval '5 minutes'/);
  assert.match(migration, /measurement_at < now\(\) - interval '24 hours'/);
  assert.match(migration, /measurement_source not in \('weighbridge_ticket','certified_onboard_scale'\)/);
  assert.match(migration, /nullif\(btrim\(v_plan\.measurement_reference\),' '\) is null/);
});

test("daily-plan trip start rechecks gross and axle load against registered limits", () => {
  assert.match(migration, /current_gross_weight_kg < v_plan\.tare_weight_kg/);
  assert.match(migration, /current_gross_weight_kg > v_plan\.registered_gross_limit_kg/);
  assert.match(migration, /current_heaviest_axle_kg > v_plan\.registered_axle_limit_kg/);
  assert.match(migration, /current_heaviest_axle_kg > v_plan\.current_gross_weight_kg/);
});

test("daily-plan load evidence must still match the reviewed vehicle registration profile", () => {
  assert.match(migration, /registration_verification_status is distinct from 'verified'/);
  assert.match(migration, /empty_weight_kg is distinct from v_plan\.tare_weight_kg/);
  assert.match(migration, /gross_weight_kg is distinct from v_plan\.registered_gross_limit_kg/);
  assert.match(migration, /weight_per_axle_kg is distinct from v_plan\.registered_axle_limit_kg/);
});

test("migration patches only the expected daily-plan trip-start function shape and fails closed on drift", () => {
  assert.match(migration, /public\.start_daily_work_plan_trip\(uuid,uuid,jsonb\)/);
  assert.match(migration, /pg_catalog\.pg_get_functiondef/);
  assert.match(migration, /refusing to patch an unexpected function/);
  assert.doesNotMatch(migration, /public\.start_trip_with_inspection/);
});
