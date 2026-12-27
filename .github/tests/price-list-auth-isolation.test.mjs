import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";

const page = readFileSync(new URL("../../app/price-lists/page.js", import.meta.url), "utf8");

test("price list workspace clears tenant data and reloads when the signed-in account changes", () => {
  assert.match(page, /const authUserIdRef=useRef\(null\)/);
  assert.match(page, /const authGenerationRef=useRef\(0\)/);
  assert.match(page, /nextUserId!==authUserIdRef\.current/);
  assert.match(page, /setCustomers\(\[\]\);setItems\(\[\]\);setLists\(\[\]\);setEntries\(\[\]\)/);
  assert.match(page, /window\.location\.reload\(\)/);
});

test("stale price-list reads and writes cannot update a later account workspace", () => {
  assert.match(page, /authGeneration===authGenerationRef\.current&&userId===authUserIdRef\.current/);
  assert.match(page, /if\(!isCurrent\(\)\)return/);
  assert.match(page, /if\(isCurrent\(\)\)setMessage\(label\)/);
  assert.match(page, /if\(isCurrent\(\)\)setSaving\(false\)/);
});
