export function normalizeDeliveryGpsCoordinates(latitude, longitude) {
  if (typeof latitude !== "number" || typeof longitude !== "number" ||
      !Number.isFinite(latitude) || !Number.isFinite(longitude) ||
      latitude < -90 || latitude > 90 || longitude < -180 || longitude > 180) {
    return null;
  }
  // The database stores NUMERIC(9,6). Normalize before sending so an
  // idempotent retry compares the exact same persisted coordinate values.
  return {
    latitude: Number(latitude.toFixed(6)),
    longitude: Number(longitude.toFixed(6))
  };
}

export function normalizeDeliveryGpsEvidence(latitude, longitude, fixTimestampMs, accuracyM) {
  const coordinates = normalizeDeliveryGpsCoordinates(latitude, longitude);
  if (!coordinates) return null;

  // Browser metadata is optional and remains device-reported/unverified.
  // Invalid or unavailable metadata is omitted rather than blocking delivery.
  const normalizedTimestamp = Number.isSafeInteger(fixTimestampMs) &&
    fixTimestampMs >= 0 && fixTimestampMs <= 253402300799999
    ? fixTimestampMs
    : null;
  const normalizedAccuracy = typeof accuracyM === "number" &&
    Number.isFinite(accuracyM) && accuracyM > 0 && accuracyM <= 999999999.999
    ? Number(accuracyM.toFixed(3))
    : null;

  return {
    ...coordinates,
    fixTimestampMs: normalizedTimestamp,
    accuracyM: normalizedAccuracy
  };
}
