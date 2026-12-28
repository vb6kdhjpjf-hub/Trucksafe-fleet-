import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const migration = readFileSync(new URL("../../supabase/migrations/20261228111000_bind_delivery_proof_replay_to_stop.sql", import.meta.url), "utf8");

test("delivery-proof replay requires the same stop as the original event", () => {
  assert.match(migration, /p\.stop_id=p_stop_id and p\.performed_by=v_actor/);
  assert.match(migration, /complete_delivery_document\(uuid,uuid,uuid,uuid,text,text,text\[\],numeric,numeric,text,text,numeric,numeric,numeric,bigint,numeric\)/);
});

test("migration fails closed if the expected single actor predicate changes", () => {
  assert.match(migration, /position\(v_old_match IN v_definition\)=0/);
  assert.match(migration, /length\(v_definition\)-length\(replace\(v_definition,v_old_match,''\)\)<>length\(v_old_match\)/);
});

test("replay guard remains inside the existing trusted function rather than adding a public RPC", () => {
  assert.match(migration, /pg_get_functiondef/);
  assert.match(migration, /EXECUTE v_definition/);
  assert.doesNotMatch(migration, /CREATE FUNCTION public\./);
});
