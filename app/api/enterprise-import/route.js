import { createClient } from "@supabase/supabase-js";
import { createHash, randomUUID } from "node:crypto";
import { readJsonBodyLimited } from "../../../lib/request-body-limits.mjs";
import { resolveFleetApiAccess } from "../../../lib/fleet-api-access.mjs";

export const runtime = "nodejs";

const MAX_REQUEST_BYTES = 4 * 1024 * 1024;
const MAX_ROWS = 5000;
const CHUNK_SIZE = 250;
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;
const SCHEMA_FIELDS = {
  drivers: ["full_name", "phone", "license_number", "license_class", "license_expires_at", "status"],
  vehicles: [
    "registration_number", "make", "model", "year", "vehicle_type", "capacity_kg", "status",
    "odometer_km", "next_service_at", "test_due_at", "insurance_due_at", "registration_due_at",
    "notes", "height_cm", "width_cm", "length_cm", "gross_weight_kg", "empty_weight_kg",
    "axle_count", "trailer_count", "weight_per_axle_kg"
  ]
};

const NO_STORE_HEADERS = { "Cache-Control": "no-store, max-age=0" };

function jsonError(error, status = 400, extra = {}) {
  return Response.json({ ok: false, error, ...extra }, { status, headers: NO_STORE_HEADERS });
}

function safeSourceLabel(value) {
  const name = String(value || "enterprise-import.csv")
    .split(/[\\/]/).pop()
    .replace(/[\u0000-\u001f\u007f]/g, "_")
    .trim()
    .slice(0, 120);
  return name || "enterprise-import.csv";
}

function sha256(value) {
  return createHash("sha256").update(value, "utf8").digest("hex");
}

function isPlainObject(value) {
  return Boolean(value) && typeof value === "object" && !Array.isArray(value);
}

export async function POST(request) {
  if (!request.headers.get("content-type")?.toLowerCase().includes("application/json")) {
    return jsonError("content_type_must_be_json", 415);
  }

  const authorization = request.headers.get("authorization") || "";
  const token = authorization.startsWith("Bearer ") ? authorization.slice(7) : "";
  if (!token || token.length > 8192) return jsonError("AUTH_REQUIRED", 401);

  const supabaseUrl = process.env.NEXT_PUBLIC_SUPABASE_URL;
  const publishableKey = process.env.NEXT_PUBLIC_SUPABASE_ANON_KEY;
  if (!supabaseUrl || !publishableKey) return jsonError("DATABASE_NOT_CONFIGURED", 503);

  const db = createClient(supabaseUrl, publishableKey, {
    global: { headers: { Authorization: `Bearer ${token}` } },
    auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false }
  });
  const gate = await resolveFleetApiAccess(db, token, { allowedRoles: ["owner"] });
  if (gate.status === 401) return jsonError("AUTH_INVALID", 401);
  if (gate.status !== 200) return jsonError("FLEET_OWNER_REQUIRED", 403);
  const { membership } = gate.data;

  const bodyResult = await readJsonBodyLimited(request, MAX_REQUEST_BYTES);
  if (!bodyResult.ok) return jsonError(bodyResult.reason || bodyResult.error, bodyResult.status);

  const body = bodyResult.value;
  if (!isPlainObject(body)) return jsonError("invalid_request");
  if (body.fleetId && body.fleetId !== membership.fleet_id) return jsonError("FLEET_SCOPE_MISMATCH", 403);

  const fleetId = membership.fleet_id;

  if (body.action === "create") {
    const datasetKey = body.datasetKey;
    if (!Object.hasOwn(SCHEMA_FIELDS, datasetKey)) return jsonError("unsupported_dataset");
    if (typeof body.sourceChecksum !== "string" || !/^[a-f0-9]{64}$/.test(body.sourceChecksum)) {
      return jsonError("invalid_source_checksum");
    }
    if (!Number.isSafeInteger(body.expectedRows) || body.expectedRows < 1 || body.expectedRows > MAX_ROWS) {
      return jsonError("row_count_out_of_range");
    }
    if (!isPlainObject(body.mapping)) return jsonError("invalid_mapping");

    const mappingEntries = Object.entries(body.mapping)
      .filter(([, source]) => source !== "" && source !== null && source !== undefined);
    if (mappingEntries.some(([field, source]) =>
      !SCHEMA_FIELDS[datasetKey].includes(field) || !Number.isSafeInteger(source) || source < 0 || source >= 100
    )) return jsonError("invalid_mapping");

    const sourceIndexes = mappingEntries.map(([, source]) => source);
    if (new Set(sourceIndexes).size !== sourceIndexes.length) return jsonError("duplicate_source_column_mapping");
    const canonicalMapping = Object.fromEntries(mappingEntries.sort(([a], [b]) => a.localeCompare(b)));
    const requiredField = datasetKey === "drivers" ? "full_name" : "registration_number";
    if (!Object.hasOwn(canonicalMapping, requiredField)) return jsonError("required_mapping_missing");

    const mappingFingerprint = sha256(JSON.stringify(canonicalMapping));
    const schemaFingerprint = sha256(JSON.stringify({
      schema: "trucksafe-enterprise-import-inline-csv",
      version: 1,
      datasetKey,
      fields: SCHEMA_FIELDS[datasetKey]
    }));

    const sourceLabel = safeSourceLabel(body.fileName);
    if (!sourceLabel.toLowerCase().endsWith(".csv")) return jsonError("csv_file_name_required");

    const { data, error } = await db.rpc("create_enterprise_import_inline_csv_job", {
      p_fleet_id: fleetId,
      p_source_label: sourceLabel,
      p_source_checksum: body.sourceChecksum,
      p_mapping_fingerprint: mappingFingerprint,
      p_schema_fingerprint: schemaFingerprint,
      p_dataset_key: datasetKey,
      p_expected_rows: body.expectedRows,
      p_request_id: randomUUID()
    });

    if (error || !data?.job_id || !data?.dataset_id) return jsonError("import_job_creation_failed", 500);
    return Response.json({
      ok: true, jobId: data.job_id, datasetId: data.dataset_id,
      revision: data.revision, state: data.state
    }, { headers: NO_STORE_HEADERS });
  }

  if (body.action === "stage") {
    if (!UUID_RE.test(String(body.jobId || "")) || !UUID_RE.test(String(body.datasetId || "")) ||
        !UUID_RE.test(String(body.chunkId || ""))) return jsonError("invalid_import_chunk_identity");
    if (!Number.isSafeInteger(body.expectedRevision) || body.expectedRevision < 1) {
      return jsonError("invalid_import_revision");
    }
    if (!Array.isArray(body.rows) || body.rows.length < 1 || body.rows.length > CHUNK_SIZE) {
      return jsonError("chunk_row_count_out_of_range");
    }
    for (const row of body.rows) {
      if (!isPlainObject(row) || typeof row.source_record_id !== "string" ||
          !/^[1-9][0-9]{0,9}$/.test(row.source_record_id) || !isPlainObject(row.normalized_record)) {
        return jsonError("invalid_import_row_envelope");
      }
      if (Object.keys(row.normalized_record).length > 24) return jsonError("too_many_record_fields");
    }

    const { data, error } = await db.rpc("stage_enterprise_import_inline_csv_chunk", {
      p_fleet_id: fleetId,
      p_job_id: body.jobId,
      p_dataset_id: body.datasetId,
      p_expected_revision: body.expectedRevision,
      p_chunk_id: body.chunkId,
      p_rows: body.rows
    });
    if (error || !data || !Number.isSafeInteger(Number(data.revision))) {
      return jsonError("import_staging_failed", 409, { jobId: body.jobId, businessRowsChanged: false });
    }
    return Response.json({ ok: true, ...data, jobId: body.jobId, datasetId: body.datasetId }, { headers: NO_STORE_HEADERS });
  }

  if (body.action === "finalize") {
    if (!UUID_RE.test(String(body.jobId || "")) || !UUID_RE.test(String(body.datasetId || ""))) {
      return jsonError("invalid_import_job_identity");
    }
    if (!Number.isSafeInteger(body.expectedRevision) || body.expectedRevision < 1) {
      return jsonError("invalid_import_revision");
    }

    const { data, error } = await db.rpc("finalize_enterprise_import_inline_csv_job", {
      p_fleet_id: fleetId,
      p_job_id: body.jobId,
      p_dataset_id: body.datasetId,
      p_expected_revision: body.expectedRevision
    });
    if (error || !data?.state) {
      return jsonError("import_finalization_failed", 409, { jobId: body.jobId, businessRowsChanged: false });
    }
    return Response.json({
      ok: true, ...data, jobId: body.jobId, datasetId: body.datasetId, businessRowsChanged: false
    }, { headers: NO_STORE_HEADERS });
  }

  return jsonError("unsupported_action");
}
