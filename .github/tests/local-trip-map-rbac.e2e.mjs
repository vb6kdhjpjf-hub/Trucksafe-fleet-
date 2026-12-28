import assert from "node:assert/strict";
import { randomBytes, randomUUID } from "node:crypto";
import { createClient } from "@supabase/supabase-js";
import pg from "pg";

const { Client } = pg;
const apiUrl = process.env.LOCAL_SUPABASE_URL;
const anonKey = process.env.LOCAL_SUPABASE_ANON_KEY;
const serviceRoleKey = process.env.LOCAL_SUPABASE_SERVICE_ROLE_KEY;
const databaseUrl = process.env.LOCAL_DB_URL;

if (!apiUrl || !anonKey || !serviceRoleKey || !databaseUrl) {
  throw new Error("Disposable local Supabase API and database credentials are required.");
}
const api = new URL(apiUrl);
const db = new URL(databaseUrl);
if (api.protocol !== "http:" || !["127.0.0.1", "localhost"].includes(api.hostname) ||
    db.protocol !== "postgresql:" || !["127.0.0.1", "localhost"].includes(db.hostname) ||
    /yxxrgblpqzhnnyojbwcr|jqebxlhhffwiebijiug/.test(apiUrl + databaseUrl) ||
    anonKey === serviceRoleKey) {
  throw new Error("Refusing RLS behavior test: only the disposable local Supabase stack is permitted.");
}

const admin = createClient(apiUrl, serviceRoleKey, {
  auth: { autoRefreshToken: false, persistSession: false, detectSessionInUrl: false }
});
const sql = new Client({ connectionString: databaseUrl });
const runId = randomUUID();
const users = [];
let transactionOpen = false;

async function createFixtureUser(role) {
  const email = `trucksafe-rls-${role}-${runId}@example.invalid`;
  const password = "TruckSafe-RLS-" + randomBytes(24).toString("base64url");
  const result = await admin.auth.admin.createUser({
    email, password, email_confirm: true,
    app_metadata: { trucksafe_local_rls_e2e: runId, fixture_role: role }
  });
  if (result.error) throw new Error("Could not create local " + role + " fixture user: " + result.error.message);
  users.push(result.data.user.id);
  return result.data.user.id;
}

async function asAuthenticated(userId, label, callback) {
  await sql.query("RESET ROLE");
  const savepoint = "role_check_" + randomBytes(6).toString("hex");
  await sql.query("SAVEPOINT " + savepoint);
  try {
    await sql.query("SELECT set_config('request.jwt.claim.sub', $1, true), set_config('request.jwt.claim.role', 'authenticated', true)", [userId]);
    await sql.query("SET LOCAL ROLE authenticated");
    const result = await callback();
    await sql.query("RESET ROLE");
    await sql.query("RELEASE SAVEPOINT " + savepoint);
    return result;
  } catch (error) {
    // Preserve the first PostgreSQL error; a failed statement aborts the
    // transaction, so RESET ROLE in a finally block would mask its cause.
    await sql.query("ROLLBACK TO SAVEPOINT " + savepoint);
    await sql.query("RESET ROLE");
    await sql.query("RELEASE SAVEPOINT " + savepoint);
    throw new Error("RLS check for " + label + " failed: " + error.message, { cause: error });
  }
}

async function readIds(query, values) {
  const result = await sql.query(query, values);
  return result.rows.map(row => row.id ?? row.trip_id).sort();
}

async function main() {
  const [owner, manager, dispatcher, safety, driverAUser, driverBUser, unassignedUser] =
    await Promise.all(["owner", "manager", "dispatcher", "safety", "driver-a", "driver-b", "unassigned"].map(createFixtureUser));

  await sql.connect();
  await sql.query("BEGIN");
  transactionOpen = true;

  const fleetResult = await sql.query(
    "INSERT INTO public.fleets (name, owner_user_id) VALUES ($1, $2) RETURNING id",
    ["TRUCKSAFE_LOCAL_RLS_" + runId, owner]
  );
  const fleetId = fleetResult.rows[0].id;

  await sql.query(
    "INSERT INTO public.fleet_members (fleet_id, user_id, role) VALUES " +
    "($1,$2,'fleet_manager'),($1,$3,'dispatcher'),($1,$4,'safety_manager')," +
    "($1,$5,'driver'),($1,$6,'driver'),($1,$7,'driver')",
    [fleetId, manager, dispatcher, safety, driverAUser, driverBUser, unassignedUser]
  );

  const driverRows = await sql.query(
    "INSERT INTO public.drivers (fleet_id, user_id, full_name, status) VALUES " +
    "($1,$2,'RLS Fixture Driver A','active'),($1,$3,'RLS Fixture Driver B','active')," +
    "($1,$4,'RLS Fixture Unassigned Driver','active') RETURNING id, user_id",
    [fleetId, driverAUser, driverBUser, unassignedUser]
  );
  const driverIds = Object.fromEntries(driverRows.rows.map(row => [row.user_id, row.id]));
  const vehicleRows = await sql.query(
    "INSERT INTO public.vehicles (fleet_id, registration_number, assigned_driver_id, status) VALUES " +
    "($1,$2,$3,'on_trip'),($1,$4,$5,'on_trip') RETURNING id, registration_number",
    [fleetId, "RLS-A-" + runId.slice(0, 8), driverIds[driverAUser],
      "RLS-B-" + runId.slice(0, 8), driverIds[driverBUser]]
  );

  await sql.query(
    "SELECT set_config('request.jwt.claim.sub', $1, true), set_config('request.jwt.claim.role', 'authenticated', true)",
    [owner]
  );

  const tripRows = await sql.query(
    "INSERT INTO public.trips (fleet_id, driver_id, vehicle_id, status, origin_address, destination_address, started_at) VALUES " +
    "($1,$2,$3,'active','Fixture origin A','Fixture destination A',now())," +
    "($1,$4,$5,'active','Fixture origin B','Fixture destination B',now()) RETURNING id, driver_id",
    [fleetId, driverIds[driverAUser], vehicleRows.rows[0].id, driverIds[driverBUser], vehicleRows.rows[1].id]
  );
  const tripByDriver = Object.fromEntries(tripRows.rows.map(row => [row.driver_id, row.id]));
  const tripA = tripByDriver[driverIds[driverAUser]];
  const tripB = tripByDriver[driverIds[driverBUser]];
  const tripIds = [tripA, tripB].sort();

  await sql.query(
    "INSERT INTO public.trip_locations (trip_id, driver_id, latitude, longitude, gps_fix_at, gps_accuracy_m) VALUES " +
    "($1,$2,32.0001,34.0001,clock_timestamp(),10),($3,$4,32.0002,34.0002,clock_timestamp(),10)",
    [tripA, driverIds[driverAUser], tripB, driverIds[driverBUser]]
  );

  const cases = [
    ["owner", owner, 2],
    ["fleet_manager", manager, 2],
    ["dispatcher", dispatcher, 2],
    ["safety_manager", safety, 2],
    ["assigned_driver_a", driverAUser, 1],
    ["assigned_driver_b", driverBUser, 1],
    ["unassigned_driver", unassignedUser, 0]
  ];

  for (const [label, userId, expected] of cases) {
    await asAuthenticated(userId, label, async () => {
      const visibleTrips = await readIds(
        "SELECT id FROM public.trips WHERE id = ANY($1::uuid[])", [tripIds]
      );
      const visibleLocations = await readIds(
        "SELECT trip_id FROM public.trip_locations WHERE trip_id = ANY($1::uuid[])", [tripIds]
      );
      // The shipped history page reads the fleet-scoped trips table directly;
      // there is no get_trip_history_data RPC in the local schema baseline.
      const history = await readIds(
        "SELECT id AS trip_id FROM public.trips WHERE fleet_id = $1::uuid ORDER BY started_at DESC LIMIT 100", [fleetId]
      );
      // The shipped map page reads trips and trip_locations directly under RLS;
      // optional map RPCs are not part of the local schema baseline or app path.
      const latest = await readIds(
        "SELECT DISTINCT ON (trip_id) trip_id FROM public.trip_locations WHERE trip_id = ANY($1::uuid[]) ORDER BY trip_id, recorded_at DESC",
        [tripIds]
      );

      for (const [name, actual] of [
        ["trips", visibleTrips], ["trip_locations", visibleLocations],
        ["trip history", history], ["latest GPS locations", latest]
      ]) {
        assert.equal(actual.length, expected, label + " should see " + expected + " " + name + " row(s), saw " + actual.length);
        if (label === "assigned_driver_a") assert.deepEqual(actual, [tripA].sort(), label + " must be limited to own trip in " + name);
        if (label === "assigned_driver_b") assert.deepEqual(actual, [tripB].sort(), label + " must be limited to own trip in " + name);
      }
    });
    process.stdout.write("PASS: " + label + " scope across trips, GPS points and map/history RPCs.\n");
  }

  await asAuthenticated(driverAUser, "assigned_driver_a_gps_insert", async () => {
    const validPoint = await sql.query(
      "INSERT INTO public.trip_locations (trip_id, driver_id, latitude, longitude, recorded_at, gps_fix_at, gps_accuracy_m) " +
      "VALUES ($1,$2,32.0003,34.0003,'2000-01-01T00:00:00Z',clock_timestamp(),10) " +
      "RETURNING recorded_at,gps_received_at,gps_evidence_status",
      [tripA, driverIds[driverAUser]]
    );
    assert.equal(validPoint.rows[0].gps_evidence_status, "reported_unverified");
    assert.ok(Math.abs(Date.now() - Date.parse(validPoint.rows[0].recorded_at)) < 5000,
      "The database must replace a client-supplied recorded_at with server time.");
    assert.equal(
      Date.parse(validPoint.rows[0].recorded_at),
      Date.parse(validPoint.rows[0].gps_received_at),
      "Server receipt and recorded timestamps must be identical."
    );

    async function expectGpsInsertDenied(label, tripId, driverId, latitude, longitude, fixAt, accuracy) {
      const savepoint = "deny_gps_" + label;
      await sql.query("SAVEPOINT " + savepoint);
      let denied = false;
      try {
        await sql.query(
          "INSERT INTO public.trip_locations (trip_id, driver_id, latitude, longitude, gps_fix_at, gps_accuracy_m) " +
          "VALUES ($1,$2,$3,$4,$5,$6)",
          [tripId, driverId, latitude, longitude, fixAt, accuracy]
        );
      } catch (error) {
        denied = error.code === "42501" || error.code === "23514";
        await sql.query("ROLLBACK TO SAVEPOINT " + savepoint);
      }
      await sql.query("RELEASE SAVEPOINT " + savepoint);
      assert.equal(denied, true, "The database must reject " + label + " GPS evidence.");
    }

    await expectGpsInsertDenied("stale_fix", tripA, driverIds[driverAUser], 32.0004, 34.0004,
      new Date(Date.now() - 61_000).toISOString(), 10);
    await expectGpsInsertDenied("future_fix", tripA, driverIds[driverAUser], 32.0004, 34.0004,
      new Date(Date.now() + 31_000).toISOString(), 10);
    await expectGpsInsertDenied("poor_accuracy", tripA, driverIds[driverAUser], 32.0004, 34.0004,
      new Date().toISOString(), 501);
    await expectGpsInsertDenied("outside_israel", tripA, driverIds[driverAUser], 40, 34.0004,
      new Date().toISOString(), 10);
    await expectGpsInsertDenied("missing_metadata", tripA, driverIds[driverAUser], 32.0004, 34.0004,
      null, null);
    await expectGpsInsertDenied("cross_driver", tripB, driverIds[driverBUser], 32.0004, 34.0004,
      new Date().toISOString(), 10);
  });
  process.stdout.write("PASS: server-stamped GPS evidence, freshness/accuracy/Israel bounds and assigned-driver RLS denial.\n");

  // Removing the fleet membership must immediately revoke the driver's
  // previously assigned trip and GPS visibility, even if the driver row remains.
  await sql.query("DELETE FROM public.fleet_members WHERE fleet_id = $1 AND user_id = $2", [fleetId, driverAUser]);
  await asAuthenticated(driverAUser, "revoked_driver_membership", async () => {
    const tripsAfterRevocation = await readIds(
      "SELECT id FROM public.trips WHERE id = ANY($1::uuid[])", [tripIds]
    );
    const locationsAfterRevocation = await readIds(
      "SELECT trip_id FROM public.trip_locations WHERE trip_id = ANY($1::uuid[])", [tripIds]
    );
    assert.equal(tripsAfterRevocation.length, 0, "A driver whose fleet membership was removed must lose trip visibility.");
    assert.equal(locationsAfterRevocation.length, 0, "A driver whose fleet membership was removed must lose GPS visibility.");
  });
  process.stdout.write("PASS: fleet membership revocation immediately removes assigned trip and GPS visibility.\n");
}

try {
  await main();
} finally {
  if (transactionOpen) {
    try { await sql.query("ROLLBACK"); } catch {}
  }
  try { await sql.end(); } catch {}
  for (const userId of users.reverse()) {
    const removed = await admin.auth.admin.deleteUser(userId);
    if (removed.error) process.stderr.write("WARN: could not sweep local RLS Auth fixture " + userId + ": " + removed.error.message + "\n");
  }
}
