import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const page=readFileSync(new URL("../../app/page.js",import.meta.url),"utf8");

test("dashboard uses one fleet-scoped latest-location RPC instead of N+1 GPS reads",()=>{
  assert.match(page,/supabase\.rpc\("get_latest_trip_locations",\{p_fleet_id:current\.id\}\)/);
  assert.match(page,/supabase\.rpc\("get_latest_trip_locations",\{p_fleet_id:currentFleetId\}\)/);
  assert.doesNotMatch(page,/from\("trip_locations"\)/);
  assert.match(page,/driver:loc\.driver_name/);
  assert.match(page,/vehicle:loc\.vehicle_registration/);
});

test("live location polling is bounded, single-flight and invalidated on account changes",()=>{
  assert.match(page,/liveLocationRequestRef=useRef\(0\)/);
  assert.match(page,/liveLocationInFlightRef=useRef\(false\)/);
  assert.match(page,/if\(!fleet\?\.id\|\|liveLocationInFlightRef\.current\)return/);
  assert.match(page,/withTimeout\(supabase\.rpc\("get_latest_trip_locations"/);
  assert.match(page,/liveLocationRequestRef\.current\+=1/);
});
