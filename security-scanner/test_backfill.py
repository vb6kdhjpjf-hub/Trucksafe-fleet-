import unittest
from unittest.mock import patch
from backfill import deterministic_request_id, queue_legacy_object, validate_legacy_object
from worker import WorkerError


class LegacyBackfillTests(unittest.TestCase):
    def test_request_id_is_stable_for_same_object(self):
        first = deterministic_request_id("vehicle-registrations", "fleet/vehicle/file.pdf")
        second = deterministic_request_id("vehicle-registrations", "fleet/vehicle/file.pdf")
        self.assertEqual(first, second)

    def test_request_id_changes_for_different_objects(self):
        first = deterministic_request_id("vehicle-registrations", "fleet/vehicle/a.pdf")
        second = deterministic_request_id("vehicle-registrations", "fleet/vehicle/b.pdf")
        self.assertNotEqual(first, second)

    def test_validates_legacy_pdf_bytes(self):
        digest = validate_legacy_object(b"%PDF-1.7", 8, "application/pdf")
        self.assertEqual(len(digest), 64)

    def test_rejects_legacy_mime_mismatch(self):
        with self.assertRaises(WorkerError) as ctx:
            validate_legacy_object(b"%PDF-1.7", 8, "image/png")
        self.assertEqual(ctx.exception.code, "legacy_mime_mismatch")

    def test_rejects_legacy_size_mismatch(self):
        with self.assertRaises(WorkerError) as ctx:
            validate_legacy_object(b"%PDF-1.7", 100, "application/pdf")
        self.assertEqual(ctx.exception.code, "legacy_size_mismatch")

    @patch("backfill.upload_quarantine")
    @patch("backfill.download_object", return_value=b"%PDF-1.7")
    @patch("backfill.rpc")
    def test_pending_legacy_job_is_marked_uploaded_only_after_quarantine_copy(
        self, rpc_mock, download, upload
    ):
        rpc_mock.side_effect = [
            [{"job_id": "job-1", "state": "pending_upload"}],
            "uploaded",
        ]
        item = {
            "bucket_id": "vehicle-registrations",
            "object_path": "fleet/vehicle/file.pdf",
            "fleet_id": "fleet-id",
            "created_by": "user-id",
            "expected_size": 8,
            "expected_mime": "application/pdf",
        }
        self.assertEqual(queue_legacy_object(item), "uploaded")
        self.assertEqual(rpc_mock.call_args_list[1].args[0], "mark_file_scan_uploaded")
        upload.assert_called_once()


if __name__ == "__main__":
    unittest.main()
