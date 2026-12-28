import assert from "node:assert/strict";
import { randomBytes, randomUUID } from "node:crypto";
import { createClient } from "@supabase/supabase-js";
import pg from "pg";

const { Client } = pg;
const apiUrl = process.env.LOCAL_SUPABASE_URL;
const serviceRoleKey = process.env.LOCAL_SUPABASE_SERVICE_ROLE_KEY;
const databaseUrl = process.env.LOCAL_DB_URL;
if (!apiUrl || !serviceRoleKey || !databaseUrl) {
  throw new Error("Disposable local Supabase credentials are required.");
}
const api = new URL(apiUrl);
const db = new URL(databaseUrl);
if (api.protocol !== "http:" || !["127.0.0.1", "localhost"].includes(api.hostname) ||
    db.protocol !== "postgresql:" || !["127.0.0.1", "localhost"].includes(db.hostname) ||
    /yxxrgblpqzhnnyojbwcr|jqebxlhhffwiebijiug/.test(apiUrl + databaseUrl)) {
  throw new Error("Refusing enterprise import RPC test outside disposable local Supabase.");
}

const admin = createClient(apiUrl, serviceRoleKey, {
  auth: { autoRefreshToken: false, persistSession: false, detectSessionInUrl: false }
});
const sql = new Client({ connectionString: databaseUrl });
const runId = randomUUID();
const users = [];
let transactionOpen = false;

async function createUser(label) {
  const email = "trucksafe-import-" + label + "-" + runId + "@example.invalid";
  const password = "TruckSafe-Import-" + randomBytes(24).toString("base64url");
  const result = await admin.auth.admin.createUser({
    email, password, email_confirm: true,
    app_metadata: { trucksafe_local_import_e2e: runId, fixture_role: label }
  });
  if (result.error) throw new Error("Could not create local import fixture user: " + result.error.message);
  users.push(result.data.user.id);
  return result.data.user.id;
}

async function asUser(userId, callback) {
  await sql.query("RESET ROLE");
  await sql.query("SELECT set_config('request.jwt.claim.sub',$1,true),set_config('request.jwt.claim.role','authenticated',true)", [userId]);
  await sql.query("SET LOCAL ROLE authenticated");
  return callback();
}

async function expectSqlError(label, expectedCode, callback) {
  const savepoint = "expected_" + label;
  await sql.query("SAVEPOINT " + savepoint);
  let actualCode = null;
  try {
    await callback();
  } catch (error) {
    actualCode = error.code;
    await sql.query("ROLLBACK TO SAVEPOINT " + savepoint);
  }
  await sql.query("RELEASE SAVEPOINT " + savepoint);
  assert.equal(actualCode, expectedCode, label + " should fail with SQLSTATE " + expectedCode);
}

async function main() {
  const ownerId = await createUser("owner");
  const managerId = await createUser("manager");
  await sql.connect();
  await sql.query("BEGIN");
  transactionOpen = true;

  const fleet = await sql.query(
    "INSERT INTO public.fleets(name,owner_user_id) VALUES($1,$2) RETURNING id",
    ["TRUCKSAFE_IMPORT_" + runId, ownerId]
  );
  const fleetId = fleet.rows[0].id;
  await sql.query(
    "INSERT INTO public.fleet_members(fleet_id,user_id,role) VALUES($1,$2,'owner') ON CONFLICT DO NOTHING",
    [fleetId, ownerId]
  );
  await sql.query(
    "INSERT INTO public.fleet_members(fleet_id,user_id,role) VALUES($1,$2,'fleet_manager')",
    [fleetId, managerId]
  );

  const requestId = randomUUID();
  const createArgs = [fleetId, "file_bundle", "Legacy TMS migration", ["vehicles","drivers"], requestId];

  const first = await asUser(ownerId, async () => {
    const r = await sql.query(
      "SELECT public.create_enterprise_import_job($1,$2,$3,$4::text[],$5) AS result",
      createArgs
    );
    return r.rows[0].result;
  });
  assert.equal(first.state, "draft");
  assert.equal(first.revision, 1);
  assert.equal(first.replayed, false);
  assert.equal(first.dataset_keys.length, 2);
  assert.ok(first.job_id);

  await sql.query("RESET ROLE");
  const counts = await sql.query(
    "SELECT (SELECT count(*) FROM public.enterprise_import_datasets WHERE job_id=$1 AND fleet_id=$2) AS datasets, " +
    "(SELECT count(*) FROM public.enterprise_import_audit_events WHERE job_id=$1 AND fleet_id=$2 AND event_type='job_created') AS audits",
    [first.job_id, fleetId]
  );
  assert.equal(Number(counts.rows[0].datasets), 2);
  assert.equal(Number(counts.rows[0].audits), 1);

  const replay = await asUser(ownerId, async () => {
    const r = await sql.query(
      "SELECT public.create_enterprise_import_job($1,$2,$3,$4::text[],$5) AS result",
      [fleetId, "file_bundle", "Legacy TMS migration", ["vehicles","drivers"], requestId.toUpperCase()]
    );
    return r.rows[0].result;
  });
  assert.equal(replay.job_id, first.job_id);
  assert.equal(replay.replayed, true);

  await sql.query("RESET ROLE");
  const afterReplay = await sql.query(
    "SELECT (SELECT count(*) FROM public.enterprise_import_datasets WHERE job_id=$1 AND fleet_id=$2) AS datasets, " +
    "(SELECT count(*) FROM public.enterprise_import_audit_events WHERE job_id=$1 AND fleet_id=$2 AND event_type='job_created') AS audits",
    [first.job_id, fleetId]
  );
  assert.equal(Number(afterReplay.rows[0].datasets), 2, "idempotent retry must not duplicate dataset rows");
  assert.equal(Number(afterReplay.rows[0].audits), 1, "idempotent retry must not duplicate audit events");

  await asUser(ownerId, () => expectSqlError("changed_idempotency_payload", "22023", () =>
    sql.query(
      "SELECT public.create_enterprise_import_job($1,$2,$3,$4::text[],$5)",
      [fleetId, "file_bundle", "Legacy TMS migration", ["vehicles"], requestId]
    )
  ));
  await asUser(ownerId, () => expectSqlError("duplicate_dataset", "22023", () =>
    sql.query(
      "SELECT public.create_enterprise_import_job($1,$2,$3,$4::text[],$5)",
      [fleetId, "file_bundle", null, ["vehicles","vehicles"], randomUUID()]
    )
  ));
  await asUser(ownerId, () => expectSqlError("unsupported_source", "22023", () =>
    sql.query(
      "SELECT public.create_enterprise_import_job($1,$2,$3,$4::text[],$5)",
      [fleetId, "adapter", null, ["vehicles"], randomUUID()]
    )
  ));
  await asUser(managerId, () => expectSqlError("manager_denied", "42501", () =>
    sql.query(
      "SELECT public.create_enterprise_import_job($1,$2,$3,$4::text[],$5)",
      [fleetId, "file_bundle", null, ["vehicles"], randomUUID()]
    )
  ));

  process.stdout.write("PASS: owner-gated import job creation, dataset staging, audit, idempotent replay, and manager/source validation.\n");
}

try {
  await main();
} finally {
  if (transactionOpen) {
    try { await sql.query("ROLLBACK"); } catch {}
  }
  try { await sql.end(); } catch {}
  for (const userId of users) {
    try { await admin.auth.admin.deleteUser(userId); } catch {}
  }
}
