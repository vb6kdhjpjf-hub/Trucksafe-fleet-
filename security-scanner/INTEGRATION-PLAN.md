# TruckSafe malware-scanning integration plan

Existing evidence surfaces: vehicle registrations and special-equipment evidence, fleet compliance documents, safety incident photos, and delivery signatures/photos.

Target flow:
1. Authenticated Next.js server route validates user, active fleet membership, role, and exact related record.
2. Server creates a tenant-bound job and signed upload URL for one private quarantine object.
3. Browser uploads only to quarantine; it cannot set scan state.
4. Worker claims the job using service-role-only RPC, verifies exact size and MIME signature, computes SHA-256, scans with ClamAV, and copies only clean bytes to the existing private bucket/path.
5. Worker deletes quarantine and records clean only after final copy succeeds. Infected/error files never get a clean state.
6. Server issues signed read URLs only after verifying the exact tenant/object has a clean verdict.
7. Backfill and scan all existing final-bucket objects before attaching clean-scan checks to current read policies.

Do not add a permissive policy alongside current Storage read policies: PostgreSQL permissive policies are OR-combined. Replace current policies only after legacy backfill and app routes are ready.

Approval gates: Test only; no Production changes. Paid hosting, region, recurring charges, and public ingress require separate explicit approval. Never expose scanner token or service-role key to browser code.
