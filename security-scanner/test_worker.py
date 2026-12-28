import unittest
from worker import WorkerError, sniff_mime, validate_payload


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


if __name__ == "__main__":
    unittest.main()
