// Keep this policy vocabulary in lockstep with the review-only SQL proposal.
// Expiry is an upload-intent/file lifecycle, not a job state.
const TRANSITIONS = Object.freeze({
  draft: new Set(["uploaded", "cancelled"]),
  uploaded: new Set(["quarantined", "validating", "cancelled"]),
  quarantined: new Set(["validating", "failed", "cancelled"]),
  validating: new Set(["needs_review", "ready", "failed", "cancelled"]),
  needs_review: new Set(["validating", "ready", "cancelled"]),
  ready: new Set(["committing", "cancelled"]),
  committing: new Set(["reconciling", "failed"]),
  reconciling: new Set(["cutover_pending", "completed", "failed"]),
  cutover_pending: new Set(["completed", "cancelled"]),
  completed: new Set(),
  failed: new Set(),
  cancelled: new Set()
});
const TERMINAL_STATES = new Set(["completed", "failed", "cancelled"]);
const UUID_PATTERN = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/iu;

export function evaluateEnterpriseImportJobTransition(job, nextStatus, { expectedRevision, now = new Date() } = {}) {
  if (!job || typeof job !== "object" || Array.isArray(job)) return { ok: false, code: "invalid_job" };
  if (!Object.hasOwn(TRANSITIONS, job.status) || !Object.hasOwn(TRANSITIONS, nextStatus)) return { ok: false, code: "unknown_status" };
  if (!Number.isSafeInteger(job.revision) || job.revision < 1) return { ok: false, code: "invalid_revision" };
  if (!Number.isSafeInteger(expectedRevision) || expectedRevision < 1) return { ok: false, code: "expected_revision_required" };
  if (job.revision !== expectedRevision) return { ok: false, code: "stale_revision" };
  const nowDate = now instanceof Date ? now : new Date(now);
  if (!Number.isFinite(nowDate.getTime())) return { ok: false, code: "invalid_clock" };
  if (!TRANSITIONS[job.status].has(nextStatus)) {
    return { ok: false, code: TERMINAL_STATES.has(job.status) ? "terminal_state" : "invalid_transition" };
  }
  return { ok: true, job: { ...job, status: nextStatus, revision: job.revision + 1, updated_at: nowDate.toISOString() } };
}

export function enterpriseImportJobIdentity({ fleetId, sourceSha256, mappingFingerprint } = {}) {
  if (typeof fleetId !== "string" || !UUID_PATTERN.test(fleetId)) return { ok: false, code: "invalid_fleet_id" };
  if (typeof sourceSha256 !== "string" || !/^[0-9a-f]{64}$/u.test(sourceSha256)) return { ok: false, code: "invalid_source_checksum" };
  if (typeof mappingFingerprint !== "string" || !/^[0-9a-f]{64}$/u.test(mappingFingerprint)) return { ok: false, code: "invalid_mapping_fingerprint" };
  return { ok: true, key: `${fleetId.toLowerCase()}:${sourceSha256}:${mappingFingerprint}` };
}
