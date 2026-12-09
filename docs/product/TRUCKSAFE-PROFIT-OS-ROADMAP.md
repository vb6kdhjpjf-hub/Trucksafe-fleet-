# TruckSafe Profit OS — Product Vision & Delivery Blueprint

**Status:** Product blueprint only. No production code, database, routing, partner connection, or deployment is changed by this document.  
**Audience:** Product, engineering, fleet operators, potential commercial partners and future acquirers.  
**Primary market:** Israeli trucking and commercial fleets first; designed for later localization and expansion.

## 1. Product thesis

TruckSafe should grow from a truck-safety and fleet-operations product into a **Profit Operating System for fleets and owner-operated transport businesses**.

The central promise is not “more dashboards”. It is:

> Help an owner decide which work to accept, how to execute it safely, what it will really cost, where money is leaking, and what action will improve net profit.

The distinctive product loop is:

1. **Plan:** estimate the real cost, time, risk and expected margin before accepting a job.
2. **Operate:** coordinate vehicles, drivers, trips, deliveries, inspections and maintenance.
3. **Measure:** reconcile planned versus actual revenue, fuel, distance, time, tolls, repairs and other costs.
4. **Improve:** explain the biggest controllable profit leaks and recommend specific actions.
5. **Prove:** track whether the action actually saved money, with source data and confidence levels.

This creates a compounding data advantage: each completed and reconciled job improves the fleet's own cost model. It must not depend on selling identifiable customer or driver data.

## 2. The owner’s command center

Create one owner-first home screen, with role-aware views for dispatcher, fleet manager, finance/admin, mechanic and driver.

The owner dashboard should answer, at a glance:

- How much did the business earn, spend and retain this week/month?
- Which jobs, customers, vehicles and routes are profitable or loss-making?
- What work is at risk of being late, unsafe, underpriced or unprofitable?
- Which vehicles are unavailable or likely to need maintenance?
- Where are fuel, idling, empty kilometres, overtime or repair costs abnormal?
- What cash is expected in, what bills are due, and which invoices are overdue?
- What are the three highest-value actions to take today?

Every recommendation should show **why**, the data used, confidence, estimated financial impact, and an approval/action path. AI must not silently dispatch vehicles, change a route, approve a payment, or make a safety-critical decision.

## 3. Differentiating product modules

### A. Job Profitability Engine (the signature feature)

For every quote, job, customer, delivery or trip, calculate:

- Expected revenue and expected contribution margin.
- Estimated distance, loaded kilometres, empty kilometres and driving time.
- Fuel cost using vehicle-specific consumption and current, timestamped price inputs.
- Driver labour/overtime, tolls, loading/unloading, subcontracting and other configurable costs.
- Capacity and vehicle suitability; schedule conflicts and return-load opportunities.
- Actual-versus-estimated margin after completion.

Show a clear **expected net contribution** and assumptions before the owner accepts a job. After completion, reconcile actuals and explain the variance. Support manual entry and imports first; integrate accounting/TMS systems later.

### B. TruckSafe Fuel Intelligence

Fuel must be treated as a financial control system, not just a litres/100 km chart.

**Core metrics**
- Litres/100 km and km/litre.
- Fuel spend per kilometre, per trip, per vehicle, per driver and per customer/job.
- Monthly spend, price paid, volume and consumption trends.
- Idle fuel where reliable engine/telematics data exists.
- Vehicle-specific baselines adjusted for load, terrain, route and operating conditions when those inputs are available.

**Data sources, with explicit provenance**
1. Fuel-card / universal fuelling-device provider transaction feeds, subject to agreements and API access.
2. Vehicle CAN/telematics or approved fuel-level sensors.
3. Receipt capture and manual entry.
4. CSV/Excel imports as an initial integration path.

Do not label a value “verified” merely because it was entered. Each record must retain source, timestamp, importing actor, vehicle/card association, and verification state. Consumption calculations should distinguish full-to-full fill-up sequences from partial fills; incomplete data must produce an estimate with a confidence label, not false precision.

**Controls and anomaly detection**
- Duplicate transaction, unusual litres, impossible tank volume, abnormal price, suspicious time/location mismatch, card/vehicle mismatch and unexplained consumption changes.
- Flag potential issues for human review; never accuse a driver based on an anomaly alone.
- Reconcile provider statements and receipts; preserve an audit trail for corrections.

### C. TruckSafe Benefits Network (partner marketplace)

A verified, useful network for fleet spending:
- Diesel and fuel arrangements.
- AdBlue/urea.
- Truck washes and parking.
- Tyres, garages, parts and preventive maintenance.
- Roadside assistance, rest areas and other relevant services.

Each offer must show eligibility, participating locations, validity dates, terms, data freshness and how the saving was calculated. Show **net saving after detour distance, time and fuel**, not just a headline discount. Never direct a driver to an unverified or unsuitable stop.

Start with a curated directory and manually verified offers. Add live availability, redemption and settlement only after signed commercial agreements and reliable partner feeds exist. Do not claim a discount or partnership before it is contractually confirmed.

### D. Maintenance & Downtime Predictor

- Service plans by date, odometer and engine hours.
- Driver defect reports with photos and severity.
- Repair requests, quotes, approvals, work orders and service history.
- Downtime and cost per vehicle.
- Reminders based on manufacturer/operator schedules where sourced and validated.
- Later: risk signals from diagnostic codes and repair history.

AI may prioritise and explain; a qualified person remains responsible for maintenance and roadworthiness decisions.

### E. Cashflow, Documents & Business Admin

A lightweight owner workspace:
- Customer invoices, supplier bills, expenses and payment status.
- Expected cash-in/cash-out and overdue reminders.
- Quote-to-job-to-delivery-to-invoice status.
- Driver/vehicle documents, expiry reminders and audit history.
- Exportable reports for the accountant.

Do not attempt to replace a full accounting system in the first release. Integrate or export to existing accounting tools.

### F. Smart Operations Assistant

A conversational assistant grounded in the fleet’s authorised data. Example questions:
- “Which customer made us the least money last month, after all trip costs?”
- “Can we accept this job without losing money?”
- “Which truck is costing more fuel than its own normal baseline?”
- “What is likely to disrupt tomorrow’s schedule?”
- “What should I deal with first today?”

Every answer must cite the underlying records/time period, distinguish facts from estimates, expose missing data, and offer a reversible next action. Use tenant-scoped permissions and never expose one fleet’s data to another.

## 4. What makes TruckSafe hard to replace

The defensible asset should be the **closed-loop operational and financial record** connecting:

Customer/job → quote → assigned vehicle/driver → safe trip → delivery proof → fuel and operating costs → invoice/payment → actual margin → next recommendation.

This creates customer-specific cost intelligence and measurable savings over time. The moat is not an “AI chatbot” or a map; it is trusted, reconciled workflow data, integrations, partner distribution and proven return on investment.

Potential commercial revenue streams:
- SaaS subscription by active vehicle, with sensible minimum fleet pricing.
- Premium modules: profitability, fuel intelligence, advanced analytics and automation.
- Enterprise/API plans and integrations.
- Contracted partner referral, redemption or volume fees, disclosed transparently.
- Paid onboarding, migration and premium support for larger fleets.

Never make the product dependent on selling identifiable driver/fleet data. Any benchmarking must be aggregated, de-identified, contractually permitted and reviewed for privacy/legal compliance.

## 5. Commercial packaging hypothesis

Validate willingness to pay before fixing prices.

- **Starter:** vehicles, drivers, inspections, trips, basic alerts and documents.
- **Operations:** dispatch, delivery workflow, maintenance and operational reports.
- **Profit:** job profitability, fuel intelligence, cost allocation and savings actions.
- **Enterprise / Network:** integrations, API, advanced controls, partner offers, custom reporting and support.

The value metric should be transparent: active vehicles and enabled modules, not opaque fees. A customer should be able to see measurable monthly value and export their data.

## 6. Delivery sequence — value before complexity

### Phase 0 — Product and data foundations
- Map existing screens, entities, roles and workflows before adding duplicate concepts.
- Define a canonical vehicle, driver, customer, job, trip, odometer, expense and transaction model.
- Establish tenant isolation, role permissions, audit events, retention, export and consent rules.
- Record data provenance, units, currency, timestamps, confidence and correction history.
- Define product analytics and baseline KPIs.

### Phase 1 — Owner value MVP
- Owner command center with honest empty states.
- Fuel expense and fill-up entry plus CSV import.
- Odometer-based distance and full-to-full consumption calculations.
- Cost/km and job/trip profitability using configurable assumptions.
- Maintenance reminders and expense capture.
- Basic owner reports and downloadable exports.

### Phase 2 — Automation and verified data
- Integrate one fuel transaction provider after commercial/API access is confirmed.
- Add receipt OCR with human confirmation.
- Connect telematics/CAN sources where compatible.
- Improve idle/consumption analytics and anomaly review.
- Add accounting exports/integrations and invoice reconciliation.

### Phase 3 — Benefits Network
- Interview fleets and suppliers; quantify purchasing volume and needs.
- Secure signed pilot agreements and confirm discount mechanics.
- Launch a small, geographically useful verified network.
- Measure actual redeemed savings after detours and fees.
- Expand by region and category only when service quality is reliable.

### Phase 4 — Decision intelligence
- Job acceptance and pricing recommendations.
- Capacity and return-load planning.
- Predictive downtime and cost variance.
- Cashflow forecasting from authorised, sufficiently complete data.
- Explainable recommendations with approval controls and measured outcomes.

## 6A. Enterprise fleet migration — one-action onboarding

Companies with 200+ trucks must be able to transfer their existing operating data without re-entering it manually. The target experience is a single primary “Start fleet migration” action after one-time secure source access, automated discovery/mapping, a consolidated validation review and owner approval. It must cover supported fleet, people, compliance, customer, job, trip, delivery, fuel, cost, maintenance, finance and document datasets; provide staging, asynchronous chunked processing, progress, pause/resume, idempotency, reconciliation, delta sync, controlled cutover and tested rollback. See [Enterprise Fleet Migration Blueprint](TRUCKSAFE-ENTERPRISE-MIGRATION.md) for the full specification.

The current CSV screen is only a read-only preview for drivers and vehicles. It is not yet an enterprise migration tool. Do not promise one-click migration for a source system until its adapter and dataset coverage are implemented, load-tested and contractually permitted.

## 7. Data and security requirements

- Strict row-level tenant isolation and server-side authorization on every read/write path.
- Least-privilege roles for owners, dispatchers, finance, mechanics and drivers.
- No secrets in client bundles; server-side provider credentials and key rotation.
- Immutable audit events for financial corrections, permissions, approvals and partner redemptions.
- Idempotent imports, duplicate detection, retry handling and reconciliation reports.
- Encryption in transit and at rest, data minimisation, retention/deletion policies and exportability.
- Explicit source and confidence for every imported or inferred value.
- AI prompt/data isolation by tenant; no training or cross-customer disclosure without explicit lawful basis and agreement.
- Human approval for payments, dispatch changes, route/safety decisions and other consequential actions.
- Independent security review and production acceptance before enabling integrations.

## 8. Success metrics that create business value

Product adoption:
- Weekly active owner/dispatcher users.
- Percentage of active vehicles with current data.
- Jobs recorded end-to-end and data completeness.
- Time to onboard a fleet and time to first measurable value.

Customer outcomes:
- Verified fuel savings per vehicle/month.
- Reduction in unexplained fuel variance and empty kilometres.
- Maintenance downtime and unplanned repair cost.
- Quote-to-actual margin accuracy.
- Late/missed jobs and administrative hours saved.

Business quality:
- Paying fleets and active paid vehicles.
- Monthly recurring revenue (MRR) and annual recurring revenue (ARR).
- Gross margin, churn, net revenue retention and customer acquisition payback.
- Expansion revenue by module.
- Signed partners, active offer locations and actual redeemed savings.
- Uptime, incident rate, support burden and integration reliability.

A future buyer will value recurring revenue, retention, clean IP ownership, reliable data rights, signed distribution/partner contracts, low customer concentration, secure architecture and independently evidenced ROI—not a long feature list alone.

## 9. Product guardrails and open questions

- Do not activate truck routing or safety-critical recommendations based on incomplete or unverified road restriction data.
- Do not present estimates as actuals or partner marketing claims as guaranteed savings.
- Do not build a large marketplace before validating fleet demand and signing supply.
- Do not write to Production or merge/deploy this blueprint without separate release approval.
- Validate local accounting, tax, privacy, labour and transport requirements with qualified professionals before commercial launch.
- Conduct discovery interviews with small fleets, owner-drivers, dispatchers, accountants and fuel/service suppliers before locking scope.

## 10. First practical milestone

Deliver a clickable, testable **Owner Profit Dashboard + Fuel MVP** in an isolated development environment:
1. One fleet, several vehicles, drivers, jobs and fuel transactions.
2. CSV/manual fuel import with provenance and duplicate protection.
3. Full-to-full fuel consumption, cost/km and confidence indicators.
4. Expected versus actual job contribution.
5. Three explainable, evidence-backed owner actions.
6. Export and tenant-isolation tests.

Only after this milestone passes user testing and security review should we expand to live provider integrations or production data.


## 11. Non-negotiable UX standard — powerful underneath, simple on the surface

The product must feel calm, fast and obvious. Complexity belongs in the data model and automation, not in the user's face.

### Navigation and screen budget
- Main navigation target: **5 primary destinations maximum** for the owner. Proposed: **בית**, **עבודה**, **צי**, **כסף**, **תובנות**. Settings, integrations, help and advanced administration live under a contextual account/settings area, not as peer destinations.
- A driver sees a separate minimal experience: **המשימה שלי**, **בדיקה/דיווח**, **עזרה**. Do not expose owner finance or fleet administration to drivers.
- Every screen has one primary purpose and one visually dominant next action.
- Prefer one well-designed screen with progressive disclosure over several shallow screens. Advanced detail appears only when relevant or requested.
- Avoid duplicate routes, duplicate data entry, unnecessary confirmation steps and decorative dashboard cards.
- The common action should be reachable in one or two taps from the user's home screen.
- Use sensible defaults, remembered filters, prefilled known data, bulk actions and automation. Never ask for information already reliably known.
- Desktop, tablet and mobile must share the same product logic but adapt layout and density to the device. Driver flows are mobile-first and usable with one hand.

### Owner home screen: answer, don't overwhelm
At first glance show only:
1. **Business pulse:** estimated net result / cash position for a clearly defined period, with data freshness and confidence.
2. **Needs attention:** up to three highest-priority exceptions, ranked by urgency and potential financial/safety impact.
3. **Today's work:** essential operational status and next commitments.
4. **One recommended action:** a concrete action, why it matters, estimated impact, and a direct way to act.

Do not show 20 KPIs at once. Additional analysis is one tap away. If data is incomplete, say so clearly; never invent a profit number.

### One workflow, not a collection of modules
Design around the user's natural workflow:
- Receive or create job → estimate profitability → schedule/assign → execute trip → confirm delivery → reconcile costs → invoice/collect → learn from actual margin.
- A fuel transaction should automatically connect to the correct vehicle/card and period where possible; ask the user to resolve only exceptions.
- A defect report should create the appropriate maintenance task, not require the driver to navigate a separate maintenance module.
- A completed delivery should update job status and prepare the next financial step without duplicate typing.

### Interaction and accessibility standards
- Plain Hebrew first for the Israeli launch, with proper RTL, consistent terminology, dates, currency and units. Architecture must allow later localization.
- Clear typography, strong contrast, large touch targets, keyboard support and accessible labels.
- Loading, empty, offline, error, success and stale-data states must be designed—not left to browser defaults.
- Every destructive or financially consequential action has an appropriate confirmation and audit record; routine reversible actions should remain quick.
- Notifications must be deduplicated, prioritised and actionable. No alert spam.
- Use consistent colour meaning: red = urgent/problem, amber = attention, green = healthy; never rely on colour alone.

### Usability gates — release criteria, not aspirations
Test with real owner-drivers, small-fleet owners and dispatchers before release. Measure:
- A first-time owner can understand the home screen and find the next action without training.
- Add a vehicle/driver, create a job, record a fill-up and find job profitability with minimal steps.
- The most common owner tasks should generally take no more than 2–3 intentional interactions after opening the relevant screen, excluding genuine data entry and safety confirmations.
- Driver can view the assigned job, report a problem and submit delivery proof without navigating owner tools.
- Test on a small phone as well as desktop; test poor connectivity and interrupted sessions.
- Track task completion, time-on-task, error rate, abandoned workflows and support questions. Remove or redesign features that add complexity without measurable user value.

**Design principle:** The system should do the hard thinking in the background and present the owner with a small number of trustworthy decisions. “More features” is never a reason to add another screen or button.
