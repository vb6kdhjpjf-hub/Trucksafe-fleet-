import assert from "node:assert/strict";
import fs from "node:fs";
import test from "node:test";

const pages = [
  "app/page.js",
  "app/special-equipment/page.js",
  "app/documents/page.js",
  "app/incidents/page.js",
  "app/shipments/page.js"
];

for (const path of pages) {
  const source = fs.readFileSync(path, "utf8");
  test(path + " keeps scan cutover disabled by default and uses quarantine upload helper", () => {
    assert.match(source, /NEXT_PUBLIC_FILE_SCAN_ENABLED === "true"/);
    assert.match(source, /uploadFileToQuarantine/);
    assert.match(source, /waitForFileScan/);
    assert.match(source, /createCleanFileSignedUrl/);
  });
}
