-- Preserve fleet operational history by preventing direct deletion of
-- drivers and vehicles through the authenticated PostgREST role.
--
-- Drivers and vehicles are lifecycle-managed records. Deactivation / retirement
-- should be used instead of physical deletion so historical assignments,
-- maintenance, equipment, fuel, shipment and trip relationships remain intact.
-- Service-role maintenance and database-owner operations are intentionally not
-- changed by this migration.
REVOKE DELETE ON TABLE public.drivers, public.vehicles FROM authenticated;
