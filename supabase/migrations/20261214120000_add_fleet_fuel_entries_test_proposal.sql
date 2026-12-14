-- Test-branch proposal: fleet-scoped fuel and expense ledger.
-- Apply only after review in Supabase Test; never run against Production.
begin;

create table if not exists public.fuel_entries (
  id uuid primary key default gen_random_uuid(),
  fleet_id uuid not null references public.fleets(id) on delete cascade,
  vehicle_id uuid not null references public.vehicles(id) on delete restrict,
  driver_id uuid null references public.drivers(id) on delete set null,
  occurred_at timestamptz not null default now(),
  odometer_km numeric(12,1) not null check (odometer_km >= 0),
  liters numeric(10,3) not null check (liters > 0 and liters <= 2000),
  price_per_liter numeric(10,3) not null check (price_per_liter >= 0 and price_per_liter <= 100),
  total_amount numeric(12,2) generated always as (round(liters * price_per_liter, 2)) stored,
  fuel_type text not null default 'diesel'
    check (fuel_type in ('diesel','gasoline','adblue','electric','other')),
  station_name text null check (station_name is null or length(trim(station_name)) <= 160),
  receipt_path text null,
  notes text null check (notes is null or length(notes) <= 1000),
  created_by uuid not null default auth.uid() references auth.users(id),
  created_at timestamptz not null default now(),
  constraint fuel_entries_id_fleet_unique unique (id, fleet_id)
);

create index if not exists fuel_entries_fleet_time_idx
  on public.fuel_entries (fleet_id, occurred_at desc);
create index if not exists fuel_entries_vehicle_time_idx
  on public.fuel_entries (vehicle_id, occurred_at desc);

alter table public.fuel_entries enable row level security;
alter table public.fuel_entries force row level security;

revoke all on public.fuel_entries from anon;
grant select, insert, update, delete on public.fuel_entries to authenticated;

drop policy if exists fuel_entries_read_finance_managers on public.fuel_entries;
create policy fuel_entries_read_finance_managers
on public.fuel_entries for select to authenticated
using (private.has_fleet_role(fleet_id, array['owner'::text,'fleet_manager'::text]));

drop policy if exists fuel_entries_insert_finance_managers on public.fuel_entries;
create policy fuel_entries_insert_finance_managers
on public.fuel_entries for insert to authenticated
with check (
  private.has_fleet_role(fleet_id, array['owner'::text,'fleet_manager'::text])
  and created_by = (select auth.uid())
  and exists (select 1 from public.vehicles v where v.id=vehicle_id and v.fleet_id=fuel_entries.fleet_id)
  and (driver_id is null or exists (select 1 from public.drivers d where d.id=driver_id and d.fleet_id=fuel_entries.fleet_id))
);

drop policy if exists fuel_entries_update_finance_managers on public.fuel_entries;
create policy fuel_entries_update_finance_managers
on public.fuel_entries for update to authenticated
using (private.has_fleet_role(fleet_id, array['owner'::text,'fleet_manager'::text]))
with check (
  private.has_fleet_role(fleet_id, array['owner'::text,'fleet_manager'::text])
  and exists (select 1 from public.vehicles v where v.id=vehicle_id and v.fleet_id=fuel_entries.fleet_id)
  and (driver_id is null or exists (select 1 from public.drivers d where d.id=driver_id and d.fleet_id=fuel_entries.fleet_id))
);

drop policy if exists fuel_entries_delete_finance_managers on public.fuel_entries;
create policy fuel_entries_delete_finance_managers
on public.fuel_entries for delete to authenticated
using (private.has_fleet_role(fleet_id, array['owner'::text,'fleet_manager'::text]));

comment on table public.fuel_entries is
  'Fleet-scoped fuel/energy ledger. Access restricted to owner and fleet_manager; no driver visibility by default.';

commit;
