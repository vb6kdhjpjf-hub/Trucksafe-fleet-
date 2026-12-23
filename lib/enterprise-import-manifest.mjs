const DATASET_POLICIES = Object.freeze({
  drivers: { maxRows: 100_000, identity: ["source_id", "license_number"], sensitive: ["password", "password_hash", "access_token", "refresh_token", "session_token"] },
  vehicles: { maxRows: 100_000, identity: ["source_id", "registration_number"], safetyReview: ["height_cm", "width_cm", "length_cm", "gross_weight_kg", "empty_weight_kg", "axle_count", "weight_per_axle_kg"] },
  customers: { maxRows: 500_000, identity: ["source_id", "customer_number", "tax_id"] },
  jobs: { maxRows: 1_000_000, identity: ["source_id", "external_job_number"] },
  trips: { maxRows: 5_000_000, identity: ["source_id", "external_trip_id"] },
  delivery_documents: { maxRows: 2_000_000, identity: ["source_id", "external_document_id"], attachments: true },
  fuel_transactions: { maxRows: 5_000_000, identity: ["source_id", "external_transaction_id"] },
  expenses: { maxRows: 5_000_000, identity: ["source_id", "external_expense_id"] },
  maintenance_records: { maxRows: 2_000_000, identity: ["source_id", "external_work_order_id"] },
  invoices: { maxRows: 2_000_000, identity: ["source_id", "external_invoice_id"], financialReview: true },
  payments: { maxRows: 2_000_000, identity: ["source_id", "external_payment_id"], financialReview: true },
  documents: { maxRows: 5_000_000, identity: ["source_id", "external_document_id"], attachments: true }
});

const SHA256 = /^[a-f0-9]{64}$/iu;
const UUID = /^[a-f0-9]{8}-[a-f0-9]{4}-[1-8][a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$/iu;
const FORBIDDEN_KEYS = new Set(["password", "passwordhash", "accesstoken", "refreshtoken", "sessiontoken", "secret", "apikey", "privatekey", "clientsecret", "authorization"]);
const MAX_RECORD_NODES = 10_000;

function findForbiddenCredentialFields(record) {
  const forbidden = [];
  const seen = new WeakSet();
  const stack = [{ value: record, path: "" }];
  let visited = 0;
  while (stack.length) {
    const current = stack.pop();
    if (!current.value || typeof current.value !== "object") continue;
    if (seen.has(current.value)) continue;
    seen.add(current.value);
    for (const [key, value] of Object.entries(current.value)) {
      visited += 1;
      if (visited > MAX_RECORD_NODES) return { error: "record_too_complex" };
      const normalizedKey = key.toLowerCase().replace(/[^a-z0-9]/gu, "");
      const path = current.path ? current.path + "." + key : key;
      const credentialLike = FORBIDDEN_KEYS.has(normalizedKey) || normalizedKey.includes("password") || normalizedKey.includes("secret") || normalizedKey.endsWith("token") || normalizedKey.endsWith("apikey") || normalizedKey.endsWith("privatekey");
      if (credentialLike) forbidden.push(path);
      if (value && typeof value === "object") stack.push({ value, path });
    }
  }
  return { fields: forbidden };
}

function fail(code, details = {}) { return { ok: false, code, ...details }; }

export function listEnterpriseImportDatasets() {
  return Object.entries(DATASET_POLICIES).map(([key, policy]) => ({
    key, maxRows: policy.maxRows, identityCandidates: [...policy.identity],
    requiresSafetyReview: Boolean(policy.safetyReview),
    requiresFinancialReview: Boolean(policy.financialReview),
    supportsAttachments: Boolean(policy.attachments)
  }));
}

export function createEnterpriseImportManifest({ fleetId, sourceSystem, sourceSha256, mappingFingerprint, datasets, createdAt, schemaVersion = 1 } = {}) {
  if (typeof fleetId !== "string" || !UUID.test(fleetId)) return fail("invalid_fleet_id");
  if (typeof sourceSystem !== "string" || !sourceSystem.trim() || sourceSystem.length > 120 || [...sourceSystem].some(character => { const code = character.charCodeAt(0); return code < 32 || code === 127; })) return fail("invalid_source_system");
  if (!SHA256.test(sourceSha256 || "")) return fail("invalid_source_checksum");
  if (!SHA256.test(mappingFingerprint || "")) return fail("invalid_mapping_fingerprint");
  if (!Number.isSafeInteger(schemaVersion) || schemaVersion < 1) return fail("invalid_schema_version");
  const timestamp = new Date(createdAt);
  if (!createdAt || !Number.isFinite(timestamp.getTime())) return fail("invalid_created_at");
  if (!Array.isArray(datasets) || datasets.length === 0 || datasets.length > Object.keys(DATASET_POLICIES).length) return fail("invalid_datasets");
  const seen = new Set();
  const normalized = [];
  for (const dataset of datasets) {
    if (!dataset || typeof dataset !== "object" || Array.isArray(dataset)) return fail("invalid_dataset");
    const { key, rowCount, fileCount = 0, attachmentCount = 0, sourceDatasetId = null } = dataset;
    const policy = DATASET_POLICIES[key];
    if (!policy) return fail("unsupported_dataset", { dataset: key });
    if (seen.has(key)) return fail("duplicate_dataset", { dataset: key });
    seen.add(key);
    if (!Number.isSafeInteger(rowCount) || rowCount < 0 || rowCount > policy.maxRows) return fail("dataset_row_limit", { dataset: key, maxRows: policy.maxRows });
    if (!Number.isSafeInteger(fileCount) || fileCount < 0 || fileCount > 10_000 || !Number.isSafeInteger(attachmentCount) || attachmentCount < 0 || attachmentCount > 5_000_000) return fail("invalid_file_counts", { dataset: key });
    if (attachmentCount > 0 && !policy.attachments) return fail("attachments_not_supported", { dataset: key });
    if (sourceDatasetId !== null && sourceDatasetId !== undefined && (typeof sourceDatasetId !== "string" || sourceDatasetId.length > 200 || [...sourceDatasetId].some(character => { const code = character.charCodeAt(0); return code < 32 || code === 127; }))) return fail("invalid_source_dataset_id", { dataset: key });
    normalized.push(Object.freeze({
      key, rowCount, fileCount, attachmentCount,
      sourceDatasetId: sourceDatasetId || null,
      identityCandidates: [...policy.identity],
      requiresSafetyReview: Boolean(policy.safetyReview),
      requiresFinancialReview: Boolean(policy.financialReview),
      supportsAttachments: Boolean(policy.attachments)
    }));
  }
  return { ok: true, manifest: Object.freeze({
    version: 1, schemaVersion, fleetId: fleetId.toLowerCase(),
    sourceSystem: sourceSystem.trim(), sourceSha256: sourceSha256.toLowerCase(),
    mappingFingerprint: mappingFingerprint.toLowerCase(),
    idempotencyKey: fleetId.toLowerCase() + ":" + sourceSha256.toLowerCase() + ":" + mappingFingerprint.toLowerCase(),
    createdAt: timestamp.toISOString(), datasets: Object.freeze(normalized)
  }) };
}

export function planEnterpriseImportChunks(manifest, { chunkSize = 1000, maxChunks = 100_000 } = {}) {
  if (!manifest || manifest.version !== 1 || !Array.isArray(manifest.datasets)) return fail("invalid_manifest");
  if (!Number.isSafeInteger(chunkSize) || chunkSize < 1 || chunkSize > 10_000) return fail("invalid_chunk_size");
  if (!Number.isSafeInteger(maxChunks) || maxChunks < 1 || maxChunks > 100_000) return fail("invalid_max_chunks");
  if (!UUID.test(manifest.fleetId || "") || !SHA256.test(manifest.sourceSha256 || "") || !SHA256.test(manifest.mappingFingerprint || "") ||
      !Number.isSafeInteger(manifest.schemaVersion) || manifest.schemaVersion < 1) return fail("invalid_manifest_identity");
  const expectedIdempotencyKey = manifest.fleetId.toLowerCase() + ":" + manifest.sourceSha256.toLowerCase() + ":" + manifest.mappingFingerprint.toLowerCase();
  if (manifest.idempotencyKey !== expectedIdempotencyKey || manifest.idempotencyKey.length > 300) return fail("invalid_manifest_identity");
  const chunks = [];
  const seenDatasets = new Set();
  for (const dataset of manifest.datasets) {
    const policy = DATASET_POLICIES[dataset?.key];
    if (!policy || !Number.isSafeInteger(dataset.rowCount) || dataset.rowCount < 0 || dataset.rowCount > policy.maxRows) return fail("invalid_manifest_dataset");
    if (seenDatasets.has(dataset.key)) return fail("duplicate_manifest_dataset", { dataset: dataset.key });
    seenDatasets.add(dataset.key);
    for (let offset = 0; offset < dataset.rowCount; offset += chunkSize) {
      chunks.push(Object.freeze({
        dataset: dataset.key, offset, limit: Math.min(chunkSize, dataset.rowCount - offset),
        idempotencyKey: manifest.idempotencyKey + ":" + dataset.key + ":" + offset
      }));
      if (chunks.length > maxChunks) return fail("chunk_plan_too_large", { maxChunks });
    }
  }
  return { ok: true, chunks: Object.freeze(chunks), totalChunks: chunks.length, totalRows: manifest.datasets.reduce((sum, item) => sum + item.rowCount, 0) };
}

export function assessEnterpriseImportRecord(datasetKey, record) {
  const policy = DATASET_POLICIES[datasetKey];
  if (!policy) return fail("unsupported_dataset");
  if (!record || typeof record !== "object" || Array.isArray(record)) return fail("invalid_record");
  const credentialScan = findForbiddenCredentialFields(record);
  if (credentialScan.error) return fail(credentialScan.error);
  if (credentialScan.fields.length) return fail("forbidden_credential_fields", { fields: credentialScan.fields });
  const safetyFieldsPresent = (policy.safetyReview || []).filter(field => record[field] !== undefined && record[field] !== null && record[field] !== "");
  const identityCandidatesPresent = policy.identity.filter(field => record[field] !== undefined && record[field] !== null && String(record[field]).trim() !== "");
  return {
    ok: true,
    review: {
      requiresSafetyReview: safetyFieldsPresent.length > 0,
      safetyFields: safetyFieldsPresent,
      requiresFinancialReview: Boolean(policy.financialReview),
      missingIdentity: identityCandidatesPresent.length === 0,
      identityCandidatesPresent
    }
  };
}
