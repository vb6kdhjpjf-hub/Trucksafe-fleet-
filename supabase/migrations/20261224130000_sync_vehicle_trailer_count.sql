-- Keep the existing vehicle trailer_count field synchronized with first-class trailer assignments.
-- Changing the physical trailer combination intentionally invalidates the vehicle registration review.
begin;
create or replace function public.sync_vehicle_trailer_count()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
declare
  v_old_fleet uuid;
  v_old_vehicle uuid;
  v_new_fleet uuid;
  v_new_vehicle uuid;
begin
  if tg_op <> 'INSERT' then
    v_old_fleet := old.fleet_id;
    v_old_vehicle := old.assigned_vehicle_id;
  end if;
  if tg_op <> 'DELETE' then
    v_new_fleet := new.fleet_id;
    v_new_vehicle := new.assigned_vehicle_id;
  end if;

  if v_old_vehicle is not null then
    update public.vehicles v
       set trailer_count = (
         select count(*)::integer from public.trailers t
         where t.fleet_id=v_old_fleet and t.assigned_vehicle_id=v_old_vehicle
       )
     where v.fleet_id=v_old_fleet and v.id=v_old_vehicle;
  end if;

  if v_new_vehicle is not null and (v_new_fleet,v_new_vehicle) is distinct from (v_old_fleet,v_old_vehicle) then
    update public.vehicles v
       set trailer_count = (
         select count(*)::integer from public.trailers t
         where t.fleet_id=v_new_fleet and t.assigned_vehicle_id=v_new_vehicle
       )
     where v.fleet_id=v_new_fleet and v.id=v_new_vehicle;
  end if;

  if tg_op='DELETE' then return old; end if;
  return new;
end;
$$;
revoke all on function public.sync_vehicle_trailer_count() from public,anon,authenticated;
drop trigger if exists sync_vehicle_trailer_count_trigger on public.trailers;
create trigger sync_vehicle_trailer_count_trigger
after insert or update or delete on public.trailers
for each row execute function public.sync_vehicle_trailer_count();
commit;
