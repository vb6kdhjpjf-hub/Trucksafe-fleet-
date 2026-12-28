import assert from "node:assert/strict";
import test from "node:test";
import {
  clearFileUploadRequestId,
  getOrCreateFileUploadRequestId
} from "../../lib/file-scan-upload.mjs";

test("file scan request IDs remain stable for the same file after a timeout/retry", () => {
  const originalWindow = globalThis.window;
  const values = new Map();
  globalThis.window = {
    sessionStorage: {
      getItem: key => values.get(key) ?? null,
      setItem: (key, value) => values.set(key, value),
      removeItem: key => values.delete(key)
    }
  };
  try {
    const file = { name: "registration.pdf", size: 2048, lastModified: 1234, type: "application/pdf" };
    const first = getOrCreateFileUploadRequestId("vehicle-registration:test", file);
    const retry = getOrCreateFileUploadRequestId("vehicle-registration:test", file);
    assert.equal(retry, first);
    const changed = getOrCreateFileUploadRequestId("vehicle-registration:test", {
      ...file, lastModified: 1235
    });
    assert.notEqual(changed, first);
    clearFileUploadRequestId("vehicle-registration:test");
    const afterClear = getOrCreateFileUploadRequestId("vehicle-registration:test", file);
    assert.notEqual(afterClear, changed);
  } finally {
    if (originalWindow === undefined) delete globalThis.window;
    else globalThis.window = originalWindow;
  }
});
