-- Keep the legacy unkeyed shipment creator private to trusted server callers.
-- Browser clients must use the keyed wrapper, which enforces durable idempotency.
revoke all on function public.create_shipment(uuid,text,text,text,timestamptz,uuid,uuid,text,jsonb,jsonb)
  from public, anon, authenticated;
grant execute on function public.create_shipment(uuid,text,text,text,timestamptz,uuid,uuid,text,jsonb,jsonb)
  to service_role;
