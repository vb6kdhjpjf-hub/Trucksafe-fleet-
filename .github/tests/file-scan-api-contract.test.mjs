import assert from "node:assert/strict";
import fs from "node:fs";
import test from "node:test";

const route = fs.readFileSync("app/api/file-scan-upload/route.js", "utf8");
const helper = fs.readFileSync("lib/file-scan-upload.mjs", "utf8");

test("scan upload API authenticates through active fleet membership", () => {
  assert.match(route, /resolveFleetApiAccess/);
  assert.match(route, /Authorization/);
  assert.match(route, /SUPABASE_SERVICE_ROLE_KEY/);
});

test("server generates target paths and does not accept arbitrary bucket paths on create", () => {
  assert.match(route, /resolveUploadTarget/);
  assert.match(route, /body\.requestId/);
  assert.match(route, /create_file_scan_job/);
  assert.match(route, /error\?\.code === "54000" \? 429/);
  const createBlock = route.split('if (body.action === "create")')[1]?.split('if (body.action === "complete" || body.action === "status")')[0] || "";
  assert.doesNotMatch(createBlock, /body\.targetPath/);
});

test("quarantine upload completion verifies object size and MIME before marking uploaded", () => {
  assert.match(route, /metadata\?\.size/);
  assert.match(route, /metadata\?\.mimetype/);
  assert.match(route, /mark_file_scan_uploaded/);
});

test("incident photo upload preserves pre-insert flow and binds existing incidents to their creator", () => {
  assert.match(route, /if \(existing && \(existing\.created_by !== user\.id \|\| existing\.photo_path !== path\)\)/);
  const incidentCreate = fs.readFileSync("app/incidents/page.js", "utf8");
  const uploadAt = incidentCreate.indexOf('targetType:"incident_photo"');
  const insertAt = incidentCreate.indexOf('supabase.from("incidents").insert(payload)');
  assert.ok(uploadAt >= 0 && insertAt > uploadAt, "incident photo upload intentionally precedes incident insert");
});

test("signed read route requires a clean scan and still uses user-scoped Storage authorization", () => {
  assert.match(route, /get_clean_file_scan_job_by_path/);
  assert.match(route, /state === "clean"/);
  assert.match(route, /db\.storage\.from\(bucket\)\.createSignedUrl/);
});

test("browser helper uploads only to quarantine and requests status through the API", () => {
  assert.match(helper, /from\("truck-safe-quarantine"\)/);
  assert.match(helper, /uploadToSignedUrl/);
  assert.match(helper, /action: "complete"/);
  assert.match(helper, /action: "status"/);
  assert.doesNotMatch(helper, /SUPABASE_SERVICE_ROLE_KEY/);
});
