-- Cover the actor foreign key used by the private create-request idempotency ledger.
create index if not exists create_request_idempotency_actor_id_idx
  on private.create_request_idempotency(actor_id);
