import assert from "node:assert/strict";
import test from "node:test";
import { handleCreateEnterpriseImportJob, handleGetEnterpriseImportJob } from "../../lib/enterprise-import-jobs-api.mjs";

const userId = "00000000-0000-4000-8000-000000000001";
const fleetId = "00000000-0000-4000-8000-000000000002";
const jobId = "00000000-0000-4000-8000-000000000003";
const idempotencyKey = "00000000-0000-4000-8000-000000000004";
const env = {
  NEXT_PUBLIC_SUPABASE_URL: "https://example.supabase.co",
  NEXT_PUBLIC_SUPABASE_ANON_KEY: "public-test-key"
};
const requestBody = () => ({
  fleetId, sourceType: "file_bundle", sourceLabel: "Migration from legacy TMS",
  datasetKeys: ["vehicles", "drivers"], idempotencyKey
});

function fixture({ role = "owner", rpcData, rpcError = null } = {}) {
  const calls = { auth: [], membership: [], rpc: [] };
  const supabase = {
    auth: { getUser: async token => {
      calls.auth.push(token);
      return { data: { user: { id: userId } }, error: null };
    } },
    from(table) {
      calls.membership.push(["from", table]);
      const query = {
        select(columns) { calls.membership.push(["select", columns]); return this; },
        eq(column, value) { calls.membership.push(["eq", column, value]); return this; },
        maybeSingle: async () => ({
          data: role ? { fleet_id: fleetId, role } : null,
          error: null
        })
      };
      return query;
    },
    rpc: async (name, args) => {
      calls.rpc.push([name, args]);
      return { data: rpcData ?? {
        job_id: jobId, state: "draft", revision: 1,
        dataset_keys: ["drivers", "vehicles"], replayed: false
      }, error: rpcError };
    }
  };
  const createSupabaseClient = (url, key, options) => {
    calls.client = { url, key, options };
    return supabase;
  };
  return { calls, createSupabaseClient };
}

function request(body = requestBody(), headers = {}) {
  return new Request("https://app.test/api/enterprise-import/jobs", {
    method: "POST",
    headers: { "content-type": "application/json", authorization: "Bearer signed.jwt.token", ...headers },
    body: JSON.stringify(body)
  });
}

test("creates a tenant-scoped draft using verified Auth and an owner-checked RLS client", async () => {
  const f = fixture();
  const result = await handleCreateEnterpriseImportJob(request(), { env, createSupabaseClient: f.createSupabaseClient });
  assert.equal(result.status, 201);
  assert.deepEqual(result.body.job, {
    id: jobId, state: "draft", revision: 1, dataset_keys: ["drivers", "vehicles"], replayed: false
  });
  assert.equal(f.calls.auth[0], "signed.jwt.token");
  assert.deepEqual(f.calls.rpc[0], ["create_enterprise_import_job", {
    p_fleet_id: fleetId,
    p_source_type: "file_bundle",
    p_source_label: "Migration from legacy TMS",
    p_dataset_keys: ["vehicles", "drivers"],
    p_idempotency_key: idempotencyKey
  }]);
  assert.equal(f.calls.client.options.global.headers.Authorization, "Bearer signed.jwt.token");
});

test("does not allow a non-owner to create an enterprise import job", async () => {
  const f = fixture({ role: "fleet_manager" });
  const result = await handleCreateEnterpriseImportJob(request(), { env, createSupabaseClient: f.createSupabaseClient });
  assert.equal(result.status, 403);
  assert.equal(result.body.error, "migration_permission_required");
  assert.equal(f.calls.rpc.length, 0);
});

test("rejects unsupported sources, unknown fields, invalid datasets and malformed idempotency keys", async () => {
  const invalid = [
    { ...requestBody(), sourceType: "adapter" },
    { ...requestBody(), createdBy: userId },
    { ...requestBody(), datasetKeys: ["vehicles", "vehicles"] },
    { ...requestBody(), datasetKeys: ["not_a_dataset"] },
    { ...requestBody(), idempotencyKey: "not-a-uuid" },
    { ...requestBody(), sourceLabel: "x".repeat(121) },
    { ...requestBody(), sourceLabel: "bad\nlabel" }
  ];
  for (const body of invalid) {
    const f = fixture();
    const result = await handleCreateEnterpriseImportJob(request(body), { env, createSupabaseClient: f.createSupabaseClient });
    assert.equal(result.status, 400);
    assert.equal(f.calls.rpc.length, 0);
  }
});

test("rejects missing credentials and wrong content type before database writes", async () => {
  let created = false;
  const createSupabaseClient = () => { created = true; throw new Error("must not create"); };
  const noAuth = new Request("https://app.test/api/enterprise-import/jobs", {
    method: "POST", headers: { "content-type": "application/json" }, body: JSON.stringify(requestBody())
  });
  const authResult = await handleCreateEnterpriseImportJob(noAuth, { env, createSupabaseClient });
  assert.equal(authResult.status, 401);
  assert.equal(created, false);

  const wrongType = await handleCreateEnterpriseImportJob(new Request("https://app.test/api/enterprise-import/jobs", {
    method: "POST", headers: { authorization: "Bearer token", "content-type": "text/plain" }, body: "x"
  }), { env, createSupabaseClient });
  assert.equal(wrongType.status, 415);
  assert.equal(created, false);
});

test("normalizes idempotency UUIDs before invoking the database", async () => {
  const f = fixture();
  const body = { ...requestBody(), idempotencyKey: idempotencyKey.toUpperCase() };
  const result = await handleCreateEnterpriseImportJob(request(body), { env, createSupabaseClient: f.createSupabaseClient });
  assert.equal(result.status, 201);
  assert.equal(f.calls.rpc[0][1].p_idempotency_key, idempotencyKey);
});

test("rejects an oversized JSON request before any RPC", async () => {
  const f = fixture();
  const body = { ...requestBody(), extra: "x".repeat(5000) };
  const result = await handleCreateEnterpriseImportJob(request(body), { env, createSupabaseClient: f.createSupabaseClient });
  assert.equal(result.status, 413);
  assert.equal(f.calls.rpc.length, 0);
});

test("returns the existing advanced job state on an idempotent retry", async () => {
  const f = fixture({ rpcData: {
    job_id: jobId, state: "completed", revision: 4,
    dataset_keys: ["drivers", "vehicles"], replayed: true
  } });
  const result = await handleCreateEnterpriseImportJob(request(), { env, createSupabaseClient: f.createSupabaseClient });
  assert.equal(result.status, 200);
  assert.equal(result.body.job.state, "completed");
  assert.equal(result.body.job.revision, 4);
  assert.equal(result.body.job.replayed, true);
});

test("maps database authorization and validation errors without leaking backend details", async () => {
  const denied = fixture({ rpcError: { code: "42501", message: "private policy detail" } });
  const deniedResult = await handleCreateEnterpriseImportJob(request(), { env, createSupabaseClient: denied.createSupabaseClient });
  assert.equal(deniedResult.status, 403);
  assert.equal(JSON.stringify(deniedResult).includes("private policy detail"), false);

  const invalid = fixture({ rpcError: { code: "22023", message: "private SQL detail" } });
  const invalidResult = await handleCreateEnterpriseImportJob(request(), { env, createSupabaseClient: invalid.createSupabaseClient });
  assert.equal(invalidResult.status, 400);
  assert.equal(JSON.stringify(invalidResult).includes("private SQL detail"), false);
});

function readFixture({ role = "owner", jobData, datasetData, jobError = null, datasetError = null } = {}) {
  const calls = { auth: [], tables: [] };
  const supabase = {
    auth: { getUser: async token => {
      calls.auth.push(token);
      return { data: { user: { id: userId } }, error: null };
    } },
    from(table) {
      calls.tables.push(table);
      if (table === "fleet_members") {
        const query = {
          select() { return this; },
          eq() { return this; },
          maybeSingle: async () => ({ data: role ? { fleet_id: fleetId, role } : null, error: null })
        };
        return query;
      }
      if (table === "enterprise_import_jobs") {
        const query = {
          select() { return this; },
          eq() { return this; },
          maybeSingle: async () => ({ data: jobData === undefined ? {
            id: jobId, state: "draft", revision: 1, source_type: "file_bundle",
            source_label: "Legacy TMS migration", created_at: "2026-12-28T06:00:00Z",
            updated_at: "2026-12-28T06:00:00Z", object_key: "must_not_be_returned"
          } : jobData, error: jobError })
        };
        return query;
      }
      if (table === "enterprise_import_datasets") {
        const query = {
          select() { return this; },
          eq() { return this; },
          order: async () => ({
            data: datasetData === undefined ? [{
              dataset_key: "vehicles", state: "pending", discovered_count: 0,
              accepted_count: 0, rejected_count: 0, duplicate_count: 0,
              review_required_count: 0, safe_error_code: null,
              updated_at: "2026-12-28T06:00:00Z", checkpoint: { secret: "must_not_be_returned" }
            }] : datasetData,
            error: datasetError
          })
        };
        return query;
      }
      throw new Error("Unexpected table " + table);
    }
  };
  return {
    calls,
    createSupabaseClient: () => supabase
  };
}

function readRequest(extra = "") {
  return new Request("https://app.test/api/enterprise-import/jobs/" + jobId + "?fleetId=" + fleetId + extra, {
    method: "GET",
    headers: { authorization: "Bearer signed.jwt.token" }
  });
}

test("reads only safe job progress for the selected fleet owner", async () => {
  const f = readFixture();
  const result = await handleGetEnterpriseImportJob(readRequest(), jobId, { env, createSupabaseClient: f.createSupabaseClient });
  assert.equal(result.status, 200);
  assert.equal(result.body.job.id, jobId);
  assert.equal(result.body.job.datasets[0].key, "vehicles");
  assert.equal(result.body.job.datasets[0].discovered, 0);
  assert.equal(result.body.job.datasets[0].safe_error_code, null);
  assert.equal(JSON.stringify(result.body).includes("must_not_be_returned"), false);
  assert.deepEqual(f.calls.tables, ["fleet_members", "enterprise_import_jobs", "enterprise_import_datasets"]);
  assert.equal(result.headers["Cache-Control"], "no-store, max-age=0");
});

test("hides a job that does not exist in the selected fleet", async () => {
  const f = readFixture({ jobData: null });
  const result = await handleGetEnterpriseImportJob(readRequest(), jobId, { env, createSupabaseClient: f.createSupabaseClient });
  assert.equal(result.status, 404);
  assert.deepEqual(f.calls.tables, ["fleet_members", "enterprise_import_jobs"]);
});

test("denies non-owners before reading enterprise import metadata", async () => {
  const f = readFixture({ role: "fleet_manager" });
  const result = await handleGetEnterpriseImportJob(readRequest(), jobId, { env, createSupabaseClient: f.createSupabaseClient });
  assert.equal(result.status, 403);
  assert.deepEqual(f.calls.tables, ["fleet_members"]);
});

test("rejects malformed job IDs and unrecognized query parameters", async () => {
  const f = readFixture();
  const badId = await handleGetEnterpriseImportJob(readRequest(), "not-a-uuid", { env, createSupabaseClient: f.createSupabaseClient });
  assert.equal(badId.status, 400);
  const badQuery = await handleGetEnterpriseImportJob(readRequest("&debug=true"), jobId, { env, createSupabaseClient: f.createSupabaseClient });
  assert.equal(badQuery.status, 400);
  assert.deepEqual(f.calls.tables, []);
});

test("fails closed on malformed dataset progress and backend errors", async () => {
  const malformed = readFixture({ datasetData: [{
    dataset_key: "vehicles", state: "pending", discovered_count: -1,
    accepted_count: 0, rejected_count: 0, duplicate_count: 0,
    review_required_count: 0, safe_error_code: null
  }] });
  const malformedResult = await handleGetEnterpriseImportJob(readRequest(), jobId, { env, createSupabaseClient: malformed.createSupabaseClient });
  assert.equal(malformedResult.status, 503);

  const failed = readFixture({ jobError: { message: "private database detail" } });
  const failedResult = await handleGetEnterpriseImportJob(readRequest(), jobId, { env, createSupabaseClient: failed.createSupabaseClient });
  assert.equal(failedResult.status, 503);
  assert.equal(JSON.stringify(failedResult).includes("private database detail"), false);
});
