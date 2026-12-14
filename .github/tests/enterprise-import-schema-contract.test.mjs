import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

const sql = readFileSync(new URL("../../docs/product/sql/enterprise-import-schema-proposal.sql", import.meta.url), "utf8");
const tables = ["enterprise_import_jobs","enterprise_import_datasets","enterprise_import_files","enterprise_import_staging","enterprise_import_audit_events"];
const clientReadableTables = ["enterprise_import_jobs","enterprise_import_datasets","enterprise_import_files","enterprise_import_audit_events"];

test("reference import tables enable RLS and owner-read policies for safe metadata", () => {
  for (const table of tables) assert.ok(sql.includes("alter table public." + table + " enable row level security"), table + " RLS");
  for (const table of clientReadableTables) {
    const policyName = table === "enterprise_import_audit_events" ? "enterprise_import_audit_owner_read" : table + "_owner_read";
    assert.ok(sql.includes("create policy " + policyName), table + " owner policy");
  }
  assert.doesNotMatch(sql, /create policy enterprise_import_staging_/i, "staging is intentionally not client-readable");
  assert.match(sql, /grant select[\s\S]*?to authenticated/i);
  assert.doesNotMatch(sql, /grant (?:insert|update|delete|all)[\s\S]*?to authenticated/i);
  const authenticatedGrants = [...sql.matchAll(/grant\\s+([^;]+?)\\s+to\\s+authenticated\\s*;/gi)].map((m) => m[1]);
  assert.ok(authenticatedGrants.length > 0, "authenticated grants are explicit");
  assert.doesNotMatch(authenticatedGrants.join(";"), /enterprise_import_staging/i, "no client grant for staging");
});

test("all child records enforce tenant-consistent job foreign keys", () => {
  assert.match(sql, /unique \(id, fleet_id\)/i);
  for (const table of ["enterprise_import_datasets","enterprise_import_files","enterprise_import_staging","enterprise_import_audit_events"]) {
    const start = sql.indexOf("create table if not exists public." + table);
    const end = sql.indexOf("\n);", start);
    assert.ok(start >= 0 && end > start, "table definition found: " + table);
    const block = sql.slice(start, end);
    assert.match(block, /foreign key \(job_id, fleet_id\) references public\.enterprise_import_jobs\(id, fleet_id\)/i, table);
    assert.doesNotMatch(block, /job_id uuid not null references public\.enterprise_import_jobs\(id\)/i, table + " must not retain unscoped FK");
  }
});

test("dataset-bound files constrain dataset, fleet and job while permitting job-level files", () => {
  const start = sql.indexOf("create table if not exists public.enterprise_import_files");
  const end = sql.indexOf("\n);", start);
  const block = sql.slice(start, end);
  assert.match(block, /dataset_id uuid,/i);
  assert.match(block, /foreign key \(dataset_id, fleet_id, job_id\)[\s\S]*?references public\.enterprise_import_datasets\(id, fleet_id, job_id\)/i);
});

const deployedMigration = readFileSync(new URL("../../supabase/migrations/20261214061200_enterprise_import_foundation_test_only.sql", import.meta.url), "utf8");
const fkIndexMigration = readFileSync(new URL("../../supabase/migrations/20261214061400_enterprise_import_fk_indexes_test_only.sql", import.meta.url), "utf8");

test("Test rollout migration is fail-closed for staging and client writes", () => {
  for (const table of tables) {
    assert.match(deployedMigration, new RegExp("alter table public\\." + table + " enable row level security", "i"));
  }
  assert.doesNotMatch(deployedMigration, /create policy enterprise_import_staging_/i);
  assert.match(deployedMigration, /revoke all privileges[\s\S]*?from public,anon,authenticated/i);
  assert.match(deployedMigration, /grant select on public\\.enterprise_import_jobs,[\s\S]*?enterprise_import_audit_events to authenticated/i);
  assert.doesNotMatch(deployedMigration, /grant select[\s\S]*?enterprise_import_staging[\s\S]*?to authenticated/i);
  assert.doesNotMatch(deployedMigration, /grant (?:insert|update|delete|all)[\s\S]*?to authenticated/i);
});

test("Test rollout includes explicit indexes for its foreign-key relationships", () => {
  for (const index of [
    "enterprise_import_jobs_created_by_idx",
    "enterprise_import_jobs_approved_by_idx",
    "enterprise_import_datasets_job_fk_idx",
    "enterprise_import_files_job_fk_idx",
    "enterprise_import_files_dataset_fk_idx",
    "enterprise_import_files_created_by_idx",
    "enterprise_import_staging_job_fk_idx",
    "enterprise_import_staging_dataset_fk_idx",
    "enterprise_import_audit_job_fk_idx",
    "enterprise_import_audit_actor_idx"
  ]) assert.ok(fkIndexMigration.includes("create index " + index), index);
});
