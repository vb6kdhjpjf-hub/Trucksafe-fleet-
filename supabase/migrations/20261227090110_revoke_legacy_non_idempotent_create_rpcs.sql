-- Remove direct access to non-idempotent legacy create overloads.
-- Current clients use the idempotent overloads; SECURITY DEFINER owners can still
-- call these legacy functions internally if a future migration needs them.
begin;

revoke all on function public.create_daily_work_plan(uuid,date,uuid,uuid,bigint,bigint,bigint,bigint,bigint,timestamptz,text,text,jsonb) from public,anon,authenticated;
revoke all on function public.create_shipment(uuid,text,text,text,timestamptz,uuid,uuid,text,jsonb,jsonb) from public,anon,authenticated;
revoke all on function public.create_direct_trip_cost_entry(uuid,uuid,uuid,text,numeric,text,text) from public,anon,authenticated;
revoke all on function public.create_trip_cost_entry(uuid,uuid,text,numeric,text) from public,anon,authenticated;
revoke all on function public.create_customer(uuid,text,text,text,text,text,text,text) from public,anon,authenticated;
revoke all on function public.create_customer_site(uuid,uuid,text,text,text,text,text,text,text) from public,anon,authenticated;

commit;
