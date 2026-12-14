-- Performance indexes for fuel ledger foreign keys.
begin;
create index if not exists fuel_entries_driver_time_idx
  on public.fuel_entries(driver_id, occurred_at desc)
  where driver_id is not null;
create index if not exists fuel_entries_created_by_idx
  on public.fuel_entries(created_by);
commit;
