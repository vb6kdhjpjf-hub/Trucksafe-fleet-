# Delivery GPS evidence contract

Status: design gate only — no schema change or Production approval.

## Current behavior

The delivery UI requests a one-time browser geolocation fix after an explicit user action. It normalizes latitude/longitude to six decimal places and displays a client-generated `capturedAt` value. The delivery RPC currently persists only the coordinate pair. The displayed client timestamp is not persisted, and `GeolocationCoordinates.accuracy` / `GeolocationPosition.timestamp` are not submitted.

Therefore the current coordinates are optional, user-device-reported location data. They are not proof that the device was physically at the delivery site, nor evidence of GPS fix freshness or precision. The UI must not call them verified location evidence.

## Required contract before stronger claims

1. Keep location capture explicit and optional. Do not introduce background tracking or make delivery completion depend on GPS.
2. Capture and submit the browser's reported fix timestamp (`GeolocationPosition.timestamp`) and horizontal accuracy in metres (`GeolocationCoordinates.accuracy`), alongside the coordinate pair.
3. Record a server-generated receipt timestamp in the database. Never trust the client clock as the authoritative receipt time.
4. Preserve device-reported values as untrusted evidence. Validate types, finite values, coordinate ranges, positive accuracy, and timestamp format/range server-side.
5. Compute a server-side evidence classification. A client-reported fix outside the accepted freshness window, with excessive accuracy radius, implausible future skew, or missing metadata must remain `reported_unverified`; it must not be upgraded by client input.
6. Agree the freshness window, maximum future clock skew, and accuracy threshold as product/safety policy before implementation. Do not hard-code arbitrary thresholds during schema work.
7. Keep the immutable delivery snapshot auditable: coordinates, reported fix time, reported accuracy, server receipt time, validation status/reason, and contract version.
8. Preserve idempotency semantics: the same event key and same normalized evidence returns the original record; changed evidence under the same key is rejected.
9. Avoid exposing exact coordinates to users who do not already have permission to view the underlying delivery proof.

## Required tests

- Missing GPS remains valid and is represented as absent, not as a failed delivery.
- Valid coordinate pair with missing fix metadata remains reported/unverified.
- Reject partial coordinate pairs, non-finite values, out-of-range coordinates, negative/zero accuracy, and malformed timestamps.
- Exercise stale fixes, future timestamps, and boundary values around the approved freshness/skew/accuracy policy.
- Verify server receipt time is generated server-side and cannot be overridden by RPC input.
- Verify idempotent retries preserve the original evidence and reject changed payloads.
- Verify immutable snapshot and RLS visibility remain intact.
- Verify device permission denial, timeout, unavailable location, and offline behavior on a real iPhone.

## Rollout boundary

Implement first as a forward-only migration and a coordinated UI/RPC change on the isolated Test project. Do not replay or push migrations to Production. Do not label coordinates as verified, enable location-based safety decisions, or enable routing until the evidence contract and real-device tests pass.
