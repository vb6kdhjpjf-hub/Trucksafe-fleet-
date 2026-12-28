-- Trailer-count synchronization is needed only when the trailer's parent
-- vehicle changes. Compliance-date, note and trip-status updates must not
-- acquire a vehicle lock after taking a trailer lock.
begin;
drop trigger if exists sync_vehicle_trailer_count_trigger on public.trailers;
create trigger sync_vehicle_trailer_count_trigger
after insert or delete or update of fleet_id,assigned_vehicle_id
on public.trailers
for each row execute function public.sync_vehicle_trailer_count();
commit;
