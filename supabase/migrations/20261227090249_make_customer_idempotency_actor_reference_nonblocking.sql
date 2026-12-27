-- Preserve the actor UUID for auditability without blocking Auth user deletion.
alter table private.customer_write_idempotency
  drop constraint if exists customer_write_idempotency_actor_id_fkey;
