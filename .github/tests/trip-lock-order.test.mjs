import test from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";

const finishMigration = await readFile(
  new URL("../../supabase/migrations/20261206140000_align_trip_lifecycle_vehicle_lock_order.sql", import.meta.url),
  "utf8",
);
const startMigration = await readFile(
  new URL("../../supabase/migrations/20261118193000_require_verified_vehicle_registration_for_trip.sql", import.meta.url),
  "utf8",
);

function ordered(source, tokens, message) {
  let cursor = -1;
  for (const token of tokens) {
    const next = source.indexOf(token, cursor + 1);
    assert.notEqual(next, -1, message + ": missing " + token);
    assert.ok(next > cursor, message + ": out of order at " + token);
    cursor = next;
  }
}

test("trip start and finish acquire shared parent locks in task-driver-vehicle order", () => {
  const start = startMigration.slice(startMigration.indexOf("CREATE OR REPLACE FUNCTION public.start_trip_with_inspection"));
  ordered(start, [
    "FROM public.tasks",
    "FOR UPDATE;",
    "FROM public.drivers",
    "FOR UPDATE;",
    "FROM public.vehicles",
    "FOR UPDATE;",
    "INSERT INTO public.trips",
  ], "start_trip_with_inspection lock order");

  ordered(finishMigration, [
    "FROM public.tasks",
    "FOR UPDATE;",
    "FROM public.drivers",
    "FOR UPDATE;",
    "FROM public.vehicles",
    "FOR UPDATE;",
    "-- Parent locks are held. Now lock and revalidate the trip row.",
    "SELECT * INTO v_trip",
    "FOR UPDATE;",
  ], "finish_trip lock order");

  assert.match(finishMigration, /v_trip\.vehicle_id IS DISTINCT FROM v_candidate_vehicle_id/);
});

test("finish_trip revalidates every assignment identifier after acquiring parent locks", () => {
  for (const field of ["driver_id", "task_id", "vehicle_id"]) {
    assert.match(
      finishMigration,
      new RegExp("v_trip\\." + field + " IS DISTINCT FROM v_candidate_" + field),
    );
  }
});
