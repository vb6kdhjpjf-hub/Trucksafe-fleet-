# TruckSafe — iPhone real-device acceptance checklist

**Candidate:** PR #29, `release/review-candidate-2026-12`  
**Status:** prepared; execution requires a physical iPhone and an approved HTTPS preview build.  
**Safety boundary:** this checklist validates fleet operations and location capture only. It does not approve truck routing or road restrictions.

## Preconditions

- Use a dedicated Test fleet and synthetic driver/vehicle/task records only.
- Use a current iPhone with Safari and record the iOS version and Safari version.
- Open only an HTTPS preview explicitly approved for testing; do not use Production.
- Confirm the test driver is assigned to the test trip and that the account has no other fleet membership.
- Do not use a real customer's personal data, signature, delivery photos or location history.
- Record test time in Israel local time. Remove test records and auth fixtures after acceptance.

## A. Sign-in, session and mobile layout

- [ ] Sign in as the test driver; verify the page remains readable at portrait width.
- [ ] Verify buttons, selects and text fields are usable without horizontal page scrolling.
- [ ] Verify touch targets can be tapped reliably and iOS does not zoom unexpectedly into form fields.
- [ ] Background Safari, return to the app, and verify the session and current page recover safely.
- [ ] Sign out; verify protected pages redirect and no fleet data remains visible.
- [ ] Sign in as a different test user; verify the prior user's data and map markers do not remain visible.

**Pass criteria:** no clipped critical controls, cross-user data, stuck loading state or access after sign-out.

## B. Explicit GPS permission and trip tracking

- [ ] With location permission set to Ask, start an assigned test trip and explicitly tap “התחלת מעקב GPS רציף”.
- [ ] Accept the iOS location prompt; verify the UI reports tracking active only after a usable point is saved.
- [ ] Verify a point appears for the correct trip and driver in the manager's test-fleet map.
- [ ] Verify the manager sees a timestamp and the UI labels delayed location honestly.
- [ ] Deny location permission; verify tracking stops, an understandable message appears, and no point is written.
- [ ] Re-enable permission in iOS Settings and retry after returning to Safari.
- [ ] Disable Location Services at device level; verify the app fails closed and remains usable for non-GPS workflows.
- [ ] Stop tracking; verify new GPS points stop arriving.
- [ ] Finish the trip; verify tracking stops and the trip becomes completed.

**Pass criteria:** location collection is initiated by an explicit driver action, restricted to the assigned driver, and can be stopped. No background tracking is assumed or approved.

## C. Poor network and recovery

- [ ] Start tracking on a stable connection and confirm a point is saved.
- [ ] Briefly enable Airplane Mode; observe and record the exact error and whether the UI remains responsive.
- [ ] Restore connectivity; verify the driver can retry and new points can be saved.
- [ ] Confirm no duplicate burst or out-of-order location points appears after recovery.
- [ ] Confirm the UI does not claim that failed points were saved.

**Pass criteria:** failures are visible and recoverable; no claim of offline GPS buffering is made unless a separate implementation and test proves it.

## D. Location integrity and privacy

- [ ] Verify the app does not request location on page load or sign-in.
- [ ] Verify the browser permission prompt appears only after the driver explicitly starts tracking.
- [ ] Verify location stops on explicit stop, trip completion, sign-out and page exit.
- [ ] Verify a different driver's account cannot read this driver's trip points.
- [ ] Verify stale points are shown as delayed, not as live positions.
- [ ] Verify the delivery proof GPS flow remains a separate, one-time, optional action and is labelled unverified.

## E. Evidence to attach to the release review

Record:
- iPhone model and iOS version;
- Safari version;
- test fleet/driver/trip synthetic IDs (never personal identifiers);
- timestamps for permission grant/denial, first successful point, stop and trip completion;
- screenshots with coordinates and personal information redacted;
- network interruption result;
- any console/browser errors and corresponding request IDs.

## Release blockers

Do not approve release if:
- another driver's or fleet's location is visible;
- tracking begins without an explicit action;
- tracking continues after stop, trip completion or sign-out;
- permission denial causes a crash or blocks unrelated fleet operations;
- the UI represents an old or failed point as current;
- any location-based routing or road-safety conclusion is presented as authoritative.

A completed checklist is evidence of device acceptance only for the tested iPhone/iOS/Safari combination. Repeat on other supported device/browser combinations before claiming broad compatibility.
