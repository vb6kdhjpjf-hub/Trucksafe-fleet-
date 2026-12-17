import test from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";

const root = new URL("../../", import.meta.url);
const read = async (path) => readFile(new URL(path, root), "utf8");

test("price-list workspace uses fleet-scoped RPCs and displays effective price history", async () => {
  const page = await read("app/price-lists/page.js");
  assert.match(page, /resolveFleetWorkspace/);
  assert.match(page, /supabase\.rpc\("create_commercial_item"/);
  assert.match(page, /supabase\.rpc\("create_price_list"/);
  assert.match(page, /supabase\.rpc\("set_price_list_item"/);
  assert.match(page, /supabase\.rpc\("activate_price_list"/);
  assert.match(page, /supabase\.rpc\("assign_customer_price_list"/);
  assert.match(page, /מחיר היסטורי/);
  assert.match(page, /המחירון האישי חל רק על הלקוח/);
  assert.doesNotMatch(page, /\.insert\(|\.update\(|\.upsert\(/);\n  assert.match(page, /הפעולה נשמרה בהצלחה, אך רענון הנתונים נכשל/);\n  assert.match(page, /אין צורך לבצע את הפעולה שוב/);
});

test("work-order workspace shows stored price snapshots and routes overrides through approval RPC", async () => {
  const page = await read("app/work-orders/page.js");
  assert.match(page, /line_net_total,line_vat_amount,line_gross_total/);
  assert.match(page, /refresh_work_order_line_price_from_list/);
  assert.match(page, /apply_work_order_line_price_override/);
  assert.match(page, /מחיר חריג שאושר/);
  assert.match(page, /סה״כ לפני מע״מ/);
  assert.match(page, /נדרש מחיר לפני אישור/);
});

test("fleet navigation exposes pricing workspace to owners and fleet managers", async () => {
  const page = await read("app/page.js");
  assert.match(page, /href="\/price-lists">מחירונים וקטלוג/);
});
