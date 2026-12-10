import test from "node:test";
import assert from "node:assert/strict";
import { enterpriseImportJobIdentity, evaluateEnterpriseImportJobTransition } from "../../lib/enterprise-import-job-state.mjs";

const baseJob = Object.freeze({
  id: "job-1", fleet_id: "00000000-0000-4000-8000-000000000001",
  status: "ready", revision: 4
});

test("allows ready-to-committing, increments revision, and leaves input untouched", () => {
  const result = evaluateEnterpriseImportJobTransition(baseJob, "committing", { expectedRevision: 4, now: "2026-12-10T12:00:00.000Z" });
  assert.equal(result.ok, true); assert.equal(result.job.status, "committing"); assert.equal(result.job.revision, 5);
  assert.equal(result.job.updated_at, "2026-12-10T12:00:00.000Z"); assert.equal(baseJob.status, "ready"); assert.equal(baseJob.revision, 4);
});
test("rejects stale revisions and invalid revisions", () => {
  assert.deepEqual(evaluateEnterpriseImportJobTransition(baseJob, "committing", { expectedRevision: 3 }), { ok: false, code: "stale_revision" });
  assert.equal(evaluateEnterpriseImportJobTransition({...baseJob,revision:0},"committing",{expectedRevision:0}).code,"invalid_revision");
});
test("enforces the SQL schema's exact lifecycle and prevents skipped transitions", () => {
  assert.equal(evaluateEnterpriseImportJobTransition({...baseJob,status:"draft"},"validating",{expectedRevision:4}).code,"invalid_transition");
  assert.equal(evaluateEnterpriseImportJobTransition({...baseJob,status:"reconciling"},"completed",{expectedRevision:4}).ok,true);
  assert.equal(evaluateEnterpriseImportJobTransition({...baseJob,status:"committing"},"completed",{expectedRevision:4}).code,"invalid_transition");
  assert.equal(evaluateEnterpriseImportJobTransition({...baseJob,status:"ready"},"expired",{expectedRevision:4}).code,"unknown_status");
});
test("does not reopen terminal states", () => {
  assert.deepEqual(evaluateEnterpriseImportJobTransition({...baseJob,status:"completed"},"committing",{expectedRevision:4}),{ok:false,code:"terminal_state"});
});
test("requires expected revision and valid clock", () => {
  assert.equal(evaluateEnterpriseImportJobTransition(baseJob,"committing").code,"expected_revision_required");
  assert.equal(evaluateEnterpriseImportJobTransition(baseJob,"committing",{expectedRevision:4,now:"nonsense"}).code,"invalid_clock");
});
test("binds idempotency identity to fleet, source checksum and mapping fingerprint", () => {
  const result=enterpriseImportJobIdentity({fleetId:baseJob.fleet_id,sourceSha256:"a".repeat(64),mappingFingerprint:"b".repeat(64)});
  assert.equal(result.ok,true); assert.equal(result.key,`${baseJob.fleet_id}:${"a".repeat(64)}:${"b".repeat(64)}`);
});
test("rejects malformed identity components", () => {
  assert.deepEqual(enterpriseImportJobIdentity({fleetId:"bad",sourceSha256:"a".repeat(64),mappingFingerprint:"b".repeat(64)}),{ok:false,code:"invalid_fleet_id"});
  assert.equal(enterpriseImportJobIdentity({fleetId:baseJob.fleet_id,sourceSha256:"bad",mappingFingerprint:"b".repeat(64)}).code,"invalid_source_checksum");
  assert.equal(enterpriseImportJobIdentity({fleetId:baseJob.fleet_id,sourceSha256:"a".repeat(64),mappingFingerprint:"bad"}).code,"invalid_mapping_fingerprint");
});
