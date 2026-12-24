# Delivery GPS evidence contract

Status: the GPS persistence migration `20261207091907_persist_delivery_gps_fix_metadata` is applied to the isolated Supabase Test project. Schema, RPC signature, constraints and storage access policies were inspected on 2026-12-24. This is not a Production rollout approval.

## Current behavior

- The delivery UI requests a one-time browser geolocation fix only after an explicit user action.
- The client submits normalized latitude/longitude, the device-reported `GeolocationPosition.timestamp`, and horizontal `accuracy`.
- The database independently validates coordinate pairs, timestamp range and finite positive accuracy, and stores a server-generated receipt timestamp.
- The server deliberately labels every GPS record `reported_unverified`. A complete coordinate/time/accuracy tuple is not treated as proof that the driver was physically at the delivery location.
- The database check constraint currently permits only `reported_unverified`; GPS data is not used to approve delivery, driver conduct, or truck routing.
- Legacy proof records remain explicitly unverified. The Test database currently contains one legacy record with reason `legacy_record_unverified`; no record was upgraded or reclassified during this review.

## Private delivery-proof storage

The `delivery-proof-private` bucket is private, with a 10 MiB object limit and PNG/JPEG/WEBP allowlist. Upload and read policies scope paths to the exact fleet, shipment and stop. Authorized fleet roles and the active assigned driver can read the proof; deletion is restricted to the uploader and only while the object is not referenced by an immutable proof record.

The delivery RPC validates stored MIME metadata, signature/photo size limits, photo count and aggregate photo size. Idempotency keys bind retries to the original submitted evidence; changed payloads under the same key are rejected. Corrections and cancellations are recorded as separate adjustment events and do not rewrite the original delivery note.

## Remaining acceptance and policy gates

- Complete real-iPhone checks for permission denied, unavailable location, timeout, offline behavior and a successful fix.
- Verify the device timestamp and accuracy are retained exactly as reported and that the server receipt time is distinct.
- Keep GPS status unverified until a separately approved policy defines freshness, future clock skew, accuracy thresholds and review responsibilities.
- Do not use these coordinates for safety decisions, driver scoring, or route approval.
- Confirm authorized users can open signed URLs while unauthorized fleet users cannot access the underlying objects.

## Rollout boundary

The GPS migration is Test-only. No Production migration, Production configuration, or stronger GPS evidence classification was applied. Do not label coordinates as verified or enable location-based safety decisions until the policy and real-device acceptance gates pass.
