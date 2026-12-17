-- Fleet-scoped customer pricing, effective-dated price lists and immutable work-order price snapshots.
begin;
create table public.commercial_items (
 id uuid primary key default gen_random_uuid(), fleet_id uuid not null references public.fleets(id) on delete restrict,
 item_code text not null check(length(btrim(item_code)) between 1 and 120),
 description text not null check(length(btrim(description)) between 1 and 300),
 unit text not null check(unit in ('pallet','carton','package','piece','roll','bundle','container','kg','tonne')),
 status text not null default 'active' check(status in ('active','archived')),
 created_by uuid not null references auth.users(id) on delete restrict, created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(), constraint commercial_items_fleet_id_id_key unique(fleet_id,id)
);
create unique index commercial_items_fleet_code_ci_key on public.commercial_items(fleet_id,lower(item_code));
create index commercial_items_fleet_status_description_idx on public.commercial_items(fleet_id,status,description);

create table public.price_lists (
 id uuid primary key default gen_random_uuid(), fleet_id uuid not null references public.fleets(id) on delete restrict,
 name text not null check(length(btrim(name)) between 1 and 160),
 list_kind text not null check(list_kind in ('base','customer')), customer_id uuid,
 currency char(3) not null default 'ILS' check(currency ~ '^[A-Z]{3}$'),
 is_default boolean not null default false, status text not null default 'draft' check(status in ('draft','active','archived')),
 created_by uuid not null references auth.users(id) on delete restrict, created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(), constraint price_lists_fleet_id_id_key unique(fleet_id,id),
 constraint price_lists_customer_same_fleet_fkey foreign key(fleet_id,customer_id) references public.customers(fleet_id,id) on delete restrict,
 constraint price_lists_kind_customer_check check((list_kind='base' and customer_id is null) or (list_kind='customer' and customer_id is not null and is_default=false))
);
create unique index price_lists_one_active_default_base_key on public.price_lists(fleet_id) where list_kind='base' and is_default and status='active';
create unique index price_lists_customer_name_ci_key on public.price_lists(fleet_id,customer_id,lower(name)) where customer_id is not null;
create index price_lists_fleet_status_idx on public.price_lists(fleet_id,status,list_kind);

create table public.price_list_items (
 id uuid primary key default gen_random_uuid(), fleet_id uuid not null, price_list_id uuid not null, commercial_item_id uuid not null,
 unit_price numeric(14,4) not null check(unit_price>=0), vat_rate_bps integer not null default 1800 check(vat_rate_bps between 0 and 3000),
 price_includes_vat boolean not null default false, status text not null default 'active' check(status in ('active','retired')),
 valid_from timestamptz not null default now(), valid_to timestamptz,
 created_by uuid not null references auth.users(id) on delete restrict, created_at timestamptz not null default now(),
 constraint price_list_items_fleet_id_id_key unique(fleet_id,id),
 constraint price_list_items_list_same_fleet_fkey foreign key(fleet_id,price_list_id) references public.price_lists(fleet_id,id) on delete restrict,
 constraint price_list_items_item_same_fleet_fkey foreign key(fleet_id,commercial_item_id) references public.commercial_items(fleet_id,id) on delete restrict,
 constraint price_list_items_validity_check check((status='active' and valid_to is null) or (status='retired' and valid_to is not null and valid_to>=valid_from))
);
create unique index price_list_items_one_current_price_key on public.price_list_items(fleet_id,price_list_id,commercial_item_id) where status='active';
create index price_list_items_item_current_idx on public.price_list_items(fleet_id,commercial_item_id,price_list_id) where status='active';

alter table public.customers add column default_price_list_id uuid;
alter table public.customers add constraint customers_default_price_list_same_fleet_fkey
 foreign key(fleet_id,default_price_list_id) references public.price_lists(fleet_id,id) on delete restrict;
create index customers_default_price_list_idx on public.customers(fleet_id,default_price_list_id) where default_price_list_id is not null;

alter table public.work_order_lines
 add column commercial_item_id uuid, add column price_list_id uuid, add column unit_price numeric(14,4), add column currency char(3),
 add column vat_rate_bps integer, add column price_includes_vat boolean,
 add column price_source text not null default 'unpriced' check(price_source in ('customer_list','base_list','manual_override','unpriced')),
 add column pricing_status text not null default 'unpriced' check(pricing_status in ('unpriced','priced','approved_override')),
 add column pricing_reason text, add column price_approved_by uuid references auth.users(id) on delete restrict,
 add column price_approved_at timestamptz, add column priced_by uuid references auth.users(id) on delete restrict, add column priced_at timestamptz,
 add column line_net_total numeric(18,2) generated always as(case when unit_price is null then null when coalesce(price_includes_vat,false) and coalesce(vat_rate_bps,0)>0 then round((ordered_quantity*unit_price)/(1+(vat_rate_bps::numeric/10000)),2) else round(ordered_quantity*unit_price,2) end) stored,
 add column line_vat_amount numeric(18,2) generated always as(case when unit_price is null then null when coalesce(price_includes_vat,false) then round(ordered_quantity*unit_price,2)-round((ordered_quantity*unit_price)/(1+(coalesce(vat_rate_bps,0)::numeric/10000)),2) else round(ordered_quantity*unit_price*(coalesce(vat_rate_bps,0)::numeric/10000),2) end) stored,
 add column line_gross_total numeric(18,2) generated always as(case when unit_price is null then null when coalesce(price_includes_vat,false) then round(ordered_quantity*unit_price,2) else round(ordered_quantity*unit_price,2)+round(ordered_quantity*unit_price*(coalesce(vat_rate_bps,0)::numeric/10000),2) end) stored,
 add constraint work_order_lines_commercial_item_same_fleet_fkey foreign key(fleet_id,commercial_item_id) references public.commercial_items(fleet_id,id) on delete restrict,
 add constraint work_order_lines_price_list_same_fleet_fkey foreign key(fleet_id,price_list_id) references public.price_lists(fleet_id,id) on delete restrict,
 add constraint work_order_lines_price_approval_metadata_check check((pricing_status='approved_override' and price_source='manual_override' and price_approved_by is not null and price_approved_at is not null and pricing_reason is not null and length(btrim(pricing_reason)) between 8 and 500) or (pricing_status<>'approved_override' and price_approved_by is null and price_approved_at is null)),
 add constraint work_order_lines_pricing_consistency_check check((pricing_status='unpriced' and price_source='unpriced' and unit_price is null) or (pricing_status='priced' and price_source in ('customer_list','base_list') and unit_price is not null and currency is not null and vat_rate_bps is not null and price_includes_vat is not null and priced_at is not null) or (pricing_status='approved_override' and unit_price is not null and currency is not null and vat_rate_bps is not null and price_includes_vat is not null)),
 add constraint work_order_lines_vat_rate_check check(vat_rate_bps is null or vat_rate_bps between 0 and 3000),
 add constraint work_order_lines_currency_check check(currency is null or currency ~ '^[A-Z]{3}$');
create index work_order_lines_pricing_status_idx on public.work_order_lines(fleet_id,pricing_status,work_order_id);

create table public.price_list_audit_events (
 id bigint generated always as identity primary key, fleet_id uuid not null, price_list_id uuid not null,
 actor_id uuid not null references auth.users(id) on delete restrict,
 event_type text not null check(event_type in ('price_list_created','price_list_activated','price_list_item_created','price_list_item_replaced','customer_price_list_assigned')),
 reason text check(reason is null or length(btrim(reason)) between 8 and 500),
 details jsonb not null default '{}'::jsonb check(jsonb_typeof(details)='object'), created_at timestamptz not null default now(),
 constraint price_list_audit_list_same_fleet_fkey foreign key(fleet_id,price_list_id) references public.price_lists(fleet_id,id) on delete restrict
);
create index price_list_audit_list_created_idx on public.price_list_audit_events(fleet_id,price_list_id,created_at desc);
create or replace function private.reject_price_list_audit_mutation() returns trigger language plpgsql set search_path=''
as $function$ begin raise exception 'Price-list audit events are immutable'; end; $function$;
revoke all on function private.reject_price_list_audit_mutation() from public,anon,authenticated;
create trigger price_list_audit_events_immutable before update or delete on public.price_list_audit_events for each row execute function private.reject_price_list_audit_mutation();

alter table public.commercial_items enable row level security; alter table public.commercial_items force row level security;
alter table public.price_lists enable row level security; alter table public.price_lists force row level security;
alter table public.price_list_items enable row level security; alter table public.price_list_items force row level security;
alter table public.price_list_audit_events enable row level security; alter table public.price_list_audit_events force row level security;
create policy commercial_items_select_roles on public.commercial_items for select to authenticated using(private.has_fleet_role(fleet_id,array['owner','fleet_manager','dispatcher']::text[]));
create policy price_lists_select_roles on public.price_lists for select to authenticated using(private.has_fleet_role(fleet_id,array['owner','fleet_manager','dispatcher']::text[]));
create policy price_list_items_select_roles on public.price_list_items for select to authenticated using(private.has_fleet_role(fleet_id,array['owner','fleet_manager','dispatcher']::text[]));
create policy price_list_audit_select_managers on public.price_list_audit_events for select to authenticated using(private.has_fleet_role(fleet_id,array['owner','fleet_manager']::text[]));
revoke all on public.commercial_items,public.price_lists,public.price_list_items,public.price_list_audit_events from public,anon,authenticated;
grant select on public.commercial_items,public.price_lists,public.price_list_items to authenticated;
grant select on public.price_list_audit_events to authenticated;

alter table public.work_order_audit_events drop constraint work_order_audit_events_event_type_check;
alter table public.work_order_audit_events add constraint work_order_audit_events_event_type_check check(event_type=any(array[
 'work_order_created','work_order_confirmed','work_order_cancelled','shipment_line_allocated','shipment_line_allocation_released',
 'work_order_line_priced','work_order_price_override_approved']::text[]));

create or replace function public.create_commercial_item(p_fleet_id uuid,p_item_code text,p_description text,p_unit text)
returns uuid language plpgsql security definer set search_path=''
as $function$
declare v_actor uuid:=auth.uid(); v_id uuid;
begin
 if v_actor is null then raise exception 'Authentication required'; end if;
 if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager']::text[]) then raise exception 'Only fleet owners and fleet managers can create catalog items'; end if;
 if p_item_code is null or length(btrim(p_item_code)) not between 1 and 120 or p_description is null or length(btrim(p_description)) not between 1 and 300 or p_unit not in ('pallet','carton','package','piece','roll','bundle','container','kg','tonne') then raise exception 'Catalog item code, description or unit is invalid'; end if;
 insert into public.commercial_items(fleet_id,item_code,description,unit,created_by) values(p_fleet_id,btrim(p_item_code),btrim(p_description),p_unit,v_actor) returning id into v_id;
 return v_id;
end; $function$;

create or replace function public.create_price_list(p_fleet_id uuid,p_name text,p_list_kind text,p_customer_id uuid default null,p_currency text default 'ILS',p_is_default boolean default false)
returns uuid language plpgsql security definer set search_path=''
as $function$
declare v_actor uuid:=auth.uid(); v_id uuid;
begin
 if v_actor is null then raise exception 'Authentication required'; end if;
 if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager']::text[]) then raise exception 'Only fleet owners and fleet managers can manage price lists'; end if;
 if p_name is null or length(btrim(p_name)) not between 1 and 160 or p_list_kind not in ('base','customer') or p_currency !~ '^[A-Z]{3}$' or (p_list_kind='base' and p_customer_id is not null) or (p_list_kind='customer' and (p_customer_id is null or p_is_default)) then raise exception 'Price-list details are invalid'; end if;
 if p_customer_id is not null and not exists(select 1 from public.customers c where c.fleet_id=p_fleet_id and c.id=p_customer_id and c.status='active') then raise exception 'Customer is not active in this fleet'; end if;
 insert into public.price_lists(fleet_id,name,list_kind,customer_id,currency,is_default,status,created_by) values(p_fleet_id,btrim(p_name),p_list_kind,p_customer_id,p_currency,p_is_default,'draft',v_actor) returning id into v_id;
 insert into public.price_list_audit_events(fleet_id,price_list_id,actor_id,event_type,details) values(p_fleet_id,v_id,v_actor,'price_list_created',jsonb_build_object('name',btrim(p_name),'list_kind',p_list_kind,'customer_id',p_customer_id,'currency',p_currency));
 return v_id;
end; $function$;

create or replace function public.activate_price_list(p_fleet_id uuid,p_price_list_id uuid)
returns void language plpgsql security definer set search_path=''
as $function$
declare v_actor uuid:=auth.uid(); v_list public.price_lists%rowtype; v_previous uuid[];
begin
 if v_actor is null then raise exception 'Authentication required'; end if;
 if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager']::text[]) then raise exception 'Only fleet owners and fleet managers can activate price lists'; end if;
 select * into v_list from public.price_lists where fleet_id=p_fleet_id and id=p_price_list_id for update;
 if not found or v_list.status='archived' then raise exception 'Price list is unavailable'; end if;
 if not exists(select 1 from public.price_list_items i where i.fleet_id=p_fleet_id and i.price_list_id=p_price_list_id and i.status='active') then raise exception 'A price list must contain at least one active item before activation'; end if;
 if v_list.list_kind='base' and v_list.is_default then
  select array_agg(id) into v_previous from public.price_lists where fleet_id=p_fleet_id and list_kind='base' and is_default and status='active' and id<>p_price_list_id;
  update public.price_lists set is_default=false,updated_at=now() where fleet_id=p_fleet_id and list_kind='base' and is_default and status='active' and id<>p_price_list_id;
 end if;
 update public.price_lists set status='active',updated_at=now() where fleet_id=p_fleet_id and id=p_price_list_id;
 insert into public.price_list_audit_events(fleet_id,price_list_id,actor_id,event_type,details) values(p_fleet_id,p_price_list_id,v_actor,'price_list_activated',jsonb_build_object('previous_default_price_list_ids',coalesce(to_jsonb(v_previous),'[]'::jsonb)));
end; $function$;

create or replace function public.set_price_list_item(p_fleet_id uuid,p_price_list_id uuid,p_commercial_item_id uuid,p_unit_price numeric,p_vat_rate_bps integer default 1800,p_price_includes_vat boolean default false)
returns uuid language plpgsql security definer set search_path=''
as $function$
declare v_actor uuid:=auth.uid(); v_list public.price_lists%rowtype; v_item public.commercial_items%rowtype; v_previous_id uuid; v_new_id uuid;
begin
 if v_actor is null then raise exception 'Authentication required'; end if;
 if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager']::text[]) then raise exception 'Only fleet owners and fleet managers can edit list prices'; end if;
 if p_unit_price is null or p_unit_price<0 or p_unit_price<>round(p_unit_price,4) or p_vat_rate_bps not between 0 and 3000 then raise exception 'Price or VAT rate is invalid'; end if;
 select * into v_list from public.price_lists where fleet_id=p_fleet_id and id=p_price_list_id for update;
 if not found or v_list.status='archived' then raise exception 'Price list is unavailable'; end if;
 select * into v_item from public.commercial_items where fleet_id=p_fleet_id and id=p_commercial_item_id and status='active' for update;
 if not found then raise exception 'Active catalog item was not found'; end if;
 select id into v_previous_id from public.price_list_items where fleet_id=p_fleet_id and price_list_id=p_price_list_id and commercial_item_id=p_commercial_item_id and status='active' for update;
 if v_previous_id is not null then update public.price_list_items set status='retired',valid_to=greatest(now(),valid_from) where fleet_id=p_fleet_id and id=v_previous_id and status='active'; end if;
 insert into public.price_list_items(fleet_id,price_list_id,commercial_item_id,unit_price,vat_rate_bps,price_includes_vat,created_by) values(p_fleet_id,p_price_list_id,p_commercial_item_id,p_unit_price,p_vat_rate_bps,p_price_includes_vat,v_actor) returning id into v_new_id;
 insert into public.price_list_audit_events(fleet_id,price_list_id,actor_id,event_type,details) values(p_fleet_id,p_price_list_id,v_actor,case when v_previous_id is null then 'price_list_item_created' else 'price_list_item_replaced' end,jsonb_build_object('commercial_item_id',p_commercial_item_id,'new_price_list_item_id',v_new_id,'previous_price_list_item_id',v_previous_id,'unit_price',p_unit_price,'vat_rate_bps',p_vat_rate_bps,'price_includes_vat',p_price_includes_vat));
 return v_new_id;
end; $function$;

create or replace function public.assign_customer_price_list(p_fleet_id uuid,p_customer_id uuid,p_price_list_id uuid)
returns void language plpgsql security definer set search_path=''
as $function$
declare v_actor uuid:=auth.uid(); v_old_id uuid;
begin
 if v_actor is null then raise exception 'Authentication required'; end if;
 if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager']::text[]) then raise exception 'Only fleet owners and fleet managers can assign customer price lists'; end if;
 perform 1 from public.customers where fleet_id=p_fleet_id and id=p_customer_id and status='active' for update;
 if not found then raise exception 'Active customer was not found'; end if;
 if p_price_list_id is not null and not exists(select 1 from public.price_lists p where p.fleet_id=p_fleet_id and p.id=p_price_list_id and p.list_kind='customer' and p.customer_id=p_customer_id and p.status='active') then raise exception 'An active customer-specific price list for this customer is required'; end if;
 select default_price_list_id into v_old_id from public.customers where fleet_id=p_fleet_id and id=p_customer_id;
 update public.customers set default_price_list_id=p_price_list_id,updated_at=now() where fleet_id=p_fleet_id and id=p_customer_id;
 if p_price_list_id is not null then
  insert into public.price_list_audit_events(fleet_id,price_list_id,actor_id,event_type,details) values(p_fleet_id,p_price_list_id,v_actor,'customer_price_list_assigned',jsonb_build_object('customer_id',p_customer_id,'previous_price_list_id',v_old_id));
 elsif v_old_id is not null then
  insert into public.price_list_audit_events(fleet_id,price_list_id,actor_id,event_type,details) values(p_fleet_id,v_old_id,v_actor,'customer_price_list_assigned',jsonb_build_object('customer_id',p_customer_id,'previous_price_list_id',v_old_id,'new_price_list_id',null));
 end if;
end; $function$;

create or replace function private.snapshot_work_order_line_price()
returns trigger language plpgsql set search_path=''
as $function$
declare v_customer_id uuid; v_customer_list_id uuid; v_base_list_id uuid; v_item public.commercial_items%rowtype; v_price record;
begin
 if new.item_code is null then return new; end if;
 select * into v_item from public.commercial_items where fleet_id=new.fleet_id and lower(item_code)=lower(new.item_code) and status='active';
 if not found then return new; end if;
 new.commercial_item_id:=v_item.id;
 if v_item.unit is distinct from new.unit then return new; end if;
 select customer_id into v_customer_id from public.work_orders where fleet_id=new.fleet_id and id=new.work_order_id;
 select default_price_list_id into v_customer_list_id from public.customers where fleet_id=new.fleet_id and id=v_customer_id;
 if v_customer_list_id is not null then
  select p.id,p.currency,i.unit_price,i.vat_rate_bps,i.price_includes_vat into v_price from public.price_lists p join public.price_list_items i on i.fleet_id=p.fleet_id and i.price_list_id=p.id
  where p.fleet_id=new.fleet_id and p.id=v_customer_list_id and p.status='active' and i.commercial_item_id=v_item.id and i.status='active' and i.valid_from<=now() and (i.valid_to is null or i.valid_to>now());
 end if;
 if v_price.id is not null then
  new.price_list_id:=v_price.id; new.unit_price:=v_price.unit_price; new.currency:=v_price.currency; new.vat_rate_bps:=v_price.vat_rate_bps; new.price_includes_vat:=v_price.price_includes_vat;
  new.price_source:='customer_list'; new.pricing_status:='priced'; new.priced_at:=now(); new.priced_by:=auth.uid(); return new;
 end if;
 select p.id into v_base_list_id from public.price_lists p where p.fleet_id=new.fleet_id and p.list_kind='base' and p.is_default and p.status='active' order by p.created_at desc limit 1;
 if v_base_list_id is not null then
  select p.id,p.currency,i.unit_price,i.vat_rate_bps,i.price_includes_vat into v_price from public.price_lists p join public.price_list_items i on i.fleet_id=p.fleet_id and i.price_list_id=p.id
  where p.fleet_id=new.fleet_id and p.id=v_base_list_id and i.commercial_item_id=v_item.id and i.status='active' and i.valid_from<=now() and (i.valid_to is null or i.valid_to>now());
  if v_price.id is not null then
   new.price_list_id:=v_price.id; new.unit_price:=v_price.unit_price; new.currency:=v_price.currency; new.vat_rate_bps:=v_price.vat_rate_bps; new.price_includes_vat:=v_price.price_includes_vat;
   new.price_source:='base_list'; new.pricing_status:='priced'; new.priced_at:=now(); new.priced_by:=auth.uid();
  end if;
 end if;
 return new;
end; $function$;
revoke all on function private.snapshot_work_order_line_price() from public,anon,authenticated;
create trigger work_order_line_price_snapshot_before_insert before insert on public.work_order_lines for each row execute function private.snapshot_work_order_line_price();

create or replace function private.guard_work_order_line_price_changes()
returns trigger language plpgsql set search_path=''
as $function$
declare v_status text;
begin
 if row(new.commercial_item_id,new.price_list_id,new.unit_price,new.currency,new.vat_rate_bps,new.price_includes_vat,new.price_source,new.pricing_status,new.pricing_reason,new.price_approved_by,new.price_approved_at,new.priced_by,new.priced_at)
 is distinct from row(old.commercial_item_id,old.price_list_id,old.unit_price,old.currency,old.vat_rate_bps,old.price_includes_vat,old.price_source,old.pricing_status,old.pricing_reason,old.price_approved_by,old.price_approved_at,old.priced_by,old.priced_at) then
  select status into v_status from public.work_orders where fleet_id=old.fleet_id and id=old.work_order_id;
  if v_status is distinct from 'draft' then raise exception 'Pricing snapshots are immutable after a work order is confirmed'; end if;
 end if;
 return new;
end; $function$;
revoke all on function private.guard_work_order_line_price_changes() from public,anon,authenticated;
create trigger work_order_line_price_immutable_after_confirmation before update on public.work_order_lines for each row execute function private.guard_work_order_line_price_changes();

create or replace function public.apply_work_order_line_price_override(p_fleet_id uuid,p_work_order_id uuid,p_work_order_line_id uuid,p_unit_price numeric,p_vat_rate_bps integer,p_price_includes_vat boolean,p_reason text)
returns void language plpgsql security definer set search_path=''
as $function$
declare v_actor uuid:=auth.uid(); v_line public.work_order_lines%rowtype;
begin
 if v_actor is null then raise exception 'Authentication required'; end if;
 if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager']::text[]) then raise exception 'Only fleet owners and fleet managers can approve price overrides'; end if;
 if p_unit_price is null or p_unit_price<0 or p_unit_price<>round(p_unit_price,4) or p_vat_rate_bps not between 0 and 3000 or p_reason is null or length(btrim(p_reason)) not between 8 and 500 then raise exception 'Override price, VAT rate or approval reason is invalid'; end if;
 select * into v_line from public.work_order_lines where fleet_id=p_fleet_id and work_order_id=p_work_order_id and id=p_work_order_line_id for update;
 if not found then raise exception 'Work-order line was not found'; end if;
 if not exists(select 1 from public.work_orders where fleet_id=p_fleet_id and id=p_work_order_id and status='draft') then raise exception 'Price overrides are allowed only while the work order is a draft'; end if;
 update public.work_order_lines set unit_price=p_unit_price,currency=coalesce(v_line.currency,'ILS'),vat_rate_bps=p_vat_rate_bps,price_includes_vat=p_price_includes_vat,price_source='manual_override',pricing_status='approved_override',pricing_reason=btrim(p_reason),price_approved_by=v_actor,price_approved_at=now(),priced_by=v_actor,priced_at=now()
 where fleet_id=p_fleet_id and work_order_id=p_work_order_id and id=p_work_order_line_id;
 insert into public.work_order_audit_events(fleet_id,work_order_id,event_type,actor_id,reason,details) values(p_fleet_id,p_work_order_id,'work_order_price_override_approved',v_actor,btrim(p_reason),jsonb_build_object('work_order_line_id',p_work_order_line_id,'previous_unit_price',v_line.unit_price,'new_unit_price',p_unit_price,'previous_price_source',v_line.price_source,'vat_rate_bps',p_vat_rate_bps,'price_includes_vat',p_price_includes_vat));
end; $function$;

create or replace function public.refresh_work_order_line_price_from_list(p_fleet_id uuid,p_work_order_id uuid,p_work_order_line_id uuid)
returns void language plpgsql security definer set search_path=''
as $function$
declare v_actor uuid:=auth.uid(); v_line public.work_order_lines%rowtype; v_old_price numeric; v_old_source text;
begin
 if v_actor is null then raise exception 'Authentication required'; end if;
 if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager','dispatcher']::text[]) then raise exception 'Not authorized to refresh work-order prices'; end if;
 select * into v_line from public.work_order_lines where fleet_id=p_fleet_id and work_order_id=p_work_order_id and id=p_work_order_line_id for update;
 if not found then raise exception 'Work-order line was not found'; end if;
 if not exists(select 1 from public.work_orders where fleet_id=p_fleet_id and id=p_work_order_id and status='draft') then raise exception 'Prices can only be refreshed while a work order is a draft'; end if;
 v_old_price:=v_line.unit_price; v_old_source:=v_line.price_source;
 update public.work_order_lines set commercial_item_id=null,price_list_id=null,unit_price=null,currency=null,vat_rate_bps=null,price_includes_vat=null,price_source='unpriced',pricing_status='unpriced',pricing_reason=null,price_approved_by=null,price_approved_at=null,priced_by=null,priced_at=null where fleet_id=p_fleet_id and id=p_work_order_line_id;
 update public.work_order_lines w set commercial_item_id=ci.id from public.commercial_items ci where w.fleet_id=p_fleet_id and w.id=p_work_order_line_id and ci.fleet_id=p_fleet_id and lower(ci.item_code)=lower(w.item_code) and ci.status='active' and ci.unit=w.unit;
 update public.work_order_lines w set price_list_id=resolved.price_list_id,unit_price=resolved.unit_price,currency=resolved.currency,vat_rate_bps=resolved.vat_rate_bps,price_includes_vat=resolved.price_includes_vat,price_source=resolved.price_source,pricing_status='priced',priced_by=v_actor,priced_at=now()
 from (
  select p.id as price_list_id,p.currency,pli.unit_price,pli.vat_rate_bps,pli.price_includes_vat,case when p.list_kind='customer' then 'customer_list' else 'base_list' end as price_source
  from public.work_orders wo join public.customers c on c.fleet_id=wo.fleet_id and c.id=wo.customer_id
  join public.work_order_lines wl on wl.fleet_id=wo.fleet_id and wl.work_order_id=wo.id and wl.id=p_work_order_line_id and wl.commercial_item_id is not null
  join lateral (select c.default_price_list_id as id,0 as priority where c.default_price_list_id is not null union all select pl.id,1 as priority from public.price_lists pl where pl.fleet_id=wo.fleet_id and pl.list_kind='base' and pl.is_default and pl.status='active') choice on true
  join public.price_lists p on p.fleet_id=wo.fleet_id and p.id=choice.id and p.status='active'
  join public.price_list_items pli on pli.fleet_id=p.fleet_id and pli.price_list_id=p.id and pli.commercial_item_id=wl.commercial_item_id and pli.status='active' and pli.valid_from<=now() and (pli.valid_to is null or pli.valid_to>now())
  where wo.fleet_id=p_fleet_id and wo.id=p_work_order_id and wl.unit=(select ci.unit from public.commercial_items ci where ci.fleet_id=wl.fleet_id and ci.id=wl.commercial_item_id)
  order by choice.priority limit 1
 ) resolved where w.fleet_id=p_fleet_id and w.id=p_work_order_line_id;
 insert into public.work_order_audit_events(fleet_id,work_order_id,event_type,actor_id,details) values(p_fleet_id,p_work_order_id,'work_order_line_priced',v_actor,jsonb_build_object('work_order_line_id',p_work_order_line_id,'previous_unit_price',v_old_price,'previous_price_source',v_old_source,'new_unit_price',(select unit_price from public.work_order_lines where fleet_id=p_fleet_id and id=p_work_order_line_id),'new_price_source',(select price_source from public.work_order_lines where fleet_id=p_fleet_id and id=p_work_order_line_id)));
end; $function$;

create or replace function private.audit_work_order_line_price_snapshot()
returns trigger language plpgsql set search_path=''
as $function$
begin
 if new.pricing_status='priced' and coalesce(auth.uid(),new.priced_by) is not null then
  insert into public.work_order_audit_events(fleet_id,work_order_id,event_type,actor_id,details) values(new.fleet_id,new.work_order_id,'work_order_line_priced',coalesce(auth.uid(),new.priced_by),jsonb_build_object('work_order_line_id',new.id,'price_list_id',new.price_list_id,'unit_price',new.unit_price,'currency',new.currency,'vat_rate_bps',new.vat_rate_bps,'price_includes_vat',new.price_includes_vat,'price_source',new.price_source));
 end if;
 return new;
end; $function$;
revoke all on function private.audit_work_order_line_price_snapshot() from public,anon,authenticated;
create trigger work_order_line_price_snapshot_audit after insert on public.work_order_lines for each row execute function private.audit_work_order_line_price_snapshot();

revoke all on function public.create_commercial_item(uuid,text,text,text) from public,anon;
revoke all on function public.create_price_list(uuid,text,text,uuid,text,boolean) from public,anon;
revoke all on function public.activate_price_list(uuid,uuid) from public,anon;
revoke all on function public.set_price_list_item(uuid,uuid,uuid,numeric,integer,boolean) from public,anon;
revoke all on function public.assign_customer_price_list(uuid,uuid,uuid) from public,anon;
revoke all on function public.apply_work_order_line_price_override(uuid,uuid,uuid,numeric,integer,boolean,text) from public,anon;
revoke all on function public.refresh_work_order_line_price_from_list(uuid,uuid,uuid) from public,anon;
grant execute on function public.create_commercial_item(uuid,text,text,text) to authenticated;
grant execute on function public.create_price_list(uuid,text,text,uuid,text,boolean) to authenticated;
grant execute on function public.activate_price_list(uuid,uuid) to authenticated;
grant execute on function public.set_price_list_item(uuid,uuid,uuid,numeric,integer,boolean) to authenticated;
grant execute on function public.assign_customer_price_list(uuid,uuid,uuid) to authenticated;
grant execute on function public.apply_work_order_line_price_override(uuid,uuid,uuid,numeric,integer,boolean,text) to authenticated;
grant execute on function public.refresh_work_order_line_price_from_list(uuid,uuid,uuid) to authenticated;
comment on table public.commercial_items is 'Fleet-scoped commercial item/service catalog; writes restricted to owner and fleet manager RPCs.';
comment on table public.price_lists is 'Fleet-scoped base or customer-specific price lists. Customer list takes precedence over base list.';
comment on table public.price_list_items is 'Effective-dated price entries. Replacements retire previous rows to preserve history.';
comment on table public.price_list_audit_events is 'Immutable audit trail for price-list and customer assignment changes.';
comment on column public.work_order_lines.unit_price is 'Immutable approved unit-price snapshot for this work-order line.';
comment on column public.work_order_lines.line_net_total is 'Generated line net amount after VAT treatment, rounded to two decimals.';
comment on column public.work_order_lines.line_gross_total is 'Generated line gross amount including VAT, rounded to two decimals.';
commit;