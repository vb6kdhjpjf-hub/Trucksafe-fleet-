import test from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";

const migrationPath = new URL("../supabase/migrations/20261214120000_add_fleet_fuel_entries_test_proposal.sql", import.meta.url);

test("fuel ledger migration is tenant scoped and financially restricted", async () => {
  const sql = await readFile(migrationPath, "utf8");
  assert.match(sql, /create table if not exists public\.fuel_entries/i);
  assert.match(sql, /enable row level security/i);
  assert.match(sql, /force row level security/i);
  assert.match(sql, /revoke all on public\.fuel_entries from anon/i);
  assert.match(sql, /has_fleet_role\(fleet_id, array\['owner'::text,'fleet_manager'::text\]\)/i);
  assert.match(sql, /v\.fleet_id=fuel_entries\.fleet_id/i);
  assert.match(sql, /d\.fleet_id=fuel_entries\.fleet_id/i);
  assert.match(sql, /generated always as \(round\(liters \* price_per_liter, 2\)\)/i);
  assert.doesNotMatch(sql, /grant .* to anon/i);
});

test("fuel ledger validates liters, odometer, price and supported energy types", async () => {
  const sql = await readFile(migrationPath, "utf8");
  assert.match(sql, /odometer_km numeric[^,]*check \(odometer_km >= 0\)/i);
  assert.match(sql, /liters numeric[^,]*check \(liters > 0 and liters <= 2000\)/i);
  assert.match(sql, /price_per_liter numeric[^,]*check \(price_per_liter >= 0 and price_per_liter <= 100\)/i);
  assert.match(sql, /fuel_type in \('diesel','gasoline','adblue','electric','other'\)/i);
});
