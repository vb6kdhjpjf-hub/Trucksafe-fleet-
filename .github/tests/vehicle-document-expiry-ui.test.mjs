import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

const source = readFileSync(new URL("../../app/page.js", import.meta.url), "utf8");

test("vehicle create and edit forms expose official document expiry dates", () => {
  for (const field of ["test_due_at", "insurance_due_at", "registration_due_at"]) {
    assert.match(source, new RegExp(field + ":"));
  }
  assert.match(source, /תוקף טסט/);
  assert.match(source, /תוקף ביטוח/);
  assert.match(source, /תוקף רישיון רכב/);
  assert.match(source, /type="date" value=\{testDueAt\}/);
  assert.match(source, /type="date" value=\{insuranceDueAt\}/);
  assert.match(source, /type="date" value=\{registrationDueAt\}/);
});

test("editing a vehicle loads and persists the existing expiry dates", () => {
  assert.match(source, /setTestDueAt\(vehicle\.test_due_at \|\| ""\)/);
  assert.match(source, /setInsuranceDueAt\(vehicle\.insurance_due_at \|\| ""\)/);
  assert.match(source, /setRegistrationDueAt\(vehicle\.registration_due_at \|\| ""\)/);
  assert.match(source, /test_due_at:testDueAt\|\|null/);
  assert.match(source, /insurance_due_at:insuranceDueAt\|\|null/);
  assert.match(source, /registration_due_at:registrationDueAt\|\|null/);
});
