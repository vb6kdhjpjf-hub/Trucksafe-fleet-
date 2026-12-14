import test from "node:test";
import assert from "node:assert/strict";
import { validateVehicleEvidenceFile, VEHICLE_EVIDENCE_MAX_BYTES } from "../../lib/vehicle-evidence-files.mjs";

const file = (type, size) => ({ type, size });

test("accepts supported PDF and image evidence at the exact size limit", () => {
  for (const type of ["application/pdf", "image/jpeg", "image/png", "image/webp"]) {
    assert.equal(validateVehicleEvidenceFile(file(type, VEHICLE_EVIDENCE_MAX_BYTES)), null);
  }
});

test("rejects unsupported formats, empty files, and missing file metadata", () => {
  for (const candidate of [null, {}, file("image/svg+xml", 100), file("application/octet-stream", 100), file("image/jpeg", 0), file("image/png", -1)]) {
    assert.equal(validateVehicleEvidenceFile(candidate), "invalid_file");
  }
});

test("rejects files larger than eight megabytes", () => {
  assert.equal(validateVehicleEvidenceFile(file("application/pdf", VEHICLE_EVIDENCE_MAX_BYTES + 1)), "too_large");
});
