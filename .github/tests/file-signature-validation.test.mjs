import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";
import { hasAllowedFileSignature } from "../../lib/file-signature-validation.mjs";

const bytes = values => Uint8Array.from(values);

test("recognizes the permitted PDF and image signatures", () => {
  assert.equal(hasAllowedFileSignature("application/pdf", new TextEncoder().encode("%PDF-1.7")), true);
  assert.equal(hasAllowedFileSignature("image/jpeg", bytes([0xff, 0xd8, 0xff, 0xe0, 0, 0])), true);
  assert.equal(hasAllowedFileSignature("image/png", bytes([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 0])), true);
  assert.equal(hasAllowedFileSignature("image/webp", new TextEncoder().encode("RIFF0000WEBP")), true);
});

test("rejects a file whose declared MIME type does not match its bytes", () => {
  const pdf = new TextEncoder().encode("%PDF-1.7");
  assert.equal(hasAllowedFileSignature("image/jpeg", pdf), false);
  assert.equal(hasAllowedFileSignature("application/pdf", new TextEncoder().encode("<script>")), false);
  assert.equal(hasAllowedFileSignature("image/svg+xml", new TextEncoder().encode("<svg></svg>")), false);
});

test("rejects truncated and unsupported signatures", () => {
  assert.equal(hasAllowedFileSignature("image/png", bytes([0x89, 0x50, 0x4e])), false);
  assert.equal(hasAllowedFileSignature("image/webp", new TextEncoder().encode("RIFF0000JPEG")), false);
  assert.equal(hasAllowedFileSignature("application/pdf", new Uint8Array()), false);
});

test("all user-facing evidence upload flows validate file signatures before upload", async () => {
  for (const [path, marker] of [
    ["app/page.js", "validateFileSignature(file)"],
    ["app/documents/page.js", "validateFileSignature(file)"],
    ["app/incidents/page.js", "validateFileSignature(photoFile)"],
    ["app/shipments/page.js", "photos.map(validateFileSignature)"]
  ]) {
    const source = await readFile(new URL("../../" + path, import.meta.url), "utf8");
    assert.ok(source.includes("file-signature-validation.mjs"), path + " must import the shared validator");
    assert.ok(source.includes(marker), path + " must validate bytes before uploading");
  }
});
