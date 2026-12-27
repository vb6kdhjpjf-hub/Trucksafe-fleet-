import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

const source=readFileSync(new URL("../../supabase/functions/invite-driver/index.ts",import.meta.url),"utf8");

test("driver invitation requires a bounded JSON request and bounded bearer token",()=>{
 assert.match(source,/token\.length > 8192/);
 assert.match(source,/application\/json/);
 assert.match(source,/declaredLength > 8192/);
 assert.match(source,/req\.body\?\.getReader\(\)/);\n assert.match(source,/byteLength > 8192/);\n assert.match(source,/await reader\.cancel\(\)/);\n assert.match(source,/new TextDecoder\(\)\.decode\(bytes\)/);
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

