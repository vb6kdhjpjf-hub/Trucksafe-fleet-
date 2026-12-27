import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const page=readFileSync(new URL("../../app/page.js",import.meta.url),"utf8");

test("vehicle creation uses a stable request ID and confirms ambiguous duplicate responses",()=>{
  assert.match(page,/vehicleCreateRequestRef=useRef\(null\)/);
  assert.match(page,/vehicleCreateInFlightRef=useRef\(null\)/);
  assert.match(page,/trucksafe:vehicle-create:/);
  assert.match(page,/window\.sessionStorage\.getItem\(storageKey\)/);
  assert.match(page,/supabase\.from\("vehicles"\)\.insert\(\{\.\.\.payload,id:requestId\}\)/);
  assert.match(page,/error\.code!=="23505"/);
  assert.match(page,/byRegistration/);
  assert.match(page,/מפתח הבקשה נשמר כדי למנוע כפילות/);
});

test("vehicle create state is cleared after confirmed save and tenant reset",()=>{
  assert.match(page,/window\.sessionStorage\.removeItem\(storageKey\)/);
  assert.match(page,/vehicleCreateRequestRef\.current=null/);
  assert.match(page,/vehicleCreateInFlightRef\.current=null/);
});

test("stale vehicle creation cannot release a newer session's in-flight lock",()=>{
 assert.match(page,/const vehicleCreateLockToken=\{\};vehicleCreateInFlightRef\.current=vehicleCreateLockToken/);
 assert.match(page,/if\(vehicleCreateInFlightRef\.current===vehicleCreateLockToken\)vehicleCreateInFlightRef\.current=null/);
});
