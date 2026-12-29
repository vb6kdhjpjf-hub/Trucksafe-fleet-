-- Final task write-boundary cutover.
-- Apply only after all task, trip, plan, shipment creation, stop-result and
-- shipment-reassignment writers use the parent-first resource-lock protocol.

REVOKE INSERT, UPDATE, DELETE ON TABLE public.tasks FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.tasks TO authenticated;
