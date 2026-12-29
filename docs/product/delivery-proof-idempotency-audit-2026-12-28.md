# Delivery-proof idempotency stop binding audit — 28 December 2026

## Finding

The Test project has a unique index on `delivery_proofs(shipment_id, event_key)`. The authenticated `complete_delivery_document` implementation looked up an existing proof by shipment and event key, then compared actor and the submitted proof payload. The replay-match predicate did not compare `delivery_proofs.stop_id` with the incoming `p_stop_id`.

As a result, accidental or malicious reuse of one event key for a different stop in the same shipment could return the first stop's delivery-note response when the remaining proof fields matched. The normal UI creates stop-scoped event keys, but the database RPC must enforce the stop binding itself.

## Test remediation

Migration `20261228110337_bind_delivery_proof_replay_to_stop` was applied to Supabase Test. It safely reads the current 16-argument `complete_delivery_document` definition, verifies that the expected actor predicate occurs exactly once, adds `p.stop_id=p_stop_id` to the replay-match predicate, and re-installs the same function definition. It fails closed if the expected function shape differs.

Read-back verified:
- The 16-argument function now requires the same stop for replay.
- The 14-argument compatibility wrapper remains anon-inaccessible and authenticated-inaccessible.
- The 16-argument function remains `SECURITY DEFINER`, with an empty `search_path`, anon denied and authenticated execution preserved.
- The existing `(shipment_id,event_key)` unique index remains unchanged.
- No delivery proof, delivery note, shipment or stop business rows were changed.

A contract test was added to `test:cargo` to check the stop binding and fail-closed migration guard. The PR remains draft. A PostgreSQL 17.11 isolated exact-signature fixture now applies the real migration and exercises same-stop replay plus cross-stop rejection through a minimal replay-branch stub. This validates the migration rewrite and expected stop mismatch behavior, but it is not a full end-to-end execution of the production delivery-document function with storage, shipment-stop and delivery-note dependencies. Full production-function integration remains outstanding. CI run #1988 passed the fixture, complete unit/safety suite, dependency audit and Next.js build. No Production database changes or deployment were made.
