-- Serialize append-only delivery-note adjustments on the parent note row.
-- Forward-only migration: do not edit the historical migration.
create or replace function public.add_delivery_note_adjustment(
 p_fleet_id uuid,p_delivery_note_id uuid,p_event_key uuid,p_adjustment_type text,p_reason text,p_payload jsonb
)
returns uuid language plpgsql security definer set search_path=''
as $function$
declare
 v_actor uuid:=auth.uid();
 v_id uuid;
 v_existing_matches boolean;
 v_locked_note uuid;
begin
 if v_actor is null then raise exception 'Authentication required'; end if;
 if not private.has_fleet_role(p_fleet_id,array['owner','fleet_manager']::text[]) then
  raise exception 'Only a fleet owner or manager may correct or cancel an issued delivery note';
 end if;
 if p_event_key is null or p_adjustment_type not in ('correction','cancellation')
  or p_reason is null or length(btrim(p_reason)) not between 3 and 1000
  or p_payload is null or jsonb_typeof(p_payload)<>'object' then
  raise exception 'Invalid delivery note adjustment';
 end if;

 -- Parent-row lock is the serialization point for all adjustments to this note.
 -- Validate fleet ownership in the locked lookup to avoid cross-fleet probing.
 select n.id into v_locked_note
 from public.delivery_notes n
 where n.id=p_delivery_note_id and n.fleet_id=p_fleet_id
 for update;
 if not found then raise exception 'Delivery note not found in this fleet'; end if;

 -- Check idempotency before terminal-state checks so a retry of the same
 -- accepted cancellation/correction returns its original result unchanged.
 select a.id,
  a.fleet_id=p_fleet_id and a.created_by=v_actor
  and a.adjustment_type=p_adjustment_type
  and a.reason=btrim(p_reason) and a.payload=p_payload
 into v_id,v_existing_matches
 from public.delivery_note_adjustments a
 where a.delivery_note_id=p_delivery_note_id and a.event_key=p_event_key;
 if v_id is not null then
  if not coalesce(v_existing_matches,false) then
   raise exception 'Adjustment idempotency key was already used with different data';
  end if;
  return v_id;
 end if;

 if exists(select 1 from public.delivery_note_adjustments a
   where a.delivery_note_id=p_delivery_note_id and a.adjustment_type='cancellation') then
  raise exception 'A cancelled delivery note cannot receive further adjustments';
 end if;

 insert into public.delivery_note_adjustments(fleet_id,delivery_note_id,event_key,adjustment_type,reason,payload,created_by)
 values(p_fleet_id,p_delivery_note_id,p_event_key,p_adjustment_type,btrim(p_reason),p_payload,v_actor)
 returning id into v_id;
 return v_id;
end;
$function$;
revoke all on function public.add_delivery_note_adjustment(uuid,uuid,uuid,text,text,jsonb) from public,anon;
grant execute on function public.add_delivery_note_adjustment(uuid,uuid,uuid,text,text,jsonb) to authenticated;
