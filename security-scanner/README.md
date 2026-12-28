# TruckSafe isolated ClamAV scanner

This is a scanner-service foundation only. It does not yet replace the application's direct Supabase Storage uploads. Do not describe documents as scanned or clean until the upload/quarantine pipeline is integrated and end-to-end tested.

## Security properties
- POST /scan accepts raw bytes and does not persist the submitted payload.
- ClamAV is reachable only over a private Docker network; no daemon port is published.
- Only the ClamAV container has outbound network access, for FreshClam signature updates. The scanner API has no outbound network route.
- The API requires a high-entropy bearer token (32+ characters).
- Request size, upload-read timeout, scan timeout, and concurrent scans are bounded.
- A clean verdict is returned only for ClamAV's explicit OK response.
- Infected content returns verdict=infected. Any timeout, malformed response, busy scanner, or daemon failure returns a non-clean response; callers must fail closed.
- Request logging omits filenames, content, and authorization data.

## Local run
1. Create a random 32+ character SCAN_TOKEN in a private .env file. Never commit it.
2. Run docker compose up --build.
3. Wait for the ClamAV database initialization and /healthz readiness.
4. Keep the scanner private. For hosting, use private network ingress or authenticated TLS ingress; never expose port 8080 directly.

Example:
curl --fail-with-body -X POST http://scanner.internal:8080/scan -H "Authorization: Bearer $SCAN_TOKEN" -H "Content-Type: application/octet-stream" --data-binary @sample.pdf

## Required app integration (not yet implemented)
The app must upload each file to a private quarantine location with a pending status. A trusted server-side worker streams that exact object to this scanner. Only after a clean verdict may a server-side transition mark the object available. Infected, pending, or scan-error objects remain inaccessible; no signed URL is issued. Bind each verdict to object key, tenant, byte size, and SHA-256 digest to prevent substitution/replay. Store an audit record and provide idempotent retries.

Never place the scanner token in browser code or a NEXT_PUBLIC variable. Clients must not set their own scan status. Browser-side MIME/signature validation is not a security boundary.

## Hosting requirements
Private network ingress, TLS, managed secrets, resource limits, monitoring of memory/disk/database freshness/scan latency, stale-signature alerts, and restricted outbound access for ClamAV database updates. Confirm host region, residency, availability, and recurring cost before provisioning.
