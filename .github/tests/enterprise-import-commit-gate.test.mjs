import test from "node:test";
import assert from "node:assert/strict";
import { evaluateEnterpriseImportCommitGate } from "../../lib/enterprise-import-commit-gate.mjs";

const valid = () => ({
  job: { fleetId:"00000000-0000-4000-8000-000000000001", jobId:"00000000-0000-4000-8000-000000000002", revision:7, state:"ready", sourceChecksum:"a".repeat(64), mappingFingerprint:"b".repeat(64), ownerUserId:"00000000-0000-4000-8000-000000000003" },
  datasets:[{key:"vehicles",state:"reconciled",discovered:2,accepted:2,rejected:0,duplicates:0,reviewRequired:0,applied:2,safetyReviewRequired:true,safetyReviewApproved:true}],
  files:[{id:"f1",state:"clean",checksumVerified:true}],
  approvals:{ownerApproved:true,approvedRevision:7,approvedBy:"00000000-0000-4000-8000-000000000003",approvedAt:"2026-12-10T00:00:00Z"},
  reconciliation:{sourceAndTargetTotalsMatch:true,relationshipIntegrityVerified:true,criticalExceptions:0},
  deltaSync:{completed:true,conflicts:0}
});

test("allows a fully verified and owner-approved import to enter transactional commit",()=>{
 const r=evaluateEnterpriseImportCommitGate(valid()); assert.equal(r.ok,true,JSON.stringify(r.blockers)); assert.equal(r.code,"commit_gate_passed"); assert.equal(r.commitPlan.expectedRevision,7);
});
test("blocks unresolved rows, dirty files, stale approvals and delta conflicts",()=>{
 const x=valid(); x.datasets[0].reviewRequired=1; x.datasets[0].accepted=1; x.datasets[0].applied=1; x.files[0].state="quarantined"; x.approvals.approvedRevision=6; x.deltaSync.conflicts=2;
 const r=evaluateEnterpriseImportCommitGate(x); assert.equal(r.ok,false);
 const codes=r.blockers.map(b=>b.code); assert.ok(codes.includes("review_items_unresolved")); assert.ok(codes.includes("file_not_clean")); assert.ok(codes.includes("approval_revision_mismatch")); assert.ok(codes.includes("delta_sync_conflicts"));
});
test("blocks missing, malformed, or oversized file references",()=>{
 for (const file of [{state:"clean",checksumVerified:true},{id:" ",state:"clean",checksumVerified:true},{id:"x".repeat(257),state:"clean",checksumVerified:true},null,[]]) {
  const x=valid(); x.files=[file];
  const r=evaluateEnterpriseImportCommitGate(x);
  assert.equal(r.ok,false);
  assert.ok(r.blockers.some(b=>b.code==="invalid_file_reference"));
 }
});
test("rejects duplicate file references and identifiers with surrounding whitespace",()=>{
 const duplicate=valid(); duplicate.files=[{id:"upload-1",state:"clean",checksumVerified:true},{id:"upload-1",state:"clean",checksumVerified:true}];
 const duplicateResult=evaluateEnterpriseImportCommitGate(duplicate);
 assert.ok(duplicateResult.blockers.some(b=>b.code==="duplicate_file_reference"));
 const padded=valid(); padded.files=[{id:" upload-1 ",state:"clean",checksumVerified:true}];
 const paddedResult=evaluateEnterpriseImportCommitGate(padded);
 assert.ok(paddedResult.blockers.some(b=>b.code==="invalid_file_reference"));
});
test("blocks missing financial approval and reconciliation integrity",()=>{
 const x=valid(); x.datasets[0].financialReviewRequired=true; x.datasets[0].financialReviewApproved=false; x.reconciliation.relationshipIntegrityVerified=false;
 const r=evaluateEnterpriseImportCommitGate(x); const codes=r.blockers.map(b=>b.code); assert.ok(codes.includes("financial_review_pending")); assert.ok(codes.includes("relationships_not_verified"));
});
test("never returns a commit plan when job is not ready",()=>{
 const x=valid(); x.job.state="validating"; const r=evaluateEnterpriseImportCommitGate(x); assert.equal(r.ok,false); assert.equal(r.commitPlan,undefined);
});

test("blocks an approval without a trustworthy timestamp",()=>{
 const x=valid(); delete x.approvals.approvedAt;
 const r=evaluateEnterpriseImportCommitGate(x);
 assert.ok(r.blockers.some(b=>b.code==="invalid_approval_timestamp"));
});


test("rejects calendar-invalid and out-of-range approval timestamps",()=>{
 for (const approvedAt of [
  "2026-02-30T10:00:00Z",
  "2026-13-01T10:00:00Z",
  "2026-12-10T24:00:00Z",
  "2026-12-10T10:60:00Z",
  "2026-12-10T10:00:00+14:30"
 ]) {
  const x=valid(); x.approvals.approvedAt=approvedAt;
  const r=evaluateEnterpriseImportCommitGate(x);
  assert.ok(r.blockers.some(b=>b.code==="invalid_approval_timestamp"), approvedAt);
 }
});
test("blocks malformed approval identity and non-ISO timestamps",()=>{
 const x=valid(); x.job.ownerUserId="owner"; x.approvals.approvedBy="owner"; x.approvals.approvedAt="December 10, 2026";
 const r=evaluateEnterpriseImportCommitGate(x); const codes=r.blockers.map(b=>b.code);
 assert.ok(codes.includes("invalid_owner_user_id")); assert.ok(codes.includes("invalid_approval_actor")); assert.ok(codes.includes("invalid_approval_timestamp"));
});

test("blocks delta-sync records with missing or malformed conflict counts",()=>{
 const x=valid(); delete x.deltaSync.conflicts;
 const r=evaluateEnterpriseImportCommitGate(x); assert.ok(r.blockers.some(b=>b.code==="delta_sync_not_verified"));
});
