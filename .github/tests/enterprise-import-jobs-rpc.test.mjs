import assert from "node:assert/strict";
import fs from "node:fs";
import test from "node:test";

const migration = fs.readFileSync(
  "supabase/migrations/20261228103000_create_enterprise_import_job_rpc.sql",
  "utf8"
);
const api = fs.readFileSync("lib/enterprise-import-jobs-api.mjs", "utf8");
const route = fs.readFileSync("app/api/enterprise-import/jobs/route.js", "utf8");
const readRoute = fs.readFileSync("app/api/enterprise-import/jobs/[jobId]/route.js", "utf8");

test("enterprise import job identity is tenant-scoped and retry-safe", () => {
  assert.match(migration, /add column idempotency_key text/);
  assert.match(migration, /create unique index enterprise_import_jobs_fleet_idempotency_idx/);
  assert.match(migration, /on public\.enterprise_import_jobs\(fleet_id,idempotency_key\)/);
  assert.match(migration, /on conflict \(fleet_id,idempotency_key\)/);
  assert.match(migration, /v_idempotency_key := pg_catalog\.lower\(p_idempotency_key\)/);
  assert.match(migration, /v_existing\.created_by is distinct from v_actor/);
  assert.match(migration, /v_existing_keys is distinct from v_requested_keys/);
});

test("database function re-authenticates and authorizes the owner inside the transaction", () => {
  assert.match(migration, /v_actor uuid := auth\.uid\(\)/);
  assert.match(migration, /private\.has_fleet_role\(p_fleet_id,array\['owner'\]::text\[\]\)/);
  assert.match(migration, /using errcode='42501'/);
  assert.match(migration, /grant execute on function public\.create_enterprise_import_job/);
  assert.match(migration, /to authenticated/);
  assert.match(migration, /from public,anon/);
});

test("job creation validates the allow-listed datasets and writes datasets plus audit atomically", () => {
  assert.match(migration, /cardinality\(p_dataset_keys\) not between 1 and 12/);
  assert.match(migration, /'drivers','vehicles','customers','jobs','trips'/);
  assert.match(migration, /'fuel_transactions','expenses','maintenance_records','invoices','payments','documents'/);
  assert.match(migration, /insert into public\.enterprise_import_datasets/);
  assert.match(migration, /insert into public\.enterprise_import_audit_events/);
  assert.match(migration, /'job_created'/);
});

test("API uses verified Auth, owner membership, a bounded JSON body and a caller-scoped RPC", () => {
  assert.match(api, /authenticateEnterpriseImportRequest/);
  assert.match(api, /authorizeEnterpriseImportFleetOwner/);
  assert.match(api, /readJsonBodyLimited\(request, 4096\)/);
  assert.match(api, /auth\.supabase\.rpc\("create_enterprise_import_job"/);
  assert.doesNotMatch(api, /SUPABASE_SERVICE_ROLE_KEY/);
  assert.match(route, /handleCreateEnterpriseImportJob/);
  assert.match(route, /headers: result\.headers/);
  assert.match(api, /Cache-Control/);
  assert.match(readRoute, /export async function GET/);
  assert.match(readRoute, /handleGetEnterpriseImportJob/);
  assert.match(readRoute, /headers: result\\.headers/);
  assert.doesNotMatch(readRoute, /SUPABASE_SERVICE_ROLE_KEY|service_role/i);
});
