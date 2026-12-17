import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";

const migration = readFileSync(new URL("../../supabase/migrations/20261217064845_classify_damaged_and_rejected_delivery_as_exception.sql", import.meta.url), "utf8");

test("damaged and rejected quantities are server-side delivery exceptions", () => {
  assert.match(migration, /pg_get_functiondef/i);
  assert.match(migration, /v_damaged>0 or v_rejected>0/i);
  assert.match(migration, /v_has_shortage:=true/i);
  assert.match(migration, /refusing to patch an unexpected function definition/i);
});
