-- Reconcile the vehicle routing-profile columns used by the application and
-- by registration/special-equipment security functions.
-- Additive and idempotent: existing installations that already have these
-- columns retain their data. This migration is replayed only in disposable CI
-- until a separate Production migration plan is reviewed and approved.

begin;

alter table public.vehicles
  add column if not exists is_demo boolean not null default false,
  add column if not exists routing_vehicle_type text,
  add column if not exists height_cm numeric,
  add column if not exists width_cm numeric,
  add column if not exists length_cm numeric,
  add column if not exists axle_count integer,
  add column if not exists trailer_count integer not null default 0,
  add column if not exists weight_per_axle_kg numeric;

do $constraints$
begin
  if not exists (select 1 from pg_constraint where conname = 'vehicles_routing_vehicle_type_check' and conrelid = 'public.vehicles'::regclass) then
    alter table public.vehicles add constraint vehicles_routing_vehicle_type_check
      check (routing_vehicle_type is null or routing_vehicle_type in ('StraightTruck','Tractor'));
  end if;
  if not exists (select 1 from pg_constraint where conname = 'vehicles_height_cm_check' and conrelid = 'public.vehicles'::regclass) then
    alter table public.vehicles add constraint vehicles_height_cm_check
      check (height_cm is null or height_cm between 100 and 600);
  end if;
  if not exists (select 1 from pg_constraint where conname = 'vehicles_width_cm_check' and conrelid = 'public.vehicles'::regclass) then
    alter table public.vehicles add constraint vehicles_width_cm_check
      check (width_cm is null or width_cm between 100 and 350);
  end if;
  if not exists (select 1 from pg_constraint where conname = 'vehicles_length_cm_check' and conrelid = 'public.vehicles'::regclass) then
    alter table public.vehicles add constraint vehicles_length_cm_check
      check (length_cm is null or length_cm between 200 and 3000);
  end if;
  if not exists (select 1 from pg_constraint where conname = 'vehicles_axle_count_check' and conrelid = 'public.vehicles'::regclass) then
    alter table public.vehicles add constraint vehicles_axle_count_check
      check (axle_count is null or axle_count between 2 and 12);
  end if;
  if not exists (select 1 from pg_constraint where conname = 'vehicles_trailer_count_check' and conrelid = 'public.vehicles'::regclass) then
    alter table public.vehicles add constraint vehicles_trailer_count_check
      check (trailer_count between 0 and 3);
  end if;
  if not exists (select 1 from pg_constraint where conname = 'vehicles_weight_per_axle_kg_check' and conrelid = 'public.vehicles'::regclass) then
    alter table public.vehicles add constraint vehicles_weight_per_axle_kg_check
      check (weight_per_axle_kg is null or weight_per_axle_kg between 500 and 30000);
  end if;
  if not exists (select 1 from pg_constraint where conname = 'vehicles_routing_weight_relationship_check' and conrelid = 'public.vehicles'::regclass) then
    alter table public.vehicles add constraint vehicles_routing_weight_relationship_check
      check (
        (gross_weight_kg is null or gross_weight_kg between 1000 and 100000)
        and (empty_weight_kg is null or empty_weight_kg between 500 and 100000)
        and (gross_weight_kg is null or empty_weight_kg is null or empty_weight_kg <= gross_weight_kg)
      );
  end if;
end
$constraints$;

comment on column public.vehicles.is_demo is
  'Demo-only vehicle marker. Demo vehicles must never be eligible for real routing or registration approval.';
comment on column public.vehicles.routing_vehicle_type is
  'Routing provider vehicle class; null until explicitly configured and validated.';
comment on column public.vehicles.weight_per_axle_kg is
  'Registered axle-weight limit in kilograms; distinct from trip-specific measured axle load.';

commit;
