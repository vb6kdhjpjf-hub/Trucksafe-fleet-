import { readFile } from "node:fs/promises";
import path from "node:path";
import { randomBytes, randomUUID } from "node:crypto";
import { createClient } from "@supabase/supabase-js";
import { Client } from "pg";

const root = process.cwd();
const TEST_PROJECT_REF = "yxxrgblpqzhnnyojbwcr";
const PRODUCTION_PROJECT_REF = "jqebxlhhffwiebijiug";
const FIXTURE_MARKER = "trucksafe-rollback-sql-ci";
const PAGE_SIZE = 1000;
const FIXTURE_FILES = new Set([
  "lifecycle-e2e.sql",
  "daily-load-ledger-e2e.sql",
  "shipment-operations-e2e.sql",
  "road-vehicle-security-e2e.sql",
  "cross-fleet-integrity-e2e.sql",
  "cross-fleet-preflight-detects-anomalies.sql",
  "task-assignment-eligibility-e2e.sql",
  "customer-master-e2e.sql",
  "multi-customer-distribution-e2e.sql",
  "work-order-commercial-e2e.sql",
]);

async function expandIncludes(file, stack = [], isIncludedMigration = false) {
  const absolute = path.resolve(root, file);
  if (stack.includes(absolute)) {
    throw new Error(`Circular SQL include: ${[...stack, absolute].join(" -> ")}`);
  }
  const source = await readFile(absolute, "utf8");
  const lines = source.split(/\r?\n/);
  const expanded = [];
  for (const line of lines) {
    const match = line.match(/^\s*\\ir\s+(.+?)\s*$/);
    if (match) {
      const includePath = path.resolve(path.dirname(absolute), match[1]);
      expanded.push(await expandIncludes(
        path.relative(root, includePath),
        [...stack, absolute],
        true
      ));
    } else if (
      isIncludedMigration &&
      /^\s*(?:BEGIN|START\s+TRANSACTION|COMMIT|END\s+TRANSACTION|ROLLBACK)\s*;\s*(?:--.*)?$/i.test(line)
    ) {
      // Included migrations must remain inside the root fixture's rollback-only
      // transaction. A migration-level COMMIT would otherwise persist every
      // synthetic fixture and DDL statement executed earlier in the test file.
      expanded.push("-- transaction boundary omitted by rollback-only SQL test runner");
    } else {
      expanded.push(line);
    }
  }
  return expanded.join("\n");
}

function readConfig() {
  const databaseUrl = process.env.SUPABASE_TEST_DB_URL;
  const url = process.env.SUPABASE_TEST_URL;
  const anonKey = process.env.SUPABASE_TEST_ANON_KEY;
  const serviceRoleKey = process.env.SUPABASE_TEST_SERVICE_ROLE_KEY;
  if (!databaseUrl || !url || !anonKey || !serviceRoleKey) {
    throw new Error("Database integration requires the dedicated Test DB URL, Auth URL, anon key and server-side service-role key.");
  }

  const parsedAuthUrl = new URL(url);
  if (parsedAuthUrl.protocol !== "https:" || parsedAuthUrl.hostname !== `${TEST_PROJECT_REF}.supabase.co`) {
    throw new Error("Refusing SQL fixture setup: Auth URL is not the exact dedicated Test project.");
  }
  if (anonKey === serviceRoleKey) {
    throw new Error("Refusing SQL fixture setup: public and server-side keys must be different.");
  }

  const parsedDatabaseUrl = new URL(databaseUrl);
  const databaseIdentity = `${parsedDatabaseUrl.hostname} ${decodeURIComponent(parsedDatabaseUrl.username || "")}`;
  if (!["postgres:", "postgresql:"].includes(parsedDatabaseUrl.protocol) ||
      !databaseIdentity.includes(TEST_PROJECT_REF) ||
      databaseIdentity.includes(PRODUCTION_PROJECT_REF)) {
    throw new Error("Refusing SQL integration: database URI does not identify only the dedicated Test project.");
  }

  return { databaseUrl, url: parsedAuthUrl.origin, anonKey, serviceRoleKey };
}

function createAdminClient(url, serviceRoleKey) {
  return createClient(url, serviceRoleKey, {
    auth: { autoRefreshToken: false, persistSession: false, detectSessionInUrl: false }
  });
}

function extractAuthFixtureRows(sql) {
  const directivePattern = /^\s*--\s*@auth-fixture\s+([a-z_][a-z0-9_]*|'[0-9a-f-]{36}')\s+([^\s]+)\s*$/gim;
  const rows = [...sql.matchAll(directivePattern)].map((match) => ({
    identity: match[1],
    email: match[2]
  }));
  return { directivePattern, rows };
}

async function createDisposableAuthUser(admin, payload) {
  const retryDelays = [1000, 2000, 4000, 8000, 15000, 20000, 20000];
  let lastError = null;
  for (let attempt = 0; attempt <= retryDelays.length; attempt += 1) {
    const result = await admin.auth.admin.createUser(payload);
    if (!result.error && result.data?.user?.id) return result;
    lastError = result.error || new Error("Auth Admin API returned no user.");
    const status = Number(lastError.status || 0);
    const retryable = status === 429 || status >= 500;
    if (!retryable || attempt === retryDelays.length) break;
    await new Promise(resolve => setTimeout(resolve, retryDelays[attempt]));
  }

  const status = Number(lastError?.status || 0);
  const code = typeof lastError?.code === "string" ? lastError.code : "unknown";
  const message = typeof lastError?.message === "string"
    ? lastError.message.replace(/[\r\n]+/g, " ").slice(0, 240)
    : "No diagnostic message returned.";
  throw new Error(
    `Supabase Auth Admin API could not create a disposable Test fixture user (status=${status || "unknown"}, code=${code}): ${message}`
  );
}

async function prepareSqlFixtures(sql, file, admin, createdUsers) {
  const { directivePattern, rows } = extractAuthFixtureRows(sql);
  if (rows.length === 0) return sql;

  const replacements = new Map();
  for (const row of rows) {
    const [localPart, domain] = row.email.split("@");
    if (!localPart || !domain) throw new Error("Invalid email in SQL fixture definition.");
    const email = `${localPart}-${randomUUID()}@${domain}`;
    // Supabase Test Auth may enforce mixed-case and numeric password requirements.
    // Keep the credential disposable/random while satisfying all common policies.
    const password = `${randomBytes(36).toString("base64url")}aA1!`;
    const { data } = await createDisposableAuthUser(admin, {
      email,
      password,
      email_confirm: true,
      app_metadata: {
        trucksafe_ci_fixture: FIXTURE_MARKER,
        fixture_file: path.basename(file)
      }
    });
    createdUsers.push(data.user.id);

    if (row.identity.startsWith("'")) {
      const originalId = row.identity.slice(1, -1);
      if (replacements.has(originalId)) throw new Error("Duplicate Auth fixture UUID in one SQL test.");
      replacements.set(originalId, data.user.id);
    } else {
      const variablePattern = new RegExp(`\\b${row.identity}\\s+uuid\\s*:=\\s*'([0-9a-f-]{36})'`, "i");
      const declaration = sql.match(variablePattern);
      if (!declaration) {
        throw new Error(`Could not bind Auth Admin fixture to SQL variable ${row.identity} in ${file}.`);
      }
      const originalId = declaration[1];
      if (replacements.has(originalId)) throw new Error("Duplicate Auth fixture UUID in one SQL test.");
      replacements.set(originalId, data.user.id);
    }
  }

  let prepared = sql.replace(
    directivePattern,
    "-- Auth user fixture created by Supabase Auth Admin API in run-sql-tests.mjs.\n"
  );
  for (const [originalId, userId] of replacements) {
    prepared = prepared.split(originalId).join(userId);
  }

  if (/\b(?:insert|update|delete)\s+(?:into\s+)?auth\.users\b/i.test(prepared)) {
    throw new Error(`Direct SQL mutation of auth.users remains in ${file}; refusing to execute.`);
  }
  return prepared;
}

const FIXTURE_PDF = Buffer.from("%PDF-1.4\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj\n2 0 obj<</Type/Pages/Count 0/Kids[]>>endobj\ntrailer<</Root 1 0 R>>\n%%EOF\n", "utf8");

function extractStorageFixtureRows(sql) {
  const pattern = /^\s*--\s*@storage-fixture\s+(fleet-compliance-documents|vehicle-registrations)\s+([^\s]+)\s*$/gim;
  return { pattern, rows: [...sql.matchAll(pattern)].map(match => ({ bucket: match[1], path: match[2] })) };
}

async function prepareStorageFixtures(sql, admin, createdObjects) {
  const { rows } = extractStorageFixtureRows(sql);
  if (!rows.length) return sql;
  let prepared = sql;
  const replacements = new Map();
  const uuidPattern = /^[0-9a-f-]{36}$/i;
  for (const row of rows) {
    const parts = row.path.split("/");
    if (!uuidPattern.test(parts[0])) {
      throw new Error("Refusing Storage fixture path without a fleet UUID.");
    }
    if (row.bucket === "fleet-compliance-documents") {
      if (parts.length !== 5 || !["driver", "vehicle"].includes(parts[1]) ||
          !uuidPattern.test(parts[2]) || !uuidPattern.test(parts[3]) ||
          !/^trucksafe-ci-fixture-[a-z-]+\.pdf$/i.test(parts[4])) {
        throw new Error("Refusing malformed compliance Storage fixture path.");
      }
    } else {
      const validRegistrationPath = parts.length === 3 &&
        uuidPattern.test(parts[1]) &&
        /^trucksafe-ci-fixture-registration-[0-9a-f-]{36}\.pdf$/i.test(parts[2]);
      if (!validRegistrationPath) {
        throw new Error("Refusing malformed vehicle registration Storage fixture path.");
      }
    }
    for (const originalId of parts.join("/").match(/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/gi) ?? []) {
      if (!replacements.has(originalId)) replacements.set(originalId, randomUUID());
    }
  }
  for (const [originalId, replacementId] of replacements) {
    prepared = prepared.split(originalId).join(replacementId);
  }
  const parsed = extractStorageFixtureRows(prepared);
  for (const row of parsed.rows) {
    const { error } = await admin.storage.from(row.bucket).upload(
      row.path,
      FIXTURE_PDF,
      { contentType: "application/pdf", upsert: false }
    );
    if (error) {
      throw new Error("Could not upload a real disposable PDF to the dedicated Test Storage bucket.");
    }
    createdObjects.push({ bucket: row.bucket, path: row.path });
  }
  return prepared.replace(parsed.pattern, "-- Real PDF uploaded through Supabase Storage API by run-sql-tests.mjs.");
}

async function deleteCreatedFixtureStorageObjects(admin, objects) {
  const failures = [];
  for (const item of [...objects].reverse()) {
    const { error } = await admin.storage.from(item.bucket).remove([item.path]);
    if (error) failures.push(item.path);
  }
  if (failures.length) {
    throw new Error("Supabase Storage cleanup failed for " + failures.length + " disposable compliance fixture object(s).");
      " disposable fixture object(s).");
  }
}

async function deleteCreatedFixtureUsers(admin, userIds) {
  const failures = [];
  for (const userId of [...userIds].reverse()) {
    const { error } = await admin.auth.admin.deleteUser(userId);
    if (error) failures.push(userId);
  }
  if (failures.length) {
    throw new Error(`Auth Admin API cleanup failed for ${failures.length} disposable Test fixture user(s).`);
  }
}

async function listMarkedSqlFixtureUsers(admin) {
  const matches = [];
  for (let page = 1; ; page += 1) {
    const { data, error } = await admin.auth.admin.listUsers({ page, perPage: PAGE_SIZE });
    if (error) throw new Error("Unable to enumerate disposable SQL fixture users in the dedicated Test project.");
    const users = data?.users ?? [];
    matches.push(...users.filter(user =>
      user.app_metadata?.trucksafe_ci_fixture === FIXTURE_MARKER
    ));
    if (users.length < PAGE_SIZE) break;
  }
  return matches;
}

async function cleanupMarkedSqlFixtureUsers(admin) {
  const users = await listMarkedSqlFixtureUsers(admin);
  for (const user of users) {
    const fixtureFile = user.app_metadata?.fixture_file;
    const email = user.email ?? "";
    if (!FIXTURE_FILES.has(fixtureFile) || !/@example\.(?:invalid|com)$/i.test(email)) {
      throw new Error("Refusing SQL fixture cleanup: a marked user has an unexpected file or email identity.");
    }
    const { error } = await admin.auth.admin.deleteUser(user.id);
    if (error) throw new Error("Unable to delete a marked disposable SQL fixture user through Auth Admin API.");
  }

  // Auth user deletion can be visible to the Admin API's paginated list a
  // short time after deleteUser returns. Verify with a bounded retry instead
  // of reporting a false cleanup failure on the first eventually-consistent read.
  let remaining = [];
  for (let attempt = 0; attempt < 5; attempt += 1) {
    remaining = await listMarkedSqlFixtureUsers(admin);
    if (remaining.length === 0) return users.length;
    // Re-issue deletion for any still-visible marked identities. This also
    // catches fixtures left by a cancelled sibling run; final verification
    // remains mandatory and no unmarked account can enter this path.
    for (const user of remaining) {
      const fixtureFile = user.app_metadata?.fixture_file;
      const email = user.email ?? "";
      if (!FIXTURE_FILES.has(fixtureFile) || !/@example\.(?:invalid|com)$/i.test(email)) {
        throw new Error("Refusing SQL fixture cleanup retry: a marked user has an unexpected file or email identity.");
      }
      await admin.auth.admin.deleteUser(user.id);
    }
    await new Promise(resolve => setTimeout(resolve, 500 * (attempt + 1)));
  }
  throw new Error("SQL Auth fixture cleanup verification failed; marked Test users remain.");
}

const databaseUrl = process.env.SUPABASE_TEST_DB_URL;
if (!databaseUrl) throw new Error("SUPABASE_TEST_DB_URL is required");

const files = [
  ".github/tests/fk-index-migration-e2e.sql",
  ".github/tests/trigger-helper-execute-privileges-e2e.sql",
  ".github/tests/active-trip-uniqueness-e2e.sql",
  ".github/tests/lifecycle-e2e.sql",
  ".github/tests/daily-load-ledger-e2e.sql",
  ".github/tests/shipment-operations-e2e.sql",
  ".github/tests/road-vehicle-security-e2e.sql",
  ".github/tests/route-quota-e2e.sql",
  ".github/tests/cross-fleet-integrity-e2e.sql",
  // cross-fleet-preflight-detects-anomalies.sql is a pre-constraint migration test; the live Test schema already enforces these FKs.
  ".github/tests/query-plan-performance-e2e.sql",
  ".github/tests/vehicle-special-equipment-schema-e2e.sql",
  ".github/tests/task-assignment-eligibility-e2e.sql",
  ".github/tests/customer-master-e2e.sql",
  ".github/tests/multi-customer-distribution-e2e.sql",
];

const { databaseUrl: verifiedDatabaseUrl, url, anonKey, serviceRoleKey } = readConfig();
const admin = createAdminClient(url, serviceRoleKey);
if (process.argv.includes("--cleanup-only")) {
  const removed = await cleanupMarkedSqlFixtureUsers(admin);
  console.log(`Cleaned ${removed} marked disposable SQL Auth fixture user(s) through Auth Admin API.`);
  process.exit(0);
}
const staleRemoved = await cleanupMarkedSqlFixtureUsers(admin);
if (staleRemoved) {
  console.log(`Cleaned ${staleRemoved} stale disposable SQL Auth fixture user(s) before starting.`);
}
const client = new Client({
  connectionString: verifiedDatabaseUrl,
  ssl: { rejectUnauthorized: false },
  connectionTimeoutMillis: 15000,
  query_timeout: 120000,
});

try {
  await client.connect();

  // Emit a sanitized fingerprint of the actual PostgreSQL endpoint used by CI.
  // This distinguishes the writable Test primary from a stale/read-only replica
  // without ever printing connection credentials or the database URI.
  const target = await client.query(`
    select
      current_database() as database_name,
      current_user as database_user,
      inet_server_addr()::text as server_address,
      inet_server_port() as server_port,
      current_setting('application_name') as application_name,
      pg_is_in_recovery() as is_replica,
      exists (
        select 1 from supabase_migrations.schema_migrations
        where name = 'test_move_daily_plan_guard_into_driver_constraint_trigger_v4'
      ) as has_daily_plan_guard_migration,
      case
        when to_regprocedure('private.check_driver_state_after_driver_change()') is null then false
        else position('v_has_active_plan' in pg_get_functiondef(
          'private.check_driver_state_after_driver_change()'::regprocedure
        )) > 0
      end as has_active_daily_plan_trigger_guard
  `);
  console.log("Sanitized Test DB connection fingerprint:", JSON.stringify(target.rows[0]));

  for (const file of files) {
    const createdUsers = [];
    const createdStorageObjects = [];
    let testError;
    try {
      console.log(`Running rollback-only SQL test: ${file}`);
      let sql = await expandIncludes(file);
      sql = await prepareSqlFixtures(sql, file, admin, createdUsers);
      sql = await prepareStorageFixtures(sql, admin, createdStorageObjects);
      if (createdUsers.length) {
        console.log(`Created ${createdUsers.length} disposable Auth fixture user(s) through Auth Admin API for ${file}.`);
      }
      // These SQL scripts test PostgreSQL RLS with synthetic request.jwt.claim settings.
      // They are database-policy tests, not signed-token or Supabase Auth E2E tests.
      const results = await client.query(sql);
      if (file === ".github/tests/cross-fleet-integrity-e2e.sql") {
        const resultList = Array.isArray(results) ? results : [results];
        const preflight = resultList.find((result) =>
          result.fields?.some((field) => field.name === "relationship")
        );
        if (!preflight) {
          throw new Error("Cross-fleet preflight diagnostic did not return its expected result set");
        }
        if (preflight.rows.length !== 0) {
          throw new Error(`Cross-fleet preflight found ${preflight.rows.length} unexpected violation(s)`);
        }
        console.log("PASS: populated synthetic fixture has zero cross-fleet preflight findings");
      }
      if (file === ".github/tests/cross-fleet-preflight-detects-anomalies.sql") {
        const resultList = Array.isArray(results) ? results : [results];
        const preflight = resultList.find((result) =>
          result.fields?.some((field) => field.name === "relationship")
        );
        if (!preflight) {
          throw new Error("Anomaly preflight diagnostic did not return its expected result set");
        }
        if (
          preflight.rows.length !== 1 ||
          preflight.rows[0].relationship !== "tasks.assigned_driver_id"
        ) {
          throw new Error(
            `Expected exactly one tasks.assigned_driver_id anomaly; received ${preflight.rows.length} finding(s)`
          );
        }
        console.log("PASS: preflight detects the synthetic cross-fleet task-driver anomaly");
      }
      if (file === ".github/tests/query-plan-performance-e2e.sql") {
        const resultList = Array.isArray(results) ? results : [results];
        const plans = resultList.filter((result) =>
          result.fields?.some((field) => field.name === "QUERY PLAN")
        );
        if (plans.length !== 2) {
          throw new Error("Expected 2 EXPLAIN plans; received " + plans.length);
        }
        const expectedIndexes = [
          "idx_trucksafe_perf_tasks_fleet_status",
          "idx_trucksafe_perf_locations_trip_recorded",
        ];
        for (let index = 0; index < plans.length; index += 1) {
          const rawPlan = plans[index].rows[0]?.["QUERY PLAN"];
          const document = Array.isArray(rawPlan) ? rawPlan[0] : rawPlan;
          const indexNames = [];
          const visit = (node) => {
            if (!node || typeof node !== "object") return;
            if (node["Index Name"]) indexNames.push(node["Index Name"]);
            for (const child of node.Plans ?? []) visit(child);
          };
          visit(document?.Plan);
          if (!indexNames.includes(expectedIndexes[index])) {
            throw new Error("Expected query plan to use " + expectedIndexes[index] +
              "; found: " + (indexNames.join(", ") || "no index"));
          }
          if (document?.Plan?.["Actual Rows"] !== 100) {
            throw new Error("Expected 100 returned rows for " + expectedIndexes[index] +
              "; received " + document?.Plan?.["Actual Rows"]);
          }
          if (!Number.isFinite(document?.["Execution Time"])) {
            throw new Error("Missing execution time for " + expectedIndexes[index]);
          }
          console.log("PASS: " + expectedIndexes[index] + " used; 100 rows returned in " +
            document["Execution Time"].toFixed(3) + " ms");
        }
      }
      console.log(`PASS: ${file}`);
    } catch (error) {
      testError = error;
    } finally {
      // Ensure an interrupted multi-statement test cannot leave the connection in an open transaction.
      await client.query("ROLLBACK").catch(() => {});
      try {
        await deleteCreatedFixtureStorageObjects(admin, createdStorageObjects);
      } catch (cleanupError) {
        if (!testError) testError = cleanupError;
        else console.error("Storage fixture cleanup also failed:", cleanupError.message);
      }
      try {
        await deleteCreatedFixtureUsers(admin, createdUsers);
      } catch (cleanupError) {
        if (!testError) testError = cleanupError;
        else console.error("Auth fixture cleanup also failed:", cleanupError.message);
      }
    }
    if (testError) throw testError;
  }
} catch (error) {
  console.error("Database integration test failed:", error.message);
  if (error.code || error.position || error.where || error.detail || error.hint) {
    console.error("PostgreSQL diagnostic:", JSON.stringify({
      code: error.code ?? null,
      position: error.position ?? null,
      where: error.where ?? null,
      detail: error.detail ?? null,
      hint: error.hint ?? null,
      schema: error.schema ?? null,
      table: error.table ?? null,
      column: error.column ?? null,
      constraint: error.constraint ?? null
    }));
  }
  process.exitCode = 1;
} finally {
  await client.end().catch(() => {});
}
