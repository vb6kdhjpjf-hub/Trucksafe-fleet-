import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";

const master = readFileSync(new URL("../../supabase/migrations/20261217050801_add_commercial_customer_master.sql", import.meta.url), "utf8");
const extension = readFileSync(new URL("../../supabase/migrations/20261217050810_add_shipment_customer_idempotency.sql", import.meta.url), "utf8");
const writeIdempotency = readFileSync(new URL("../../supabase/migrations/20261227090101_customer_write_idempotency.sql", import.meta.url), "utf8");

test("commercial customer master reuses tenant-safe customer, site, ERP-reference and audit tables", () => {
  for (const table of ["customers","customer_sites","customer_external_refs","customer_audit_events"]) {
    assert.match(master, new RegExp("alter table public\\." + table + " enable row level security", "i"), table + " RLS enabled");
    assert.match(master, new RegExp("alter table public\\." + table + " force row level security", "i"), table + " RLS forced");
  }
  assert.match(master, /foreign key \(fleet_id,customer_id\) references public\.customers\(fleet_id,id\)/i);
  assert.match(master, /customer_audit_events_immutable/);
  assert.match(master, /reject_customer_audit_mutation/);
  assert.match(master, /revoke all on public\.customers,public\.customer_sites,public\.customer_external_refs,public\.customer_audit_events from public,anon,authenticated/i);
  assert.match(master, /grant select on public\.customers,public\.customer_sites to authenticated/i);
  assert.doesNotMatch(master, /grant (?:insert|update|delete|all)[\s\S]*?to authenticated/i);
});

test("existing customer creation RPCs are tenant-role checked security-definer functions", () => {
  for (const name of ["create_customer","create_customer_site","link_shipment_customer"]) {
    const start = master.toLowerCase().indexOf("create or replace function public." + name);
    const end = master.indexOf("$function$;", start);
    assert.ok(start >= 0 && end > start, name + " function exists");
    const definition = master.slice(start,end);
    assert.match(definition,/security definer/i);
    assert.match(definition,/set search_path = ''/i);
    assert.match(definition,/auth\.uid\(\)/i);
    assert.match(definition,/private\.has_fleet_role/i);
  }
});

test("shipment customer idempotency extension does not duplicate existing customer tables", () => {
  assert.doesNotMatch(extension,/create table public\.customers/i);
  assert.doesNotMatch(extension,/create table public\.customer_sites/i);
  assert.match(extension,/create table public\.shipment_customer_request_bindings/i);
  assert.match(extension,/alter table public\.shipment_customer_request_bindings enable row level security/i);
  assert.match(extension,/alter table public\.shipment_customer_request_bindings force row level security/i);
  assert.match(extension,/revoke all on public\.shipment_customer_request_bindings from public,anon,authenticated/i);
  assert.doesNotMatch(extension,/grant (?:select|insert|update|delete|all)[\s\S]*?shipment_customer_request_bindings[\s\S]*?to authenticated/i);
});

test("customer corrections are role-checked and append-only audit events remain immutable", () => {
  assert.match(extension,/customer_updated/);
  assert.match(extension,/customer_archived/);
  assert.match(extension,/site_updated/);
  assert.match(extension,/site_archived/);
  assert.match(extension,/customer_audit_events_event_type_check/);
  for (const name of ["update_customer","archive_customer","update_customer_site","archive_customer_site"]) {
    const start = extension.toLowerCase().indexOf("create or replace function public." + name);
    const end = extension.indexOf("$function$;", start);
    assert.ok(start >= 0 && end > start, name + " function exists");
    const definition = extension.slice(start,end);
    assert.match(definition,/security definer/i);
    assert.match(definition,/set search_path = ''/i);
    assert.match(definition,/auth\.uid\(\)/i);
    assert.match(definition,/private\.has_fleet_role/i);
    assert.match(definition,/customer_audit_events/i);
  }
});

test("new shipment creation binds customer identity to the existing shipment idempotency contract", () => {
  const start = extension.toLowerCase().indexOf("create or replace function public.create_shipment_for_customer");
  const end = extension.indexOf("$function$;",start);
  const definition = extension.slice(start,end);
  assert.ok(start >= 0 && end > start);
  assert.match(definition,/security definer/i);
  assert.match(definition,/set search_path = ''/i);
  assert.match(definition,/private\.has_fleet_role/i);
  assert.match(definition,/customer_name_snapshot/i);
  assert.match(definition,/different customer/i);
  assert.match(definition,/public\.create_shipment\(/i);
  assert.match(definition,/customer_audit_events/i);
  assert.match(extension,/grant execute on function public\.create_shipment_for_customer[\s\S]*?to authenticated/i);
});

test("customer and site creation RPCs persist request identity and reject key reuse with changed payloads",()=>{
  assert.match(writeIdempotency,/create table if not exists private\.customer_write_idempotency/);
  assert.match(writeIdempotency,/primary key \(fleet_id,request_type,request_id\)/);
  assert.match(writeIdempotency,/create_customer_idempotent/);
  assert.match(writeIdempotency,/create_customer_site_idempotent/);
  assert.match(writeIdempotency,/payload_hash is distinct from v_hash/);
  assert.match(writeIdempotency,/for update/);
  assert.match(writeIdempotency,/on conflict\(fleet_id,request_type,request_id\) do nothing/);
  assert.match(writeIdempotency,/grant execute on function public\.create_customer_idempotent/);
  assert.match(writeIdempotency,/grant execute on function public\.create_customer_site_idempotent/);
  assert.match(writeIdempotency,/revoke all on table private\.customer_write_idempotency from public,anon,authenticated/);
});

test("legacy non-idempotent customer creation RPCs are not directly executable by clients",()=>{
  const revoke=readFileSync(new URL("../../supabase/migrations/20261227090110_revoke_legacy_non_idempotent_create_rpcs.sql",import.meta.url),"utf8");
  assert.match(revoke,/revoke all on function public\.create_customer\(uuid,text,text,text,text,text,text,text\) from public,anon,authenticated/);
  assert.match(revoke,/revoke all on function public\.create_customer_site\(uuid,uuid,text,text,text,text,text,text,text\) from public,anon,authenticated/);
});

test("idempotent customer and site replays revalidate active fleet-manager authorization",()=>{
 const customerFn=writeIdempotency.slice(writeIdempotency.indexOf("create or replace function public.create_customer_idempotent"),writeIdempotency.indexOf("create or replace function public.create_customer_site_idempotent"));
 const siteFn=writeIdempotency.slice(writeIdempotency.indexOf("create or replace function public.create_customer_site_idempotent"));
 for(const fn of [customerFn,siteFn]){
  assert.match(fn,/v_actor is null or p_request_id is null/);
  assert.match(fn,/not private\.has_fleet_role\(p_fleet_id,array\['owner','fleet_manager','dispatcher'\]::text\[\]\)/);
  assert.ok(fn.indexOf("has_fleet_role")<fn.indexOf("from private.customer_write_idempotency"));
 }
});

test("customer idempotency audit actor references do not block Auth account deletion",()=>{const actorReference=readFileSync(new URL("../../supabase/migrations/20261227090249_make_customer_idempotency_actor_reference_nonblocking.sql",import.meta.url),"utf8");assert.match(actorReference,/drop constraint if exists customer_write_idempotency_actor_id_fkey/);});
