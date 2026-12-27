import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

const source=readFileSync(new URL("../../supabase/functions/invite-driver/index.ts",import.meta.url),"utf8");
const migration=readFileSync(new URL("../../supabase/migrations/20261227150000_driver_invitation_rate_limits_and_audit.sql",import.meta.url),"utf8");

test("driver invitation requires a bounded JSON request and bounded bearer token",()=>{
 assert.match(source,/token\.length > 8192/);
 assert.match(source,/application\/json/);
 assert.match(source,/declaredLength > 8192/);
 assert.match(source,/req\.body\?\.getReader\(\)/);
 assert.match(source,/byteLength > 8192/);
 assert.match(source,/await reader\.cancel\(\)/);
 assert.match(source,/new TextDecoder\(\)\.decode\(bytes\)/);
 assert.match(source,/Array\.isArray\(parsed\)/);
 assert.doesNotMatch(source,/req\.json\(\)/);
});

test("driver invitation remains authenticated, role-gated and active-driver-only",()=>{
 assert.match(source,/authClient\.auth\.getUser\(token\)/);
 assert.match(source,/\["owner", "fleet_manager"\]/);
 assert.ok(source.indexOf("const { data: membership")<source.indexOf('if (driver.status !== "active")'));
 assert.match(source,/driver\.status !== "active"/);
 assert.match(source,/הנהג לא נמצא או שאין הרשאה לפעולה/);
 assert.match(source,/driver\.user_id\) return respond\(409/);
});

test("driver invitation verifies compensating cleanup instead of ignoring rollback failures",()=>{
 assert.match(source,/userCleanupError/);
 assert.match(source,/membershipCleanupError/);
 assert.match(source,/ניקוי ההרשאות הזמניות לא הושלם/);
 assert.match(source,/Cache-Control": "no-store, max-age=0/);
});


test("driver invitations use durable actor/email quotas and append-only privacy-safe audit",()=>{
 assert.match(source,/consume_driver_invitation_quota/);
 assert.match(source,/hmacSha256Hex\(email, serviceRoleKey\)/);
 assert.match(source,/crypto\.subtle\.sign\("HMAC"/);
 assert.match(source,/event_type: "started"/);
 assert.match(source,/writeAudit\("success"/);
 assert.match(source,/writeAudit\("cleanup_failed"/);
 assert.doesNotMatch(source,/driver_invitation_audit"\)\.update/);
 assert.match(migration,/pg_advisory_xact_lock/);
 assert.match(migration,/interval '15 minutes'/);
 assert.match(migration,/interval '24 hours'/);
 assert.match(migration,/driver_invitation_rate_limit_events/);
 assert.match(migration,/revoke all on public\.driver_invitation_audit from public,anon,authenticated/);
 assert.match(migration,/grant select,insert on public\.driver_invitation_audit to service_role/);
 assert.match(migration,/grant select on public\.driver_invitation_audit to authenticated/);
 assert.match(migration,/private\.has_fleet_role\(\s*driver_invitation_audit\.fleet_id/);
 assert.match(migration,/array\['owner','fleet_manager'\]::text\[\]/);
 assert.match(migration,/revoke all on function public\.consume_driver_invitation_quota/);
 assert.match(migration,/grant execute on function public\.consume_driver_invitation_quota\(uuid,uuid,text\) to service_role/);
 assert.doesNotMatch(migration,/grant .*driver_invitation_audit to authenticated/i);
});

test("driver invitation CORS is restricted to TruckSafe app origins",()=>{
 assert.doesNotMatch(source,/Access-Control-Allow-Origin": "\*"/);
 assert.match(source,/trucksafe-fleet-v1\.vercel\.app/);
 assert.match(source,/trucksafe-fleet-v1-\[a-z0-9-\]\+\\\.vercel\\\.app/);
 assert.match(source,/Origin not allowed/);
 assert.match(source,/Vary": "Origin"/);
});

test("driver invitation quota migration is complete, syntactically balanced and uniquely versioned",()=>{
 assert.match(migration,/p_email_hash !~ '\^\[0-9a-f\]\{64\}\$' then/);
 assert.equal((migration.match(/\\bbegin;/g)||[]).length,1);
 assert.equal((migration.match(/\\bcommit;/g)||[]).length,1);
 assert.ok(migration.trimEnd().endsWith("commit;"));
 assert.doesNotMatch(migration,/^ then$/m);
});
