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
const table = "trucksafe_race_probe_" + randomUUID().replaceAll("-", "");
const quoted = '"' + table + '"';
let created = false;
try {
  await Promise.all(clients.map(c => c.connect()));
  await clients[0].query(`CREATE TABLE public.${quoted} (key text PRIMARY KEY, claimant text NOT NULL)`);
  created = true;
  // PostgreSQL's real unique index arbitrates the race across independent sessions.
  let readyCount = 0;
  let release;
  const gate = new Promise(resolve => release = resolve);
  const contenders = clients.map((client, i) => (async () => {
    await client.query("BEGIN");
    readyCount += 1;
    if (readyCount === clients.length) release();
    await gate; // Both independent transactions are open before either insert starts.
    try {
      await client.query(`INSERT INTO public.${quoted}(key, claimant) VALUES ($1,$2)`, ["same-active-assignment", "session-" + i]);
      await client.query("COMMIT");
      return { outcome: "inserted" };
    } catch (error) {
      await client.query("ROLLBACK").catch(() => {});
      if (error.code === "23505") return { outcome: "unique_rejected" };
      throw error;
    }
  })());
  release();
  const outcomes = await Promise.all(contenders);
  assert.equal(outcomes.filter(x => x.outcome === "inserted").length, 1, JSON.stringify(outcomes));
  assert.equal(outcomes.filter(x => x.outcome === "unique_rejected").length, 1, JSON.stringify(outcomes));
  const persisted = await clients[0].query(`SELECT count(*)::int AS n FROM public.${quoted} WHERE key=$1`, ["same-active-assignment"]);
  assert.equal(persisted.rows[0].n, 1);
  console.log("PASS: two independent PostgreSQL sessions raced; exactly one committed and one received unique_violation (23505).");
  console.log("Scope: isolated concurrency proof of unique-index arbitration only; not RPC/trigger lock-order or hosted DB validation.");
} finally {
  if (created) await clients[0].query(`DROP TABLE IF EXISTS public.${quoted}`).catch(() => {});
  await Promise.all(clients.map(c => c.end().catch(() => {})));
}
