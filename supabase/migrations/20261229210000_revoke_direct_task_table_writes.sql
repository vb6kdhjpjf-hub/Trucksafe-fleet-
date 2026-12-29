-- Final task write-boundary cutover.
-- Apply only after all task, trip, plan and shipment writers use the
-- parent-first resource-lock protocol and the browser uses public.save_task.

REVOKE INSERT, UPDATE, DELETE ON TABLE public.tasks FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.tasks TO authenticated;
