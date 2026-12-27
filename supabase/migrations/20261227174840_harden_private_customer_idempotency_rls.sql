-- Harden the private idempotency ledger against accidental privilege grants.
-- The SECURITY DEFINER wrappers own this table and can continue to access it;
-- application roles receive no direct table privileges and no RLS policies.
begin;

alter table private.customer_write_idempotency enable row level security;
revoke all on table private.customer_write_idempotency from public, anon, authenticated;

commit;
