import json
import unittest
from unittest.mock import patch

from worker import WorkerError, process_job, sniff_mime, validate_payload


class WorkerValidationTests(unittest.TestCase):
    def test_detects_pdf(self):
        self.assertEqual(sniff_mime(b"%PDF-1.7 payload"), "application/pdf")

    def test_detects_jpeg(self):
        self.assertEqual(sniff_mime(b"\xff\xd8\xff" + b"x" * 20), "image/jpeg")

    def test_detects_png(self):
        self.assertEqual(sniff_mime(b"\x89PNG\r\n\x1a\n" + b"x" * 20), "image/png")

    def test_detects_webp(self):
        self.assertEqual(sniff_mime(b"RIFF" + b"\x10\x00\x00\x00" + b"WEBP" + b"x" * 8), "image/webp")

    def test_rejects_mime_mismatch(self):
        with self.assertRaises(WorkerError) as ctx:
            validate_payload(b"%PDF-1.7 payload", 16, "image/png")
        self.assertEqual(ctx.exception.code, "mime_mismatch")

    def test_rejects_size_mismatch(self):
        with self.assertRaises(WorkerError) as ctx:
            validate_payload(b"%PDF-1.7", 100, "application/pdf")
        self.assertEqual(ctx.exception.code, "size_mismatch")

    def test_rejects_unknown_signature(self):
        with self.assertRaises(WorkerError) as ctx:
            validate_payload(b"not a known file", 16, "application/pdf")
        self.assertEqual(ctx.exception.code, "mime_mismatch")


class WorkerPipelineTests(unittest.TestCase):
    def setUp(self):
        self.job = {
            "id": "job-1",
            "quarantine_path": "fleet/vehicle/job/file.pdf",
            "target_bucket": "vehicle-registrations",
            "target_path": "fleet/vehicle/file.pdf",
            "expected_size": 8,
            "expected_mime": "application/pdf",
        }

    @patch("worker.delete_object")
    @patch("worker.finish_job")
    @patch("worker.upload_final")
    @patch("worker.scan_payload")
    @patch("worker.download_object")
    def test_clean_verdict_is_recorded_before_quarantine_cleanup(
        self, download, scan, upload, finish, delete
    ):
        order = []
        download.side_effect = lambda *a: (order.append("download") or b"%PDF-1.7")
        scan.side_effect = lambda *_: (order.append("scan") or "clean")
        upload.side_effect = lambda *a: order.append("upload")
        finish.side_effect = lambda *a, **k: (order.append("finish") or "clean")
        delete.side_effect = lambda *a: order.append("delete")
        self.job["expected_size"] = len(b"%PDF-1.7")
        self.assertEqual(process_job(self.job), "clean")
        self.assertEqual(order, ["download", "scan", "upload", "finish", "delete"])

    @patch("worker.delete_object")
    @patch("worker.finish_job", return_value="infected")
    @patch("worker.upload_final")
    @patch("worker.scan_payload")
    @patch("worker.download_object")
    def test_infected_verdict_never_uploads_final_object(
        self, download, scan, upload, finish, delete
    ):
        order = []
        download.side_effect = lambda *a: (order.append("download") or b"%PDF-1.7")
        scan.side_effect = lambda *_: (order.append("scan") or "infected")
        finish.side_effect = lambda *a, **k: (order.append("finish") or "infected")
        delete.side_effect = lambda *a: order.append("delete")
        self.job["expected_size"] = len(b"%PDF-1.7")
        self.assertEqual(process_job(self.job), "infected")
        upload.assert_not_called()
        self.assertEqual(order, ["download", "scan", "finish", "delete"])

    @patch("worker.delete_object")
    @patch("worker.finish_job", return_value="scanning")
    @patch("worker.upload_final")
    @patch("worker.scan_payload", return_value="clean")
    @patch("worker.download_object", return_value=b"%PDF-1.7")
    def test_unconfirmed_clean_state_keeps_quarantine_copy(
        self, download, scan, upload, finish, delete
    ):
        self.job["expected_size"] = len(b"%PDF-1.7")
        self.assertEqual(process_job(self.job), "retryable_error")
        upload.assert_called_once()
        delete.assert_not_called()
        self.assertEqual(finish.call_args_list[-1].args[1], "retryable_error")

    @patch("worker.delete_object")
    @patch("worker.finish_job")
    @patch("worker.scan_payload", side_effect=WorkerError("scanner_unavailable"))
    @patch("worker.download_object", return_value=b"%PDF-1.7")
    def test_scan_failure_never_releases_file(self, download, scan, finish, delete):
        self.job["expected_size"] = len(b"%PDF-1.7")
        self.assertEqual(process_job(self.job), "retryable_error")
        finish.assert_called_once()
        self.assertEqual(finish.call_args.args[1], "retryable_error")
        delete.assert_not_called()

    @patch("worker.http_request", return_value=(200, {}, b"{}"))
    def test_delete_uses_storage_bucket_remove_endpoint(self, request):
        import worker
        worker.SUPABASE_URL = "https://test-project.supabase.co"
        worker.delete_object("truck-safe-quarantine", "fleet/job/upload")
        method, url = request.call_args.args[:2]
        self.assertEqual(method, "DELETE")
        self.assertEqual(url, "https://test-project.supabase.co/storage/v1/object/truck-safe-quarantine")
        body = json.loads(request.call_args.kwargs["body"].decode())
        self.assertEqual(body, {"prefixes": ["fleet/job/upload"]})
        self.assertEqual(request.call_args.kwargs["headers"]["Content-Type"], "application/json")

    @patch("worker.delete_object")
    @patch("worker.finish_job", return_value="infected")
    @patch("worker.upload_final")
    @patch("worker.scan_payload", return_value="infected")
    @patch("worker.download_object", return_value=b"%PDF-1.7")
    def test_infected_legacy_file_is_preserved_for_controlled_remediation(
        self, download, scan, upload, finish, delete
    ):
        self.job["expected_size"] = len(b"%PDF-1.7")
        self.job["source_type"] = "legacy"
        self.assertEqual(process_job(self.job), "infected")
        upload.assert_not_called()
        self.assertEqual(finish.call_args.args[1], "infected")
        delete.assert_not_called()


if __name__ == "__main__":
    unittest.main()
