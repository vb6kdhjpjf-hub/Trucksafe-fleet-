# Trailer / vehicle lock-order audit — 2026-12-28

## Canonical order

For operations that change a trailer assignment or start/finish a trip, the intended lock order is:

1. Lock affected parent vehicle rows in ascending UUID order.
2. Lock the trailer rows in ascending UUID order.
3. Perform trailer writes and lifecycle changes.
4. Let the trailer-count trigger update the already-locked parent vehicle rows only when the assignment itself changes.

A reassignment locks both the old and new parent vehicles before the trailer row. After locking the trailer, the RPC re-checks that its assignment still matches the pre-lock snapshot; a concurrent change returns a retryable conflict.

## Implemented in Test

- `private.save_trailer` is the guarded SECURITY DEFINER implementation with an empty search_path and owner/fleet-manager authorization.
- Public `save_trailer` is a SECURITY INVOKER wrapper in the exposed API schema.
- Authenticated users have SELECT only on `public.trailers`; create/update go through the RPC.
- The trailer UI calls the RPC and retains its create-request UUID for safe retry.
- A trailer in `in_use` cannot have its assignment, status, physical profile or compliance dates edited through the RPC. Notes remain editable.
- `sync_vehicle_trailer_count_trigger` fires only on INSERT, DELETE, or UPDATE OF `fleet_id, assigned_vehicle_id`. Status, notes and compliance-date updates no longer update/lock the parent vehicle after the trailer row.
- `enforce_trip_compliance_documents` locks the parent vehicle first, then all assigned trailer rows in ascending trailer UUID order before validating their count, physical data, status and documents.
- Trip start/finish lifecycle triggers update trailer status after the vehicle has already been locked by the trip lifecycle path.

## Why the trigger scope matters

The compliance-document verification trigger updates trailer expiry fields while holding a compliance-document row lock. Previously, any trailer UPDATE also invoked the trailer-count trigger, which then updated the parent vehicle. That created a document -> trailer -> vehicle path, opposite to trip start's vehicle -> trailer path. Restricting count synchronization to assignment changes removes that reverse parent lock from compliance-date and status updates.

## Verification performed

- Applied four migrations to the Supabase Test project only: `20261228123000`, `20261228124500`, `20261228125500`, and `20261228131000`.
- Read back the public wrapper security mode, empty search_path and execute grants: authenticated allowed, anon denied.
- Read back trailer table grants: authenticated SELECT only.
- Read back the trailer trigger definition: only INSERT, DELETE and UPDATE OF assignment fields.
- Read back the trip compliance function: vehicle FOR UPDATE precedes ordered trailer FOR UPDATE.
- Called the public RPC without authentication and confirmed it rejects the request before any write.
- Security advisor no longer reports `save_trailer` as an additional public SECURITY DEFINER warning.
- No trailer rows existed in Test during these migrations.

## Still required before calling this complete

- GitHub Actions run #1725 passed the complete repository CI suite, isolated ClamAV scanner protocol tests, and Next.js production build.
- Execute two-session database concurrency tests for trailer reassignment vs trip start, trailer compliance update vs trip start, concurrent reassignment in opposite directions, and trip finish vs trailer maintenance.
- Exercise the new UI on Preview after CI, then run the user's manual acceptance test at the planned final stage.

No Production database, main branch, or Production deployment was changed.
