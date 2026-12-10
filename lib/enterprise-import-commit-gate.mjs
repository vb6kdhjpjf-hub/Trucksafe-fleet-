const SHA256 = /^[a-f0-9]{64}$/iu;
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/iu;

const REQUIRED_DATASETS = new Set([
  "drivers", "vehicles", "customers", "jobs", "trips", "delivery_documents",
  "fuel_transactions", "expenses", "maintenance_records", "invoices", "payments", "documents"
]);

function blocker(code, details = {}) {
  return { code, ...details };
}

/**
 * Pure pre-commit policy gate. It does not authorize a database write:
 * callers must independently authenticate/authorize and perform a locked,
 * revision-checked transaction on the server.
 */
function isValidIsoTimestamp(value) {
  if (typeof value !== "string") return false;
  const match = /^(\d{4})-(\d{2})-(\d{2})T(\d{2}):(\d{2}):(\d{2})(?:\.(\d{1,3}))?(Z|([+-])(\d{2}):(\d{2}))$/u.exec(value);
  if (!match) return false;
  const [, yearText, monthText, dayText, hourText, minuteText, secondText, , zone, , offsetHourText, offsetMinuteText] = match;
  const year = Number(yearText), month = Number(monthText), day = Number(dayText);
  const hour = Number(hourText), minute = Number(minuteText), second = Number(secondText);
  if (month < 1 || month > 12 || hour > 23 || minute > 59 || second > 59) return false;
  const daysInMonth = new Date(Date.UTC(year, month, 0)).getUTCDate();
  if (day < 1 || day > daysInMonth) return false;
  if (zone !== "Z") {
    const offsetHour = Number(offsetHourText), offsetMinute = Number(offsetMinuteText);
    if (offsetHour > 14 || offsetMinute > 59 || (offsetHour === 14 && offsetMinute !== 0)) return false;
  }
  return Number.isFinite(Date.parse(value));
}

export function evaluateEnterpriseImportCommitGate(input = {}) {
  const blockers = [];
  const { job, datasets, files, approvals, reconciliation, deltaSync } = input;

  if (!job || typeof job !== "object" || Array.isArray(job)) return { ok: false, code: "invalid_job", blockers: [blocker("invalid_job")] };
  if (!UUID.test(job.fleetId || "")) blockers.push(blocker("invalid_fleet_id"));
  if (!UUID.test(job.jobId || "")) blockers.push(blocker("invalid_job_id"));
  if (!UUID.test(job.ownerUserId || "")) blockers.push(blocker("invalid_owner_user_id"));
  if (!Number.isSafeInteger(job.revision) || job.revision < 1) blockers.push(blocker("invalid_revision"));
  if (job.state !== "ready") blockers.push(blocker("job_not_ready", { state: job.state }));
  if (!SHA256.test(job.sourceChecksum || "")) blockers.push(blocker("source_checksum_missing"));
  if (!SHA256.test(job.mappingFingerprint || "")) blockers.push(blocker("mapping_fingerprint_missing"));

  if (!Array.isArray(datasets) || datasets.length === 0) {
    blockers.push(blocker("datasets_missing"));
  } else {
    const seen = new Set();
    for (const d of datasets) {
      if (!d || !REQUIRED_DATASETS.has(d.key)) { blockers.push(blocker("unsupported_dataset", { key: d?.key })); continue; }
      if (seen.has(d.key)) blockers.push(blocker("duplicate_dataset", { key: d.key }));
      seen.add(d.key);
      if (d.state !== "reconciled") blockers.push(blocker("dataset_not_reconciled", { key: d.key, state: d.state }));
      for (const field of ["discovered", "accepted", "rejected", "duplicates", "reviewRequired", "applied"]) {
        if (!Number.isSafeInteger(d[field]) || d[field] < 0) blockers.push(blocker("invalid_dataset_count", { key: d.key, field }));
      }
      if ([d.discovered, d.accepted, d.rejected, d.duplicates, d.reviewRequired, d.applied].every(Number.isSafeInteger)) {
        if (d.accepted + d.rejected + d.duplicates + d.reviewRequired !== d.discovered)
          blockers.push(blocker("row_count_not_accounted", { key: d.key }));
        if (d.applied !== d.accepted) blockers.push(blocker("accepted_rows_not_fully_applied", { key: d.key }));
        if (d.rejected !== 0) blockers.push(blocker("rejected_rows_need_resolution", { key: d.key, count: d.rejected }));
        if (d.duplicates !== 0) blockers.push(blocker("duplicates_need_resolution", { key: d.key, count: d.duplicates }));
        if (d.reviewRequired !== 0) blockers.push(blocker("review_items_unresolved", { key: d.key, count: d.reviewRequired }));
      }
      if (d.safetyReviewRequired && d.safetyReviewApproved !== true) blockers.push(blocker("safety_review_pending", { key: d.key }));
      if (d.financialReviewRequired && d.financialReviewApproved !== true) blockers.push(blocker("financial_review_pending", { key: d.key }));
    }
  }

  if (!Array.isArray(files) || files.length === 0) blockers.push(blocker("files_missing"));
  else {
    const seenFileIds = new Set();
    for (const file of files) {
      if (!file || typeof file !== "object" || Array.isArray(file) ||
          typeof file.id !== "string" || !file.id.trim() || file.id !== file.id.trim() || file.id.length > 256) {
        blockers.push(blocker("invalid_file_reference"));
        continue;
      }
      if (seenFileIds.has(file.id)) blockers.push(blocker("duplicate_file_reference", { fileId: file.id }));
      seenFileIds.add(file.id);
      if (file.state !== "clean") blockers.push(blocker("file_not_clean", { fileId: file.id, state: file.state }));
      if (file.checksumVerified !== true) blockers.push(blocker("file_checksum_unverified", { fileId: file.id }));
    }
  }

  if (!approvals || approvals.ownerApproved !== true) blockers.push(blocker("owner_approval_required"));
  if (approvals?.approvedRevision !== job.revision) blockers.push(blocker("approval_revision_mismatch"));
  if (!UUID.test(approvals?.approvedBy || "")) blockers.push(blocker("invalid_approval_actor"));
  if (approvals?.approvedBy !== job.ownerUserId) blockers.push(blocker("approval_actor_mismatch"));
  if (typeof approvals?.approvedAt !== "string" || !/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{1,3})?(?:Z|[+-]\d{2}:\d{2})$/u.test(approvals.approvedAt) || !Number.isFinite(new Date(approvals.approvedAt).getTime())) blockers.push(blocker("invalid_approval_timestamp"));

  if (!reconciliation || reconciliation.sourceAndTargetTotalsMatch !== true)
    blockers.push(blocker("reconciliation_mismatch"));
  if (reconciliation?.relationshipIntegrityVerified !== true)
    blockers.push(blocker("relationships_not_verified"));
  if (reconciliation?.criticalExceptions !== 0)
    blockers.push(blocker("critical_exceptions_present"));
  if (!deltaSync || deltaSync.completed !== true || !Number.isSafeInteger(deltaSync.conflicts) || deltaSync.conflicts < 0)
    blockers.push(blocker("delta_sync_not_verified"));
  if (deltaSync?.conflicts !== 0) blockers.push(blocker("delta_sync_conflicts", { count: deltaSync?.conflicts }));

  return blockers.length ? { ok: false, code: "commit_blocked", blockers } : {
    ok: true,
    code: "commit_gate_passed",
  if (!isValidIsoTimestamp(approvals?.approvedAt)) blockers.push(blocker("invalid_approval_timestamp"));
      fleetId: job.fleetId, jobId: job.jobId, expectedRevision: job.revision,
      sourceChecksum: job.sourceChecksum, mappingFingerprint: job.mappingFingerprint,
      datasetKeys: Object.freeze(datasets.map(d => d.key)),
      approvedBy: approvals.approvedBy, approvedAt: approvals.approvedAt
    })
  };
}
