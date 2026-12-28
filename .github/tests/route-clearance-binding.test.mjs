import test from "node:test";
import assert from "node:assert/strict";
import { digestRouteBinding, validateRouteClearanceForTrip } from "../../lib/route-clearance-binding.mjs";

const ids = {
  fleet_id: "11111111-1111-4111-8111-111111111111",
  actor_id: "88888888-8888-4888-8888-888888888888",
  task_id: null,
  driver_id: "33333333-3333-4333-8333-333333333333",
  vehicle_id: "44444444-4444-4444-8444-444444444444",
  plan_id: "77777777-7777-4777-8777-777777777777"
};
const digest = value => digestRouteBinding(value);
const expected = {
  ...ids,
  load_revision: 4,
  stop_sequence_digest: digest([{ stop: 1 }, { stop: 2 }]),
  cargo_digest: digest({ weightKg: 12000, pallets: 8 }),
  weight_evidence_digest: digest({ planId: ids.plan_id, loadRevision: 4, grossKg: 18000, axleKg: [5000, 6000, 7000], source: "weighbridge_ticket", reference: "WB-2026-0042", measuredAt: "2026-12-28T11:55:00.000Z", verified: true }),
  vehicle_profile_digest: digest({ heightCm: 390, grossWeightKg: 26000 }),
  route_result_digest: digest({ provider: "here", sections: 2 }),
  restriction_catalogue_digest: digest({ count: 12, revision: "test-revision" })
};
const now = new Date("2026-12-28T12:00:00.000Z");
const approved = {
  id: "55555555-5555-4555-8555-555555555555",
  ...expected,
  status: "approved",
  checked_at: "2026-12-28T11:58:00.000Z",
  expires_at: "2026-12-28T12:03:00.000Z",
  consumed_at: null,
  consumed_trip_id: null
};

test("canonical binding digest is independent of object key order", () => {
  assert.equal(digestRouteBinding({ b: 2, a: { y: true, x: 1 } }), digestRouteBinding({ a: { x: 1, y: true }, b: 2 }));
});

test("canonical binding digest preserves array order", () => {
  assert.notEqual(digestRouteBinding(["first", "second"]), digestRouteBinding(["second", "first"]));
});

test("canonical binding digest rejects non-JSON and non-finite values", () => {
  assert.throws(() => digestRouteBinding({ amount: Number.NaN }), /finite/);
  assert.throws(() => digestRouteBinding(new Date()), /plain JSON/);
  assert.throws(() => digestRouteBinding(new Array(1)), /holes/);
  const arrayWithExtraProperty = ["safe"];
  arrayWithExtraProperty.extra = "not part of JSON";
  assert.throws(() => digestRouteBinding(arrayWithExtraProperty), /extra properties/);
  assert.throws(() => digestRouteBinding({ [Symbol("hidden")]: 1 }), /symbol keys/);
  const accessor = Object.defineProperty({}, "value", { enumerable: true, get() { return 1; } });
  assert.throws(() => digestRouteBinding(accessor), /data properties/);
  const nonEnumerable = Object.defineProperty({}, "hidden", { value: 1 });
  assert.throws(() => digestRouteBinding(nonEnumerable), /data properties/);
});

test("accepts a fresh approved assessment bound to the exact daily plan and load revision", () => {
  assert.deepEqual(validateRouteClearanceForTrip({ assessment: approved, expected, now }), { valid: true });
});

test("rejects cross-fleet, driver, vehicle and daily-plan reuse", () => {
  for (const key of ["fleet_id", "actor_id", "driver_id", "vehicle_id", "plan_id"]) {
    const result = validateRouteClearanceForTrip({ assessment: approved, expected: { ...expected, [key]: "66666666-6666-4666-8666-666666666666" }, now });
    assert.equal(result.valid, false, key);
    assert.equal(result.reason, `binding_mismatch:${key}`);
  }
});

test("rejects a changed or malformed daily load revision", () => {
  assert.equal(validateRouteClearanceForTrip({ assessment: approved, expected: { ...expected, load_revision: 5 }, now }).reason, "binding_mismatch:load_revision");
  assert.equal(validateRouteClearanceForTrip({ assessment: { ...approved, load_revision: "4" }, expected, now }).reason, "binding_mismatch:load_revision");
  assert.equal(validateRouteClearanceForTrip({ assessment: { ...approved, load_revision: -1 }, expected, now }).reason, "binding_mismatch:load_revision");
});

test("rejects changed stops, cargo, weight evidence, vehicle profile, provider result or restriction snapshot", () => {
  for (const key of ["stop_sequence_digest", "cargo_digest", "weight_evidence_digest", "vehicle_profile_digest", "route_result_digest", "restriction_catalogue_digest"]) {
    const result = validateRouteClearanceForTrip({ assessment: approved, expected: { ...expected, [key]: digest({ changed: key }) }, now });
    assert.equal(result.valid, false, key);
    assert.equal(result.reason, `binding_mismatch:${key}`);
  }
});

test("rejects non-approved, replayed, expired, stale and future-dated assessments", () => {
  assert.equal(validateRouteClearanceForTrip({ assessment: { ...approved, status: "rejected" }, expected, now }).reason, "not_approved");
  assert.equal(validateRouteClearanceForTrip({ assessment: { ...approved, consumed_at: now.toISOString() }, expected, now }).reason, "already_consumed");
  assert.equal(validateRouteClearanceForTrip({ assessment: { ...approved, expires_at: "2026-12-28T11:59:59.000Z" }, expected, now }).reason, "stale_or_expired");
  assert.equal(validateRouteClearanceForTrip({ assessment: { ...approved, checked_at: "2026-12-28T11:50:00.000Z" }, expected, now }).reason, "stale_or_expired");
  assert.equal(validateRouteClearanceForTrip({ assessment: { ...approved, checked_at: "2026-12-28T12:00:01.000Z" }, expected, now }).reason, "stale_or_expired");
});


test("accepts a standalone task with no daily plan when verified weighing evidence is bound", () => {
  const standaloneExpected = {
    ...expected,
    task_id: "22222222-2222-4222-8222-222222222222",
    plan_id: null,
    load_revision: null,
    weight_evidence_digest: digest({
      grossKg: 18000,
      axleKg: [5000, 6000, 7000],
      source: "weighbridge_ticket",
      reference: "WB-STANDALONE-0043",
      measuredAt: "2026-12-28T11:55:00.000Z",
      verified: true
    })
  };
  const standaloneAssessment = {
    ...approved,
    ...standaloneExpected
  };
  assert.deepEqual(
    validateRouteClearanceForTrip({ assessment: standaloneAssessment, expected: standaloneExpected, now }),
    { valid: true }
  );
});

test("rejects omitted plan IDs instead of treating them as explicit standalone nulls", () => {
  const standaloneExpected = { ...expected, task_id: "22222222-2222-4222-8222-222222222222", plan_id: null, load_revision: null };
  const standaloneAssessment = { ...approved, task_id: "22222222-2222-4222-8222-222222222222", plan_id: null, load_revision: null };
  const { plan_id: omittedAssessmentPlanId, ...missingAssessmentPlan } = standaloneAssessment;
  const { plan_id: omittedExpectedPlanId, ...missingExpectedPlan } = standaloneExpected;
  assert.equal(
    validateRouteClearanceForTrip({ assessment: missingAssessmentPlan, expected: standaloneExpected, now }).reason,
    "binding_mismatch:plan_id"
  );
  assert.equal(
    validateRouteClearanceForTrip({ assessment: standaloneAssessment, expected: missingExpectedPlan, now }).reason,
    "binding_mismatch:plan_id"
  );
});

test("daily-plan assessments require task_id null and standalone assessments require an exact task ID", () => {
  assert.equal(
    validateRouteClearanceForTrip({ assessment: { ...approved, task_id: "22222222-2222-4222-8222-222222222222" }, expected, now }).reason,
    "binding_mismatch:task_id"
  );
  const standaloneExpected = {
    ...expected,
    task_id: "22222222-2222-4222-8222-222222222222",
    plan_id: null,
    load_revision: null
  };
  const standaloneAssessment = { ...approved, ...standaloneExpected };
  assert.equal(
    validateRouteClearanceForTrip({ assessment: { ...standaloneAssessment, task_id: null }, expected: standaloneExpected, now }).reason,
    "binding_mismatch:task_id"
  );
  assert.equal(
    validateRouteClearanceForTrip({ assessment: standaloneAssessment, expected: { ...standaloneExpected, plan_id: undefined }, now }).reason,
    "binding_mismatch:plan_id"
  );
});

test("rejects a standalone assessment carrying a plan revision or a plan assessment without a revision", () => {
  const standaloneExpected = { ...expected, task_id: "22222222-2222-4222-8222-222222222222", plan_id: null, load_revision: null };
  assert.equal(
    validateRouteClearanceForTrip({
      assessment: { ...approved, task_id: "22222222-2222-4222-8222-222222222222", plan_id: null, load_revision: 4 },
      expected: standaloneExpected,
      now
    }).reason,
    "binding_mismatch:load_revision"
  );
  assert.equal(
    validateRouteClearanceForTrip({
      assessment: { ...approved, load_revision: null },
      expected: { ...expected, load_revision: null },
      now
    }).reason,
    "binding_mismatch:load_revision"
  );
});
