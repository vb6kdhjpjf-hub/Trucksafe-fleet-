const UUID_PATTERN = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

export function shipmentStopAttemptStorageKey(userId, shipmentId, stopId) {
  if (![userId, shipmentId, stopId].every(value => typeof value === "string" && value.trim())) {
    throw new Error("A user, shipment and stop are required for a delivery attempt.");
  }
  return `trucksafe:shipment-stop:v1:${userId}:${shipmentId}:${stopId}`;
}

export function getOrCreateShipmentStopAttempt({
  storage,
  storageKey,
  payload,
  exceptionReason = null,
  createKey = () => globalThis.crypto.randomUUID()
}) {
  if (!storage || typeof storage.getItem !== "function" || typeof storage.setItem !== "function" || typeof storage.removeItem !== "function") {
    throw new Error("Secure retry storage is unavailable; the stop result was not submitted.");
  }
  if (!storageKey || !Array.isArray(payload) || payload.length === 0) {
    throw new Error("A storage key and complete stop-result payload are required.");
  }

  let raw;
  try {
    raw = storage?.getItem(storageKey);
  } catch {
    throw new Error("Secure retry storage is unavailable; the stop result was not submitted.");
  }

  if (raw !== null && raw !== undefined) {
    let existing;
    try { existing = JSON.parse(raw); } catch {
      throw new Error("A previous delivery attempt cannot be recovered safely. Do not submit a new attempt.");
    }
    if (!existing || !UUID_PATTERN.test(existing.eventKey || "") ||
        !Array.isArray(existing.payload) || existing.payload.length === 0 ||
        !(existing.exceptionReason === null || typeof existing.exceptionReason === "string")) {
      throw new Error("A previous delivery attempt is incomplete. Do not submit a new attempt.");
    }
    return { ...existing, reused: true };
  }

  const attempt = {
    eventKey: createKey(),
    payload: structuredClone(payload),
    exceptionReason: exceptionReason || null
  };
  if (!UUID_PATTERN.test(attempt.eventKey)) throw new Error("A secure delivery attempt identifier could not be created.");
  try {
    storage?.setItem(storageKey, JSON.stringify(attempt));
  } catch {
    throw new Error("The delivery attempt could not be saved for safe retry; nothing was submitted.");
  }
  return { ...attempt, reused: false };
}

export function clearShipmentStopAttempt(storage, storageKey, eventKey) {
  if (!storageKey || !eventKey) return;
  try {
    const raw = storage?.getItem(storageKey);
    if (!raw) return;
    const existing = JSON.parse(raw);
    if (existing?.eventKey === eventKey) storage.removeItem(storageKey);
  } catch {
    // A stale key is harmless; the server remains authoritative.
  }
}
