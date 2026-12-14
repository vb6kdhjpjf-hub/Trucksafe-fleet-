-- Keyed create RPCs are user-session entry points; service_role retains only
-- the trusted legacy server-side entry points.
revoke execute on function public.create_shipment(uuid,text,text,text,timestamptz,uuid,uuid,text,jsonb,jsonb,uuid)
  from service_role;
revoke execute on function public.create_daily_work_plan(uuid,date,uuid,uuid,bigint,bigint,bigint,bigint,bigint,timestamptz,text,text,jsonb,uuid)
  from service_role;
