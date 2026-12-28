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
 assert.match(docs,/vehicle_id:entityType==="vehicle"\|\|entityType==="equipment"\?entityId:null/);
 assert.match(docs,/equipment:\s*\[/);
 assert.match(docs,/אינו נחשב מאומת עד לאישור מורשה/);
 assert.match(docs,/requiresExpiry&&!expiresAt/);
 assert.match(docs,/לא ניתן לאשר מסמך שפג תוקפו/);
});

test("trailer management captures legal dates, dimensions and fleet assignment",()=>{
 for(const field of ["registration_number","gross_weight_kg","tare_weight_kg","length_cm","width_cm","height_cm","axle_count","test_due_at","insurance_due_at","registration_due_at","assigned_vehicle_id"]) assert.match(trailers,new RegExp(field));
 assert.match(migration,/trailers_assigned_vehicle_same_fleet_fkey/);
});

test("trailer loading and authentication are bounded and save submissions are idempotently guarded",()=>{
 assert.match(trailers,/function withTimeout\(promise,ms,message\)/);
 assert.match(trailers,/טעינת הנגררים ארכה יותר מדי/);
 assert.match(trailers,/בדיקת ההתחברות ארכה יותר מדי/);
 assert.match(trailers,/טעינת סביבת החברה ארכה יותר מדי/);
 assert.match(trailers,/saveInFlightRef=useRef\(null\)/);
 assert.match(trailers,/busy\|\|saveInFlightRef\.current/);
 assert.match(trailers,/נגרר נשמר בהצלחה, אך הרשימה לא התרעננה/);
 assert.match(trailers,/maxLength=\{key==="registration_number"\?32:undefined\}/);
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

const tripGateMigration=readFileSync(new URL("../../supabase/migrations/20261224140000_enforce_verified_documents_for_active_trips.sql",import.meta.url),"utf8");
test("active trip creation and activation require verified current driver and vehicle evidence",()=>{
 assert.match(tripGateMigration,/before insert or update of status on public\.trips/i);
 assert.match(tripGateMigration,/driver_license/);
 assert.match(tripGateMigration,/vehicle_test/);
 assert.match(tripGateMigration,/vehicle_insurance/);
 assert.match(tripGateMigration,/registration_verification_status is distinct from 'verified'/);
 assert.match(tripGateMigration,/storage\.objects/);
 assert.match(tripGateMigration,/sync_verified_compliance_document_expiry_trigger/);
});
test("assigned trailers require matching verified documents and physical configuration",()=>{
 for(const type of ["trailer_registration","trailer_test","trailer_insurance"]) assert.ok(tripGateMigration.includes(type));
 assert.match(tripGateMigration,/v_trailer_count<>v_vehicle\.trailer_count/);
 assert.match(tripGateMigration,/gross_weight_kg is null/);
 assert.match(tripGateMigration,/length_cm is null or t\.width_cm is null or t\.height_cm is null/);
 assert.match(tripGateMigration,/sync_trailer_trip_status_trigger/);
});

const nonExpiringMigration=readFileSync(new URL("../../supabase/migrations/20261224143000_allow_nonexpiring_document_verification.sql",import.meta.url),"utf8");
test("non-expiring invoices and equipment manuals can be reviewed without expiry dates",()=>{
 assert.match(nonExpiringMigration,/new\.document_type in \('vehicle_test','vehicle_insurance','vehicle_registration','driver_license','driver_permit','driver_medical_certificate','trailer_registration','trailer_test','trailer_insurance'\)/);
 assert.match(nonExpiringMigration,/new\.verified_by is distinct from auth\.uid\(\)/);
});

const indexMigration=readFileSync(new URL("../../supabase/migrations/20261224145000_index_compliance_document_foreign_keys.sql",import.meta.url),"utf8");
test("compliance document foreign keys have supporting indexes",()=>{
 for(const indexName of ["fleet_documents_uploaded_by_idx","fleet_documents_verified_by_idx","fleet_documents_maintenance_fk_idx","fleet_document_audit_document_fk_idx","fleet_document_audit_actor_fk_idx"]) assert.ok(indexMigration.includes(indexName));
});

test("fleet compliance dashboard surfaces missing, expired and mismatched documents",()=>{
 assert.match(docs,/const complianceAlerts=useMemo/);
 assert.match(docs,/תאריך התוקף אינו תואם למסמך המאומת/);
 assert.match(docs,/פג תוקף/);
 assert.match(docs,/התראות מסמכים ותוקף/);
 assert.match(docs,/השלמת מסמך/);
});
test("compliance alerts surface unavailable vehicles and trailers that cannot start a new trip",()=>{
 assert.match(docs,/select\("id,registration_number,make,model,status,test_due_at/);
 assert.match(docs,/!\["available","assigned"\]\.includes\(v\.status\)/);
 assert.match(docs,/הרכב כבר בנסיעה פעילה/);
 assert.match(docs,/t\.status==="in_use"/);
 assert.match(docs,/הנגרר בשימוש ואינו זמין לנסיעה חדשה/);
 assert.match(docs,/הנגרר מסומן כמשויך אך לא הוגדר לו רכב גורר/);
});

test("trailer alerts include missing physical dimensions and inactive status",()=>{
 assert.match(docs,/חסרים משקל או מידות הנדרשים לבדיקת שילוב גרירה/);
 assert.match(docs,/הנגרר אינו פעיל/);
});

const integrityMigration=readFileSync(new URL("../../supabase/migrations/20261224150000_harden_compliance_document_integrity.sql",import.meta.url),"utf8");
test("database binds document type to entity and requires expiry for regulated evidence",()=>{
 assert.match(integrityMigration,/fleet_documents_type_matches_entity/);
 assert.match(integrityMigration,/fleet_documents_required_expiry/);
 assert.match(integrityMigration,/fleet_documents_metadata_bounds/);
});
const immutableMetadataMigration=readFileSync(new URL("../../supabase/migrations/20261227083234_lock_compliance_document_file_metadata.sql",import.meta.url),"utf8");
test("uploaded compliance file identity and metadata cannot be silently rewritten or unarchived",()=>{
 for(const field of ["fleet_id","entity_type","vehicle_id","driver_id","trailer_id","maintenance_record_id","document_type","title","file_path","original_filename","mime_type","file_size_bytes","document_number","issued_at","expires_at","uploaded_by","uploaded_at"]) {
  assert.match(immutableMetadataMigration,new RegExp("new\\."+field+"\\s+is distinct from old\\."+field));
 }
 assert.match(immutableMetadataMigration,/old\.archived_at is not null and new\.archived_at is distinct from old\.archived_at/);
 assert.match(immutableMetadataMigration,/before update on public\.fleet_compliance_documents/);
});

test("document metadata cannot be detached from its private object or another fleet entity",()=>{
 assert.match(integrityMigration,/Document storage path must be bound to its fleet, entity and document identifiers/);
 assert.match(integrityMigration,/Stored document object, MIME type and byte size must match/);
 assert.match(integrityMigration,/Document ownership and storage path are immutable/);
});
test("trailer records reject invalid types, blank registration and tare above gross weight",()=>{
 assert.match(integrityMigration,/trailers_registration_nonempty/);
 assert.match(integrityMigration,/trailers_type_allowed/);
 assert.match(integrityMigration,/trailers_tare_not_over_gross/);
});


test("compliance alert completion action scrolls the upload form into view on mobile",()=>{
 assert.match(docs,/document\.getElementById\("document-upload-panel"\)\?\.scrollIntoView\(\{\s*behavior:\s*"smooth",\s*block:\s*"start"\s*\}\)/);
 assert.match(docs,/id="document-upload-panel"/);
});


const cleanupMigration=readFileSync(new URL("../../supabase/migrations/20261224113238_allow_safety_manager_cleanup_of_unreferenced_compliance_uploads.sql",import.meta.url),"utf8");
const driverReadPolicyMigration=readFileSync(new URL("../../supabase/migrations/20261227083229_harden_compliance_document_driver_read_policy.sql",import.meta.url),"utf8");
test("safety managers can clean up only unreferenced failed compliance uploads",()=>{
 assert.match(cleanupMigration,/fleet_compliance_documents_delete_unreferenced/);
 assert.match(cleanupMigration,/array\['owner','fleet_manager','safety_manager'\]/);
 assert.match(cleanupMigration,/not exists\s*\(\s*select 1\s*from public\.fleet_compliance_documents/i);
});

test("compliance workspace paginates every fleet table and refuses silent truncation",()=>{
 assert.match(docs,/async function fetchAllRows\(queryFactory,pageSize=500,maxRows=10000\)/);
 assert.match(docs,/queryFactory\(\)\.range\(offset,Math\.min\(offset\+pageSize-1,maxRows-1\)\)/);
 assert.match(docs,/queryFactory\(\)\.range\(maxRows,maxRows\)/);
 assert.match(docs,/היקף הרשומות עבר את מגבלת הטעינה הבטוחה/);
 assert.equal((docs.match(/fetchAllRows\(\(\)=>supabase\.from\(/g)||[]).length,5);
 assert.match(docs,/\.order\("uploaded_at",\{ascending:false\}\)\.order\("id"\)/);
 assert.match(docs,/30000,"טעינת נתוני הצי ארכה יותר מדי/);
});

test("document center bounds session, workspace and list loading time",()=>{
 assert.match(docs,/function withTimeout\(promise, ms, message\)/);
 assert.match(docs,/withTimeout\(Promise\.all\(\[/);
 assert.match(docs,/בדיקת ההתחברות ארכה יותר מדי/);
 assert.match(docs,/טעינת סביבת החברה ארכה יותר מדי/);
});

test("document upload validates metadata bounds and cleans up a failed temporary object",()=>{
 assert.match(docs,/file\.name\.length>255/);
 assert.match(docs,/title\.trim\(\)\.length>160/);
 assert.match(docs,/documentNumber\.trim\(\)\.length>128/);
 assert.match(docs,/if\(uploadError\)\{[\s\S]*?storage\.from\(BUCKET\)\.remove\(\[path\]\)/);
 assert.match(docs,/לא ניתן לנקות את הקובץ לאחר דחיית השמירה/);
 assert.match(docs,/maxLength=\{160\}/);
 assert.match(docs,/maxLength=\{128\}/);
 assert.match(docs,/maxLength=\{1000\}/);
 assert.match(docs,/note\.length>1000/);
});

test("document upload prevents duplicate submits and verifies ambiguous database outcomes before cleanup",()=>{
 assert.match(docs,/uploadInFlightRef=useRef\(null\)/);
 assert.match(docs,/uploadInFlightRef\.current\)return/);
 assert.match(docs,/const uploadLockToken=\{\};uploadInFlightRef\.current=uploadLockToken/);
 assert.match(docs,/select\("id,file_path"\)\.eq\("id",documentId\)\.eq\("fleet_id",fleetId\)\.maybeSingle\(\)/);
 assert.match(docs,/לא ניתן לוודא אם המסמך נשמר/);
 assert.match(docs,/לא ניתן לנקות את הקובץ לאחר דחיית השמירה/);
 assert.match(docs,/finally\{\s*if\(!preserveUploadLock&&uploadInFlightRef\.current===uploadLockToken\)uploadInFlightRef\.current=null/);
});

test("compliance alerts prefer a verified document matching the entity's current legal expiry",()=>{
 assert.match(docs,/const findComplianceDocument=\(entityType,entityId,documentType,dueDate=null\)=>/);
 assert.match(docs,/doc\.verification_status==="verified"&&\(!dueDate\|\|doc\.expires_at===dueDate\)/);
 assert.match(docs,/findComplianceDocument\("vehicle",v\.id,"vehicle_test",v\.test_due_at\)/);
 assert.match(docs,/findComplianceDocument\("driver",d\.id,"driver_license",d\.license_expires_at\)/);
 assert.match(docs,/findComplianceDocument\("trailer",t\.id,"trailer_test",t\.test_due_at\)/);
});

test("driver permit and medical certificate expiry dates appear in compliance alerts",()=>{
 assert.match(docs,/\["driver_permit","היתר נהיגה"\]/);
 assert.match(docs,/\["driver_medical_certificate","תעודה רפואית"\]/);
 assert.match(docs,/differenceInCalendarDays\(doc\.expires_at,getIsraelCalendarDate\(\)\)/);
});

test("a saved document is not reported as a failed upload when refresh fails",()=>{
 assert.match(docs,/המסמך נשמר בהצלחה, אך הרשימה לא התרעננה/);
});

test("upload retries are protected against duplicate submissions and ambiguous insert responses",()=>{
 assert.match(docs,/uploadInFlightRef=useRef\(null\)/);
 assert.match(docs,/busy\|\|uploadInFlightRef\.current/);
 assert.match(docs,/eq\("id",documentId\)\.eq\("fleet_id",fleetId\)\.maybeSingle\(\)/);
 assert.match(docs,/לא ניתן לוודא אם המסמך נשמר/);
 assert.match(docs,/לא ניתן לנקות את הקובץ לאחר דחיית השמירה/);
});
test("driver permit and medical certificate expiries are included when such documents exist",()=>{
 assert.match(docs,/\["driver_permit","היתר נהיגה"\]/);
 assert.match(docs,/\["driver_medical_certificate","תעודה רפואית"\]/);
 assert.match(docs,/if\(optionalDocument\)add\(/);
 assert.match(docs,/doc\.expires_at<getIsraelCalendarDate\(\)/);
});

test("document review and archive actions verify committed state and never trust zero-row updates",()=>{
 const reviewStart=docs.indexOf("async function reviewDocument(doc,status)");
 const archiveStart=docs.indexOf("async function archiveDocument(doc)",reviewStart);
 const end=docs.indexOf("if(loading)",archiveStart);
 const review=docs.slice(reviewStart,archiveStart);
 const archive=docs.slice(archiveStart,end);
 assert.match(review,/\.select\("id"\)\.maybeSingle\(\)/);
 assert.match(review,/existing\.verification_status===status/);
 assert.match(review,/existing\.verified_by===requestingUserId/);
 assert.match(review,/existing\.rejection_reason===note/);
 assert.match(review,/לא ניתן לוודא אם בדיקת המסמך נשמרה/);
 assert.match(archive,/\.select\("id"\)\.maybeSingle\(\)/);
 assert.match(archive,/select\("id,archived_at"\)/);
 assert.match(archive,/!existing\?\.archived_at/);
 assert.match(archive,/לא ניתן לוודא אם המסמך הועבר לארכיון/);
});

test("signed document tabs open synchronously before requesting a URL for iOS Safari",()=>{
 const start=docs.indexOf("async function openDocument(doc)");
 const end=docs.indexOf("async function reviewDocument",start);
 const body=docs.slice(start,end);
 assert.ok(start>=0&&end>start);
 assert.ok(body.indexOf('window.open("about:blank","_blank")')<body.indexOf("createSignedUrl"));
 assert.match(body,/tab\.location\.replace\(signedUrl\)/);
});

test("vehicle and special-equipment document types match their entity constraints",()=>{
 const vehicleOptions=docs.match(/vehicle:\s*\[([\s\S]*?)\n  \],/)?.[1]||"";
 assert.match(vehicleOptions,/vehicle_test/);
 assert.match(vehicleOptions,/vehicle_insurance/);
 assert.doesNotMatch(vehicleOptions,/equipment_manual|equipment_certificate/);
 assert.match(docs,/equipment:\s*\[\s*\["equipment_manual"/);
});


const turnstile=readFileSync(new URL("../../components/TurnstileCaptcha.jsx",import.meta.url),"utf8");
test("Turnstile loader times out, clears stale scripts and offers an explicit retry",()=>{
 assert.match(turnstile,/script-timeout/);
 assert.match(turnstile,/staleScript\.remove\(\)/);
 assert.match(turnstile,/setAttempt\(\(value\) => value \+ 1\)/);
 assert.match(turnstile,/נסה לטעון שוב/);
 assert.match(turnstile,/"error-callback": \(code\) => fail\(code \|\| "widget-error"\)/);
});

test("compliance document center clears private data and ignores stale requests on account changes",()=>{
 assert.match(docs,/authGenerationRef=useRef\(0\)/);
 assert.match(docs,/authUserIdRef=useRef\(null\)/);
 assert.match(docs,/onAuthStateChange/);
 assert.match(docs,/clearPrivateState/);
 assert.match(docs,/window\.location\.reload\(\)/);
 assert.match(docs,/initialAuthGeneration!==authGenerationRef\.current/);
 assert.match(docs,/if\(!isCurrent\(\)\)return/);
 assert.match(docs,/if\(!isCurrent\(\)\)\{if\(!tab\.closed\)tab\.close\(\);return;\}/);
});

test("authorized managers can inspect the latest compliance document audit events",()=>{
 assert.match(docs,/from\("fleet_compliance_document_audit"\)/);
 assert.match(docs,/\.order\("created_at",\{ascending:false\}\)\.limit\(50\)/);
 assert.match(docs,/יומן ביקורת מסמכים/);
 assert.match(docs,/מסמך אושר/);
 assert.match(docs,/מסמך נדחה/);
 assert.match(docs,/מסמך הועבר לארכיון/);
});

test("driver compliance document reads are explicitly fleet scoped and hide archived metadata",()=>{
 assert.match(driverReadPolicyMigration,/d\.fleet_id\s*=\s*public\.fleet_compliance_documents\.fleet_id/);
 assert.match(driverReadPolicyMigration,/public\.fleet_compliance_documents\.archived_at is null/);
 assert.match(driverReadPolicyMigration,/private\.is_fleet_member\(public\.fleet_compliance_documents\.fleet_id\)/);
 assert.doesNotMatch(driverReadPolicyMigration,/d\.fleet_id\s*=\s*d\.fleet_id/);
});

test("trailer creation keeps the same idempotency UUID across uncertain retries",()=>{
 assert.match(trailers,/createRequestRef=useRef\(null\)/);
 assert.match(trailers,/requestPayload=JSON\.stringify\(payload\)/);
 assert.match(trailers,/supabase\.rpc\("save_trailer"/);
 assert.doesNotMatch(trailers,/supabase\.from\("trailers"\)\.insert\(/);
 assert.doesNotMatch(trailers,/supabase\.from\("trailers"\)\.update\(/);
 assert.match(trailers,/createRequestRef\.current\.payload!==requestPayload/);
 assert.match(trailers,/id:globalThis\.crypto\.randomUUID\(\)/);
 assert.match(trailers,/const trailerId=editing\?\.id\|\|createRequestRef\.current\.id/);
 assert.match(trailers,/if\(!editing\)createRequestRef\.current=null/);
 assert.match(trailers,/שמירת הנגרח ארכה יותר מדי|שמירת הנגרר ארכה יותר מדי/);
 assert.match(trailers,/אימות שמירת הנגרר ארך יותר מדי/);
});

test("a stale compliance upload cannot release a newer account's in-flight lock",()=>{
 assert.match(docs,/const uploadLockToken=\{\};uploadInFlightRef\.current=uploadLockToken/);
 assert.match(docs,/if\(!preserveUploadLock&&uploadInFlightRef\.current===uploadLockToken\)uploadInFlightRef\.current=null/);
});

test("document review and archive actions serialize requests without retaining locks after validation or cancellation",()=>{
 const reviewStart=docs.indexOf("async function reviewDocument(doc,status)");
 const archiveStart=docs.indexOf("async function archiveDocument(doc)",reviewStart);
 const end=docs.indexOf("if(loading)",archiveStart);
 const review=docs.slice(reviewStart,archiveStart);
 const archive=docs.slice(archiveStart,end);
 assert.match(review,/busy\|\|documentActionInFlightRef\.current/);
 assert.ok(review.indexOf("const actionLockToken={}")>review.indexOf('if(status==="rejected"&&note.length<5)'));
 assert.match(review,/finally\{if\(documentActionInFlightRef\.current===actionLockToken\)documentActionInFlightRef\.current=null/);
 assert.match(archive,/if\(!window\.confirm/);
 assert.match(archive,/documentActionInFlightRef\.current===actionLockToken\)documentActionInFlightRef\.current=null/);
 assert.match(archive,/finally\{if\(documentActionInFlightRef\.current===actionLockToken\)documentActionInFlightRef\.current=null/);
});

test("ambiguous compliance document inserts retain the uploaded file and block duplicate retry until refresh",()=>{
 assert.match(docs,/let storageUploadAttempted=false,databaseInsertAttempted=false,preserveUploadLock=false/);
 assert.match(docs,/databaseInsertAttempted=true/);
 assert.match(docs,/if\(!existing&&!definitiveDatabaseRejection\)/);
 assert.match(docs,/preserveUploadLock=true/);
 assert.match(docs,/if\(!preserveUploadLock&&uploadInFlightRef\.current===uploadLockToken\)uploadInFlightRef\.current=null/);
 assert.match(docs,/if\(!preserveUploadLock&&isCurrent\(\)\)setBusy\(false\)/);
 assert.match(docs,/הקובץ נשמר מטעמי בטיחות/);
});

test("compliance upload retries reuse the same content fingerprint, document ID and object path",()=>{
 assert.match(docs,/async function fingerprintComplianceFile\(file\)/);
 assert.match(docs,/crypto\.subtle\.digest\("SHA-256"/);
 assert.match(docs,/trucksafe:compliance-document-upload:/);
 assert.match(docs,/matchingAttempt\?\.id\|\|globalThis\.crypto\.randomUUID\(\)/);
 assert.match(docs,/matchingAttempt\?\.path\|\|/);
 assert.match(docs,/ageMs<120000/);
 assert.match(docs,/duplicateUpload/);
});

test("ambiguous compliance storage and database outcomes preserve the same request for refresh-safe retry",()=>{
 assert.match(docs,/storageUploadAttempted=false,databaseInsertAttempted=false,preserveUploadLock=false/);
 assert.match(docs,/databaseInsertAttempted=true/);
 assert.match(docs,/if\(\(databaseInsertAttempted&&!definitiveDatabaseRejection\)\|\|/);
 assert.match(docs,/if\(!preserveUploadLock&&isCurrent\(\)\)setBusy\(false\)/);
 assert.match(docs,/רענן ובדוק אם המסמך מופיע לפני ניסיון נוסף/);
});

test("compliance upload retry detection does not interpret load's void return as a refresh failure",()=>{
 const previousAttemptStart=docs.indexOf("if(previous?.file_path===storedAttempt.path)");
 const previousAttemptEnd=docs.indexOf("storedAttempt=null",previousAttemptStart);
 const previousAttempt=docs.slice(previousAttemptStart,previousAttemptEnd);
 assert.match(previousAttempt,/await load\(fleetId,fleet\.role,authGeneration\)/);
 assert.match(previousAttempt,/המסמך מהניסיון הקודם כבר נשמר/);
 assert.doesNotMatch(previousAttempt,/const refreshed=await load/);
});
