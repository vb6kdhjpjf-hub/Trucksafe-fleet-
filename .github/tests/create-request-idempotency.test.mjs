import assert from "node:assert/strict";
import test from "node:test";
import { webcrypto } from "node:crypto";
import {
  CREATE_REQUEST_ATTEMPT_TTL_MS,
  clearCreateRequestAttempt,
  createRequestStorageKey,
  fingerprintCreateRequest,
  getOrCreateCreateRequestAttempt
} from "../../lib/create-request-idempotency.mjs";

function memoryStorage() {
  const values = new Map();
  return {
    getItem: key => values.has(key) ? values.get(key) : null,
    setItem: (key, value) => values.set(key, value),
    removeItem: key => values.delete(key),
    values
  };
}

test("request fingerprints are stable SHA-256 digests and do not expose payload text", async () => {
  const payload = { fleet_id: "fleet-a", customer: "Private customer", lines: [{ quantity: 4 }] };
  const first = await fingerprintCreateRequest(payload, webcrypto);
  const second = await fingerprintCreateRequest(payload, webcrypto);
  assert.equal(first, second);
  assert.match(first, /^[0-9a-f]{64}$/);
  assert.equal(first.includes("Private"), false);
});

test("pending attempt is reused for the same request across reloads and stored without payload", async () => {
  const storage = memoryStorage();
  const storageKey = createRequestStorageKey("create_shipment", "fleet-a", "user-a");
  const fingerprint = "a".repeat(64);
  const first = getOrCreateCreateRequestAttempt({
    storage, storageKey, fingerprint, now: 1000,
    createKey: () => "123e4567-e89b-42d3-a456-426614174000"
  });
  const reloaded = getOrCreateCreateRequestAttempt({
    storage, storageKey, fingerprint, now: 2000,
    createKey: () => "123e4567-e89b-42d3-a456-426614174001"
  });
  assert.equal(reloaded.key, first.key);
  assert.equal(storage.getItem(storageKey).includes("Private"), false);
});

test("daily measurement metadata is retained with the pending key across reloads", () => {
  const storage = memoryStorage();
  const storageKey = createRequestStorageKey("create_daily_work_plan", "fleet-a", "user-a");
  const fingerprint = "e".repeat(64);
  const first = getOrCreateCreateRequestAttempt({
    storage, storageKey, fingerprint, now: 1000,
    createKey: () => "123e4567-e89b-42d3-a456-426614174000",
    metadata: { measurementAt: "2026-11-28T17:00:00.000Z" }
  });
  const reloaded = getOrCreateCreateRequestAttempt({
    storage, storageKey, fingerprint, now: 2000,
    createKey: () => "123e4567-e89b-42d3-a456-426614174001",
    metadata: { measurementAt: "2026-11-28T17:01:00.000Z" }
  });
  assert.equal(reloaded.key, first.key);
  assert.equal(reloaded.metadata.measurementAt, "2026-11-28T17:00:00.000Z");
});

test("different request fingerprints keep distinct pending keys and clear independently", () => {
  const storage = memoryStorage();
  const storageKey = createRequestStorageKey("create_daily_work_plan", "fleet-a", "user-a");
  const first = getOrCreateCreateRequestAttempt({
    storage, storageKey, fingerprint: "b".repeat(64), now: 1000,
    createKey: () => "123e4567-e89b-42d3-a456-426614174000"
  });
  const second = getOrCreateCreateRequestAttempt({
    storage, storageKey, fingerprint: "c".repeat(64), now: 1000,
    createKey: () => "123e4567-e89b-42d3-a456-426614174001"
  });
  assert.notEqual(first.key, second.key);
  clearCreateRequestAttempt({ storage, storageKey, key: first.key, now: 1100 });
  const remaining = JSON.parse(storage.getItem(storageKey));
  assert.deepEqual(remaining.map(item => item.key), [second.key]);
});

test("expired pending attempts are discarded", () => {
  const storage = memoryStorage();
  const storageKey = createRequestStorageKey("create_shipment", "fleet-a", "user-a");
  const stale = { fingerprint: "d".repeat(64), key: "123e4567-e89b-42d3-a456-426614174000", createdAt: 1 };
  storage.setItem(storageKey, JSON.stringify([stale]));
  const current = getOrCreateCreateRequestAttempt({
    storage, storageKey, fingerprint: "d".repeat(64),
    now: CREATE_REQUEST_ATTEMPT_TTL_MS + 2,
    createKey: () => "123e4567-e89b-42d3-a456-426614174001"
  });
  assert.notEqual(current.key, stale.key);
});
