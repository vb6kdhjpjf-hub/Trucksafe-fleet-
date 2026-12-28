import unittest
from unittest.mock import patch

import worker


PNG = b"\x89PNG\r\n\x1a\n" + b"\x00" * 24
JOB = {
    "id": "11111111-1111-4111-8111-111111111111",
    "fleet_id": "22222222-2222-4222-8222-222222222222",
    "target_bucket": "incident-photos",
    "target_path": "22222222-2222-4222-8222-222222222222/incidents/photo.png",
    "quarantine_path": "22222222-2222-4222-8222-222222222222/11111111-1111-4111-8111-111111111111/upload",
    "expected_size": len(PNG),
    "expected_mime": "image/png",
    "source_type": "upload",
}


class WorkerFileValidationTests(unittest.TestCase):
    def test_detects_supported_file_signatures(self):
        self.assertEqual(worker.sniff_mime(b"%PDF-1.7\n"), "application/pdf")
        self.assertEqual(worker.sniff_mime(PNG), "image/png")
        self.assertEqual(worker.sniff_mime(b"\xff\xd8\xff" + b"\x00" * 10), "image/jpeg")
        self.assertEqual(worker.sniff_mime(b"RIFF" + b"\x00" * 4 + b"WEBP" + b"\x00" * 4), "image/webp")
        self.assertIsNone(worker.sniff_mime(b"not a supported file"))

    def test_object_path_rejects_traversal(self):
        with self.assertRaises(worker.WorkerError):
            worker._encoded_object_path("../secret")
        with self.assertRaises(worker.WorkerError):
            worker._encoded_object_path("fleet//file.png")
        with self.assertRaises(worker.WorkerError):
            worker._encoded_object_path("fleet\\file.png")


class WorkerJobTests(unittest.TestCase):
    @patch("worker.storage_delete")
    @patch("worker.finish_job")
    @patch("worker.storage_upload")
    @patch("worker.scan_payload", return_value="clean")
    @patch("worker.storage_download", return_value=PNG)
    def test_clean_upload_copies_to_final_only_after_clean_scan(
        self, download, scan, upload, finish, delete
    ):
        result = worker.process_job(JOB)
        self.assertEqual(result, "clean")
        scan.assert_called_once_with(PNG)
        upload.assert_called_once_with(JOB["target_bucket"], JOB["target_path"], PNG, "image/png")
        finish.assert_called_once()
        self.assertEqual(finish.call_args.args[1], "clean")
        delete.assert_called_once_with(worker.QUARANTINE_BUCKET, JOB["quarantine_path"])

    @patch("worker.storage_delete")
    @patch("worker.finish_job")
    @patch("worker.storage_upload")
    @patch("worker.scan_payload", return_value="infected")
    @patch("worker.storage_download", return_value=PNG)
    def test_infected_upload_never_reaches_final_bucket(
        self, download, scan, upload, finish, delete
    ):
        result = worker.process_job(JOB)
        self.assertEqual(result, "infected")
        upload.assert_not_called()
        delete.assert_not_called()
        self.assertEqual(finish.call_args.args[1], "infected")

    @patch("worker.storage_delete")
    @patch("worker.storage_upload")
    @patch("worker.finish_job")
    @patch("worker.scan_payload", return_value="clean")
    @patch("worker.storage_download", return_value=PNG)
    def test_clean_legacy_file_stays_in_original_bucket(
        self, download, scan, finish, upload, delete
    ):
        legacy = {**JOB, "source_type": "legacy"}
        self.assertEqual(worker.process_job(legacy), "clean")
        scan.assert_called_once_with(PNG)
        upload.assert_not_called()
        delete.assert_not_called()
        self.assertEqual(finish.call_args.args[1], "clean")

    @patch("worker.storage_delete")
    @patch("worker.storage_upload")
    @patch("worker.finish_job")
    @patch("worker.scan_payload", return_value="infected")
    @patch("worker.storage_download", return_value=PNG)
    def test_infected_legacy_file_is_moved_to_private_quarantine(
        self, download, scan, finish, upload, delete
    ):
        legacy = {**JOB, "source_type": "legacy"}
        self.assertEqual(worker.process_job(legacy), "infected")
        upload.assert_called_once_with(worker.QUARANTINE_BUCKET, legacy["quarantine_path"], PNG, "image/png")
        delete.assert_called_once_with(legacy["target_bucket"], legacy["target_path"])
        self.assertEqual(finish.call_args.args[1], "infected")

    @patch("worker.storage_delete")
    @patch("worker.storage_upload")
    @patch("worker.finish_job")
    @patch("worker.scan_payload")
    @patch("worker.storage_download", return_value=b"%PDF-1.7\n")
    def test_mime_mismatch_is_rejected_without_scanner_release(
        self, download, scan, finish, upload, delete
    ):
        self.assertEqual(worker.process_job({**JOB, "expected_size": len(b"%PDF-" + b"X" * (len(PNG) - 5))}), "infected")
        scan.assert_not_called()
        upload.assert_not_called()
        self.assertEqual(finish.call_args.args[1], "infected")

    @patch("worker.finish_job")
    @patch("worker.scan_payload", side_effect=worker.WorkerError("scanner_unavailable", 503))
    @patch("worker.storage_download", return_value=PNG)
    def test_scanner_failure_fails_closed_and_is_retryable(self, download, scan, finish):
        self.assertEqual(worker.process_job(JOB), "retryable_error")
        self.assertEqual(finish.call_args.args[1], "retryable_error")
        self.assertIsNone(finish.call_args.args[2])
        self.assertEqual(finish.call_args.args[3], "scanner_unavailable")

    @patch("worker.finish_job")
    @patch("worker.storage_download", return_value=PNG[:-1])
    def test_size_mismatch_never_reaches_scanner_or_final_bucket(self, download, finish):
        with patch("worker.scan_payload") as scan, patch("worker.storage_upload") as upload:
            self.assertEqual(worker.process_job(JOB), "infected")
            scan.assert_not_called()
            upload.assert_not_called()
            self.assertEqual(finish.call_args.args[1], "infected")


if __name__ == "__main__":
    unittest.main()
