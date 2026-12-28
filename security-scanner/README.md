# TruckSafe isolated ClamAV scanner and quarantine worker

This is a development implementation of the private scanner and worker. The authenticated Next.js upload/read integration is present behind a feature flag, but the worker is not hosted, the flag remains off, and the final-bucket clean-scan RLS gate is not applied. User uploads are not actively malware-scanned yet. Do not enable the flag or describe scanning as operational until the private worker is hosted and end-to-end Test checks pass.

## Network layout
- ClamAV has outbound access only for FreshClam signature updates.
- scanner_api is attached only to the internal Docker network; it has no published port and no outbound route.
- scan_worker can reach scanner_api over the internal network and Supabase over a separate egress network.
- Only scan_worker receives the Supabase service-role secret. Never put it in browser code, scanner_api, or a NEXT_PUBLIC variable.

## Required secrets
Set these only in a private server-side .env file or secret manager:
- SUPABASE_URL: the TruckSafe Test project URL during development.
- SUPABASE_SERVICE_ROLE_KEY: Test service-role key, never Production during development.
- SCAN_TOKEN: random 32+ character secret shared by scanner_api and scan_worker.

Never commit the .env file or any secret values.

## Local run
1. Set the three secrets above in .env.
2. Run docker compose up --build.
3. Wait for ClamAV database initialization and scanner_api health.
4. The worker polls service-role-only RPCs, reads the exact quarantine object, validates file signature/size, computes SHA-256, scans bytes, and copies only a clean object to its final private bucket.
5. The worker records a clean verdict only after the final copy succeeds, then performs best-effort quarantine cleanup. A retry can safely recognize an already-copied final object only when its SHA-256 matches exactly.

## Failure behavior
- Unknown file signatures, MIME/size mismatch, scanner errors, timeouts, stale/unavailable signature databases, and storage failures do not produce a clean verdict.
- Before each scan, the API reads ClamAV's loaded database build timestamp using the documented `VERSION` command. It fails closed when the timestamp is unavailable, more than 72 hours old by default, or implausibly in the future. Tune `MAX_SIGNATURE_AGE_HOURS` only through an explicit operational decision.
- The worker uses a bounded lease and retryable error state; the database expires jobs after five failed attempts.
- The worker records clean/infected before best-effort quarantine cleanup, so a cleanup timeout cannot turn a completed scan into a stuck job.
- A clean final object is not readable until the database has confirmed the clean verdict. The final RLS gate enforces this even if a worker loses its lease after copying the object.
- Infected legacy evidence is preserved in its original private bucket and in quarantine for controlled remediation; after the final RLS cutover it is unreadable because only a clean verdict grants access. No legacy evidence is automatically deleted.
- The final bucket object is not created for infected content.
- Quarantine remains private and has no authenticated Storage policies.
- Logs contain job IDs and bounded error codes, not file contents, filenames, or auth tokens.

## Legacy-file backfill (manual maintenance step)

The backfill command is intentionally not part of the always-on worker. After the private host is provisioned and the owner explicitly approves copying existing Test files into quarantine, run:

    docker compose --profile maintenance run --rm backfill

It lists only objects whose first path segment maps to an existing fleet, resolves a valid uploader or fleet owner, verifies size and file signature, and queues a byte-for-byte copy into the private quarantine bucket. It does not alter or delete the original object. Legacy jobs remain in `pending_upload` while the quarantine copy is being transferred, so the worker cannot claim a half-copied object; unlike ordinary uploads, interrupted legacy jobs are not auto-expired and remain resumable. The backfill marks a job `uploaded` only after the copy is present and hash-verified. Interrupted copies are retried idempotently; existing active legacy scan jobs remain in the listing until they reach a terminal verdict. The normal worker then scans the copy; a clean verdict is recorded only after the final object hash is confirmed. Orphaned objects from deleted fleets/users are skipped and remain untouched.

Do not run this against Production without separate explicit authorization.

## Final Storage policy cutover

A migration that adds clean-scan checks to all four final-bucket read policies and removes direct authenticated uploads is prepared in the repository but is deliberately not applied yet. Apply it only after the legacy backfill has been scanned and reconciled, because it will make any unscanned final object unreadable. The existing read policies are altered in place; no additional permissive read policy is added. This cutover is also what closes the direct-to-final-bucket upload path; do not expose the quarantine workflow while those permissive final-bucket upload policies remain in place.

## Remaining integration work
- An authenticated Next.js quarantine API and browser helper now exist for creating jobs, signed uploads, upload completion, status checks, and clean-only signed reads.
- The five existing UI surfaces now contain a feature-flagged cutover to the quarantine helper and clean-read endpoint. The flag defaults off.
- Safe rollout order: (1) provision and verify the private worker against Test, (2) backfill and reconcile every eligible live-fleet legacy object, (3) pause file uploads for a short maintenance window, apply the final-bucket RLS cutover while the feature flag is still off, and (4) enable the flag on the Preview deployment and immediately verify uploads, clean reads, and blocked direct uploads. This order intentionally prefers a brief upload interruption over a window in which direct final-bucket uploads could bypass scanning. Do not enable the flag before the RLS cutover.
- The API verifies fleet membership, role, related record, file size/MIME metadata, and the clean scan record before issuing a signed read URL.
- Objects belonging to deleted fleets/users remain untouched; reconcile them separately rather than deleting them automatically.
- Test EICAR, clean fixtures, cross-tenant IDs, expired leases, replay, object substitution, retries, and idempotent final copy.
- Do not deploy a public scanner endpoint. Choose a private ingress/host and confirm cost and data-residency before provisioning.
