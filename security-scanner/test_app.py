import os
import unittest
from unittest.mock import patch

os.environ.setdefault("SCAN_TOKEN", "t" * 40)
from app import ScanError, scan_bytes


class ScannerProtocolTests(unittest.TestCase):
    @patch("app.socket.create_connection")
    def test_clean_response_and_chunk_framing(self, connect):
        sock = connect.return_value.__enter__.return_value
        sock.recv.side_effect = [b"stream: OK\\0"]
        payload = b"a" * 70000
        self.assertEqual(scan_bytes(payload), "clean")
        sent = b"".join(call.args[0] for call in sock.sendall.call_args_list)
        self.assertTrue(sent.startswith(b"zINSTREAM\\0"))
        self.assertIn((65536).to_bytes(4, "big") + payload[:65536], sent)
        self.assertIn((4464).to_bytes(4, "big") + payload[65536:], sent)
        self.assertTrue(sent.endswith(b"\\0\\0\\0\\0"))

    @patch("app.socket.create_connection")
    def test_infected_response(self, connect):
        sock = connect.return_value.__enter__.return_value
        sock.recv.side_effect = [b"stream: Eicar-Test-Signature FOUND\\0"]
        self.assertEqual(scan_bytes(b"test payload"), "infected")

    @patch("app.socket.create_connection")
    def test_unknown_response_fails_closed(self, connect):
        sock = connect.return_value.__enter__.return_value
        sock.recv.side_effect = [b"stream: ERROR\\0"]
        with self.assertRaises(ScanError):
            scan_bytes(b"test payload")

    @patch("app.socket.create_connection", side_effect=OSError("offline"))
    def test_daemon_unavailable_fails_closed(self, _connect):
        with self.assertRaises(OSError):
            scan_bytes(b"test payload")

    def test_rejects_empty_payload(self):
        with self.assertRaises(ScanError):
            scan_bytes(b"")


if __name__ == "__main__":
    unittest.main()
