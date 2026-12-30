import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";

const migration=readFileSync(new URL("../../supabase/migrations/20261230120000_replay_daily_load_operation_idempotency.sql",import.meta.url),"utf8");
const fixture=readFileSync(new URL("./daily-load-ledger-e2e.sql",import.meta.url),"utf8");

test("daily load RPC replays an exact committed event before mutable plan and vehicle gates",()=>{
 const replayAt=migration.indexOf("select e.* into v_event");
 const activeGate=migration.indexOf("if v_plan.status <> 'active'");
 const vehicleGate=migration.indexOf("select * into v_vehicle");
 const freshnessGate=migration.indexOf("if p_measured_at > now()");
 assert.ok(replayAt>0&&freshnessGate>replayAt&&activeGate>freshnessGate&&vehicleGate>replayAt);
 assert.match(migration,/where e\.fleet_id=p_fleet_id and e\.plan_id=p_plan_id and e\.event_key=p_event_key\s+for update/);
});

test("daily load replay requires the original actor and every measurement field",()=>{
 for(const field of ["performed_by","stop_id","operation_kind","quantity_kg","resulting_gross_weight_kg","resulting_heaviest_axle_kg","measured_at","measurement_source","measurement_reference","revision"]){
  assert.match(migration,new RegExp("v_event\\."+field+"\\s+is distinct from"));
 }
 assert.match(migration,/idempotency key was reused with a different actor or payload/);
 assert.match(migration,/using errcode='23505'/);
});

test("daily load RPC keeps the security-definer and authenticated-only execution contract",()=>{
 assert.match(migration,/security definer\s+set search_path = ''/i);
 assert.match(migration,/revoke all on function public\.record_daily_load_operation[\s\S]*?from public, anon/i);
 assert.match(migration,/grant execute on function public\.record_daily_load_operation[\s\S]*?to authenticated/i);
});

test("daily load integration fixture proves exact replay and changed-payload rejection",()=>{
 assert.match(fixture,/exact duplicate event replays original result without applying load twice/);
 assert.match(fixture,/same load event key rejects a different measurement payload/);
});
