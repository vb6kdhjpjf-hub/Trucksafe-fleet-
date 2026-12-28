import os
import unittest
from datetime import datetime, timedelta, timezone
from unittest.mock import patch

os.environ.setdefault("SCAN_TOKEN", "t" * 40)
from app import ScanError, clamav_version, ensure_fresh_database, scan_bytes


class ScannerProtocolTests(unittest.TestCase):
    @patch("app.ensure_fresh_database")
    @patch("app.socket.create_connection")
    def test_clean_response_and_chunk_framing(self, connect, _freshness):
        sock = connect.return_value.__enter__.return_value
        sock.recv.side_effect = [b"stream: OK\0"]
        payload = b"a" * 70000
        self.assertEqual(scan_bytes(payload), "clean")
        sent = b"".join(call.args[0] for call in sock.sendall.call_args_list)
        self.assertTrue(sent.startswith(b"zINSTREAM\0"))
        self.assertIn((65536).to_bytes(4, "big") + payload[:65536], sent)
        self.assertIn((4464).to_bytes(4, "big") + payload[65536:], sent)
        self.assertTrue(sent.endswith(b"\0\0\0\0"))

    @patch("app.ensure_fresh_database")
    @patch("app.socket.create_connection")
    def test_infected_response(self, connect, _freshness):
        sock = connect.return_value.__enter__.return_value
        sock.recv.side_effect = [b"stream: Eicar-Test-Signature FOUND\0"]
        self.assertEqual(scan_bytes(b"test payload"), "infected")

    @patch("app.ensure_fresh_database")
    @patch("app.socket.create_connection")
    def test_unknown_response_fails_closed(self, connect, _freshness):
        sock = connect.return_value.__enter__.return_value
        sock.recv.side_effect = [b"stream: ERROR\0"]
        with self.assertRaises(ScanError):
            scan_bytes(b"test payload")

    @patch("app.ensure_fresh_database")
    @patch("app.socket.create_connection", side_effect=OSError("offline"))
    def test_daemon_unavailable_fails_closed(self, _connect, _freshness):
        with self.assertRaises(OSError):
            scan_bytes(b"test payload")


    @patch("app.socket.create_connection")
    def test_version_command_reads_signature_build_time(self, connect):
        sock = connect.return_value.__enter__.return_value
        sock.recv.side_effect = [b"ClamAV 1.4.3/27902/Mon Dec 28 05:55:00 2026\0"]
        version, built_at = clamav_version()
        self.assertIn("27902", version)
        self.assertEqual(built_at, datetime(2026, 12, 28, 5, 55, tzinfo=timezone.utc))
        sock.sendall.assert_called_once_with(b"zVERSION\0")

    @patch("app.clamav_version")
    def test_stale_signature_database_fails_closed(self, version):
        version.return_value = ("ClamAV 1.4.3/1/old", datetime.now(timezone.utc) - timedelta(hours=73))
        with self.assertRaises(ScanError) as ctx:
            ensure_fresh_database()
        self.assertEqual(str(ctx.exception), "stale_signature_database")

    @patch("app.clamav_version")
    def test_recent_signature_database_is_accepted(self, version):
        version.return_value = ("ClamAV 1.4.3/1/recent", datetime.now(timezone.utc) - timedelta(hours=1))
        ensure_fresh_database()


    @patch("app.clamav_version")
    def test_future_signature_timestamp_fails_closed(self, version):
        version.return_value = ("ClamAV 1.4.3/1/future", datetime.now(timezone.utc) + timedelta(hours=1))
        with self.assertRaises(ScanError) as ctx:
            ensure_fresh_database()
        self.assertEqual(str(ctx.exception), "stale_signature_database")

    @patch("app.socket.create_connection")
    def test_unparseable_signature_timestamp_fails_closed(self, connect):
        sock = connect.return_value.__enter__.return_value
        sock.recv.side_effect = [b"ClamAV 1.4.3/27902/not-a-date\\0"]
        with self.assertRaises(ScanError) as ctx:
            clamav_version()
        self.assertEqual(str(ctx.exception), "signature_version_unavailable")

    def test_rejects_empty_payload(self):
        with self.assertRaises(ScanError):
            scan_bytes(b"")


if __name__ == "__main__":
    unittest.main()
