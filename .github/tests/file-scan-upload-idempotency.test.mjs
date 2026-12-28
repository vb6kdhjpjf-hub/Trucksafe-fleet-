import assert from "node:assert/strict";
import test from "node:test";
import {
  clearFileUploadRequestId,
  getOrCreateFileUploadRequestId
} from "../../lib/file-scan-upload.mjs";

test("file scan request IDs remain stable for the same file after a timeout/retry", async () => {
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
    const makeFile = (bytes, lastModified = 1234) => ({
      name: "registration.pdf",
      size: bytes.length,
      lastModified,
      type: "application/pdf",
      arrayBuffer: async () => Uint8Array.from(bytes).buffer
    });
    const file = makeFile([1, 2, 3]);
    const first = await getOrCreateFileUploadRequestId("vehicle-registration:test", file);
    const retry = await getOrCreateFileUploadRequestId("vehicle-registration:test", file);
    assert.equal(retry, first);
    const sameMetadataDifferentContent = await getOrCreateFileUploadRequestId(
      "vehicle-registration:test", makeFile([3, 2, 1])
    );
    assert.notEqual(sameMetadataDifferentContent, first);
    const changed = await getOrCreateFileUploadRequestId(
      "vehicle-registration:test", makeFile([1, 2, 3], 1235)
    );
    assert.notEqual(changed, first);
    clearFileUploadRequestId("vehicle-registration:test");
    const afterClear = await getOrCreateFileUploadRequestId("vehicle-registration:test", file);
    assert.notEqual(afterClear, changed);
  } finally {
    if (originalWindow === undefined) delete globalThis.window;
    else globalThis.window = originalWindow;
  }
});
