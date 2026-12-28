import unittest
from backfill import deterministic_request_id, validate_legacy_object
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


if __name__ == "__main__":
    unittest.main()
