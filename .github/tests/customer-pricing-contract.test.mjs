import test from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";

const root = new URL("../../", import.meta.url);
const read = async (path) => readFile(new URL(path, root), "utf8");
const schema = await read("supabase/migrations/20261217065455_add_customer_price_lists_and_work_order_snapshots.sql");
const hardening = await read("supabase/migrations/20261217065518_harden_price_list_activation_and_snapshot_audit.sql");

test("commercial pricing schema is fleet-scoped and preserves effective-dated history", () => {
  assert.match(schema, /create table public\.commercial_items/);
  assert.match(schema, /create table public\.price_lists/);
  assert.match(schema, /list_kind text not null check\(list_kind in \('base','customer'\)\)/);
  assert.match(schema, /price_lists_customer_same_fleet_fkey/);
  assert.match(schema, /create table public\.price_list_items/);
  assert.match(schema, /price_list_items_one_current_price_key/);
  assert.match(schema, /status='retired',valid_to=greatest\(now\(\),valid_from\)/);
  assert.match(schema, /customers_default_price_list_same_fleet_fkey/);
  assert.match(schema, /price_list_audit_events_immutable/);
});

test("all exposed pricing tables enforce RLS and deny direct client writes", () => {
  for (const table of ["commercial_items", "price_lists", "price_list_items", "price_list_audit_events"]) {
    assert.match(schema, new RegExp(`alter table public\\.${table} enable row level security`));
    assert.match(schema, new RegExp(`alter table public\\.${table} force row level security`));
  }
  assert.match(schema, /revoke all on public\.commercial_items,public\.price_lists,public\.price_list_items,public\.price_list_audit_events from public,anon,authenticated/);
  assert.match(schema, /grant select on public\.commercial_items,public\.price_lists,public\.price_list_items to authenticated/);
});

test("work-order lines snapshot price, currency and VAT and compute rounded totals", () => {
  assert.match(schema, /add column unit_price numeric\(14,4\)/);
  assert.match(schema, /add column vat_rate_bps integer/);
  assert.match(schema, /line_net_total numeric\(18,2\) generated always/);
  assert.match(schema, /line_vat_amount numeric\(18,2\) generated always/);
  assert.match(schema, /line_gross_total numeric\(18,2\) generated always/);
  assert.match(schema, /create trigger work_order_line_price_snapshot_before_insert/);
  assert.match(schema, /new\.price_source:='customer_list'/);
  assert.match(schema, /new\.price_source:='base_list'/);
  assert.match(schema, /where p\.fleet_id=new\.fleet_id and p\.id=v_customer_list_id and p\.status='active'/);
  assert.match(schema, /v_item\.unit is distinct from new\.unit/);
});

test("customer list overrides the base list and refresh falls back when customer list lacks an item", () => {
  assert.match(schema, /select default_price_list_id into v_customer_list_id/);
  assert.match(schema, /select p\.id into v_base_list_id/);
  assert.match(hardening, /select c\.default_price_list_id as id,0 as priority/);
  assert.match(hardening, /select pl\.id,1 as priority from public\.price_lists pl/);
  assert.match(hardening, /order by choice\.priority limit 1/);
});

test("approved prices are immutable after confirmation and overrides require manager authorization and reason", () => {
  assert.match(schema, /Pricing snapshots are immutable after a work order is confirmed/);
  assert.match(schema, /private\.has_fleet_role\(p_fleet_id,array\['owner','fleet_manager'\]::text\[\]\)/);
  assert.match(schema, /p_reason is null or length\(btrim\(p_reason\)\) not between 8 and 500/);
  assert.match(schema, /work_order_price_override_approved/);
  assert.match(schema, /price_approved_by=v_actor,price_approved_at=now\(\)/);
});

test("pricing RPCs use a fixed search path and are not executable by anon", () => {
  for (const fn of ["create_commercial_item", "create_price_list", "activate_price_list", "set_price_list_item", "assign_customer_price_list", "apply_work_order_line_price_override", "refresh_work_order_line_price_from_list"]) {
    assert.match(schema, new RegExp(`create or replace function public\\.${fn}\\(`));
    assert.match(schema, /security definer set search_path=''/);
  }
  assert.match(schema, /revoke all on function public\.apply_work_order_line_price_override/);
  assert.match(schema, /revoke all on function public\.refresh_work_order_line_price_from_list/);
  assert.match(schema, /grant execute on function public\.apply_work_order_line_price_override/);
  assert.match(schema, /grant execute on function public\.refresh_work_order_line_price_from_list/);
});

test("price-list activation and line-price snapshots have immutable audit evidence", () => {
  assert.match(hardening, /previous_default_price_list_ids/);
  assert.match(hardening, /work_order_line_price_snapshot_audit/);
  assert.doesNotMatch(schema, /work_order_line_price_snapshot_audit/);
  assert.match(hardening, /work_order_line_priced/);
});

test("unpriced lines block work-order confirmation at the database boundary", async () => {
  const guard = await read("supabase/migrations/20261217065827_require_priced_work_order_confirmation.sql");
  assert.match(guard, /work_order_confirmation_requires_pricing/);
  assert.match(guard, /new\.status='confirmed'/);
  assert.match(guard, /pricing_status='unpriced'/);
  assert.match(guard, /All work-order lines must have an approved price before confirmation/);
  assert.match(guard, /revoke all on function private\.guard_work_order_confirmation_pricing\(\) from public,anon,authenticated/);
});

test("customer and base price lists cannot introduce mixed currencies", async () => {
  const guard = await read("supabase/migrations/20261217070014_enforce_consistent_customer_and_base_price_currency.sql");
  assert.match(guard, /Customer price-list currency must match the fleet default base currency/);
  assert.match(guard, /Default base currency must match every assigned active customer price list/);
  assert.match(guard, /b\.currency<>v_list\.currency/);
});

test("manual price overrides inherit the customer's or fleet base currency", async () => {
  const override = await read("supabase/migrations/20261217070437_use_fleet_currency_for_manual_price_overrides.sql");
  assert.match(override, /cp\.currency into v_fallback_currency/);
  assert.match(override, /bp\.currency into v_fallback_currency/);
  assert.match(override, /coalesce\(v_line\.currency,v_fallback_currency,'ILS'\)/);
  assert.match(override, /revoke all on function public\.apply_work_order_line_price_override/);
});
