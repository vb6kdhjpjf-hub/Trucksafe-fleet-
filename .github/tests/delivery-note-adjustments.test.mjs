import test from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";

const migration = await readFile(new URL("../../supabase/migrations/20261207120000_serialize_delivery_note_adjustments.sql", import.meta.url), "utf8");

test("locks and scopes the parent delivery note before reading lifecycle state", () => {
  const lock = migration.indexOf("from public.delivery_notes n");
  const forUpdate = migration.indexOf("for update", lock);
  const lifecycle = migration.indexOf("select a.id,", forUpdate);
  assert.ok(lock >= 0 && forUpdate > lock && lifecycle > forUpdate, "parent-row lock must precede adjustment lifecycle/idempotency reads");
  assert.match(migration, /where n\.id=p_delivery_note_id and n\.fleet_id=p_fleet_id\s+for update/i);
  assert.match(migration, /if not found then raise exception 'Delivery note not found in this fleet'/);
});

test("idempotent retry returns same row only for identical actor and payload", () => {
  assert.match(migration, /a\.created_by=v_actor/);
  assert.match(migration, /a\.adjustment_type=p_adjustment_type/);
  assert.match(migration, /a\.reason=btrim\(p_reason\) and a\.payload=p_payload/);
  assert.match(migration, /Adjustment idempotency key was already used with different data/);
  assert.match(migration, /return v_id;/);
});

test("cancellation is terminal and insert occurs only after serialized checks", () => {
  const terminal = migration.indexOf("A cancelled delivery note cannot receive further adjustments");
  const insert = migration.indexOf("insert into public.delivery_note_adjustments");
  assert.ok(terminal >= 0 && insert > terminal);
  assert.match(migration, /where a\.delivery_note_id=p_delivery_note_id and a\.adjustment_type='cancellation'/);
  assert.doesNotMatch(migration, /on conflict\s*\(/i, "race-prone conflict fallback must not bypass the serialized lifecycle check");
});

test("RPC remains restricted to authenticated callers and authorized fleet managers", () => {
  assert.match(migration, /v_actor uuid:=auth\.uid\(\)/);
  assert.match(migration, /if v_actor is null then raise exception 'Authentication required'/);
  assert.match(migration, /private\.has_fleet_role\(p_fleet_id,array\['owner','fleet_manager'\]/);
  assert.match(migration, /revoke all on function public\.add_delivery_note_adjustment[\s\S]*from public,anon/);
  assert.match(migration, /grant execute on function public\.add_delivery_note_adjustment[\s\S]*to authenticated/);
});
