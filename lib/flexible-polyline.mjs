const MAX_ENCODED_LENGTH = 2_000_000;
const DEFAULT_MAX_POINTS = 100_000;

function decodeUnsigned(encoded, state) {
  let result = 0;
  let shift = 0;
  while (true) {
    if (state.index >= encoded.length || shift > 50) throw new Error("invalid_varint");
    const code = encoded.charCodeAt(state.index++);
    if (code < 63 || code > 126) throw new Error("invalid_character");
    const byte = code - 63;
    result += (byte & 0x1f) * (2 ** shift);
    if (!Number.isSafeInteger(result)) throw new Error("integer_overflow");
    if (byte < 0x20) return result;
    shift += 5;
  }
}

function decodeSigned(value) {
  const magnitude = Math.floor(value / 2);
  return value % 2 === 1 ? -magnitude - 1 : magnitude;
}

export function decodeFlexiblePolyline(encoded, { maxPoints = DEFAULT_MAX_POINTS } = {}) {
  if (typeof encoded !== "string" || !encoded.length || encoded.length > MAX_ENCODED_LENGTH) return [];
  if (!Number.isSafeInteger(maxPoints) || maxPoints < 1 || maxPoints > DEFAULT_MAX_POINTS) return [];

  try {
    const state = { index: 0 };
    const version = decodeUnsigned(encoded, state);
    if (version !== 1) return [];
    const precision = decodeUnsigned(encoded, state);
    const thirdDimension = decodeUnsigned(encoded, state);
    const thirdDimensionPrecision = decodeUnsigned(encoded, state);
    if (precision > 15 || thirdDimension > 7 || thirdDimensionPrecision > 15) return [];

    const factor = 10 ** precision;
    let lat = 0;
    let lng = 0;
    let z = 0;
    const points = [];
    while (state.index < encoded.length) {
      lat += decodeSigned(decodeUnsigned(encoded, state));
      lng += decodeSigned(decodeUnsigned(encoded, state));
      if (!Number.isSafeInteger(lat) || !Number.isSafeInteger(lng)) return [];
      if (thirdDimension) {
        z += decodeSigned(decodeUnsigned(encoded, state));
        if (!Number.isSafeInteger(z)) return [];
      }
      const latitude = lat / factor;
      const longitude = lng / factor;
      if (!Number.isFinite(latitude) || !Number.isFinite(longitude) ||
          latitude < -90 || latitude > 90 || longitude < -180 || longitude > 180) return [];
      points.push([latitude, longitude]);
      if (points.length > maxPoints) return [];
    }
    return points;
  } catch {
    return [];
  }
}
