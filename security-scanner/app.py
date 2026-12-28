import hmac
import json
import os
import re
import socket
import threading
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

HOST = os.getenv("CLAMD_HOST", "clamav")
PORT = int(os.getenv("CLAMD_PORT", "3310"))
TOKEN = os.getenv("SCAN_TOKEN", "")
MAX_BYTES = int(os.getenv("MAX_SCAN_BYTES", str(40 * 1024 * 1024)))
TIMEOUT = int(os.getenv("SCAN_TIMEOUT_SECONDS", "90"))
READ_TIMEOUT = int(os.getenv("UPLOAD_READ_TIMEOUT_SECONDS", "15"))
MAX_SIGNATURE_AGE_HOURS = int(os.getenv("MAX_SIGNATURE_AGE_HOURS", "72"))
MAX_CONCURRENT_SCANS = int(os.getenv("MAX_CONCURRENT_SCANS", "2"))
SCAN_SLOTS = threading.BoundedSemaphore(MAX_CONCURRENT_SCANS)


class ScanError(Exception):
    pass


def scan_bytes(payload):
    if not payload or len(payload) > MAX_BYTES:
        raise ScanError("invalid_size")
    ensure_fresh_database()
    with socket.create_connection((HOST, PORT), timeout=TIMEOUT) as sock:
        sock.settimeout(TIMEOUT)
        sock.sendall(b"zINSTREAM\0")
        for offset in range(0, len(payload), 65536):
            chunk = payload[offset:offset + 65536]
            sock.sendall(len(chunk).to_bytes(4, "big") + chunk)
        sock.sendall((0).to_bytes(4, "big"))
        response = bytearray()
        while len(response) < 4096:
            part = sock.recv(1024)
            if not part:
                break
            response.extend(part)
            if b"\0" in part or b"\n" in part:
                break
    result = bytes(response).decode("utf-8", "replace").strip("\0\r\n")
    if result.endswith(": OK"):
        return "clean"
    if result.endswith(" FOUND"):
        return "infected"
    raise ScanError("invalid_scanner_response")


def clamav_version():
    with socket.create_connection((HOST, PORT), timeout=TIMEOUT) as sock:
        sock.settimeout(TIMEOUT)
        sock.sendall(b"zVERSION\0")
        response = bytearray()
        while len(response) < 4096:
            part = sock.recv(1024)
            if not part:
                break
            response.extend(part)
            if b"\0" in part or b"\n" in part:
                break
    result = bytes(response).decode("utf-8", "replace").strip("\0\r\n")
    match = re.search(r"/\d+/([A-Za-z]{3} [A-Za-z]{3}\s+\d{1,2} \d{2}:\d{2}:\d{2} \d{4})", result)
    if not match:
        raise ScanError("signature_version_unavailable")
    try:
        built_at = datetime.strptime(match.group(1), "%a %b %d %H:%M:%S %Y").replace(tzinfo=timezone.utc)
    except ValueError as exc:
        raise ScanError("signature_version_invalid") from exc
    return result, built_at


def ensure_fresh_database():
    if MAX_SIGNATURE_AGE_HOURS < 1:
        raise ScanError("invalid_signature_age_limit")
    _, built_at = clamav_version()
    age = datetime.now(timezone.utc) - built_at
    if age < timedelta(minutes=-5) or age > timedelta(hours=MAX_SIGNATURE_AGE_HOURS):
        raise ScanError("stale_signature_database")


class Handler(BaseHTTPRequestHandler):
    server_version = "TruckSafeScanner"
    sys_version = ""

    def reply(self, status, body, retry_after=None):
        data = json.dumps(body, separators=(",", ":")).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        if retry_after is not None:
            self.send_header("Retry-After", str(retry_after))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.path != "/healthz":
            return self.reply(404, {"status": "not_found"})
        try:
            with socket.create_connection((HOST, PORT), timeout=3) as sock:
                sock.sendall(b"zPING\0")
                if b"PONG" not in sock.recv(32):
                    raise ScanError("not_ready")
            ensure_fresh_database()
            return self.reply(200, {"status": "ready"})
        except (OSError, ScanError):
            return self.reply(503, {"status": "not_ready"})

    def do_POST(self):
        if self.path != "/scan":
            return self.reply(404, {"status": "not_found"})
        if not TOKEN or not hmac.compare_digest(
            self.headers.get("Authorization", ""), "Bearer " + TOKEN
        ):
            return self.reply(401, {"status": "unauthorized"})
        if self.headers.get("Content-Encoding", "identity").lower() != "identity":
            return self.reply(415, {"status": "unsupported_encoding"})
        if self.headers.get("Transfer-Encoding"):
            return self.reply(411, {"status": "content_length_required"})
        try:
            length = int(self.headers.get("Content-Length", "-1"))
        except ValueError:
            length = -1
        if length < 1 or length > MAX_BYTES:
            return self.reply(413, {"status": "invalid_size"})
        if not SCAN_SLOTS.acquire(blocking=False):
            return self.reply(503, {"status": "scanner_busy"}, retry_after=5)
        try:
            self.connection.settimeout(READ_TIMEOUT)
            payload = self.rfile.read(length)
            if len(payload) != length:
                return self.reply(400, {"status": "incomplete_body"})
            return self.reply(200, {"verdict": scan_bytes(payload)})
        except (OSError, ScanError):
            return self.reply(503, {"status": "scan_unavailable"})
        finally:
            SCAN_SLOTS.release()

    def log_message(self, fmt, *args):
        return


if __name__ == "__main__":
    if len(TOKEN) < 32:
        raise SystemExit("SCAN_TOKEN must contain at least 32 characters")
    if MAX_BYTES < 1 or TIMEOUT < 1 or READ_TIMEOUT < 1 or MAX_CONCURRENT_SCANS < 1 or MAX_SIGNATURE_AGE_HOURS < 1:
        raise SystemExit("Scanner limits must be positive integers")
    ThreadingHTTPServer(("0.0.0.0", 8080), Handler).serve_forever()
