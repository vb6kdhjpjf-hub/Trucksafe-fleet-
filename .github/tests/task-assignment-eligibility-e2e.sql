-- Rollback-only database-boundary tests for task assignment eligibility.
-- Auth identities are created by the SQL runner through Supabase Auth Admin API.
BEGIN;

\ir ../../supabase/migrations/20261118194500_guard_task_assignment_eligibility.sql
\ir ../../supabase/migrations/20261130140000_enforce_driver_license_expiry_on_work_assignments.sql
\ir ../../supabase/migrations/20261130180000_prevent_vehicle_cross_workflow_conflicts.sql
\ir ../../supabase/migrations/20261130210000_revalidate_task_driver_on_assignment_activation.sql
\ir ../../supabase/migrations/20261130220000_prevent_task_cancellation_during_trip.sql
\ir ../../supabase/migrations/20261201090000_guard_driver_deactivation_for_reserved_work.sql
\ir ../../supabase/migrations/20261201130000_allow_assigned_task_driver_vehicle_status_transition.sql

-- @auth-fixture 'ba000000-0000-4000-8000-000000000001' task-guard-owner@example.invalid
-- @auth-fixture 'ba000000-0000-4000-8000-000000000002' task-guard-other-owner@example.invalid
-- @auth-fixture 'ba000000-0000-4000-8000-000000000003' task-guard-assigned-driver@example.invalid
-- @auth-fixture 'ba000000-0000-4000-8000-000000000004' task-guard-other-driver@example.invalid
-- @storage-fixture fleet-compliance-documents bb000000-0000-4000-8000-000000000001/driver/bc000000-0000-4000-8000-000000000001/f1d0f66b-52e6-4e7e-a641-5c0f2f8eaf61/trucksafe-ci-fixture-driver-license.pdf
-- @storage-fixture fleet-compliance-documents bb000000-0000-4000-8000-000000000001/vehicle/bd000000-0000-4000-8000-000000000005/f1d0f66b-52e6-4e7e-a641-5c0f2f8eaf62/trucksafe-ci-fixture-vehicle-test.pdf
-- @storage-fixture fleet-compliance-documents bb000000-0000-4000-8000-000000000001/vehicle/bd000000-0000-4000-8000-000000000005/f1d0f66b-52e6-4e7e-a641-5c0f2f8eaf63/trucksafe-ci-fixture-vehicle-insurance.pdf
-- @storage-fixture vehicle-registrations bb000000-0000-4000-8000-000000000001/bd000000-0000-4000-8000-000000000005/trucksafe-ci-fixture-registration-f1d0f66b-52e6-4e7e-a641-5c0f2f8eaf64.pdf
-- @storage-fixture fleet-compliance-documents bb000000-0000-4000-8000-000000000001/vehicle/bd000000-0000-4000-8000-000000000006/f1d0f66b-52e6-4e7e-a641-5c0f2f8eaf65/trucksafe-ci-fixture-vehicle-test.pdf
-- @storage-fixture fleet-compliance-documents bb000000-0000-4000-8000-000000000001/vehicle/bd000000-0000-4000-8000-000000000006/f1d0f66b-52e6-4e7e-a641-5c0f2f8eaf66/trucksafe-ci-fixture-vehicle-insurance.pdf
-- @storage-fixture vehicle-registrations bb000000-0000-4000-8000-000000000001/bd000000-0000-4000-8000-000000000006/trucksafe-ci-fixture-registration-f1d0f66b-52e6-4e7e-a641-5c0f2f8eaf67.pdf

INSERT INTO public.fleets (id, name, owner_user_id)
VALUES
 ('bb000000-0000-4000-8000-000000000001', 'Task Guard Test Fleet', 'ba000000-0000-4000-8000-000000000001'),
 ('bb000000-0000-4000-8000-000000000002', 'Task Guard Other Fleet', 'ba000000-0000-4000-8000-000000000002');

INSERT INTO public.drivers (id, fleet_id, full_name, license_class, status, license_expires_at)
VALUES
 ('bc000000-0000-4000-8000-000000000001','bb000000-0000-4000-8000-000000000001','Valid driver','C','active',(now() at time zone 'Asia/Jerusalem')::date + 30),
 ('bc000000-0000-4000-8000-000000000002','bb000000-0000-4000-8000-000000000001','Inactive driver',NULL,'off_duty',(now() at time zone 'Asia/Jerusalem')::date + 30),
 ('bc000000-0000-4000-8000-000000000003','bb000000-0000-4000-8000-000000000001','Expired driver',NULL,'active',(now() at time zone 'Asia/Jerusalem')::date - 1),
 ('bc000000-0000-4000-8000-000000000004','bb000000-0000-4000-8000-000000000001','Missing expiry driver',NULL,'active',NULL),
 ('bc000000-0000-4000-8000-000000000005','bb000000-0000-4000-8000-000000000001','Expires today driver',NULL,'active',(now() at time zone 'Asia/Jerusalem')::date),
 ('bc000000-0000-4000-8000-000000000006','bb000000-0000-4000-8000-000000000001','Reserved work driver',NULL,'active',(now() at time zone 'Asia/Jerusalem')::date + 30),
 ('bc000000-0000-4000-8000-000000000007','bb000000-0000-4000-8000-000000000001','Different fleet driver',NULL,'active',(now() at time zone 'Asia/Jerusalem')::date + 30),
 ('bc000000-0000-4000-8000-000000000099','bb000000-0000-4000-8000-000000000002','Other fleet driver',NULL,'active',(now() at time zone 'Asia/Jerusalem')::date + 30);

UPDATE public.drivers SET user_id = 'ba000000-0000-4000-8000-000000000003'
WHERE id = 'bc000000-0000-4000-8000-000000000001'
  AND fleet_id = 'bb000000-0000-4000-8000-000000000001';
UPDATE public.drivers SET user_id = 'ba000000-0000-4000-8000-000000000004'
WHERE id = 'bc000000-0000-4000-8000-000000000007'
  AND fleet_id = 'bb000000-0000-4000-8000-000000000001';
INSERT INTO public.fleet_members (fleet_id,user_id,role)
VALUES
 ('bb000000-0000-4000-8000-000000000001','ba000000-0000-4000-8000-000000000003','driver'),
 ('bb000000-0000-4000-8000-000000000001','ba000000-0000-4000-8000-000000000004','driver')
ON CONFLICT DO NOTHING;

INSERT INTO public.vehicles (
  id, fleet_id, registration_number, status, is_demo,
  test_due_at, insurance_due_at, registration_due_at
)
VALUES
 ('bd000000-0000-4000-8000-000000000001','bb000000-0000-4000-8000-000000000001','TASK-GUARD-AVAILABLE','available',false,current_date+365,current_date+365,current_date+365),
 ('bd000000-0000-4000-8000-000000000002','bb000000-0000-4000-8000-000000000001','TASK-GUARD-MAINT','maintenance',false,current_date+365,current_date+365,current_date+365),
 ('bd000000-0000-4000-8000-000000000003','bb000000-0000-4000-8000-000000000001','TASK-GUARD-DEMO','available',true,current_date+365,current_date+365,current_date+365),
 ('bd000000-0000-4000-8000-000000000004','bb000000-0000-4000-8000-000000000001','TASK-GUARD-TRIP','on_trip',false,current_date+365,current_date+365,current_date+365),
 ('bd000000-0000-4000-8000-000000000005','bb000000-0000-4000-8000-000000000001','TASK-GUARD-ACTIVATION','available',false,current_date+365,current_date+365,current_date+365),
 ('bd000000-0000-4000-8000-000000000006','bb000000-0000-4000-8000-000000000001','TASK-GUARD-DRIVER-STATUS','available',false,current_date+365,current_date+365,current_date+365),
 ('bd000000-0000-4000-8000-000000000099','bb000000-0000-4000-8000-000000000002','TASK-GUARD-OTHER','available',false,current_date+365,current_date+365,current_date+365);

SELECT set_config('request.jwt.claim.sub','ba000000-0000-4000-8000-000000000001',true);
SELECT set_config('request.jwt.claim.role','authenticated',true);

INSERT INTO public.fleet_compliance_documents(
  id,fleet_id,entity_type,vehicle_id,driver_id,document_type,title,file_path,
  original_filename,mime_type,file_size_bytes,issued_at,expires_at,uploaded_by
) VALUES
(
  'f1d0f66b-52e6-4e7e-a641-5c0f2f8eaf61','bb000000-0000-4000-8000-000000000001',
  'driver',NULL,'bc000000-0000-4000-8000-000000000001','driver_license','CI driver licence',
  'bb000000-0000-4000-8000-000000000001/driver/bc000000-0000-4000-8000-000000000001/f1d0f66b-52e6-4e7e-a641-5c0f2f8eaf61/trucksafe-ci-fixture-driver-license.pdf',
  'trucksafe-ci-fixture-driver-license.pdf','application/pdf',
  octet_length(convert_to(E'%PDF-1.4\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj\n2 0 obj<</Type/Pages/Count 0/Kids[]>>endobj\ntrailer<</Root 1 0 R>>\n%%EOF\n','UTF8')),current_date-30,current_date+30,'ba000000-0000-4000-8000-000000000001'
),(
  'f1d0f66b-52e6-4e7e-a641-5c0f2f8eaf62','bb000000-0000-4000-8000-000000000001',
  'vehicle','bd000000-0000-4000-8000-000000000005',NULL,'vehicle_test','CI vehicle inspection',
  'bb000000-0000-4000-8000-000000000001/vehicle/bd000000-0000-4000-8000-000000000005/f1d0f66b-52e6-4e7e-a641-5c0f2f8eaf62/trucksafe-ci-fixture-vehicle-test.pdf',
  'trucksafe-ci-fixture-vehicle-test.pdf','application/pdf',
  octet_length(convert_to(E'%PDF-1.4\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj\n2 0 obj<</Type/Pages/Count 0/Kids[]>>endobj\ntrailer<</Root 1 0 R>>\n%%EOF\n','UTF8')),current_date-30,current_date+365,'ba000000-0000-4000-8000-000000000001'
),(
  'f1d0f66b-52e6-4e7e-a641-5c0f2f8eaf63','bb000000-0000-4000-8000-000000000001',
  'vehicle','bd000000-0000-4000-8000-000000000005',NULL,'vehicle_insurance','CI vehicle insurance',
  'bb000000-0000-4000-8000-000000000001/vehicle/bd000000-0000-4000-8000-000000000005/f1d0f66b-52e6-4e7e-a641-5c0f2f8eaf63/trucksafe-ci-fixture-vehicle-insurance.pdf',
  'trucksafe-ci-fixture-vehicle-insurance.pdf','application/pdf',
  octet_length(convert_to(E'%PDF-1.4\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj\n2 0 obj<</Type/Pages/Count 0/Kids[]>>endobj\ntrailer<</Root 1 0 R>>\n%%EOF\n','UTF8')),current_date-30,current_date+365,'ba000000-0000-4000-8000-000000000001'
);

UPDATE public.fleet_compliance_documents
SET verification_status='verified',verified_at=now(),verified_by='ba000000-0000-4000-8000-000000000001',
    verification_note='CI compliance document reviewed by fleet owner'
WHERE fleet_id='bb000000-0000-4000-8000-000000000001'
  AND id IN (
    'f1d0f66b-52e6-4e7e-a641-5c0f2f8eaf61',
    'f1d0f66b-52e6-4e7e-a641-5c0f2f8eaf62',
    'f1d0f66b-52e6-4e7e-a641-5c0f2f8eaf63'
  );

UPDATE public.vehicles
SET registration_document_path='bb000000-0000-4000-8000-000000000001/bd000000-0000-4000-8000-000000000005/trucksafe-ci-fixture-registration-f1d0f66b-52e6-4e7e-a641-5c0f2f8eaf64.pdf',
    registration_document_uploaded_at=now()
WHERE id='bd000000-0000-4000-8000-000000000005';
SELECT public.review_vehicle_registration(
  'bd000000-0000-4000-8000-000000000005','verified','CI fixture registration reviewed by fleet owner'
);

INSERT INTO public.fleet_compliance_documents(
  id,fleet_id,entity_type,vehicle_id,driver_id,document_type,title,file_path,
  original_filename,mime_type,file_size_bytes,issued_at,expires_at,uploaded_by
) VALUES
(
  'f1d0f66b-52e6-4e7e-a641-5c0f2f8eaf65','bb000000-0000-4000-8000-000000000001',
  'vehicle','bd000000-0000-4000-8000-000000000006',NULL,'vehicle_test','CI second vehicle inspection',
  'bb000000-0000-4000-8000-000000000001/vehicle/bd000000-0000-4000-8000-000000000006/f1d0f66b-52e6-4e7e-a641-5c0f2f8eaf65/trucksafe-ci-fixture-vehicle-test.pdf',
  'trucksafe-ci-fixture-vehicle-test.pdf','application/pdf',
  octet_length(convert_to(E'%PDF-1.4\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj\n2 0 obj<</Type/Pages/Count 0/Kids[]>>endobj\ntrailer<</Root 1 0 R>>\n%%EOF\n','UTF8')),current_date-30,current_date+365,'ba000000-0000-4000-8000-000000000001'
),(
  'f1d0f66b-52e6-4e7e-a641-5c0f2f8eaf66','bb000000-0000-4000-8000-000000000001',
  'vehicle','bd000000-0000-4000-8000-000000000006',NULL,'vehicle_insurance','CI second vehicle insurance',
  'bb000000-0000-4000-8000-000000000001/vehicle/bd000000-0000-4000-8000-000000000006/f1d0f66b-52e6-4e7e-a641-5c0f2f8eaf66/trucksafe-ci-fixture-vehicle-insurance.pdf',
  'trucksafe-ci-fixture-vehicle-insurance.pdf','application/pdf',
  octet_length(convert_to(E'%PDF-1.4\n1 0 obj<</Type/Catalog/Pages 2 0 R>>endobj\n2 0 obj<</Type/Pages/Count 0/Kids[]>>endobj\ntrailer<</Root 1 0 R>>\n%%EOF\n','UTF8')),current_date-30,current_date+365,'ba000000-0000-4000-8000-000000000001'
);

UPDATE public.fleet_compliance_documents
SET verification_status='verified',verified_at=now(),verified_by='ba000000-0000-4000-8000-000000000001',
    verification_note='CI compliance document reviewed by fleet owner'
WHERE id IN (
  'f1d0f66b-52e6-4e7e-a641-5c0f2f8eaf65',
  'f1d0f66b-52e6-4e7e-a641-5c0f2f8eaf66'
);

UPDATE public.vehicles
SET registration_document_path='bb000000-0000-4000-8000-000000000001/bd000000-0000-4000-8000-000000000006/trucksafe-ci-fixture-registration-f1d0f66b-52e6-4e7e-a641-5c0f2f8eaf67.pdf',
    registration_document_uploaded_at=now()
WHERE id='bd000000-0000-4000-8000-000000000006';
SELECT public.review_vehicle_registration(
  'bd000000-0000-4000-8000-000000000006','verified','CI second vehicle registration reviewed by fleet owner'
);

CREATE FUNCTION pg_temp.assert_assignment_rejected(statement text, scenario text)
RETURNS void LANGUAGE plpgsql AS $assignment_guard$
DECLARE
  rejected boolean := false;
BEGIN
  BEGIN
    EXECUTE statement;
  EXCEPTION WHEN OTHERS THEN
    IF SQLSTATE IN ('P0001','23514','23503') THEN
      rejected := true;
    ELSE
      RAISE;
    END IF;
  END;
  IF rejected IS FALSE THEN
    RAISE EXCEPTION 'Expected database rejection: %', scenario;
  END IF;
END;
$assignment_guard$;

DO $test$
DECLARE
  valid_task uuid;
  activation_task uuid;
  trip_id uuid;
  daily_plan_id uuid := 'be000000-0000-4000-8000-000000000001';
BEGIN
  -- The trigger intentionally allows fleet managers to advance task state.
  -- Bind the owner fixture as a real authenticated fleet member for these writes.
  PERFORM set_config('request.jwt.claim.sub','ba000000-0000-4000-8000-000000000001',true);
  PERFORM set_config('request.jwt.claim.role','authenticated',true);

  INSERT INTO public.tasks (fleet_id,title,assigned_driver_id,assigned_vehicle_id,status)
  VALUES ('bb000000-0000-4000-8000-000000000001','Valid assigned task',
    'bc000000-0000-4000-8000-000000000001','bd000000-0000-4000-8000-000000000001','assigned')
  RETURNING id INTO valid_task;

  INSERT INTO public.tasks (fleet_id,title,status)
  VALUES ('bb000000-0000-4000-8000-000000000001','Valid unassigned task','pending');

  -- Assignment details can be stored while a task is pending. Recheck both
  -- driver licence and vehicle state at the later pending -> assigned transition.
  INSERT INTO public.tasks (fleet_id,title,assigned_driver_id,assigned_vehicle_id,status)
  VALUES ('bb000000-0000-4000-8000-000000000001','Delayed assignment activation',
    'bc000000-0000-4000-8000-000000000001','bd000000-0000-4000-8000-000000000005','pending')
  RETURNING id INTO activation_task;

  -- A normal licence-expiry write must be blocked while assigned or pending
  -- work still reserves the driver. Simulate a legacy/out-of-band expiry only
  -- after proving that guard, so activation's independent revalidation is tested.
  PERFORM pg_temp.assert_assignment_rejected(
    format(
      'UPDATE public.drivers SET license_expires_at = %L WHERE id = %L AND fleet_id = %L',
      (now() at time zone 'Asia/Jerusalem')::date - 1,
      'bc000000-0000-4000-8000-000000000001',
      'bb000000-0000-4000-8000-000000000001'
    ),
    'driver licence cannot expire while assigned or pending work remains'
  );

  EXECUTE 'ALTER TABLE public.drivers DISABLE TRIGGER prevent_driver_licence_expiry_with_reserved_work';
  UPDATE public.drivers
     SET license_expires_at=(now() at time zone 'Asia/Jerusalem')::date - 1
   WHERE id='bc000000-0000-4000-8000-000000000001'
     AND fleet_id='bb000000-0000-4000-8000-000000000001';
  EXECUTE 'ALTER TABLE public.drivers ENABLE TRIGGER prevent_driver_licence_expiry_with_reserved_work';

  PERFORM pg_temp.assert_assignment_rejected(
    format('UPDATE public.tasks SET status = %L WHERE id = %L','assigned',activation_task),
    'driver licence expires after pending task assignment but before activation');

  UPDATE public.drivers
     SET license_expires_at=(now() at time zone 'Asia/Jerusalem')::date + 30
   WHERE id='bc000000-0000-4000-8000-000000000001'
     AND fleet_id='bb000000-0000-4000-8000-000000000001';

  UPDATE public.vehicles SET status='maintenance'
   WHERE id='bd000000-0000-4000-8000-000000000005'
     AND fleet_id='bb000000-0000-4000-8000-000000000001';

  PERFORM pg_temp.assert_assignment_rejected(
    format('UPDATE public.tasks SET status = %L WHERE id = %L','assigned',activation_task),
    'vehicle becomes unavailable after pending task assignment but before activation');

  UPDATE public.vehicles SET status='available'
   WHERE id='bd000000-0000-4000-8000-000000000005'
     AND fleet_id='bb000000-0000-4000-8000-000000000001';

  UPDATE public.tasks SET status='assigned' WHERE id=activation_task;
  IF NOT EXISTS (
    SELECT 1 FROM public.tasks
    WHERE id=activation_task AND status='assigned'
      AND assigned_driver_id='bc000000-0000-4000-8000-000000000001'
      AND assigned_vehicle_id='bd000000-0000-4000-8000-000000000005'
  ) THEN
    RAISE EXCEPTION 'Eligible pending task could not be activated after driver and vehicle were restored';
  END IF;

  -- A licence remains valid through its Israel-local expiry date, inclusive.
  INSERT INTO public.tasks (fleet_id,title,assigned_driver_id,assigned_vehicle_id,status)
  VALUES ('bb000000-0000-4000-8000-000000000001','Licence expires today',
    'bc000000-0000-4000-8000-000000000005','bd000000-0000-4000-8000-000000000001','assigned');

  PERFORM pg_temp.assert_assignment_rejected(
    $sql$INSERT INTO public.tasks (fleet_id,title,assigned_driver_id,status)
      VALUES ('bb000000-0000-4000-8000-000000000001','Partial assignment',
        'bc000000-0000-4000-8000-000000000001','pending')$sql$,
    'partial driver-only assignment');

  PERFORM pg_temp.assert_assignment_rejected(
    $sql$INSERT INTO public.tasks (fleet_id,title,assigned_driver_id,assigned_vehicle_id,status)
      VALUES ('bb000000-0000-4000-8000-000000000001','Cross-fleet driver assignment',
        'bc000000-0000-4000-8000-000000000099','bd000000-0000-4000-8000-000000000001','assigned')$sql$,
    'driver from another fleet');

  PERFORM pg_temp.assert_assignment_rejected(
    $sql$INSERT INTO public.tasks (fleet_id,title,assigned_driver_id,assigned_vehicle_id,status)
      VALUES ('bb000000-0000-4000-8000-000000000001','Cross-fleet vehicle assignment',
        'bc000000-0000-4000-8000-000000000001','bd000000-0000-4000-8000-000000000099','assigned')$sql$,
    'vehicle from another fleet');

  PERFORM pg_temp.assert_assignment_rejected(
    $sql$INSERT INTO public.tasks (fleet_id,title,assigned_driver_id,assigned_vehicle_id,status)
      VALUES ('bb000000-0000-4000-8000-000000000001','Inactive driver assignment',
        'bc000000-0000-4000-8000-000000000002','bd000000-0000-4000-8000-000000000001','assigned')$sql$,
    'inactive driver assignment');

  PERFORM pg_temp.assert_assignment_rejected(
    $sql$INSERT INTO public.tasks (fleet_id,title,assigned_driver_id,assigned_vehicle_id,status)
      VALUES ('bb000000-0000-4000-8000-000000000001','Expired driver assignment',
        'bc000000-0000-4000-8000-000000000003','bd000000-0000-4000-8000-000000000001','assigned')$sql$,
    'expired driver assignment');

  PERFORM pg_temp.assert_assignment_rejected(
    $sql$INSERT INTO public.tasks (fleet_id,title,assigned_driver_id,assigned_vehicle_id,status)
      VALUES ('bb000000-0000-4000-8000-000000000001','Missing expiry assignment',
        'bc000000-0000-4000-8000-000000000004','bd000000-0000-4000-8000-000000000001','assigned')$sql$,
    'missing driver expiry');

  PERFORM pg_temp.assert_assignment_rejected(
    $sql$INSERT INTO public.tasks (fleet_id,title,assigned_driver_id,assigned_vehicle_id,status)
      VALUES ('bb000000-0000-4000-8000-000000000001','Maintenance vehicle assignment',
        'bc000000-0000-4000-8000-000000000001','bd000000-0000-4000-8000-000000000002','assigned')$sql$,
    'maintenance vehicle assignment');

  PERFORM pg_temp.assert_assignment_rejected(
    $sql$INSERT INTO public.tasks (fleet_id,title,assigned_driver_id,assigned_vehicle_id,status)
      VALUES ('bb000000-0000-4000-8000-000000000001','Demo vehicle assignment',
        'bc000000-0000-4000-8000-000000000001','bd000000-0000-4000-8000-000000000003','assigned')$sql$,
    'demo vehicle assignment');

  PERFORM pg_temp.assert_assignment_rejected(
    $sql$INSERT INTO public.tasks (fleet_id,title,assigned_driver_id,assigned_vehicle_id,status)
      VALUES ('bb000000-0000-4000-8000-000000000001','On-trip vehicle assignment',
        'bc000000-0000-4000-8000-000000000001','bd000000-0000-4000-8000-000000000004','assigned')$sql$,
    'on-trip vehicle assignment');

  PERFORM pg_temp.assert_assignment_rejected(
    $sql$INSERT INTO public.tasks (fleet_id,title,assigned_driver_id,status)
      VALUES ('bb000000-0000-4000-8000-000000000001','Assigned without pair',
        'bc000000-0000-4000-8000-000000000001','assigned')$sql$,
    'assigned task without both references');

  PERFORM pg_temp.assert_assignment_rejected(
    format('UPDATE public.tasks SET assigned_driver_id = %L WHERE id = %L',
      'bc000000-0000-4000-8000-000000000002', valid_task),
    'update to inactive driver');

  IF NOT EXISTS (
    SELECT 1 FROM public.tasks
    WHERE id = valid_task
      AND assigned_driver_id = 'bc000000-0000-4000-8000-000000000001'
      AND assigned_vehicle_id = 'bd000000-0000-4000-8000-000000000001'
  ) THEN
    RAISE EXCEPTION 'Rejected assignment update changed the previously valid task';
  END IF;

  -- Once work has started, even a fleet manager cannot rewrite the historical
  -- driver/vehicle assignment through a direct table update.
  UPDATE public.tasks SET status = 'in_progress' WHERE id = valid_task;
  PERFORM pg_temp.assert_assignment_rejected(
    format('UPDATE public.tasks SET assigned_vehicle_id = %L WHERE id = %L',
      'bd000000-0000-4000-8000-000000000002', valid_task),
    'vehicle reassignment after task start');
  IF NOT EXISTS (
    SELECT 1 FROM public.tasks
    WHERE id = valid_task
      AND status = 'in_progress'
      AND assigned_driver_id = 'bc000000-0000-4000-8000-000000000001'
      AND assigned_vehicle_id = 'bd000000-0000-4000-8000-000000000001'
  ) THEN
    RAISE EXCEPTION 'Started task assignment changed after rejected reassignment';
  END IF;

  -- A task cannot be cancelled while its linked trip is planned or active,
  -- even if a direct database update bypasses the client-side precheck.
  INSERT INTO public.tasks (fleet_id,title,assigned_driver_id,assigned_vehicle_id,status,created_by)
  VALUES ('bb000000-0000-4000-8000-000000000001','Trip cancellation guard',
    'bc000000-0000-4000-8000-000000000001','bd000000-0000-4000-8000-000000000005','assigned',
    'ba000000-0000-4000-8000-000000000001')
  RETURNING id INTO activation_task;
  UPDATE public.tasks SET status='in_progress' WHERE id=activation_task;
  INSERT INTO public.trips (fleet_id,task_id,driver_id,vehicle_id,status)
  VALUES ('bb000000-0000-4000-8000-000000000001',activation_task,
    'bc000000-0000-4000-8000-000000000001','bd000000-0000-4000-8000-000000000005','planned')
  RETURNING id INTO trip_id;
  PERFORM pg_temp.assert_assignment_rejected(
    format('UPDATE public.tasks SET status = %L WHERE id = %L','cancelled',activation_task),
    'task cancellation while its linked trip is planned');
  UPDATE public.trips SET status='active' WHERE id=trip_id;
  PERFORM pg_temp.assert_assignment_rejected(
    format('UPDATE public.tasks SET status = %L WHERE id = %L','cancelled',activation_task),
    'task cancellation while its linked trip is active');
  IF NOT EXISTS (
    SELECT 1 FROM public.tasks WHERE id=activation_task AND status='in_progress'
  ) THEN
    RAISE EXCEPTION 'Rejected task cancellation changed the task status';
  END IF;
  UPDATE public.trips SET status='completed' WHERE id=trip_id;
  UPDATE public.tasks SET status='cancelled' WHERE id=activation_task;
  PERFORM pg_temp.assert_assignment_rejected(
    format(
      'INSERT INTO public.trips (fleet_id,task_id,driver_id,vehicle_id,status) VALUES (%L,%L,%L,%L,%L)',
      'bb000000-0000-4000-8000-000000000001',activation_task,
      'bc000000-0000-4000-8000-000000000001','bd000000-0000-4000-8000-000000000005','planned'
    ),
    'planned trip cannot be attached to a cancelled task'
  );
  -- Completion must preserve the same audit trail as an in-progress task.
  UPDATE public.tasks SET status = 'completed' WHERE id = valid_task;
  PERFORM pg_temp.assert_assignment_rejected(
    format('UPDATE public.tasks SET assigned_driver_id = %L WHERE id = %L',
      'bc000000-0000-4000-8000-000000000002', valid_task),
    'driver reassignment after task completion');
  IF NOT EXISTS (
    SELECT 1 FROM public.tasks
    WHERE id = valid_task
      AND status = 'completed'
      AND assigned_driver_id = 'bc000000-0000-4000-8000-000000000001'
      AND assigned_vehicle_id = 'bd000000-0000-4000-8000-000000000001'
  ) THEN
    RAISE EXCEPTION 'Completed task assignment changed after rejected reassignment';
  END IF;

  -- Clear the earlier valid reservation fixture before activating the daily plan.
  UPDATE public.tasks SET status = 'completed' WHERE title = 'Licence expires today';

  -- Once a daily work plan is active, new task reservations and trips
  -- must not claim the same vehicle through another workflow.
  INSERT INTO public.daily_work_plans(
    id,fleet_id,work_date,driver_id,vehicle_id,status,tare_weight_kg,
    registered_gross_limit_kg,registered_axle_limit_kg,current_gross_weight_kg,
    current_heaviest_axle_kg,measurement_at,measurement_source,measurement_reference,created_by
  ) VALUES(
    daily_plan_id,'bb000000-0000-4000-8000-000000000001',current_date,
    'bc000000-0000-4000-8000-000000000001','bd000000-0000-4000-8000-000000000001',
    'active',9000,26000,10000,20000,8000,now(),'weighbridge_ticket','TASK-CROSS-WORKFLOW',
    'ba000000-0000-4000-8000-000000000001'
  );

  PERFORM pg_temp.assert_assignment_rejected(
    $sql$INSERT INTO public.tasks (fleet_id,title,assigned_driver_id,assigned_vehicle_id,status,created_by)
      VALUES ('bb000000-0000-4000-8000-000000000001','Task during active daily plan',
        'bc000000-0000-4000-8000-000000000001','bd000000-0000-4000-8000-000000000001','assigned',
        'ba000000-0000-4000-8000-000000000001')$sql$,
    'task assignment while vehicle has active daily plan');

  PERFORM pg_temp.assert_assignment_rejected(
    format('INSERT INTO public.trips (fleet_id,task_id,driver_id,vehicle_id,status) VALUES (%L,%L,%L,%L,%L)',
      'bb000000-0000-4000-8000-000000000001',valid_task,
      'bc000000-0000-4000-8000-000000000001','bd000000-0000-4000-8000-000000000001','active'),
    'trip start while vehicle has active daily plan');
  -- The active daily plan fixture created above must also keep its driver active.
  PERFORM pg_temp.assert_assignment_rejected(
    $sql$UPDATE public.drivers SET status='off_duty'
      WHERE id='bc000000-0000-4000-8000-000000000001'
        AND fleet_id='bb000000-0000-4000-8000-000000000001'$sql$,
    'driver cannot be deactivated while an active daily work plan remains'
  );
  IF NOT EXISTS (
    SELECT 1 FROM public.drivers
    WHERE id='bc000000-0000-4000-8000-000000000001' AND status='active'
  ) THEN
    RAISE EXCEPTION 'Active daily work plan deactivation rejection changed driver status';
  END IF;

  -- A driver cannot be deactivated while an assigned task still requires them.
  INSERT INTO public.tasks (fleet_id,title,assigned_driver_id,assigned_vehicle_id,status,created_by)
  VALUES ('bb000000-0000-4000-8000-000000000001','Driver reservation task',
    'bc000000-0000-4000-8000-000000000006','bd000000-0000-4000-8000-000000000005','assigned',
    'ba000000-0000-4000-8000-000000000001')
  RETURNING id INTO activation_task;

  PERFORM pg_temp.assert_assignment_rejected(
    $sql$UPDATE public.drivers SET status='off_duty'
      WHERE id='bc000000-0000-4000-8000-000000000006'
        AND fleet_id='bb000000-0000-4000-8000-000000000001'$sql$,
    'driver cannot be deactivated while an assigned task remains'
  );

  -- Planned trips and open shipments are also reservations, even before a trip starts.
  UPDATE public.tasks SET status='in_progress' WHERE id=activation_task;
  INSERT INTO public.trips (fleet_id,task_id,driver_id,vehicle_id,status)
  VALUES ('bb000000-0000-4000-8000-000000000001',activation_task,
    'bc000000-0000-4000-8000-000000000006','bd000000-0000-4000-8000-000000000005','planned')
  RETURNING id INTO trip_id;

  INSERT INTO public.shipments (fleet_id,customer_name,status,assigned_driver_id,created_by)
  VALUES ('bb000000-0000-4000-8000-000000000001','Driver reservation shipment','assigned',
    'bc000000-0000-4000-8000-000000000006','ba000000-0000-4000-8000-000000000001');

  PERFORM pg_temp.assert_assignment_rejected(
    $sql$UPDATE public.drivers SET status='off_duty'
      WHERE id='bc000000-0000-4000-8000-000000000006'
        AND fleet_id='bb000000-0000-4000-8000-000000000001'$sql$,
    'driver cannot be deactivated while a planned trip and open shipment remain'
  );

  IF NOT EXISTS (
    SELECT 1 FROM public.drivers
    WHERE id='bc000000-0000-4000-8000-000000000006' AND status='active'
  ) THEN
    RAISE EXCEPTION 'Rejected driver deactivation changed the driver status';
  END IF;

  UPDATE public.trips SET status='completed' WHERE id=trip_id;
  UPDATE public.shipments SET status='cancelled'
    WHERE fleet_id='bb000000-0000-4000-8000-000000000001'
      AND customer_name='Driver reservation shipment';
  UPDATE public.tasks SET status='completed' WHERE id=activation_task;

  UPDATE public.drivers SET status='off_duty'
    WHERE id='bc000000-0000-4000-8000-000000000006'
      AND fleet_id='bb000000-0000-4000-8000-000000000001';
  IF NOT EXISTS (
    SELECT 1 FROM public.drivers
    WHERE id='bc000000-0000-4000-8000-000000000006' AND status='off_duty'
  ) THEN
    RAISE EXCEPTION 'Driver could not be deactivated after all reserved work was closed';
  END IF;
END
$test$;

DO $vehicle_driver_guard$
DECLARE
  activation_task uuid;
  trip_id uuid;
BEGIN

  -- A pending task is not yet an active assignment and must not grant a
  -- driver permission to change the vehicle status.
  INSERT INTO public.tasks (fleet_id,title,assigned_driver_id,assigned_vehicle_id,status,created_by)
  VALUES ('bb000000-0000-4000-8000-000000000001',
    'Task-based vehicle status permission',
    'bc000000-0000-4000-8000-000000000001',
    'bd000000-0000-4000-8000-000000000006',
    'pending','ba000000-0000-4000-8000-000000000001')
  RETURNING id INTO activation_task;

  PERFORM set_config('request.jwt.claim.sub','ba000000-0000-4000-8000-000000000003',true);
  PERFORM set_config('request.jwt.claim.role','authenticated',true);

  PERFORM pg_temp.assert_assignment_rejected(
    $sql$UPDATE public.vehicles SET status='on_trip'
      WHERE id='bd000000-0000-4000-8000-000000000006'
        AND fleet_id='bb000000-0000-4000-8000-000000000001'$sql$,
    'pending task does not authorize driver vehicle status change'
  );

  IF NOT EXISTS (
    SELECT 1 FROM public.vehicles
    WHERE id='bd000000-0000-4000-8000-000000000006' AND status='available'
  ) THEN
    RAISE EXCEPTION 'Rejected pending-task status change modified the vehicle';
  END IF;

  -- Once a fleet manager activates the assignment, the assigned driver may
  -- perform only the narrow trip-start/trip-finish status transitions.
  PERFORM set_config('request.jwt.claim.sub','ba000000-0000-4000-8000-000000000001',true);
  UPDATE public.tasks SET status='assigned' WHERE id=activation_task;

  INSERT INTO public.trips (fleet_id,task_id,driver_id,vehicle_id,status)
  VALUES ('bb000000-0000-4000-8000-000000000001',activation_task,
    'bc000000-0000-4000-8000-000000000001',
    'bd000000-0000-4000-8000-000000000006','active')
  RETURNING id INTO trip_id;

  PERFORM set_config('request.jwt.claim.sub','ba000000-0000-4000-8000-000000000004',true);
  PERFORM pg_temp.assert_assignment_rejected(
    $sql$UPDATE public.vehicles SET status='on_trip'
      WHERE id='bd000000-0000-4000-8000-000000000006'
        AND fleet_id='bb000000-0000-4000-8000-000000000001'$sql$,
    'another driver in the same fleet cannot borrow the assigned driver vehicle permission'
  );
  IF NOT EXISTS (
    SELECT 1 FROM public.vehicles
    WHERE id='bd000000-0000-4000-8000-000000000006' AND status='available'
  ) THEN
    RAISE EXCEPTION 'Rejected different-driver status change modified the vehicle';
  END IF;

  PERFORM set_config('request.jwt.claim.sub','ba000000-0000-4000-8000-000000000003',true);
  PERFORM pg_temp.assert_assignment_rejected(
    $sql$UPDATE public.vehicles SET status='maintenance'
      WHERE id='bd000000-0000-4000-8000-000000000006'
        AND fleet_id='bb000000-0000-4000-8000-000000000001'$sql$,
    'assigned driver cannot use trip lifecycle permission to place vehicle into maintenance'
  );

  UPDATE public.vehicles SET status='on_trip'
  WHERE id='bd000000-0000-4000-8000-000000000006'
    AND fleet_id='bb000000-0000-4000-8000-000000000001';
  UPDATE public.tasks SET status='in_progress' WHERE id=activation_task;

  IF NOT EXISTS (
    SELECT 1 FROM public.vehicles
    WHERE id='bd000000-0000-4000-8000-000000000006' AND status='on_trip'
  ) THEN
    RAISE EXCEPTION 'Assigned task driver could not move the vehicle to on_trip';
  END IF;

  PERFORM pg_temp.assert_assignment_rejected(
    $sql$UPDATE public.vehicles SET status='on_trip'
      WHERE id='bd000000-0000-4000-8000-000000000002'
        AND fleet_id='bb000000-0000-4000-8000-000000000001'$sql$,
    'driver cannot update a vehicle not assigned through a task'
  );

  PERFORM pg_temp.assert_assignment_rejected(
    $sql$UPDATE public.vehicles SET registration_number='UNAUTHORIZED-CHANGE'
      WHERE id='bd000000-0000-4000-8000-000000000006'
        AND fleet_id='bb000000-0000-4000-8000-000000000001'$sql$,
    'task-assigned driver cannot change vehicle identity or registration'
  );

  UPDATE public.trips SET status='completed' WHERE id=trip_id;
  UPDATE public.vehicles SET status='available'
  WHERE id='bd000000-0000-4000-8000-000000000006'
    AND fleet_id='bb000000-0000-4000-8000-000000000001';
  UPDATE public.tasks SET status='completed' WHERE id=activation_task;
  IF NOT EXISTS (
    SELECT 1 FROM public.trips WHERE id=trip_id AND status='completed'
  ) OR NOT EXISTS (
    SELECT 1 FROM public.vehicles WHERE id='bd000000-0000-4000-8000-000000000006' AND status='available'
  ) OR NOT EXISTS (
    SELECT 1 FROM public.tasks WHERE id=activation_task AND status='completed'
  ) THEN
    RAISE EXCEPTION 'Assigned task driver could not complete the vehicle status lifecycle';
  END IF;

  PERFORM set_config('request.jwt.claim.sub','ba000000-0000-4000-8000-000000000001',true);

END
$vehicle_driver_guard$;

ROLLBACK;
