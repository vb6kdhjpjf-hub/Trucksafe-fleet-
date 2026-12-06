import test from "node:test";
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";

test("trip history formats timestamps in Israel time and scopes linked records to the fleet", async () => {
  const source = await readFile("app/history/page.js", "utf8");
  assert.match(source, /toLocaleString\("he-IL", \{ timeZone: "Asia\/Jerusalem" \}\)/);
  assert.match(source, /select\("full_name"\)\.eq\("id", trip\.driver_id\)\.eq\("fleet_id", id\)/);
  assert.match(source, /select\("registration_number"\)\.eq\("id", trip\.vehicle_id\)\.eq\("fleet_id", id\)/);
});

test("driver license expiry display uses an Israel-stable calendar date", async () => {
  const source = await readFile("app/drivers/page.js", "utf8");
  assert.match(source, /license_expires_at \+ "T00:00:00\.000Z"\)\.toLocaleDateString\("he-IL", \{ timeZone: "Asia\/Jerusalem" \}\)/);
});

test("vehicle document reminder day counts use Israel calendar arithmetic", async () => {
  const source = await readFile("app/maintenance/page.js", "utf8");
  assert.match(source, /differenceInCalendarDays\(value,today\)/);
  assert.match(source, /differenceInCalendarDays/);
});
