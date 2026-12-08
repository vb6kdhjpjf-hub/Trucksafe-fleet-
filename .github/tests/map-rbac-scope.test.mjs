import test from "node:test";
import { readFile } from "node:fs/promises";
import assert from "node:assert/strict";

test("live map uses verified fleet scope and active-trip-only queries", async () => {
  const source = await readFile("app/map/page.js", "utf8");
  assert.match(source, /resolveFleetWorkspace\(supabase, data\.session\.user\.id\)/);
  assert.match(source, /supabase\.from\("trips"\)[\s\S]*?\.eq\("fleet_id", id\)\.eq\("status", "active"\)/);
  assert.match(source, /supabase\.from\("trip_locations"\)[\s\S]*?\.eq\("trip_id", trip\.id\)/);
  assert.doesNotMatch(source, /\.from\("(?:trips|trip_locations)"\)\s*\.select\("\*"\)/);
});

test("live map only renders explicit demo road events as unverified examples", async () => {
  const source = await readFile("app/map/page.js", "utf8");
  assert.match(source, /האירועים במפה הם נתונים מדומים בלבד/);
  assert.match(source, /הדגמה בלבד/);
  assert.match(source, /אינם דיווחי אמת, אינם הנחיות ניווט/);
});


test("trip and GPS RLS keeps driver access bound to current fleet membership", async () => {
  const migration = await readFile(
    "supabase/migrations/20261207092856_scope_fleet_read_policies_to_roles_and_assignments.sql",
    "utf8"
  );
  assert.match(migration, /private\.is_fleet_member\(fleet_id\)[\s\S]*?d\.user_id = \(select auth\.uid\(\)\)/);
  assert.match(migration, /private\.is_fleet_member\(t\.fleet_id\)[\s\S]*?d\.user_id = \(select auth\.uid\(\)\)/);
  assert.match(migration, /array\['owner', 'fleet_manager'\]::text\[\][\s\S]*?or user_id = \(select auth\.uid\(\)\)/);
});
