import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

const sql = readFileSync(new URL("../../supabase/migrations/20261217120000_add_customer_master_and_shipment_link.sql", import.meta.url), "utf8");

test("customer master is tenant-scoped, RLS protected and read-only to browser table clients", () => {
  for (const table of ["customers", "customer_sites", "customer_events", "shipment_customer_request_bindings"]) {
    assert.match(sql, new RegExp("alter table public\\." + table + " enable row level security", "i"), table + " RLS enabled");
    assert.match(sql, new RegExp("alter table public\\." + table + " force row level security", "i"), table + " RLS forced");
  }
  assert.match(sql, /foreign key \\(fleet_id,customer_id\\) references public\\.customers\\(fleet_id,id\\)/i);
  assert.match(sql, /foreign key \\(fleet_id,customer_id,site_id\\)[\\s\\S]*?references public\\.customer_sites\\(fleet_id,customer_id,id\\)/i);
  assert.match(sql, /foreign key \\(fleet_id,customer_id\\) references public\\.customers\\(fleet_id,id\\)/i);
  assert.match(sql, /shipments_customer_same_fleet_fkey[\\s\\S]*?foreign key \\(fleet_id,customer_id\\) references public\\.customers\\(fleet_id,id\\)/i);
  assert.match(sql, /revoke all on public\\.customers,public\\.customer_sites,public\\.customer_events,[\\s\\S]*?from public,anon,authenticated/i);
  assert.doesNotMatch(sql, /grant (?:insert|update|delete|all)[\\s\\S]*?to authenticated/i);
  assert.match(sql, /grant select on public\\.customers,public\\.customer_sites,public\\.customer_events to authenticated/i);
});

test("commercial mutations are authenticated, role-checked security-definer RPCs with fixed search_path", () => {
  for (const name of [
    "create_customer", "update_customer", "archive_customer",
    "create_customer_site", "update_customer_site", "archive_customer_site",
    "create_shipment_for_customer"
  ]) {
    const start = sql.toLowerCase().indexOf("create or replace function public." + name);
    assert.ok(start >= 0, name + " function exists");
    const end = sql.indexOf("$function$;", start);
    assert.ok(end > start, name + " function body closes");
    const definition = sql.slice(start, end);
    assert.match(definition, /security definer/i, name + " is security definer");
    assert.match(definition, /set search_path = ''/i, name + " pins search_path");
    assert.match(definition, /auth\\.uid\\(\\)/i, name + " binds actor to Auth identity");
    assert.match(definition, /private\\.has_fleet_role/i, name + " checks fleet role");
  }
  assert.match(sql, /grant execute on function public\\.create_shipment_for_customer[\\s\\S]*?to authenticated/i);
});

test("shipment linkage preserves legacy customer snapshots and binds customer identity to idempotency", () => {
  assert.match(sql, /alter table public\\.shipments\\s+add column customer_id uuid/i);
  assert.match(sql, /customer_name text not null/i);
  assert.match(sql, /customer_name_snapshot text not null/i);
  assert.match(sql, /different customer/i);
  assert.match(sql, /different request/i);
  assert.match(sql, /public\\.create_shipment\\(/i);
});
