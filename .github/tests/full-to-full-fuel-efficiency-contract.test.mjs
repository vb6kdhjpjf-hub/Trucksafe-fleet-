import test from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
const root = new URL("../../", import.meta.url);

test("full-to-full fuel model preserves historical unknowns and secures its read-only view", async () => {
 const s = await readFile(new URL("supabase/migrations/20261217080000_add_full_to_full_fuel_efficiency_model.sql", root), "utf8");
 for (const required of [
  "add column if not exists tank_fill_status text",
  "tank_fill_status is null or tank_fill_status in ('full','partial')",
  "partition by f.vehicle_id,f.fuel_type order by f.occurred_at,f.id",
  "f.occurred_at>p.previous_full_fill_at",
  "f.occurred_at<=p.occurred_at",
  "sum(f.liters)",
  "sum(f.total_amount)",
  "unclassified_fill_count",
  "out_of_range_odometer_count",
  "with (security_invoker = true)",
  "revoke all on public.vehicle_fuel_efficiency from anon,authenticated",
  "grant select on public.vehicle_fuel_efficiency to authenticated"
 ]) assert.ok(s.toLowerCase().includes(required.toLowerCase()), "missing full-to-full contract: "+required);
 assert.match(s,/when period_end_at<=period_start_at then 'invalid_time_range'/);
 assert.match(s,/when end_odometer_km<=start_odometer_km then 'invalid_odometer'/);
});

test("fuel efficiency formula includes partial fills and closing full fill, not opening full fill", async () => {
 const s = await readFile(new URL("supabase/migrations/20261217080000_add_full_to_full_fuel_efficiency_model.sql", root), "utf8");
 assert.match(s,/f\.occurred_at>p\.previous_full_fill_at[\s\S]*?f\.occurred_at<=p\.occurred_at/);
 assert.match(s,/round\(consumed_liters\*100\/\(end_odometer_km-start_odometer_km\),3\)/);
 assert.match(s,/round\(fuel_cost_ils\/\(end_odometer_km-start_odometer_km\),4\)/);
});
