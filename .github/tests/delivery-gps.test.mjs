import test from "node:test";
import assert from "node:assert/strict";
import { normalizeDeliveryGpsCoordinates, normalizeDeliveryGpsEvidence } from "../../lib/delivery-gps.mjs";

test("normalizes valid GPS coordinates to the database's six-decimal precision", () => {
  assert.deepEqual(normalizeDeliveryGpsCoordinates(32.8123456, 35.5123456), {
    latitude: 32.812346,
    longitude: 35.512346
  });
});

test("accepts valid coordinate boundaries", () => {
  assert.deepEqual(normalizeDeliveryGpsCoordinates(-90, -180), { latitude: -90, longitude: -180 });
  assert.deepEqual(normalizeDeliveryGpsCoordinates(90, 180), { latitude: 90, longitude: 180 });
});

test("rejects missing, non-numeric, non-finite and out-of-range coordinates", () => {
  for (const pair of [
    [null, 35], [32, null], ["32", 35], [32, "35"],
    [NaN, 35], [32, Infinity], [-90.000001, 0], [0, 180.000001]
  ]) {
    assert.equal(normalizeDeliveryGpsCoordinates(...pair), null);
  }
});

test("normalizes device-reported fix timestamp and horizontal accuracy without treating them as verified", () => {
  assert.deepEqual(normalizeDeliveryGpsEvidence(32.8123456, 35.5123456, 1796601600000, 5.2567), {
    latitude: 32.812346,
    longitude: 35.512346,
    fixTimestampMs: 1796601600000,
    accuracyM: 5.257
  });
});

test("keeps coordinates optional and omits unavailable or invalid device metadata", () => {
  assert.deepEqual(normalizeDeliveryGpsEvidence(32.8, 35.5, null, null), {
    latitude: 32.8,
    longitude: 35.5,
    fixTimestampMs: null,
    accuracyM: null
  });
  assert.deepEqual(normalizeDeliveryGpsEvidence(32.8, 35.5, -1, 0), {
    latitude: 32.8,
    longitude: 35.5,
    fixTimestampMs: null,
    accuracyM: null
  });
  assert.equal(normalizeDeliveryGpsEvidence(91, 35.5, 1796601600000, 5), null);
});
