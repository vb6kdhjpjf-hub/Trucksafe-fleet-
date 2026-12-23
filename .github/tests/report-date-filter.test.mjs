import assert from "node:assert/strict";
import test from "node:test";
import { toIsraelDateKey } from "../../lib/report-date-filter.mjs";

test("converts UTC timestamps to the correct Israel calendar date", () => {
  assert.equal(toIsraelDateKey("2026-11-29T22:30:00.000Z"), "2026-11-30");
  assert.equal(toIsraelDateKey("2026-11-30T21:59:59.000Z"), "2026-11-30");
  assert.equal(toIsraelDateKey("2026-11-30T22:00:00.000Z"), "2026-12-01");
});

test("keeps ISO date-only maintenance values on their calendar date", () => {
  assert.equal(toIsraelDateKey("2026-11-30"), "2026-11-30");
});

test("returns null for absent or invalid dates", () => {
  assert.equal(toIsraelDateKey(null), null);
  assert.equal(toIsraelDateKey(""), null);
  assert.equal(toIsraelDateKey("not-a-date"), null);
});
