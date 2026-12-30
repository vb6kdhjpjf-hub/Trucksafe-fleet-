# File scan upload and release security review — 2026-12-30

## Scope and evidence

Read-only review of:
- `app/api/file-scan-upload/route.js`
- `security-scanner/worker.py`
- `security-scanner/test_worker.py`
- Test database definitions for `create_file_scan_job`, `get_file_scan_job`, `mark_file_scan_uploaded`, `get_clean_file_scan_job_by_path`, `expire_pending_file_scan_job`, `claim_file_scan_jobs`, and `finish_file_scan_job`
- Storage bucket configuration and Storage RLS policies for compliance documents, delivery proofs, incident photos, and vehicle registrations.

No database, storage, Auth, infrastructure, or deployment changes were made.

## Positive security controls verified

1. **Authenticated upload gateway:** the API requires a Bearer token, resolves an active fleet membership, and uses the caller-scoped client for membership and entity checks. The service-role client is confined to server-side scan-job and quarantine operations.
2. **Role and entity checks:** upload target validation applies role allowlists and verifies the target vehicle, driver, trailer, maintenance record, shipment, or stop belongs to the selected fleet. Driver delivery-proof upload is restricted to the assigned driver.
3. **Bounded inputs:** JSON body is capped; file size, MIME allowlist, UUID identifiers, filename normalization, and per-bucket size limits are checked before creating a scan job.
4. **Private quarantine:** uploads first receive a signed upload URL for the private quarantine bucket. The API checks the received object's metadata against the requested size and MIME before marking it uploaded.
5. **Worker-side content validation:** the worker independently checks actual byte length and file signatures for PDF/JPEG/PNG/WEBP, calculates SHA-256, and sends the bytes to the scanner. It does not release a file on scanner errors or invalid verdicts.
6. **Release ordering:** the worker uploads the final object only after a clean scanner verdict, records the clean result, then attempts quarantine cleanup. If the clean state cannot be confirmed, the quarantine copy is retained and the operation becomes retryable.
7. **Worker isolation:** claim/finish RPCs require JWT role `service_role`, use fixed empty search_path, and are not executable by anon/authenticated. Finish requires the matching worker lease and unexpired lease; clean/infected verdicts require a 64-character SHA-256.
8. **Signed reads:** the API allows only a fixed bucket allowlist and current-fleet path prefix, requires a clean scan job, and creates a short-lived signed URL through the caller-scoped Storage client. Storage RLS still applies.
9. **Private storage policies:** all four reviewed buckets are non-public and have explicit MIME and size limits. Object read policies are tied to fleet membership, assigned driver, or linked business record as appropriate.
10. **Idempotency and quotas:** scan-job creation is keyed by creator/request ID, locks by creator, rejects a changed payload for the same key, expires stale pending uploads, and limits active jobs per creator.

## Remaining release gates / caveats

- The live private scanner worker host is not provisioned. Unit/protocol tests do not prove the complete live pipeline, scanner availability, worker secrets, network isolation, or operational alerting.
- The API validates declared MIME and object metadata before queueing; the worker's byte-signature validation is the trusted content check. Preserve this two-stage design and do not release based on Storage metadata alone.
- The worker uses a service-role key. It must remain server-only, stored in a secret manager, rotated, never logged, and never exposed to browser bundles or client responses.
- Validate the production deployment's quarantine bucket, service-role secret, scanner token, network access, lease recovery, queue monitoring, and retention/cleanup procedures before enabling live uploads.
- Add a real integration test in an isolated Test environment covering upload -> quarantine -> worker claim -> signature validation -> infected/clean verdict -> final object release -> signed read. The live ClamAV integration remains blocked until the private worker host exists.

## Conclusion

The reviewed source and Test database definitions show a coherent fail-closed quarantine-and-scan architecture with strong server-side checks. No cross-fleet bypass was identified in this scoped review. This is not a claim that the live scanner pipeline is operational or production-ready: the private worker host and end-to-end integration gate remain outstanding.

## Change scope

Documentation-only review. No runtime changes, migrations, grants, RLS policies, Auth settings, Test/Production writes, or deployments.
