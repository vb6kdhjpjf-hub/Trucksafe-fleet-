import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import test from "node:test";

const migration = readFileSync(new URL("../../supabase/migrations/20261229130002_enterprise_import_inline_csv_staging.sql", import.meta.url), "utf8");
const route = readFileSync(new URL("../../app/api/enterprise-import/route.js", import.meta.url), "utf8");
const page = readFileSync(new URL("../../app/imports/page.js", import.meta.url), "utf8");

function functionBody(name) {
  const start = migration.indexOf(`CREATE OR REPLACE FUNCTION public.${name}(`);
  assert.ok(start >= 0, `missing function ${name}`);
  const next = migration.indexOf("CREATE OR REPLACE FUNCTION", start + 10);
  return migration.slice(start, next < 0 ? migration.length : next);
}

test("inline CSV is an explicit source type and raw source files are not persisted", () => {
  assert.match(migration, /'inline_csv'::text/);
  assert.match(migration, /source_checksum/);
  assert.doesNotMatch(migration, /storage\.objects|storage\.buckets|file_scan_jobs/i);
  assert.doesNotMatch(route, /csvText|fileContent|uploadToStorage/i);
  assert.match(route, /sourceChecksum/);
  assert.match(route, /CHUNK_SIZE = 250/);
});

test("all public staging RPCs are SECURITY DEFINER with an empty search_path", () => {
  for (const name of [
    "create_enterprise_import_inline_csv_job",
    "stage_enterprise_import_inline_csv_chunk",
    "finalize_enterprise_import_inline_csv_job"
  ]) {
    const body = functionBody(name);
    assert.match(body, /SECURITY DEFINER/);
    assert.match(body, /SET search_path TO ''/);
  }
  assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.create_enterprise_import_inline_csv_job[\s\S]*TO authenticated/);
  assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.stage_enterprise_import_inline_csv_chunk[\s\S]*TO authenticated/);
  assert.match(migration, /GRANT EXECUTE ON FUNCTION public\.finalize_enterprise_import_inline_csv_job[\s\S]*TO authenticated/);
});

test("private validation helpers are not directly executable by client roles", () => {
  assert.match(migration, /REVOKE ALL ON FUNCTION private\.normalize_enterprise_import_identity\(text\) FROM PUBLIC,anon,authenticated,service_role/);
  assert.match(migration, /REVOKE ALL ON FUNCTION private\.validate_enterprise_import_record\(uuid,text,jsonb\) FROM PUBLIC,anon,authenticated,service_role/);
});

test("staging requires the creating owner and serializes chunks by job revision", () => {
  assert.match(migration, /private\.has_fleet_role\(p_fleet_id,ARRAY\['owner'\]::text\[\]\)/);
  assert.match(migration, /v_job\.created_by IS DISTINCT FROM v_actor/);
  assert.match(migration, /FOR UPDATE/);
  assert.match(migration, /last_chunk_id/);
  assert.match(migration, /last_chunk_hash/);
  assert.match(migration, /Import chunk ID was reused with a different payload/);
  assert.match(migration, /Import job revision changed/);
});

test("staging writes only to import staging and audit tables, never fleet business records", () => {
  const stage = functionBody("stage_enterprise_import_inline_csv_chunk");
  const finalize = functionBody("finalize_enterprise_import_inline_csv_job");
  assert.match(stage, /INSERT INTO public\.enterprise_import_staging/);
  assert.match(stage, /INSERT INTO public\.enterprise_import_audit_events/);
  assert.doesNotMatch(stage + finalize, /INSERT INTO public\.(drivers|vehicles|tasks|shipments|trips)/i);
  assert.doesNotMatch(stage + finalize, /UPDATE public\.(drivers|vehicles|tasks|shipments|trips)/i);
});

test("vehicle imports remain review-gated until safety profile and registration evidence are checked", () => {
  assert.match(migration, /vehicle_safety_profile_incomplete/);
  assert.match(migration, /vehicle_registration_document_review_required/);
  assert.match(migration, /driver_license_review_required/);
  assert.match(migration, /duplicate_identity_in_fleet/);
  assert.match(migration, /empty_weight_exceeds_gross/);
});

test("API authenticates the caller, enforces fleet-owner access and bounded chunk requests", () => {
  assert.match(route, /resolveFleetApiAccess\(db, token, \{ allowedRoles: \["owner"\] \}\)/);
  assert.match(route, /membership\.fleet_id/);
  assert.match(route, /MAX_REQUEST_BYTES = 4 \* 1024 \* 1024/);
  assert.match(route, /Cache-Control": "no-store(?:, max-age=0)?"/);
  assert.match(route, /CHUNK_SIZE = 250/);
  assert.match(route, /sourceLabel\.toLowerCase\(\)\.endsWith\("\.csv"\)/);
  assert.match(route, /new Set\(sourceIndexes\)/);
  assert.match(route, /required_mapping_missing/);
});

test("UI offers server staging only to the owner and clearly says business records are unchanged", () => {
  assert.match(page, /role === "owner" && <button[^>]*stageImport/s);
  assert.match(page, /sourceText/);
  assert.match(page, /לא נוצרו או עודכנו נהגים ורכבים/);
  assert.match(page, /רישוי ופרופיל בטיחות/);
});
