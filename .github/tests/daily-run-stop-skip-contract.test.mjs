import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";

const migration = readFileSync(new URL("../../supabase/migrations/20261217150000_add_daily_run_stop_skip_audit.sql", import.meta.url), "utf8");
const page = readFileSync(new URL("../../app/daily-work/page.js", import.meta.url), "utf8");
const fixture = readFileSync(new URL("./multi-customer-distribution-e2e.sql", import.meta.url), "utf8");

function functionBody(source, name) {
  const start = source.toLowerCase().indexOf("create or replace function " + name.toLowerCase());
  const end = source.indexOf("$function$;", start);
  assert.ok(start >= 0 && end > start, name + " exists");
  return source.slice(start, end);
}

test("skipped physical stops retain reason, actor and immutable audit history", () => {
  assert.match(migration, /add column if not exists skipped_reason text/i);
  assert.match(migration, /create table public\.daily_work_stop_status_events/i);
  assert.match(migration, /force row level security/i);
  assert.match(migration, /revoke all on public\.daily_work_stop_status_events/i);
  assert.match(migration, /daily_work_stop_status_events_immutable/i);
  assert.match(migration, /reject_daily_work_stop_status_event_mutation/i);
});

test("only the assigned driver or authorized manager can skip a pending stop with a reason", () => {
  const body = functionBody(migration, "public.skip_daily_work_stop");
  assert.match(body, /security definer/i);
  assert.match(body, /set search_path = ''/i);
  assert.match(body, /length\(btrim\(p_reason\)\) not between 8 and 500/i);
  assert.match(body, /v_plan\.status<>'active'/i);
  assert.match(body, /d\.user_id=v_actor and d\.status='active'/i);
  assert.match(body, /for share/i);
  assert.match(body, /daily_load_events/i);
  assert.match(body, /shipment_stops ss/i);
  assert.match(body, /ss\.status in \('in_progress','completed','partially_completed'\)/i);
  assert.match(body, /status='skipped'/i);
  assert.match(body, /daily_work_stop_status_events/i);
});

test("a GPS trip cannot close a run while physical stops remain pending", () => {
  const body = functionBody(migration, "private.reject_daily_work_plan_completion_with_pending_stops");
  assert.match(body, /new\.status='completed'/i);
  assert.match(body, /s\.status='pending'/i);
  assert.match(migration, /daily_work_plan_completion_requires_resolved_stops/i);
});

test("daily-work UI shows skipped status/reason and offers audited skip for eligible pending stops", () => {
  assert.match(page, /skip_daily_work_stop/);
  assert.match(page, /stop\.skipped_reason/);
  assert.match(page, /stop\.status === "skipped"/);
  assert.match(page, /const resolved = completed \+ skipped/);
  assert.match(page, /hasProgressedShipmentDelivery/);
});

test("rollback integration fixture records a measured stop, skips another and closes the GPS run", () => {
  assert.match(fixture, /record_daily_load_operation/);
  assert.match(fixture, /skip_daily_work_stop/);
  assert.match(fixture, /daily_work_stop_status_events/);
  assert.match(fixture, /finish_trip/);
});
