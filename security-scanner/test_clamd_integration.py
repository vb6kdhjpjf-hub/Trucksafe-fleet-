import os
import unittest

from app import scan_bytes


@unittest.skipUnless(os.getenv("CLAMD_HOST"), "requires the live ClamAV CI service")
class ClamAVLiveIntegrationTests(unittest.TestCase):
    def test_clean_payload_returns_clean(self):
        payload = b"TruckSafe clean document integration fixture. No executable content."
        self.assertEqual(scan_bytes(payload), "clean")

    def test_eicar_signature_returns_infected(self):
        eicar = rb"X5O!P%@AP[4\PZX54(P^)7CC)7}$EICAR-STANDARD-ANTIVIRUS-TEST-FILE!$H+H*"
        self.assertEqual(scan_bytes(eicar), "infected")


if __name__ == "__main__":
    unittest.main()
