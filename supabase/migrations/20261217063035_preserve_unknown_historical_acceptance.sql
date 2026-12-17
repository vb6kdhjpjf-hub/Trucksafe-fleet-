-- Preserve historical deliveries as unknown until explicit acceptance evidence is recorded.
begin;

alter table public.shipment_stop_lines
  alter column accepted_quantity drop default,
  alter column accepted_quantity drop not null;

update public.shipment_stop_lines
set accepted_quantity=null
where accepted_quantity=0;

alter table public.shipment_stop_lines
  drop constraint if exists shipment_stop_lines_accepted_quantity_check;

alter table public.shipment_stop_lines
  add constraint shipment_stop_lines_accepted_quantity_check
  check (
    accepted_quantity is null
    or (
      accepted_quantity >= 0
      and accepted_quantity <= delivered_quantity
      and accepted_quantity + returned_quantity <= delivered_quantity
    )
  );

commit;
