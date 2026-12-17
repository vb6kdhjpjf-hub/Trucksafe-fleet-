import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";

const migration = readFileSync(new URL("../../supabase/migrations/20261217063035_preserve_unknown_historical_acceptance.sql", import.meta.url), "utf8");
const shipmentPage = readFileSync(new URL("../../app/shipments/page.js", import.meta.url), "utf8");

test("historical deliveries remain unknown instead of being falsely recorded as zero accepted", () => {
  assert.match(migration, /alter column accepted_quantity drop default/i);
  assert.match(migration, /alter column accepted_quantity drop not null/i);
  assert.match(migration, /set accepted_quantity=null/i);
  assert.match(migration, /accepted_quantity is null or/i);
  assert.match(shipmentPage, /line\.accepted_quantity\?\?"—"/);
  assert.match(shipmentPage, /item\.accepted_quantity==null\?"לא תועד"/);
});
