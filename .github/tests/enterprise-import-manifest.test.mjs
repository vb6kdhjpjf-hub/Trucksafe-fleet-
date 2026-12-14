import test from "node:test";
import assert from "node:assert/strict";
import { assessEnterpriseImportRecord, createEnterpriseImportManifest, listEnterpriseImportDatasets, planEnterpriseImportChunks } from "../../lib/enterprise-import-manifest.mjs";

const fleetId = "00000000-0000-4000-8000-000000000001";
const sourceSha256 = "a".repeat(64);
const mappingFingerprint = "b".repeat(64);
const base = {
  fleetId, sourceSystem: "Legacy TMS", sourceSha256, mappingFingerprint,
  createdAt: "2026-12-09T10:00:00.000Z",
  datasets: [{ key: "vehicles", rowCount: 200 }, { key: "drivers", rowCount: 200 }]
};

test("catalog exposes supported enterprise datasets and review requirements", () => {
  const list = listEnterpriseImportDatasets();
  assert.ok(list.some(item => item.key === "trips" && item.maxRows >= 5_000_000));
  assert.ok(list.some(item => item.key === "invoices" && item.requiresFinancialReview));
  assert.ok(list.some(item => item.key === "vehicles" && item.requiresSafetyReview));
});

test("creates immutable tenant-scoped manifest with stable idempotency key", () => {
  const result = createEnterpriseImportManifest(base);
  assert.equal(result.ok, true);
  assert.equal(result.manifest.fleetId, fleetId);
  assert.equal(result.manifest.idempotencyKey, fleetId + ":" + sourceSha256 + ":" + mappingFingerprint);
  assert.equal(Object.isFrozen(result.manifest), true);
  assert.equal(Object.isFrozen(result.manifest.datasets), true);
});

test("rejects malformed tenant, source, hashes and timestamp", () => {
  assert.equal(createEnterpriseImportManifest({ ...base, fleetId: "bad" }).code, "invalid_fleet_id");
  assert.equal(createEnterpriseImportManifest({ ...base, sourceSystem: " " }).code, "invalid_source_system");
  assert.equal(createEnterpriseImportManifest({ ...base, sourceSha256: "nope" }).code, "invalid_source_checksum");
  assert.equal(createEnterpriseImportManifest({ ...base, mappingFingerprint: "x" }).code, "invalid_mapping_fingerprint");
  assert.equal(createEnterpriseImportManifest({ ...base, createdAt: "not a date" }).code, "invalid_created_at");
});

test("rejects unknown, duplicate, excessive or malformed dataset entries", () => {
  assert.equal(createEnterpriseImportManifest({ ...base, datasets: [{ key: "users", rowCount: 1 }] }).code, "unsupported_dataset");
  assert.equal(createEnterpriseImportManifest({ ...base, datasets: [{ key: "vehicles", rowCount: 1 }, { key: "vehicles", rowCount: 2 }] }).code, "duplicate_dataset");
  assert.equal(createEnterpriseImportManifest({ ...base, datasets: [{ key: "vehicles", rowCount: 100001 }] }).code, "dataset_row_limit");
  assert.equal(createEnterpriseImportManifest({ ...base, datasets: [{ key: "vehicles", rowCount: -1 }] }).code, "dataset_row_limit");
  assert.equal(createEnterpriseImportManifest({ ...base, datasets: [{ key: "vehicles", rowCount: 1, fileCount: -1 }] }).code, "invalid_file_counts");
});

test("plans deterministic bounded chunks for large fleet migration", () => {
  const manifest = createEnterpriseImportManifest({ ...base, datasets: [{ key: "vehicles", rowCount: 20001 }] }).manifest;
  const result = planEnterpriseImportChunks(manifest, { chunkSize: 5000 });
  assert.equal(result.ok, true);
  assert.equal(result.totalChunks, 5);
  assert.equal(result.totalRows, 20001);
  assert.deepEqual(result.chunks.map(chunk => chunk.limit), [5000, 5000, 5000, 5000, 1]);
  assert.equal(new Set(result.chunks.map(chunk => chunk.idempotencyKey)).size, 5);
});

test("rejects unsafe chunk plans and malformed manifests", () => {
  const manifest = createEnterpriseImportManifest(base).manifest;
  assert.equal(planEnterpriseImportChunks(manifest, { chunkSize: 0 }).code, "invalid_chunk_size");
  assert.equal(planEnterpriseImportChunks(manifest, { chunkSize: 1, maxChunks: 1 }).code, "chunk_plan_too_large");
  assert.equal(planEnterpriseImportChunks({ version: 2, datasets: [] }).code, "invalid_manifest");
});

test("never imports authentication credentials and flags safety/financial review", () => {
  assert.equal(assessEnterpriseImportRecord("drivers", { full_name: "Dana", password: "secret" }).code, "forbidden_credential_fields");
  const vehicle = assessEnterpriseImportRecord("vehicles", { registration_number: "123", gross_weight_kg: 40000 });
  assert.equal(vehicle.ok, true);
  assert.equal(vehicle.review.requiresSafetyReview, true);
  assert.deepEqual(vehicle.review.safetyFields, ["gross_weight_kg"]);
  const invoice = assessEnterpriseImportRecord("invoices", { external_invoice_id: "INV-1", total: 500 });
  assert.equal(invoice.review.requiresFinancialReview, true);
});

test("recursively rejects credentials hidden in nested objects and arrays", () => {
  const nested = assessEnterpriseImportRecord("drivers", {
    full_name: "Dana",
    integrations: [{ provider: "legacy", credentials: { apiKey: "do-not-import" } }]
  });
  assert.equal(nested.code, "forbidden_credential_fields");
  assert.deepEqual(nested.fields, ["integrations.0.credentials.apiKey"]);

  const auth = assessEnterpriseImportRecord("customers", {
    contacts: [{ metadata: { refresh_token: "do-not-import" } }]
  });
  assert.equal(auth.code, "forbidden_credential_fields");
  assert.deepEqual(auth.fields, ["contacts.0.metadata.refresh_token"]);
});

test("normalizes credential key spelling and casing", () => {
  assert.equal(
    assessEnterpriseImportRecord("drivers", { profile: { PRIVATE_KEY: "do-not-import" } }).code,
    "forbidden_credential_fields"
  );
});

test("bounds caller-supplied chunk limits and rejects forged duplicate datasets", () => {
  const manifest = createEnterpriseImportManifest(base).manifest;
  assert.equal(planEnterpriseImportChunks(manifest, { maxChunks: 100001 }).code, "invalid_max_chunks");
  assert.equal(
    planEnterpriseImportChunks({
      ...manifest,
      datasets: [manifest.datasets[0], manifest.datasets[0]]
    }).code,
    "duplicate_manifest_dataset"
  );
  assert.equal(
    planEnterpriseImportChunks({
      ...manifest,
      datasets: [{ ...manifest.datasets[0], rowCount: 100001 }]
    }).code,
    "invalid_manifest_dataset"
  );
});

test("rejects credential-like field variants and safely bounds cyclic objects", () => {
  const credentials = assessEnterpriseImportRecord("drivers", {
    integration: { oauthAccessToken: "x", clientSecret: "y" }
  });
  assert.equal(credentials.code, "forbidden_credential_fields");
  assert.deepEqual(credentials.fields.sort(), ["integration.clientSecret", "integration.oauthAccessToken"]);

  const cyclic = { full_name: "Dana" };
  cyclic.profile = cyclic;
  assert.equal(assessEnterpriseImportRecord("drivers", cyclic).ok, true);

  const huge = {};
  for (let index = 0; index < 10_001; index += 1) huge["field_" + index] = index;
  assert.equal(assessEnterpriseImportRecord("drivers", huge).code, "record_too_complex");
});

test("rejects invalid source metadata and attachment counts for datasets without attachment support", () => {
  assert.equal(createEnterpriseImportManifest({ ...base, sourceSystem: "legacy\nsource" }).code, "invalid_source_system");
  assert.equal(createEnterpriseImportManifest({
    ...base,
    datasets: [{ key: "vehicles", rowCount: 10, attachmentCount: 1 }]
  }).code, "attachments_not_supported");
  assert.equal(createEnterpriseImportManifest({
    ...base,
    datasets: [{ key: "documents", rowCount: 10, attachmentCount: 5_000_001 }]
  }).code, "invalid_file_counts");
  assert.equal(createEnterpriseImportManifest({
    ...base,
    datasets: [{ key: "documents", rowCount: 10, sourceDatasetId: 123 }]
  }).code, "invalid_source_dataset_id");
});

test("chunk planner rejects manifests with forged tenant or source identity", () => {
  const manifest = createEnterpriseImportManifest(base).manifest;
  assert.equal(planEnterpriseImportChunks({ ...manifest, fleetId: "not-a-uuid" }).code, "invalid_manifest_identity");
  assert.equal(planEnterpriseImportChunks({ ...manifest, sourceSha256: "c".repeat(64) }).code, "invalid_manifest_identity");
  assert.equal(planEnterpriseImportChunks({ ...manifest, idempotencyKey: "other-tenant:forged" }).code, "invalid_manifest_identity");
});
