import os
import unittest
from urllib.error import HTTPError
from urllib.request import Request, urlopen
from unittest.mock import patch

from app import clamav_version, scan_bytes
from worker import SCANNER_URL, process_job, scan_payload


EICAR = rb"X5O!P%@AP[4\PZX54(P^)7CC)7}$EICAR-STANDARD-ANTIVIRUS-TEST-FILE!$H+H*"


@unittest.skipUnless(os.getenv("CLAMD_HOST"), "requires the live ClamAV CI service and scanner API")
class ClamAVLiveIntegrationTests(unittest.TestCase):
    def test_direct_clamd_clean_and_eicar_protocol(self):
        version, built_at = clamav_version()
        print(f"ClamAV VERSION response={version!r}; built_at_utc={built_at.isoformat()}")
        self.assertEqual(scan_bytes(b"TruckSafe direct ClamAV fixture."), "clean")
        self.assertEqual(scan_bytes(EICAR), "infected")

    def test_scanner_api_rejects_invalid_bearer_token(self):
        request = Request(
            SCANNER_URL,
            data=b"not scanned",
            headers={
                "Authorization": "Bearer invalid-ci-token",
                "Content-Type": "application/octet-stream",
            },
            method="POST",
        )
        with self.assertRaises(HTTPError) as error:
            urlopen(request, timeout=5)
        self.assertEqual(error.exception.code, 401)

    def test_clean_payload_returns_clean_through_authenticated_http_api(self):
        payload = b"%PDF-1.7\nTruckSafe clean document integration fixture.\n%%EOF"
        self.assertEqual(scan_payload(payload), "clean")

    def test_eicar_signature_returns_infected_through_authenticated_http_api(self):
        self.assertEqual(scan_payload(EICAR), "infected")

    @patch("worker.delete_object")
    @patch("worker.finish_job")
    @patch("worker.upload_final")
    @patch("worker.download_object")
    def test_worker_releases_clean_pdf_only_after_real_clamav_clean_verdict(
        self, download, upload, finish, delete
    ):
        payload = b"%PDF-1.7\nTruckSafe clean worker fixture.\n%%EOF"
        download.return_value = payload
        finish.return_value = "clean"
        job = {
            "id": "11111111-1111-4111-8111-111111111111",
            "quarantine_path": "fleet/job/upload",
            "target_bucket": "fleet-compliance-documents",
            "target_path": "fleet/vehicle/document/file.pdf",
            "expected_size": len(payload),
            "expected_mime": "application/pdf",
        }
        self.assertEqual(process_job(job), "clean")
        upload.assert_called_once()
        self.assertEqual(finish.call_args.args[1], "clean")
        delete.assert_called_once()

    @patch("worker.delete_object")
    @patch("worker.finish_job")
    @patch("worker.upload_final")
    @patch("worker.download_object")
    @patch("worker.sniff_mime", return_value="application/pdf")
    def test_worker_never_releases_eicar_infected_file(
        self, sniff, download, upload, finish, delete
    ):
        download.return_value = EICAR
        finish.return_value = "infected"
        job = {
            "id": "22222222-2222-4222-8222-222222222222",
            "quarantine_path": "fleet/job/upload",
            "target_bucket": "fleet-compliance-documents",
            "target_path": "fleet/vehicle/document/infected.pdf",
            "expected_size": len(EICAR),
            "expected_mime": "application/pdf",
        }
        self.assertEqual(process_job(job), "infected")
        upload.assert_not_called()
        self.assertEqual(finish.call_args.args[1], "infected")
        delete.assert_called_once()


if __name__ == "__main__":
    unittest.main()
