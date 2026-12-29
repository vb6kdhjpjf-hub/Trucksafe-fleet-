import { createHash, randomUUID } from "node:crypto";
import { readJsonBodyLimited } from "../../../../lib/request-body-limits.mjs";
import { parseEnterpriseCsv } from "../../../../lib/enterprise-import-csv.mjs";
import { validateEnterpriseImportRows } from "../../../../lib/enterprise-import-mapping.mjs";
import {
  authenticateEnterpriseImportRequest,
  authorizeEnterpriseImportFleetOwner
} from "../../../../lib/enterprise-import-auth.mjs";

export const runtime = "nodejs";

const MAX_CSV_BYTES = 20 * 1024 * 1024;
const MAX_REQUEST_BYTES = 22 * 1024 * 1024;
const MAX_ROWS = 5000;
const CHUNK_SIZE = 250;

const SCHEMA_FIELDS = {
  drivers: ["full_name", "phone", "license_number", "license_class", "license_expires_at", "status"],
  vehicles: [
    "registration_number", "make", "model", "year", "vehicle_type", "capacity_kg", "status",
    "odometer_km", "next_service_at", "test_due_at", "insurance_due_at", "registration_due_at",
    "notes", "height_cm", "width_cm", "length_cm", "gross_weight_kg", "empty_weight_kg",
    "axle_count", "trailer_count", "weight_per_axle_kg"
  ]
};

function jsonError(error, status = 400, extra = {}) {
  return Response.json({ ok: false, error, ...extra }, { status });
}

function sha256(value) {
  return createHash("sha256").update(value, "utf8").digest("hex");
}

function safeSourceLabel(value) {
  const name = String(value || "enterprise-import.csv")
    .split(/[\\/]/).pop()
    .replace(/[\u0000-\u001f\u007f]/g, "_")
    .trim()
    .slice(0, 120);
  return name || "enterprise-import.csv";
}

export async function POST(request) {
  const contentType = request.headers.get("content-type") || "";
  if (!contentType.toLowerCase().includes("application/json")) {
    return jsonError("content_type_must_be_json", 415);
  }

  const bodyResult = await readJsonBodyLimited(request, MAX_REQUEST_BYTES);
  if (!bodyResult.ok) return jsonError(bodyResult.error, bodyResult.status);

  const body = bodyResult.value;
  if (!body || typeof body !== "object" || Array.isArray(body)) {
    return jsonError("invalid_request");
  }

  const fleetId = typeof body.fleetId === "string" ? body.fleetId : "";
  const datasetKey = body.datasetKey;
  const csvText = body.csvText;
  const mapping = body.mapping;
  const fileName = body.fileName;

  if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(fleetId)) {
    return jsonError("invalid_fleet_id");
  }
  if (!Object.hasOwn(SCHEMA_FIELDS, datasetKey)) return jsonError("unsupported_dataset");
  if (typeof csvText !== "string" || !csvText.trim()) return jsonError("csv_text_required");
  if (Buffer.byteLength(csvText, "utf8") > MAX_CSV_BYTES) return jsonError("file_too_large", 413);
  if (csvText.includes("\u0000")) return jsonError("binary_content_not_supported");
  if (!mapping || typeof mapping !== "object" || Array.isArray(mapping)) return jsonError("invalid_mapping");

  const auth = await authenticateEnterpriseImportRequest(request);
  if (!auth.ok) return jsonError(auth.error, auth.status);

  const authorization = await authorizeEnterpriseImportFleetOwner(auth.supabase, auth.userId, fleetId);
  if (!authorization.ok) return jsonError(authorization.error, authorization.status);

  const parsed = parseEnterpriseCsv(csvText, {
    maxBytes: MAX_CSV_BYTES,
    maxRows: MAX_ROWS,
    maxColumns: 100,
    maxFieldLength: 10000
  });
  if (!parsed.ok) return jsonError(parsed.error);
  if (parsed.rows.length < 1 || parsed.rows.length > MAX_ROWS) return jsonError("row_count_out_of_range");

  const validation = validateEnterpriseImportRows(parsed, datasetKey, { fields: mapping });
  if (!validation.ok) return jsonError(validation.error || "validation_failed", 422, {
    missingRequiredFields: validation.missingRequiredFields || []
  });

  const canonicalMapping = Object.fromEntries(
    Object.entries(mapping)
      .filter(([, source]) => source !== "" && source !== null && source !== undefined)
      .sort(([left], [right]) => left.localeCompare(right))
      .map(([field, source]) => [field, Number(source)])
  );
  const sourceChecksum = sha256(csvText);
  const mappingFingerprint = sha256(JSON.stringify(canonicalMapping));
  const schemaFingerprint = sha256(JSON.stringify({
    schema: "trucksafe-enterprise-import-inline-csv",
    version: 1,
    datasetKey,
    fields: SCHEMA_FIELDS[datasetKey]
  }));
  const sourceLabel = safeSourceLabel(fileName);
  const requestId = randomUUID();

  const { data: job, error: createError } = await auth.supabase.rpc(
    "create_enterprise_import_inline_csv_job",
    {
      p_fleet_id: fleetId,
      p_source_label: sourceLabel,
      p_source_checksum: sourceChecksum,
      p_mapping_fingerprint: mappingFingerprint,
      p_schema_fingerprint: schemaFingerprint,
      p_dataset_key: datasetKey,
      p_expected_rows: validation.rows.length,
      p_request_id: requestId
    }
  );

  if (createError || !job?.job_id || !job?.dataset_id) {
    return jsonError("import_job_creation_failed", 500);
  }

  let revision = Number(job.revision);
  const stagingRows = validation.rows.map(row => ({
    source_record_id: String(row.rowNumber),
    normalized_record: row.errors.length
      ? { ...row.data, _source_row_error: row.errors.map(error => error.code).join(",") }
      : row.data
  }));

  for (let offset = 0; offset < stagingRows.length; offset += CHUNK_SIZE) {
    const chunk = stagingRows.slice(offset, offset + CHUNK_SIZE);
    const chunkId = randomUUID();
    const { data: staged, error: stageError } = await auth.supabase.rpc(
      "stage_enterprise_import_inline_csv_chunk",
      {
        p_fleet_id: fleetId,
        p_job_id: job.job_id,
        p_dataset_id: job.dataset_id,
        p_expected_revision: revision,
        p_chunk_id: chunkId,
        p_rows: chunk
      }
    );

    if (stageError || !staged || !Number.isSafeInteger(Number(staged.revision))) {
      return jsonError("import_staging_incomplete", 500, {
        jobId: job.job_id,
        partial: true,
        businessRowsChanged: false
      });
    }
    revision = Number(staged.revision);
  }

  const { data: finalized, error: finalizeError } = await auth.supabase.rpc(
    "finalize_enterprise_import_inline_csv_job",
    {
      p_fleet_id: fleetId,
      p_job_id: job.job_id,
      p_dataset_id: job.dataset_id,
      p_expected_revision: revision
    }
  );

  if (finalizeError || !finalized?.state) {
    return jsonError("import_finalization_incomplete", 500, {
      jobId: job.job_id,
      partial: true,
      businessRowsChanged: false
    });
  }

  return Response.json({
    ok: true,
    jobId: job.job_id,
    datasetId: job.dataset_id,
    state: finalized.state,
    revision: finalized.revision,
    total: validation.rows.length,
    acceptedCount: finalized.accepted_count,
    rejectedCount: finalized.rejected_count,
    duplicateCount: finalized.duplicate_count,
    reviewRequiredCount: finalized.review_required_count,
    sourceFileStored: false,
    businessRowsChanged: false
  });
}
