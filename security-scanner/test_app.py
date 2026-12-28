import os
import unittest
from unittest.mock import patch
os.environ.setdefault("SCAN_TOKEN", "t" * 40)
from app import ScanError, scan_bytes

class ScannerProtocolTests(unittest.TestCase):
    @patch("app.socket.create_connection")
    def test_clean_response(self, connect):
        sock = connect.return_value.__enter__.return_value
        sock.recv.side_effect = [b"stream: OK\\0"]
        self.assertEqual(scan_bytes(b"%PDF-1.7 sample"), "clean")
        sent = b"".join(call.args[0] for call in sock.sendall.call_args_list)
        self.assertIn(b"INSTREAM", sent)
        self.assertTrue(sent.endswith(b"\\0\\0\\0\\0"))
    @patch("app.socket.create_connection")
    def test_infected_response(self, connect):
        sock = connect.return_value.__enter__.return_value
        sock.recv.side_effect = [b"stream: Eicar-Test-Signature FOUND\\0"]
        self.assertEqual(scan_bytes(b"test payload"), "infected")
    def test_rejects_empty_payload(self):
        with self.assertRaises(ScanError):
            scan_bytes(b"")
if __name__ == "__main__":
    unittest.main()
