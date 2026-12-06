export const CREATE_REQUEST_ATTEMPT_TTL_MS = 30 * 24 * 60 * 60 * 1000;
const MAX_PENDING_ATTEMPTS = 50;
const UUID_PATTERN = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-8][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

export function createRequestStorageKey(operation, fleetId, userId) {
  if (!operation || !fleetId || !userId) throw new Error("Operation, fleet and user are required.");
  return `trucksafe:create-request:v1:${operation}:${fleetId}:${userId}`;
}

export async function fingerprintCreateRequest(payload, cryptoProvider = globalThis.crypto) {
  if (!cryptoProvider?.subtle?.digest) {
    throw new Error("Secure request fingerprinting is unavailable in this browser.");
  }
  const bytes = new TextEncoder().encode(JSON.stringify(payload));
  const digest = await cryptoProvider.subtle.digest("SHA-256", bytes);
  return Array.from(new Uint8Array(digest), byte => byte.toString(16).padStart(2, "0")).join("");
}

function readAttempts(storage, storageKey, now) {
  try {
    const parsed = JSON.parse(storage?.getItem(storageKey) || "[]");
    if (!Array.isArray(parsed)) return [];
    return parsed.filter(item =>
      item &&
      typeof item.fingerprint === "string" &&
      /^[0-9a-f]{64}$/i.test(item.fingerprint) &&
      typeof item.key === "string" &&
      UUID_PATTERN.test(item.key) &&
      Number.isFinite(item.createdAt) &&
      item.createdAt <= now &&
      now - item.createdAt <= CREATE_REQUEST_ATTEMPT_TTL_MS
    ).slice(-MAX_PENDING_ATTEMPTS);
  } catch {
    return [];
  }
}

export function getOrCreateCreateRequestAttempt({
  storage,
  storageKey,
  fingerprint,
  now = Date.now(),
  createKey = () => globalThis.crypto.randomUUID(),
  metadata = {}
}) {
  if (!storageKey || !/^[0-9a-f]{64}$/i.test(fingerprint || "")) {
    throw new Error("A storage key and SHA-256 request fingerprint are required.");
  }
  const attempts = readAttempts(storage, storageKey, now);
  const existing = attempts.find(item => item.fingerprint === fingerprint);
  if (existing) return existing;

  const attempt = { fingerprint, key: createKey(), createdAt: now, metadata: metadata && typeof metadata === "object" ? metadata : {} };
  const next = [...attempts, attempt].slice(-MAX_PENDING_ATTEMPTS);
  try {
    storage?.setItem(storageKey, JSON.stringify(next));
  } catch {
    // In-memory page state still protects retries when browser storage is unavailable.
  }
  return attempt;
}

export function clearCreateRequestAttempt({ storage, storageKey, key, now = Date.now() }) {
  if (!storageKey || !key) return;
  const remaining = readAttempts(storage, storageKey, now).filter(item => item.key !== key);
  try {
    if (remaining.length) storage?.setItem(storageKey, JSON.stringify(remaining));
    else storage?.removeItem(storageKey);
  } catch {
    // A stale local key is harmless: the server remains authoritative.
  }
}
