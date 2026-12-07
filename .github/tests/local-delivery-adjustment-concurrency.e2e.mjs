import assert from "node:assert/strict";
import { randomBytes, randomUUID } from "node:crypto";
import { createClient } from "@supabase/supabase-js";
import { Client } from "pg";

// This test creates a real shipment, delivery note and adjustment in the
// disposable local Supabase stack. It deliberately refuses hosted endpoints.
const databaseUrl = process.env.LOCAL_DB_URL;
const url = process.env.LOCAL_SUPABASE_URL;
const anonKey = process.env.LOCAL_SUPABASE_ANON_KEY;
const serviceRoleKey = process.env.LOCAL_SUPABASE_SERVICE_ROLE_KEY;
if (!databaseUrl || !url || !anonKey || !serviceRoleKey) {
  throw new Error("Disposable local Supabase DB/Auth configuration is required.");
}
const db = new URL(databaseUrl);
const api = new URL(url);
if (!["postgres:", "postgresql:"].includes(db.protocol) ||
    db.hostname !== "127.0.0.1" || db.port !== "55432" || db.pathname !== "/postgres" ||
    api.protocol !== "http:" || !["127.0.0.1", "localhost"].includes(api.hostname) ||
    /yxxrgblpqzhnnyojbwcr|jqebxlhhffwiebijiug/i.test(databaseUrl + " " + url) ||
    anonKey === serviceRoleKey) {
  throw new Error("Refusing delivery-adjustment race test: only disposable local Supabase is permitted.");
}

const runId = randomUUID();
const email = `trucksafe-adjustment-race-${runId}@example.invalid`;
const password = "TruckSafe-Local-" + randomBytes(32).toString("base64url") + "aA1!";
const admin = createClient(url, serviceRoleKey, {
  auth: { autoRefreshToken: false, persistSession: false, detectSessionInUrl: false }
});
const clients = [
  new Client({ connectionString: databaseUrl, ssl: false, application_name: "ts-adjustment-race-holder" }),
  new Client({ connectionString: databaseUrl, ssl: false, application_name: "ts-adjustment-race-contender" })
];
let ownerId;
let fleetId;
let contenderPromise;
let contenderSettled = false;

function fail(label, error) {
  if (error) throw new Error(label + ": " + (error.message || String(error)));
}

async function main() {
  const created = await admin.auth.admin.createUser({
    email, password, email_confirm: true,
    app_metadata: { trucksafe_local_adjustment_race: runId }
  });
  fail("Create disposable local owner", created.error);
  ownerId = created.data.user.id;

  const fleet = await admin.from("fleets").insert({
    name: "TRUCKSAFE_LOCAL_ADJUSTMENT_RACE_" + runId,
    owner_user_id: ownerId
  }).select("id").single();
  fail("Create disposable local fleet", fleet.error);
  fleetId = fleet.data.id;

  const membership = await admin.from("fleet_members").select("role")
    .eq("fleet_id", fleetId).eq("user_id", ownerId).maybeSingle();
  fail("Verify local owner membership", membership.error);
  assert.equal(membership.data?.role, "owner", "Fleet creation must provision the owner membership.");

  const owner = createClient(url, anonKey, {
    auth: { autoRefreshToken: false, persistSession: false, detectSessionInUrl: false }
  });
  const login = await owner.auth.signInWithPassword({ email, password });
  fail("Sign in disposable local owner", login.error);

  const lines = [{ description: "Synthetic race-test cargo", unit: "pallet", planned_quantity: 1 }];
  const stops = [{
    address: "Synthetic local-only delivery stop",
    stop_type: "delivery",
    items: [{ line_index: 0, planned_quantity: 1 }]
  }];
  const shipmentResult = await owner.rpc("create_shipment", {
    p_fleet_id: fleetId,
    p_customer_name: "Synthetic concurrency customer",
    p_customer_reference: "LOCAL-RACE-" + runId.slice(0, 8),
    p_delivery_reference: "LOCAL-RACE-" + runId.slice(0, 8),
    p_scheduled_at: new Date(Date.now() + 3600000).toISOString(),
    p_assigned_driver_id: null,
    p_assigned_vehicle_id: null,
    p_notes: "Disposable local database concurrency fixture",
    p_lines: lines,
    p_stops: stops,
    p_idempotency_key: randomUUID()
  });
  fail("Create synthetic local shipment", shipmentResult.error);
  const shipmentId = shipmentResult.data;

  const stop = await admin.from("shipment_stops").select("id")
    .eq("fleet_id", fleetId).eq("shipment_id", shipmentId).single();
  fail("Read synthetic stop", stop.error);
  const stopLine = await admin.from("shipment_stop_lines").select("id")
    .eq("fleet_id", fleetId).eq("shipment_id", shipmentId).eq("stop_id", stop.data.id).single();
  fail("Read synthetic stop line", stopLine.error);

  const stopResult = await owner.rpc("record_shipment_stop_result", {
    p_fleet_id: fleetId,
    p_shipment_id: shipmentId,
    p_stop_id: stop.data.id,
    p_event_key: randomUUID(),
    p_results: [{
      stop_line_id: stopLine.data.id,
      delivered_quantity: 1,
      damaged_quantity: 0,
      rejected_quantity: 0,
      returned_quantity: 0
    }],
    p_exception_reason: null
  });
  fail("Complete synthetic local delivery stop", stopResult.error);

  const issued = await owner.rpc("complete_delivery_document", {
    p_fleet_id: fleetId,
    p_shipment_id: shipmentId,
    p_stop_id: stop.data.id,
    p_event_key: randomUUID(),
    p_recipient_name: null,
    p_signature_object_path: null,
    p_photo_object_paths: [],
    p_gps_latitude: null,
    p_gps_longitude: null,
    p_recipient_note: "Local concurrency fixture",
    p_exception_reason: "Manager-approved exception for disposable local test",
    p_pallets_delivered: 1,
    p_pallets_received: 1,
    p_pallets_damaged: 0
  });
  fail("Issue synthetic local delivery note", issued.error);
  const noteId = issued.data?.note_id;
  assert.ok(noteId, "The local delivery-note RPC must return a note id.");

  await Promise.all(clients.map(client => client.connect()));
  for (const client of clients) {
    await client.query("select set_config('request.jwt.claim.sub', $1, false)", [ownerId]);
    await client.query("select set_config('request.jwt.claim.role', 'authenticated', false)");
  }

  // Session A owns the parent-row lock. Session B calls the real RPC and must
  // wait. A then commits a cancellation; B must wake and reject a correction.
  await clients[0].query("begin");
  await clients[0].query(
    "select id from public.delivery_notes where id = $1 and fleet_id = $2 for update",
    [noteId, fleetId]
  );

  const contenderPid = (await clients[1].query("select pg_backend_pid() as pid")).rows[0].pid;
  contenderPromise = clients[1].query("begin").then(() =>
    clients[1].query(
      "select public.add_delivery_note_adjustment($1,$2,$3,'correction',$4,$5::jsonb) as adjustment_id",
      [fleetId, noteId, randomUUID(), "Concurrent correction must not follow cancellation",
        JSON.stringify({ recipient_name: "Must be rejected" })]
    )
  ).then(result => {
    contenderSettled = true;
    return { result };
  }).catch(error => {
    contenderSettled = true;
    return { error };
  });

  const holderPid = Number((await clients[0].query("select pg_backend_pid() as pid")).rows[0].pid);
  const waitUntil = Date.now() + 5000;
  let blocked = false;
  while (Date.now() < waitUntil) {
    const activity = await clients[0].query(
      "select wait_event_type, wait_event, state, query, pg_blocking_pids(pid) as blockers " +
      "from pg_stat_activity where pid = $1",
      [contenderPid]
    );
    if (activity.rows.some(row =>
      row.wait_event_type === "Lock" &&
      row.blockers.map(Number).includes(holderPid)
    )) {
      blocked = true;
      break;
    }
    if (contenderSettled) break;
    await new Promise(resolve => setTimeout(resolve, 50));
  }
  if (!blocked) {
    const diagnostic = await contenderPromise;
    const activity = await clients[0].query(
      "select wait_event_type, wait_event, state, query from pg_stat_activity where pid = $1",
      [contenderPid]
    );
    throw new Error(
      "Second session did not block on the parent row. " +
      "RPC outcome=" + (diagnostic.error?.message || JSON.stringify(diagnostic.result?.rows || null)) +
      "; activity=" + JSON.stringify(activity.rows)
    );
  }

  const cancelled = await clients[0].query(
    "select public.add_delivery_note_adjustment($1,$2,$3,'cancellation',$4,'{}'::jsonb) as adjustment_id",
    [fleetId, noteId, randomUUID(), "Cancellation wins serialized lifecycle race"]
  );
  assert.ok(cancelled.rows[0]?.adjustment_id, "The lock holder must record the cancellation.");
  await clients[0].query("commit");

  const contender = await contenderPromise;
  assert.ok(contender.error, "The waiting correction must be rejected after cancellation commits.");
  assert.match(contender.error.message || "", /A cancelled delivery note cannot receive further adjustments/);
  await clients[1].query("rollback").catch(() => {});

  const state = await clients[0].query(
    "select adjustment_type, count(*)::int as count from public.delivery_note_adjustments where delivery_note_id=$1 group by adjustment_type",
    [noteId]
  );
  assert.deepEqual(state.rows, [{ adjustment_type: "cancellation", count: 1 }],
    "Only the terminal cancellation may persist; the concurrent correction must not be inserted.");

  process.stdout.write(
    "PASS: two independent PostgreSQL sessions raced a real add_delivery_note_adjustment RPC; the second waited on the parent row, then rejected a correction after cancellation committed. Exactly one cancellation persisted.\n"
  );
}

let testError;
try {
  await main();
} catch (error) {
  testError = error;
} finally {
  // Release the holder first so a waiting contender cannot keep cleanup hung
  // when an assertion fails before the intended commit.
  await clients[0].query("rollback").catch(() => {});
  if (contenderPromise) await contenderPromise.catch(() => {});
  await clients[1].query("rollback").catch(() => {});
  await Promise.all(clients.map(client => client.end().catch(() => {})));
  // All fixture data is in a disposable local Supabase stack. The workflow
  // tears down that entire stack even when this test fails.
}
if (testError) {
  process.stderr.write("Local delivery-adjustment concurrency E2E failed: " +
    (testError.stack || testError.message) + "\n");
  process.exitCode = 1;
}
