# TruckSafe – Full-to-full fuel efficiency model

## Purpose
Calculate actual fuel consumption and cost per kilometre for diesel and gasoline vehicles without treating a purchase as fuel consumed on the same trip.

## Full-to-full interval
- A full fill opens a new measurement baseline.
- The next explicitly marked full fill closes the interval.
- The interval includes every fuel entry after the opening full fill through and including the closing full fill.
- Distance is closing odometer minus opening odometer.
- Litres/100 km = interval litres × 100 ÷ interval distance.
- Fuel cost/km = interval fuel purchase cost ÷ interval distance.
- Partial fills are included in both litres and cost.
- The opening full fill is excluded because it fills the tank at the beginning of the measured interval; its purchase belongs to the preceding interval.

## Data quality
- Historical entries remain unclassified (NULL); they are never silently assumed to be full or partial.
- An interval containing any unclassified entry is shown as needing review and is not presented as verified.
- Non-increasing odometer values and non-increasing timestamps are flagged.
- Only diesel and gasoline are included. AdBlue, electricity, and other energy types are excluded because they use different measurement units or accounting models.
- This view is a read-only, security-invoker view. Underlying fuel-entry RLS restricts it to fleet owners and fleet managers. Anonymous access is revoked; authenticated SELECT is explicitly granted.

## Important boundary
The calculated fuel cost/km is a vehicle operating rate for the measured interval. It is not yet automatically posted to distribution trips or customer profitability. Before posting, TruckSafe must reconcile non-distribution/personal kilometres and any GPS/odometer distance variance so that costs are not double-counted or allocated to the wrong customer.

## Maintenance
Scheduled maintenance cost per km requires a verified next-service odometer target or an observed completed-service interval. Existing maintenance records only carry a completed odometer reading and date; they do not contain a planned next-service odometer. Do not invent a default interval or automatically spread a repair cost. This is intentionally a separate next decision.
