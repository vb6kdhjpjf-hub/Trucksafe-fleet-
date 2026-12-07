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
