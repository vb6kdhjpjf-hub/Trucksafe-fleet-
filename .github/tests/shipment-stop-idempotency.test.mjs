import assert from "node:assert/strict";
import test from "node:test";
import {
  clearShipmentStopAttempt,
  getOrCreateShipmentStopAttempt,
  shipmentStopAttemptStorageKey
} from "../../lib/shipment-stop-idempotency.mjs";

function memoryStorage() {
  const values = new Map();
  return {
    getItem: key => values.get(key) ?? null,
    setItem: (key, value) => values.set(key, value),
    removeItem: key => values.delete(key)
  };
}

test("a stop submission reuses the same event key and exact payload after retry", () => {
  const storage = memoryStorage();
  const storageKey = shipmentStopAttemptStorageKey("user-1", "shipment-1", "stop-1");
  const payload = [{ stop_line_id: "line-1", delivered_quantity: 10, accepted_quantity: 9, returned_quantity: 1 }];
  const first = getOrCreateShipmentStopAttempt({
    storage, storageKey, payload, exceptionReason: "One pallet returned", createKey: () => "123e4567-e89b-42d3-a456-426614174000"
  });
  const retry = getOrCreateShipmentStopAttempt({
    storage, storageKey, payload: [{ stop_line_id: "line-1", delivered_quantity: 5 }], exceptionReason: null,
    createKey: () => "123e4567-e89b-42d3-a456-426614174001"
  });
  assert.equal(first.eventKey, retry.eventKey);
  assert.deepEqual(retry.payload, payload);
  assert.equal(retry.exceptionReason, "One pallet returned");
  assert.equal(retry.reused, true);
});

test("a completed attempt is cleared only when the matching event key is supplied", () => {
  const storage = memoryStorage();
  const storageKey = shipmentStopAttemptStorageKey("user-1", "shipment-1", "stop-1");
  const attempt = getOrCreateShipmentStopAttempt({
    storage, storageKey, payload: [{ stop_line_id: "line-1", delivered_quantity: 1 }],
    createKey: () => "123e4567-e89b-42d3-a456-426614174000"
  });
  clearShipmentStopAttempt(storage, storageKey, "123e4567-e89b-42d3-a456-426614174001");
  assert.ok(storage.getItem(storageKey));
  clearShipmentStopAttempt(storage, storageKey, attempt.eventKey);
  assert.equal(storage.getItem(storageKey), null);
});

test("storage failure fails closed before submitting a stop result", () => {
  const storage = { getItem: () => null, setItem: () => { throw new Error("quota"); }, removeItem: () => {} };
  assert.throws(() => getOrCreateShipmentStopAttempt({
    storage, storageKey: "attempt", payload: [{ stop_line_id: "line-1" }],
    createKey: () => "123e4567-e89b-42d3-a456-426614174000"
  }), /could not be saved/);
});

test("missing browser storage fails closed instead of returning an unpersisted attempt", () => {
  assert.throws(() => getOrCreateShipmentStopAttempt({
    storage: null, storageKey: "attempt", payload: [{ stop_line_id: "line-1" }],
    createKey: () => "123e4567-e89b-42d3-a456-426614174000"
  }), /Secure retry storage is unavailable/);
});
