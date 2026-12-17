# TruckSafe — Delivery acceptance quantities (December 2026)

## Purpose

A delivery is not commercially accepted merely because a driver unloaded cargo. The system now stores the recipient's accepted quantity independently from the quantity physically unloaded.

## Quantity meanings

- Allocated — work-order quantity reserved against a shipment line (active work-order line allocations only).
- Planned / dispatched — shipment-line quantity planned for the shipment.
- Delivered — quantity physically unloaded at the customer stop.
- Accepted — quantity explicitly accepted by the recipient.
- Damaged / rejected — separately recorded exception quantities.
- Returned — part of the physically delivered quantity recorded as returned.

The database enforces 0 <= accepted_quantity, accepted_quantity <= delivered_quantity, and accepted_quantity + returned_quantity <= delivered_quantity. The existing shipment quantity ceiling and three-decimal precision validation remain in force.

## Compatibility

The existing record_shipment_stop_result RPC accepts accepted_quantity per line. Older clients that omit the field retain backward-compatible behavior: accepted quantity defaults to delivered quantity less returned quantity. New clients should always submit it explicitly.

The write remains one database transaction: quantities, stop state, shipment state and immutable stop event are updated together. Existing driver/dispatcher authorization and fleet isolation checks remain authoritative.

## Important boundary

This is operational delivery evidence, not yet an invoice, tax document, payment, revenue recognition or profit calculation. A signed delivery note remains proof-of-delivery documentation and does not by itself establish commercial acceptance for billing. Finance and dispute workflows will be a separate phase.


## Historical records

Acceptance was not explicitly captured by the older delivery workflow. Historical rows therefore keep accepted_quantity as NULL (unknown), not zero. The UI prints an em dash / "לא תועד" for those records. New stop-result writes always persist an explicit accepted quantity; older clients retain the documented compatibility fallback.
