import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

const migration=readFileSync(new URL("../../supabase/migrations/20261224123000_add_fleet_compliance_documents_and_trailers.sql",import.meta.url),"utf8");
const docs=readFileSync(new URL("../../app/documents/page.js",import.meta.url),"utf8");
const trailers=readFileSync(new URL("../../app/trailers/page.js",import.meta.url),"utf8");
const dashboard=readFileSync(new URL("../../app/page.js",import.meta.url),"utf8");

test("compliance documents use private storage and bounded file types",()=>{
 assert.ok(migration.includes("values ('fleet-compliance-documents','fleet-compliance-documents',false,10485760"));
 assert.match(migration,/application\/pdf/);
 assert.match(migration,/fleet_compliance_documents_upload/);
 assert.match(migration,/fleet_compliance_documents_read/);
 assert.match(migration,/verification_status <> 'verified' or/);
});

test("document metadata is fleet scoped, reviewable and auditable",()=>{
 assert.match(migration,/fleet_documents_vehicle_same_fleet_fkey/);
 assert.match(migration,/fleet_documents_driver_same_fleet_fkey/);
 assert.match(migration,/fleet_documents_trailer_same_fleet_fkey/);
 assert.match(migration,/fleet_compliance_document_audit/);
 assert.match(migration,/Only authorized fleet compliance reviewers/);
 assert.match(migration,/Deliberately no DELETE policy/);
});

test("document UI validates file type and size and requires human verification",()=>{
 assert.match(docs,/MAX_FILE_BYTES = 10 \* 1024 \* 1024/);
 assert.match(docs,/MIME_TYPES\.includes\(file\.type\)/);
 assert.match(docs,/verification_status:"verified"/);
 assert.match(docs,/verification_note:note/);
 assert.match(docs,/אינו נחשב מאומת עד לאישור מורשה/);
 assert.match(docs,/requiresExpiry&&!expiresAt/);
 assert.match(docs,/לא ניתן לאשר מסמך שפג תוקפו/);
});

test("trailer management captures legal dates, dimensions and fleet assignment",()=>{
 for(const field of ["registration_number","gross_weight_kg","tare_weight_kg","length_cm","width_cm","height_cm","axle_count","test_due_at","insurance_due_at","registration_due_at","assigned_vehicle_id"]) assert.match(trailers,new RegExp(field));
 assert.match(migration,/trailers_assigned_vehicle_same_fleet_fkey/);
});

test("dashboard exposes document center and trailer management",()=>{
 assert.match(dashboard,/<a href="\/trailers">ניהול נגררים<\/a>/);
 assert.match(dashboard,/<a href="\/documents">מרכז מסמכים<\/a>/);
});

const grantsMigration=readFileSync(new URL("../../supabase/migrations/20261224133000_grant_compliance_table_privileges.sql",import.meta.url),"utf8");
const trailerSyncMigration=readFileSync(new URL("../../supabase/migrations/20261224130000_sync_vehicle_trailer_count.sql",import.meta.url),"utf8");
test("new tables receive only the minimum authenticated privileges",()=>{
 assert.match(grantsMigration,/grant select,insert,update on public\.trailers to authenticated/i);
 assert.match(grantsMigration,/grant select,insert,update on public\.fleet_compliance_documents to authenticated/i);
 assert.match(grantsMigration,/grant select on public\.fleet_compliance_document_audit to authenticated/i);
 assert.doesNotMatch(grantsMigration,/grant delete|grant all|grant truncate/i);
});
test("trailer assignments synchronize vehicle trailer_count through a trigger",()=>{
 assert.match(trailerSyncMigration,/sync_vehicle_trailer_count_trigger/);
 assert.match(trailerSyncMigration,/set trailer_count =/);
 assert.match(trailerSyncMigration,/registration review/i);
});
