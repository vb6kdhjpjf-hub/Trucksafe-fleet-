import test from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
const migrationUrl = new URL("../../supabase/migrations/20261214120000_add_fleet_fuel_entries_test_proposal.sql", import.meta.url);
test("fuel ledger migration is tenant scoped and restricted", async () => {
 const s = await readFile(migrationUrl, "utf8");
 assert.match(s, /enable row level security/i);
 assert.match(s, /force row level security/i);
 assert.match(s, /revoke all on public.fuel_entries from anon/i);
 assert.match(s, /has_fleet_role\\(fleet_id,array\\['owner'::text,'fleet_manager'::text\\]\\)/i);
 assert.match(s, /v.fleet_id=fuel_entries.fleet_id/i);
 assert.match(s, /d.fleet_id=fuel_entries.fleet_id/i);
 assert.match(s, /generated always as \\(round\\(liters \\* price_per_liter, 2\\)\\)/i);
 assert.doesNotMatch(s, /grant .* to anon/i);
});
test("fuel ledger numeric fields have sanity constraints", async () => {
 const s = await readFile(migrationUrl, "utf8");
 assert.match(s, /odometer_km numeric\\(12,1\\) not null check \\(odometer_km >= 0\\)/i);
 assert.match(s, /liters numeric\\(10,3\\) not null check \\(liters > 0 and liters <= 2000\\)/i);
 assert.match(s, /price_per_liter numeric\\(10,3\\) not null check \\(price_per_liter >= 0 and price_per_liter <= 100\\)/i);
});
