import { createHash } from "node:crypto";

function canonicalize(value) {
  if (value === null || typeof value === "string" || typeof value === "boolean") return JSON.stringify(value);
  if (typeof value === "number") {
    if (!Number.isFinite(value)) throw new TypeError("digest values must be finite JSON numbers");
    return JSON.stringify(value);
  }
  if (Array.isArray(value)) {
    for (let index = 0; index < value.length; index += 1) {
      const descriptor = Object.getOwnPropertyDescriptor(value, String(index));
      if (!descriptor || !descriptor.enumerable || !("value" in descriptor)) {
        throw new TypeError("digest arrays must contain dense data elements without holes or accessors");
      }
    }
    if (Reflect.ownKeys(value).length !== value.length + 1) {
      throw new TypeError("digest arrays must be dense JSON arrays without extra properties");
    }
    return `[${value.map(canonicalize).join(",")}]`;
  }
  if (typeof value !== "object" || Object.getPrototypeOf(value) !== Object.prototype) {
    throw new TypeError("digest input must contain plain JSON values only");
  }
  const ownKeys = Reflect.ownKeys(value);
  if (ownKeys.some(key => typeof key !== "string")) {
    throw new TypeError("digest objects must not contain symbol keys");
  }
  const keys = ownKeys.sort();
  return `{${keys.map(key => {
    const descriptor = Object.getOwnPropertyDescriptor(value, key);
    if (!descriptor?.enumerable || !("value" in descriptor)) {
      throw new TypeError("digest objects must contain enumerable data properties only");
    }
    return `${JSON.stringify(key)}:${canonicalize(descriptor.value)}`;
  }).join(",")}}`;
}

export function digestRouteBinding(value) {
  return createHash("sha256").update(canonicalize(value), "utf8").digest("hex");
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const SHA256 = /^[0-9a-f]{64}$/i;

export function validateRouteClearanceForTrip({
  assessment,
  expected,
  now = new Date(),
  maxAgeMs = 5 * 60 * 1000
}) {
  const reject = reason => ({ valid: false, reason });
  if (!assessment || typeof assessment !== "object" || !expected || typeof expected !== "object") return reject("missing_binding");
  if (!UUID.test(assessment.id || "")) return reject("invalid_assessment_id");
  for (const key of ["fleet_id", "actor_id", "driver_id", "vehicle_id"]) {
    if (!UUID.test(assessment[key] || "") || assessment[key] !== expected[key]) return reject(`binding_mismatch:${key}`);
  }
  // A trip is bound to exactly one operational subject: a standalone task, or
  // a daily plan. Daily-plan trips have task_id = NULL by database design.
  const assessmentPlanId = assessment.plan_id;
  const expectedPlanId = expected.plan_id;
  if (assessmentPlanId !== expectedPlanId) return reject("binding_mismatch:plan_id");
  if (expectedPlanId === null) {
    if (!UUID.test(assessment.task_id || "") ||
        !UUID.test(expected.task_id || "") ||
        assessment.task_id !== expected.task_id) return reject("binding_mismatch:task_id");
    if (assessment.load_revision !== null || expected.load_revision !== null) return reject("binding_mismatch:load_revision");
  } else {
    if (!UUID.test(assessmentPlanId || "") || !UUID.test(expectedPlanId || "")) return reject("binding_mismatch:plan_id");
    if (assessment.task_id !== null || expected.task_id !== null) return reject("binding_mismatch:task_id");
    if (!Number.isSafeInteger(assessment.load_revision) || assessment.load_revision < 0 ||
        assessment.load_revision !== expected.load_revision) return reject("binding_mismatch:load_revision");
  }
  for (const key of ["stop_sequence_digest", "cargo_digest", "weight_evidence_digest", "vehicle_profile_digest", "route_result_digest", "restriction_catalogue_digest"]) {
    if (!SHA256.test(assessment[key] || "") || assessment[key] !== expected[key]) return reject(`binding_mismatch:${key}`);
  }
  if (assessment.status !== "approved") return reject("not_approved");
  if (assessment.consumed_at != null || assessment.consumed_trip_id != null) return reject("already_consumed");
  const checkedAt = Date.parse(assessment.checked_at);
  const expiresAt = Date.parse(assessment.expires_at);
  const current = now instanceof Date ? now.getTime() : Date.parse(now);
  if (![checkedAt, expiresAt, current, maxAgeMs].every(Number.isFinite) || maxAgeMs <= 0) return reject("invalid_time_window");
  if (checkedAt > current || expiresAt <= current || current - checkedAt > maxAgeMs) return reject("stale_or_expired");
  return { valid: true };
}
