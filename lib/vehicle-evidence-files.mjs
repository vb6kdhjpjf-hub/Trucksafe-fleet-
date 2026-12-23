export const VEHICLE_EVIDENCE_MAX_BYTES = 8 * 1024 * 1024;
export const VEHICLE_EVIDENCE_MIME_TYPES = Object.freeze([
  "application/pdf",
  "image/jpeg",
  "image/png",
  "image/webp"
]);

export function validateVehicleEvidenceFile(file) {
  if (!file || !Number.isFinite(file.size) || file.size <= 0 ||
      !VEHICLE_EVIDENCE_MIME_TYPES.includes(file.type)) {
    return "invalid_file";
  }
  if (file.size > VEHICLE_EVIDENCE_MAX_BYTES) return "too_large";
  return null;
}
