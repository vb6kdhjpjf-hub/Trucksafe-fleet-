import assert from "node:assert/strict";
import { randomUUID } from "node:crypto";
import { Client } from "pg";

// This harness is intentionally restricted to the disposable local Supabase
// PostgreSQL endpoint created by local-migration-replay.yml. Never point it at
// hosted Test or Production.
const raw = process.env.LOCAL_DB_URL;
if (!raw) throw new Error("LOCAL_DB_URL is required.");
const endpoint = new URL(raw);
if (!["postgres:", "postgresql:"].includes(endpoint.protocol) ||
    endpoint.hostname !== "127.0.0.1" || endpoint.port !== "55432" ||
    endpoint.pathname !== "/postgres" ||
    /yxxrgblpqzhnnyojbwcr|jqebxlhhffwiebijiug/i.test(raw)) {
  throw new Error("Refusing concurrency test: only 127.0.0.1:55432/postgres disposable local DB is permitted.");
}
const clients = [new Client({ connectionString: raw, ssl: false }), new Client({ connectionString: raw, ssl: false })];
const table = "tsrace_" + randomUUID().replaceAll("-", "");
const quoted = '"' + table + '"';
let created = false;
try {
  await Promise.all(clients.map(c => c.connect()));
  await clients[0].query(`CREATE TABLE public.${quoted} (
    trip_id uuid PRIMARY KEY,
    driver_id uuid NOT NULL,
    vehicle_id uuid NOT NULL,
    task_id uuid,
    status text NOT NULL
  )`);
  created = true;
  await clients[0].query(`CREATE UNIQUE INDEX ${table}_driver_active ON public.${quoted}(driver_id) WHERE status='active'`);
  await clients[0].query(`CREATE UNIQUE INDEX ${table}_vehicle_active ON public.${quoted}(vehicle_id) WHERE status='active'`);
  await clients[0].query(`CREATE UNIQUE INDEX ${table}_task_active ON public.${quoted}(task_id) WHERE status='active' AND task_id IS NOT NULL`);
  // Race the same active driver from two independent, already-open transactions.
  const driver = randomUUID();
  let readyCount = 0;
  let release;
  const gate = new Promise(resolve => release = resolve);
  const contenders = clients.map((client, i) => (async () => {
    await client.query("BEGIN");
    readyCount += 1;
    if (readyCount === clients.length) release();
    await gate;
    try {
      await client.query(`INSERT INTO public.${quoted}(trip_id,driver_id,vehicle_id,task_id,status) VALUES ($1,$2,$3,$4,'active')`, [randomUUID(), driver, randomUUID(), randomUUID()]);
      await client.query("COMMIT");
      return "inserted";
    } catch (error) {
      await client.query("ROLLBACK").catch(() => {});
      if (error.code === "23505") return "unique_rejected";
      throw error;
    }
  })());
  const outcomes = await Promise.all(contenders);
  assert.equal(outcomes.filter(x => x === "inserted").length, 1, JSON.stringify(outcomes));
  assert.equal(outcomes.filter(x => x === "unique_rejected").length, 1, JSON.stringify(outcomes));
  const winner = (await clients[0].query(`SELECT driver_id,vehicle_id,task_id FROM public.${quoted} WHERE driver_id=$1 AND status='active'`, [driver])).rows[0];
  assert.ok(winner, "one active driver assignment must persist");
  // The same assignment keys are legal for non-active history, matching the partial predicates.
  await clients[0].query(`INSERT INTO public.${quoted}(trip_id,driver_id,vehicle_id,task_id,status) VALUES ($1,$2,$3,$4,'completed'),($5,$2,$6,$7,'planned')`, [randomUUID(),driver,winner.vehicle_id,winner.task_id,randomUUID(),randomUUID(),randomUUID()]);
  async function mustReject(label, values) {
    let rejected = false;
    try { await clients[0].query(`INSERT INTO public.${quoted}(trip_id,driver_id,vehicle_id,task_id,status) VALUES ($1,$2,$3,$4,'active')`, values); }
    catch (error) { if (error.code !== "23505") throw error; rejected = true; }
    assert.ok(rejected, label + " active uniqueness must reject duplicates");
  }
  await mustReject("driver", [randomUUID(),randomUUID(),randomUUID(),randomUUID()].map((v,i)=>i===0?v:i===1?driver:v));
  await mustReject("vehicle", [randomUUID(),randomUUID(),winner.vehicle_id,randomUUID()]);
  await mustReject("task", [randomUUID(),randomUUID(),randomUUID(),winner.task_id]);
  await clients[0].query("INSERT INTO public." + quoted + "(trip_id,driver_id,vehicle_id,task_id,status) VALUES ($1,$2,$3,NULL,'active'),($4,$5,$6,NULL,'active')", [randomUUID(),randomUUID(),randomUUID(),randomUUID(),randomUUID(),randomUUID()]);
  const nullTaskCount = await clients[0].query("SELECT count(*)::int AS count FROM public." + quoted + " WHERE status='active' AND task_id IS NULL");
  assert.equal(nullTaskCount.rows[0].count, 2, "multiple active trips with NULL task_id must be allowed");
  console.log("PASS: two concurrent sessions produced exactly one active driver assignment; active driver/vehicle/task partial indexes reject duplicates while planned/completed history is allowed.");
  console.log("Scope: isolated local PostgreSQL partial-index concurrency and predicate probe; not RPC/trigger lock-order or hosted DB validation.");
} finally {
  if (created) await clients[0].query(`DROP TABLE IF EXISTS public.${quoted}`).catch(() => {});
  await Promise.all(clients.map(c => c.end().catch(() => {})));
}
