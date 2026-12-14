import test from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
const migrationUrl = new URL("../../supabase/migrations/20261214120000_add_fleet_fuel_entries_test_proposal.sql", import.meta.url);
test("fuel ledger migration is tenant scoped and restricted", async () => {
 const s = await readFile(migrationUrl, "utf8");
 for (const required of ["enable row level security","force row level security","revoke all on public.fuel_entries from anon","has_fleet_role(fleet_id,array['owner'::text,'fleet_manager'::text])","v.fleet_id=fuel_entries.fleet_id","d.fleet_id=fuel_entries.fleet_id","generated always as (round(liters * price_per_liter, 2))"]) assert.ok(s.toLowerCase().includes(required.toLowerCase()), "missing contract: "+required);
 assert.ok(!/grant .* to anon/i.test(s));
});
test("fuel ledger numeric fields have sanity constraints", async () => {
 const s = await readFile(migrationUrl, "utf8");
 for (const required of ["odometer_km numeric(12,1) not null check (odometer_km >= 0)","liters numeric(10,3) not null check (liters > 0 and liters <= 2000)","price_per_liter numeric(10,3) not null check (price_per_liter >= 0 and price_per_liter <= 100)"]) assert.ok(s.toLowerCase().includes(required.toLowerCase()), "missing numeric bound: "+required);
});

test("fuel ledger follow-up migration applies least privilege", async () => {
 const s = await readFile(new URL("../../supabase/migrations/20261214130000_fuel_ledger_read_insert_only.sql", import.meta.url), "utf8");
 for (const required of ["drop policy if exists fuel_entries_update_finance_managers","drop policy if exists fuel_entries_delete_finance_managers","revoke update, delete on public.fuel_entries from authenticated","grant select, insert on public.fuel_entries to authenticated"]) assert.ok(s.toLowerCase().includes(required.toLowerCase()), "missing least-privilege clause: "+required);
});
