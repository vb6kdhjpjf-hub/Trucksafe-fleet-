import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const page=readFileSync(new URL("../../app/reports/page.js",import.meta.url),"utf8");
const migration=readFileSync(new URL("../../supabase/migrations/20261227140000_filter_trip_distance_summary_outliers.sql",import.meta.url),"utf8");

test("reports read the distance column actually returned by the RPC",()=>{
  assert.match(page,/summary\?\.distance_km/);
  assert.doesNotMatch(page,/summary\?\.gps_distance_km/);
});

test("report GPS distance ignores non-positive or long gaps and implausible speed jumps",()=>{
  assert.match(migration,/lag\(tl\.recorded_at\)/);
  assert.match(migration,/gap_minutes>0/);
  assert.match(migration,/gap_minutes<=15/);
  assert.match(migration,/segment_distance_km\/\(gap_minutes\/60\.0\)<=160/);
  assert.match(migration,/set search_path to ''/i);
});
