# TruckSafe — Current UI Inventory & Information Architecture Audit

**Audit basis:** read-only inspection of `release/review-candidate-2026-12` application source on 2026-12-09.  
**Status:** recommendations only. This document does not change application code, database, routing, Production, or deployment.

## Executive finding

The application already contains useful operational capabilities, but the current home header exposes too many peer-level destinations. The owner header contains **14 navigation links**; the driver header contains **6**. This conflicts with the product's target of five owner destinations and a deliberately minimal driver experience.

The immediate product improvement is not to delete features or rewrite routes. It is to reorganize access around a small number of user jobs, preserve existing URLs during transition, and reveal advanced functions only in the relevant workflow.

## 1. Observed current navigation

### Owner / non-driver header — 14 links

| Existing route | Current label | Recommended destination |
|---|---|---|
| `/shipments` | משלוחים ותעודות | עבודה |
| `/imports` | קליטת נתונים | צי / הגדרות (owner/admin only; contextual action) |
| `/daily-work` | תוכניות עבודה | עבודה |
| `/drivers` | ניהול נהגים | צי |
| `/tasks` | משימות ונסיעות | עבודה |
| `/map` | מפת נהגים | עבודה (live operations view) |
| `/routing` | ניווט משאיות | עבודה (only when routing is approved and available) |
| `/special-equipment` | ציוד מיוחד ומנופים | צי |
| `/road-restrictions` | מגבלות דרך | עבודה / כלי מתקדם, permission-gated |
| `/daily-report` | דוח יומי | תובנות |
| `/history` | היסטוריית נסיעות | תובנות |
| `/reports` | דוחות נסיעות | תובנות |
| `/maintenance` | תחזוקת רכבים | צי |
| `/incidents` | אירועי בטיחות | עבודה (exception queue) and relevant vehicle/driver record |

### Driver header — 6 links

Current links: shipments, daily work, tasks/trips, map, trip history and safety reports.

Target driver navigation:
1. **המשימה שלי** — one assigned work queue, with route/stop details and delivery proof.
2. **בדיקה ודיווח** — pre-trip inspection and report a defect/incident.
3. **עזרה** — contact/assistance and essential guidance.

Do not expose fleet management, owner reports, imports, financials, partner marketplace or administration to drivers. Keep existing task-specific URLs reachable internally until each driver flow has been consolidated and tested.

## 2. Existing dashboard signals

The current home screen already loads and displays useful fleet-level signals: vehicle count, driver count, open tasks, active trips and open safety incidents. It also loads incident alerts, maintenance alerts and live trip locations.

This is a sound operational starting point, but the first screen should become an owner decision surface rather than a collection of links and counts. In particular, the source currently inspected does not show an owner profit/cash pulse or job-margin view. Those should not be fabricated: introduce them only after the underlying financial data model and completeness rules exist.

## 3. Recommended five-destination owner structure

### בית
- Business pulse for a selected, explicit period: actuals versus estimates, freshness and confidence.
- Up to three urgent exceptions, ranked by safety/operational/financial impact.
- Today's commitments and a single recommended next action.
- Preserve current fleet status cards only when they answer an immediate owner question.

### עבודה
- Daily work plans, tasks, active trips, map, shipments and delivery proofs.
- Incident queue surfaced as an exception, not an isolated top-level destination.
- Truck routing appears only when its data source, safety validation and release gates are approved. A navigation link must not imply that production truck-safe routing is active.

### צי
- Vehicles, drivers, maintenance, special equipment, compliance documents and fleet data imports.
- A vehicle detail page should gather its status, assigned driver, documents, maintenance, incidents and history instead of forcing the user to visit unrelated modules.
- Imports are an admin/contextual action, not a permanent primary navigation item.

### כסף
- Introduce in stages: fuel transactions and expenses first; then job cost and margin; later invoices, collections and cashflow.
- Until validated data exists, show a clear “not yet connected / insufficient data” state rather than an empty profit dashboard or estimated financial claim.

### תובנות
- Daily and periodic reports, trip history, trends, exports and explainable recommendations.
- Avoid maintaining separate top-level destinations for daily report, trip history and reports when they can be views within one analytics workspace.

## 4. UX and implementation rules

1. **Do not delete working routes as the first step.** Introduce grouped navigation and preserve direct URLs until usage and role tests pass.
2. **One role, one relevant home.** Owner, dispatcher, fleet manager, finance/admin, mechanic and driver should see only the actions they need.
3. **One primary action per screen.** Secondary actions should be contextual and visually subordinate.
4. **Progressive disclosure.** Advanced routing, restriction-source administration, imports and special-equipment configuration belong behind relevant context and permissions.
5. **No premature financial claims.** Profit, savings and cashflow must expose period, source, freshness, assumptions and confidence.
6. **Keep safety controls visible.** A safety-critical defect or trip exception must never be buried under a generic analytics page.
7. **Mobile-first driver tasks.** Assigned work, pre-trip check, delivery proof and incident reporting must be fast, thumb-friendly and resilient to interrupted connectivity.
8. **Audit before redesign.** Record existing route access, role checks, data writes and tests for every page before moving or combining flows.

## 5. Recommended first implementation slice

Implement only the navigation shell and owner home information hierarchy in an isolated development branch:

- Replace the 14 peer-level owner links with five grouped destinations.
- Replace the six driver peer-level links with three task-oriented destinations.
- Preserve existing page implementations and route URLs behind the new groups.
- Keep permission checks server-side; hiding a link is not authorization.
- Do not add new financial metrics, change database schema, activate routing, or touch Production in this slice.
- Add automated tests for role-specific navigation visibility and direct-route authorization.
- Run desktop and narrow-mobile RTL checks, then test with an owner and a driver before considering a merge.

## 6. Acceptance criteria

- Owner sees no more than five primary destinations.
- Driver sees no more than three primary destinations.
- No unauthorized route becomes accessible through a direct URL.
- Existing operational tasks remain reachable and retain their data behavior.
- Common tasks can be found without scanning a long horizontal header.
- No financial KPI appears unless its source data, period and confidence are explicit.
- Navigation remains usable on a small mobile screen in Hebrew RTL.
- No merge, deployment, Production schema change or routing activation occurs without separate approval.

## 7. Evidence inspected

- `app/page.js`: current role-dependent header navigation, home-screen status cards and loaded operational signals.
- `app/drivers/page.js`: driver management and license-expiry workflow.
- `app/daily-work/page.js`, `app/tasks/page.js`, `app/shipments/page.js`: planning, trip and delivery workflows.
- `app/maintenance/page.js`, `app/incidents/page.js`: fleet maintenance and safety exception workflows.
- `app/reports/page.js`, `app/daily-report/page.js`, `app/history/page.js`: overlapping reporting/history destinations.
- `app/map/page.js`, `app/routing`, `app/road-restrictions`: mapping and advanced routing/restriction surfaces.

**Conclusion:** TruckSafe does not need fewer capabilities. It needs fewer decisions presented at once. Consolidate navigation and workflow entry points first; preserve capability and data, then add the profit layer only on trustworthy foundations.
