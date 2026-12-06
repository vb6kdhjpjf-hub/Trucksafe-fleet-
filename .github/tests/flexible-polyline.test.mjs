import test from "node:test";
import assert from "node:assert/strict";
import { decodeFlexiblePolyline } from "../../lib/flexible-polyline.mjs";

function encodeUnsigned(value) {
  let remaining = value;
  let output = "";
  while (remaining > 0x1f) {
    output += String.fromCharCode(((remaining & 0x1f) | 0x20) + 63);
    remaining = Math.floor(remaining / 32);
  }
  return output + String.fromCharCode(remaining + 63);
}

function encodeSigned(value) {
  return encodeUnsigned(value < 0 ? (-value * 2) - 1 : value * 2);
}

function encodeCoordinates(points, precision = 5) {
  const factor = 10 ** precision;
  let previousLat = 0;
  let previousLng = 0;
  let output = [1, precision, 0, 0].map(encodeUnsigned).join("");
  for (const [latitude, longitude] of points) {
    const lat = Math.round(latitude * factor);
    const lng = Math.round(longitude * factor);
    output += encodeSigned(lat - previousLat) + encodeSigned(lng - previousLng);
    previousLat = lat;
    previousLng = lng;
  }
  return output;
}

test("decodes valid multi-point flexible polylines", () => {
  const encoded = encodeCoordinates([[32.0853, 34.7818], [32.086, 34.7825]]);
  const points = decodeFlexiblePolyline(encoded);
  assert.equal(points.length, 2);
  assert.ok(Math.abs(points[0][0] - 32.0853) < 0.00001);
  assert.ok(Math.abs(points[0][1] - 34.7818) < 0.00001);
  assert.ok(Math.abs(points[1][0] - 32.086) < 0.00001);
});

test("rejects unsupported versions and invalid precision headers", () => {
  assert.deepEqual(decodeFlexiblePolyline([2, 5, 0, 0].map(encodeUnsigned).join("") + encodeSigned(1) + encodeSigned(1)), []);
  assert.deepEqual(decodeFlexiblePolyline([1, 16, 0, 0].map(encodeUnsigned).join("")), []);
  assert.deepEqual(decodeFlexiblePolyline([1, 5, 8, 0].map(encodeUnsigned).join("")), []);
});

test("rejects truncated varints, invalid characters and invalid coordinates", () => {
  assert.deepEqual(decodeFlexiblePolyline([1, 5, 0, 0].map(encodeUnsigned).join("") + "~"), []);
  assert.deepEqual(decodeFlexiblePolyline("\u0000"), []);
  assert.deepEqual(decodeFlexiblePolyline(encodeCoordinates([[91, 34]])), []);
  assert.deepEqual(decodeFlexiblePolyline(encodeCoordinates([[32, 181]])), []);
});

test("enforces encoded length and point-count limits", () => {
  assert.deepEqual(decodeFlexiblePolyline("x".repeat(2_000_001)), []);
  assert.deepEqual(decodeFlexiblePolyline(encodeCoordinates([[32, 34], [32.1, 34.1]]), { maxPoints: 1 }), []);
  assert.deepEqual(decodeFlexiblePolyline(encodeCoordinates([[32, 34]]), { maxPoints: 0 }), []);
});

test("supports flexible polylines with a third dimension", () => {
  let encoded = [1, 5, 2, 0].map(encodeUnsigned).join("");
  encoded += encodeSigned(3200000) + encodeSigned(3470000) + encodeSigned(120);
  const points = decodeFlexiblePolyline(encoded);
  assert.equal(points.length, 1);
  assert.ok(Math.abs(points[0][0] - 32) < 0.00001);
  assert.ok(Math.abs(points[0][1] - 34.7) < 0.00001);
});
