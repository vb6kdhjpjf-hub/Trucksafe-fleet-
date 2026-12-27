-- The legacy delivery-proof overload only forwards to the GPS-aware RPC.
-- Keep the authenticated entry point on the full overload, which performs
-- active-fleet membership and assigned-driver/manager authorization checks.
-- The wrapper itself adds no authorization boundary and should not be exposed.
begin;

revoke execute on function public.complete_delivery_document(
  uuid, uuid, uuid, uuid, text, text, text[], numeric, numeric,
  text, text, numeric, numeric, numeric
) from authenticated;

commit;
