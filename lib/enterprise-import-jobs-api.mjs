import { authenticateEnterpriseImportRequest, authorizeEnterpriseImportFleetOwner } from "./enterprise-import-auth.mjs";
import { readJsonBodyLimited } from "./request-body-limits.mjs";
import { listEnterpriseImportDatasets } from "./enterprise-import-manifest.mjs";

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/iu;
const DATASET_KEYS = new Set(listEnterpriseImportDatasets().map(dataset => dataset.key));
const JOB_STATES = new Set(["draft", "uploaded", "quarantined", "validating", "needs_review", "ready", "committing", "reconciling", "cutover_pending", "completed", "failed", "cancelled"]);
const ALLOWED_FIELDS = new Set(["fleetId", "sourceType", "sourceLabel", "datasetKeys", "idempotencyKey"]);

function result(status, body) {
  return { status, body, headers: { "Cache-Control": "no-store, max-age=0" } };
}

function badRequest(code) {
  return result(400, { error: code });
}

export async function handleCreateEnterpriseImportJob(request, {
  env = process.env,
  createSupabaseClient
} = {}) {
  if (!request?.headers?.get?.("content-type")?.toLowerCase().includes("application/json")) {
    return result(415, { error: "json_content_type_required" });
  }

  const auth = await authenticateEnterpriseImportRequest(request, {
    env,
    ...(createSupabaseClient ? { createSupabaseClient } : {})
  });
  if (!auth.ok) return result(auth.status, { error: auth.code });

  const parsed = await readJsonBodyLimited(request, 4096);
  if (!parsed.ok) {
    return result(parsed.status, {
      error: parsed.status === 413 ? "request_body_too_large" : "invalid_json_body"
    });
  }
  const raw = parsed.value;
  if (!raw || typeof raw !== "object" || Array.isArray(raw)) return badRequest("invalid_request");
  if (Object.keys(raw).some(key => !ALLOWED_FIELDS.has(key))) return badRequest("unsupported_request_field");

  if (typeof raw.fleetId !== "string" || !UUID.test(raw.fleetId)) return badRequest("invalid_fleet_selection");
  if (raw.sourceType !== "file_bundle") return badRequest("source_type_not_enabled");
  if (raw.sourceLabel !== undefined && raw.sourceLabel !== null &&
      (typeof raw.sourceLabel !== "string" || raw.sourceLabel.length > 120 ||
       /[\u0000-\u001f\u007f]/u.test(raw.sourceLabel))) {
    return badRequest("invalid_source_label");
  }
  if (!Array.isArray(raw.datasetKeys) || raw.datasetKeys.length < 1 || raw.datasetKeys.length > 12 ||
      raw.datasetKeys.some(key => typeof key !== "string" || !DATASET_KEYS.has(key)) ||
      new Set(raw.datasetKeys).size !== raw.datasetKeys.length) {
    return badRequest("invalid_dataset_selection");
  }
  if (typeof raw.idempotencyKey !== "string" || !UUID.test(raw.idempotencyKey)) {
    return badRequest("invalid_idempotency_key");
  }

  const owner = await authorizeEnterpriseImportFleetOwner(
    auth.supabase,
    auth.userId,
    raw.fleetId.toLowerCase()
  );
  if (!owner.ok) return result(owner.status, { error: owner.code });

  let rpc;
  try {
    rpc = await auth.supabase.rpc("create_enterprise_import_job", {
      p_fleet_id: owner.fleetId,
      p_source_type: "file_bundle",
      p_source_label: typeof raw.sourceLabel === "string" ? raw.sourceLabel.trim() || null : null,
      p_dataset_keys: [...raw.datasetKeys],
      p_idempotency_key: raw.idempotencyKey.toLowerCase()
    });
  } catch {
    return result(503, { error: "import_job_service_unavailable" });
  }

  if (rpc?.error) {
    if (rpc.error.code === "42501") return result(403, { error: "migration_permission_required" });
    if (rpc.error.code === "22023") return badRequest("invalid_import_job_request");
    if (rpc.error.code === "23505") return result(409, { error: "import_job_conflict" });
    return result(503, { error: "import_job_service_unavailable" });
  }

  const job = rpc?.data;
  if (!job || typeof job !== "object" || Array.isArray(job) ||
      typeof job.job_id !== "string" || !UUID.test(job.job_id) ||
      !JOB_STATES.has(job.state) ||
      !Number.isSafeInteger(job.revision) || job.revision < 1 ||
      !Array.isArray(job.dataset_keys) ||
      job.dataset_keys.length !== raw.datasetKeys.length ||
      job.dataset_keys.some(key => typeof key !== "string" || !DATASET_KEYS.has(key)) ||
      [...job.dataset_keys].sort().join("|") !== [...raw.datasetKeys].sort().join("|") ||
      typeof job.replayed !== "boolean") {
    return result(503, { error: "invalid_import_job_service_response" });
  }

  return result(job.replayed ? 200 : 201, {
    request_id: raw.idempotencyKey.toLowerCase(),
    job: {
      id: job.job_id,
      state: job.state,
      revision: job.revision,
      dataset_keys: job.dataset_keys,
      replayed: job.replayed
    }
  });
}

const DATASET_STATES = new Set(["pending", "discovered", "validating", "staged", "applying", "reconciled", "failed", "skipped"]);

export async function handleGetEnterpriseImportJob(request, jobId, {
  env = process.env,
  createSupabaseClient
} = {}) {
  const auth = await authenticateEnterpriseImportRequest(request, {
    env,
    ...(createSupabaseClient ? { createSupabaseClient } : {})
  });
  if (!auth.ok) return result(auth.status, { error: auth.code });

  let url;
  try {
    url = new URL(request.url);
  } catch {
    return badRequest("invalid_request_url");
  }
  const allowedParams = new Set(["fleetId"]);
  if ([...url.searchParams.keys()].some(key => !allowedParams.has(key))) {
    return badRequest("unsupported_query_parameter");
  }
  const fleetId = url.searchParams.get("fleetId");
  if (typeof jobId !== "string" || !UUID.test(jobId) ||
      typeof fleetId !== "string" || !UUID.test(fleetId)) {
    return badRequest("invalid_job_selection");
  }

  const owner = await authorizeEnterpriseImportFleetOwner(auth.supabase, auth.userId, fleetId.toLowerCase());
  if (!owner.ok) return result(owner.status, { error: owner.code });

  let jobQuery;
  try {
    jobQuery = await auth.supabase
      .from("enterprise_import_jobs")
      .select("id,state,revision,source_type,source_label,created_at,updated_at")
      .eq("id", jobId.toLowerCase())
      .eq("fleet_id", owner.fleetId)
      .maybeSingle();
  } catch {
    return result(503, { error: "import_job_service_unavailable" });
  }
  if (jobQuery?.error) return result(503, { error: "import_job_service_unavailable" });
  const job = jobQuery?.data;
  if (!job) return result(404, { error: "import_job_not_found" });
  if (job.id !== jobId.toLowerCase() || !JOB_STATES.has(job.state) ||
      !Number.isSafeInteger(job.revision) || job.revision < 1 ||
      job.source_type !== "file_bundle") {
    return result(503, { error: "invalid_import_job_service_response" });
  }

  let datasetQuery;
  try {
    datasetQuery = await auth.supabase
      .from("enterprise_import_datasets")
      .select("dataset_key,state,discovered_count,accepted_count,rejected_count,duplicate_count,review_required_count,safe_error_code,updated_at")
      .eq("job_id", job.id)
      .eq("fleet_id", owner.fleetId)
      .order("dataset_key", { ascending: true });
  } catch {
    return result(503, { error: "import_job_service_unavailable" });
  }
  if (datasetQuery?.error || !Array.isArray(datasetQuery?.data)) {
    return result(503, { error: "import_job_service_unavailable" });
  }

  if (datasetQuery.data.length < 1 || datasetQuery.data.length > 12) {
    return result(503, { error: "invalid_import_job_service_response" });
  }
  const datasets = [];
  const seenDatasetKeys = new Set();
  for (const row of datasetQuery.data) {
    if (seenDatasetKeys.has(row?.dataset_key)) {
      return result(503, { error: "invalid_import_job_service_response" });
    }
    seenDatasetKeys.add(row?.dataset_key);
    if (!row || !DATASET_KEYS.has(row.dataset_key) || !DATASET_STATES.has(row.state)) {
      return result(503, { error: "invalid_import_job_service_response" });
    }
    const counts = {};
    for (const [field, value] of Object.entries({
      discovered: row.discovered_count,
      accepted: row.accepted_count,
      rejected: row.rejected_count,
      duplicates: row.duplicate_count,
      review_required: row.review_required_count
    })) {
      const count = typeof value === "string" && /^\\d+$/u.test(value) ? Number(value) : value;
      if (!Number.isSafeInteger(count) || count < 0) {
        return result(503, { error: "invalid_import_job_service_response" });
      }
      counts[field] = count;
    }
    datasets.push({
      key: row.dataset_key,
      state: row.state,
      ...counts,
      safe_error_code: typeof row.safe_error_code === "string" && /^[a-z0-9_]{1,80}$/iu.test(row.safe_error_code)
        ? row.safe_error_code
        : null,
      updated_at: typeof row.updated_at === "string" ? row.updated_at : null
    });
  }

  const safeSourceLabel = typeof job.source_label === "string" &&
    job.source_label.length <= 120 && !/[\\u0000-\\u001f\\u007f]/u.test(job.source_label)
    ? job.source_label
    : null;

  return result(200, {
    job: {
      id: job.id,
      state: job.state,
      revision: job.revision,
      source_type: job.source_type,
      source_label: safeSourceLabel,
      created_at: typeof job.created_at === "string" ? job.created_at : null,
      updated_at: typeof job.updated_at === "string" ? job.updated_at : null,
      datasets
    }
  });
}
