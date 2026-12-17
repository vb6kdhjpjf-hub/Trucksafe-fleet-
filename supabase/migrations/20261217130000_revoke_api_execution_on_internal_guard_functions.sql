-- Keep the legacy unkeyed shipment creator private to trusted server callers.
-- Browser clients must use the keyed wrapper, which enforces durable idempotency.
REVOKE ALL ON FUNCTION public.create_shipment(uuid,text,text,text,timestamptz,uuid,uuid,text,jsonb,jsonb)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.create_shipment(uuid,text,text,text,timestamptz,uuid,uuid,text,jsonb,jsonb)
  TO service_role;

-- Trigger-only guard function: PostgreSQL invokes it through its trigger.
-- API roles do not need direct EXECUTE privileges on trigger functions.
REVOKE ALL ON FUNCTION private.reject_shipment_if_daily_plan_active()
  FROM PUBLIC, anon, authenticated;
