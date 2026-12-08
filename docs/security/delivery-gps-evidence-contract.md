# Delivery GPS evidence contract

Status: candidate implementation added in forward migration `20261207150000_persist_delivery_gps_fix_metadata.sql`; isolated replay and SQL assertions pending. No hosted Test or Production migration has been applied.

## Current behavior

The delivery UI requests a one-time browser geolocation fix after an explicit user action. The candidate now submits normalized coordinates plus `GeolocationPosition.timestamp` and `GeolocationCoordinates.accuracy`. A forward migration adds device-reported fix time, reported horizontal accuracy, server-generated receipt time, an evidence status and a reason to the immutable delivery proof and snapshot. Missing metadata is allowed and remains explicitly unverified.

The server currently labels every GPS record `reported_unverified`; a complete metadata pair is not treated as proof of physical presence. The client timestamp and accuracy remain untrusted device reports. No freshness window, future-skew allowance or accuracy threshold has been invented. GPS remains optional, there is no background tracking, and delivery completion does not depend on GPS.

## Implemented candidate contract and remaining gates

1. Implemented: keep location capture explicit and optional. No background tracking is introduced and delivery completion does not depend on GPS.
2. Implemented in the candidate UI/RPC: capture and submit the browser's reported fix timestamp (`GeolocationPosition.timestamp`) and horizontal accuracy in metres (`GeolocationCoordinates.accuracy`), alongside the coordinate pair.
3. Implemented in the candidate RPC: record server-generated receipt time; never trust the client clock as authoritative receipt time.
4. Implemented in the candidate RPC: preserve device-reported values as untrusted evidence; validate coordinate ranges, finite positive accuracy and representable timestamp range server-side.
5. Implemented conservatively: all records remain `reported_unverified`, with server-derived reason codes. No client input can upgrade status.
6. Remaining policy gate: agree freshness window, maximum future clock skew and accuracy threshold before adding any stronger classification. No arbitrary thresholds are hard-coded.
7. Candidate snapshot stores coordinates, reported fix time, reported accuracy, server receipt time and evidence status/reason. A future schema version field may be added when the validation policy is versioned.
8. Preserve idempotency semantics: the same event key and same normalized evidence returns the original record; changed evidence under the same key is rejected.
9. Avoid exposing exact coordinates to users who do not already have permission to view the underlying delivery proof.

## Required tests and acceptance

- Missing GPS remains valid and is represented as absent, not as a failed delivery.
- Valid coordinate pair with missing fix metadata remains reported/unverified.
- Reject partial coordinate pairs, non-finite values, out-of-range coordinates, negative/zero accuracy, and malformed timestamps.
- Exercise stale fixes, future timestamps, and boundary values around the approved freshness/skew/accuracy policy.
- Candidate SQL assertions verify server receipt time exists and is generated server-side, not accepted as RPC input.
- Candidate SQL assertions verify idempotent retries preserve identical evidence and reject changed GPS evidence under the same event key.
- Verify immutable snapshot and RLS visibility remain intact.
- Still required: verify device permission denial, timeout, unavailable location, and offline behavior on a real iPhone.

## Rollout boundary

The forward migration and coordinated UI/RPC change are in the review candidate and must pass disposable local replay plus isolated integration tests first. Do not push migrations to hosted Test or Production without separate approval. Do not label coordinates as verified, enable location-based safety decisions, or enable routing until policy decisions and real-device tests pass.
