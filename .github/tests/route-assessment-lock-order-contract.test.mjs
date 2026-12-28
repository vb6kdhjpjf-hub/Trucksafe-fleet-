import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

const dailyRouteMigration = readFileSync(
  new URL("../../supabase/migrations/20261227120431_add_multi_task_daily_route.sql", import.meta.url),
  "utf8"
);
const tripLifecycleMigration = readFileSync(
  new URL("../../supabase/migrations/20261227101606_link_task_shipments_and_guard_trip_completion.sql", import.meta.url),
  "utf8"
);
const trailerSyncMigration = readFileSync(
  new URL("../../supabase/migrations/20261224130000_sync_vehicle_trailer_count.sql", import.meta.url),
  "utf8"
);
const lockAudit = readFileSync(
  new URL("../../docs/safety/route-assessment-lock-order-audit-2026-12-28.md", import.meta.url),
  "utf8"
);

function section(source, start, end) {
  const startAt = source.toLowerCase().indexOf(start.toLowerCase());
  assert.notEqual(startAt, -1, `missing section start: ${start}`);
  const endAt = source.toLowerCase().indexOf(end.toLowerCase(), startAt);
  assert.notEqual(endAt, -1, `missing section end: ${end}`);
  return source.slice(startAt, endAt);
}

function assertInOrder(source, fragments) {
  let previous = -1;
  for (const fragment of fragments) {
    const next = source.toLowerCase().indexOf(fragment.toLowerCase());
    assert.ok(next > previous, `expected lock fragment in order: ${fragment}`);
    previous = next;
  }
}

test("daily-plan trip start preserves driver -> plan -> vehicle row-lock order", () => {
  const start = section(
    dailyRouteMigration,
    "create or replace function public.start_daily_work_plan_trip",
    "revoke all on function public.start_daily_work_plan_trip"
  );
  assertInOrder(start, [
    "from public.drivers d",
    "for update;",
    "from public.daily_work_plans p",
    "for update;",
    "from public.vehicles v",
    "for update;"
  ]);
});

test("ordinary task trip start and daily-plan trip start remain separate ungated RPC entry points", () => {
  assert.match(tripLifecycleMigration, /start_trip_with_inspection\s*\(\s*p_fleet_id uuid\s*,\s*p_task_id uuid/i);
  assert.match(dailyRouteMigration, /start_daily_work_plan_trip\s*\(\s*p_fleet_id uuid\s*,\s*p_plan_id uuid\s*,\s*p_checklist jsonb/i);
  assert.doesNotMatch(
    section(dailyRouteMigration, "create or replace function public.start_daily_work_plan_trip", "revoke all on function public.start_daily_work_plan_trip"),
    /assessment_id|route_assessment/i
  );
  assert.doesNotMatch(
    section(tripLifecycleMigration, "CREATE OR REPLACE FUNCTION public.start_trip_with_inspection", "CREATE OR REPLACE FUNCTION public.finish_trip"),
    /assessment_id|route_assessment/i
  );
});

test("trip completion locks parent records and linked operational rows before the trip row", () => {
  const finish = section(
    tripLifecycleMigration,
    "CREATE OR REPLACE FUNCTION public.finish_trip",
    "revoke all on function public.finish_trip"
  );
  assertInOrder(finish, [
    "from public.tasks",
    "from public.drivers",
    "from public.daily_work_plans",
    "from public.vehicles",
    "from public.shipments s",
    "from public.shipment_stops st",
    "from public.daily_work_stops dws",
    "where id=p_trip_id and fleet_id=p_fleet_id for update;"
  ]);
});

test("trailer synchronization still updates the parent vehicle from a trailer trigger", () => {
  assert.match(trailerSyncMigration, /after insert or update or delete on public\.trailers/i);
  assert.match(trailerSyncMigration, /update public\.vehicles v/i);
  assert.match(lockAudit, /trailer -> vehicle/i);
  assert.match(lockAudit, /potential lock-order cycle/i);
});

test("lock audit documents the second trip-start path and missing assessment consumption", () => {
  assert.match(lockAudit, /start_daily_work_plan_trip/i);
  assert.match(lockAudit, /does not accept a route-assessment ID/i);
  assert.match(lockAudit, /complete ordered physical stop set/i);
});
