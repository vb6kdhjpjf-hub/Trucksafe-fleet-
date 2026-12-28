import hashlib
import json
import logging
import os
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid

SUPABASE_URL = os.getenv("SUPABASE_URL", "").rstrip("/")
SERVICE_ROLE_KEY = os.getenv("SUPABASE_SERVICE_ROLE_KEY", "")
SCANNER_URL = os.getenv("SCANNER_URL", "http://scanner_api:8080/scan")
SCAN_TOKEN = os.getenv("SCAN_TOKEN", "")
SCANNER_VERSION = os.getenv("SCANNER_VERSION", "clamav-service")
POLL_SECONDS = int(os.getenv("POLL_SECONDS", "5"))
REQUEST_TIMEOUT = int(os.getenv("REQUEST_TIMEOUT_SECONDS", "120"))
MAX_FILE_BYTES = int(os.getenv("MAX_FILE_BYTES", str(10 * 1024 * 1024)))
WORKER_ID = os.getenv("WORKER_ID", str(uuid.uuid4()))

logging.basicConfig(level=os.getenv("LOG_LEVEL", "INFO"), format="%(asctime)s %(levelname)s %(message)s")
log = logging.getLogger("trucksafe-scan-worker")


class WorkerError(Exception):
    def __init__(self, code):
        super().__init__(code)
        self.code = code


def http_request(method, url, body=None, headers=None):
    req = urllib.request.Request(url, data=body, headers=headers or {}, method=method)
    try:
        with urllib.request.urlopen(req, timeout=REQUEST_TIMEOUT) as response:
            return response.status, response.headers, response.read(MAX_FILE_BYTES + 65536)
    except urllib.error.HTTPError as exc:
        return exc.code, exc.headers, exc.read(65536)
    except (urllib.error.URLError, TimeoutError, OSError) as exc:
        raise WorkerError("upstream_unavailable") from exc


def api_headers(content_type=None):
    headers = {"apikey": SERVICE_ROLE_KEY, "Authorization": "Bearer " + SERVICE_ROLE_KEY}
    if content_type:
        headers["Content-Type"] = content_type
    return headers


def rpc(name, payload):
    status, _, body = http_request("POST", f"{SUPABASE_URL}/rest/v1/rpc/{name}",
        json.dumps(payload).encode(), api_headers("application/json"))
    if status < 200 or status >= 300:
        raise WorkerError("database_rpc_failed")
    try:
        return json.loads(body.decode())
    except (ValueError, UnicodeDecodeError) as exc:
        raise WorkerError("invalid_rpc_response") from exc


def storage_url(bucket, path):
    return f"{SUPABASE_URL}/storage/v1/object/{bucket}/{urllib.parse.quote(path, safe='/')}"


def download_object(bucket, path):
    url = f"{SUPABASE_URL}/storage/v1/object/authenticated/{bucket}/{urllib.parse.quote(path, safe='/')}"
    status, _, body = http_request("GET", url, headers=api_headers())
    if status != 200:
        raise WorkerError("quarantine_download_failed")
    if len(body) > MAX_FILE_BYTES:
        raise WorkerError("file_too_large")
    return body


def delete_object(bucket, path):
    # Supabase Storage removes object paths through the bucket endpoint with
    # a prefixes array; the object path is not part of the DELETE URL.
    body = json.dumps({"prefixes": [path]}).encode()
    status, _, _ = http_request(
        "DELETE",
        f"{SUPABASE_URL}/storage/v1/object/{bucket}",
        body=body,
        headers=api_headers("application/json"),
    )
    if status not in (200, 204):
        raise WorkerError("quarantine_cleanup_failed")


def upload_final(bucket, path, payload, mime, digest):
    headers = api_headers(mime)
    headers["x-upsert"] = "false"
    status, _, _ = http_request("POST", storage_url(bucket, path), body=payload, headers=headers)
    if 200 <= status < 300:
        return
    if status in (400, 409):
        existing = download_object(bucket, path)
        if hashlib.sha256(existing).hexdigest() == digest:
            return
        raise WorkerError("final_object_conflict")
    raise WorkerError("final_object_upload_failed")


def sniff_mime(payload):
    if payload.startswith(b"%PDF-"):
        return "application/pdf"
    if payload.startswith(b"\xff\xd8\xff"):
        return "image/jpeg"
    if payload.startswith(b"\x89PNG\r\n\x1a\n"):
        return "image/png"
    if len(payload) >= 12 and payload[:4] == b"RIFF" and payload[8:12] == b"WEBP":
        return "image/webp"
    return None


def validate_payload(payload, expected_size, expected_mime):
    if not payload or len(payload) > MAX_FILE_BYTES or len(payload) != int(expected_size):
        raise WorkerError("size_mismatch")
    actual_mime = sniff_mime(payload)
    if actual_mime is None or actual_mime != expected_mime:
        raise WorkerError("mime_mismatch")
    return hashlib.sha256(payload).hexdigest()


def scan_payload(payload):
    headers = {"Authorization": "Bearer " + SCAN_TOKEN,
        "Content-Type": "application/octet-stream", "Content-Length": str(len(payload))}
    status, _, body = http_request("POST", SCANNER_URL, body=payload, headers=headers)
    if status != 200:
        raise WorkerError("scanner_unavailable")
    try:
        verdict = json.loads(body.decode()).get("verdict")
    except (ValueError, UnicodeDecodeError, AttributeError) as exc:
        raise WorkerError("invalid_scanner_response") from exc
    if verdict not in ("clean", "infected"):
        raise WorkerError("invalid_scanner_verdict")
    return verdict


def finish_job(job_id, verdict, digest=None, error_code=None):
    return rpc("finish_file_scan_job", {
        "p_job_id": job_id, "p_worker_id": WORKER_ID, "p_verdict": verdict,
        "p_sha256": digest, "p_scanner_version": SCANNER_VERSION, "p_error_code": error_code,
    })


def process_job(job):
    job_id = job["id"]
    quarantine_path = job["quarantine_path"]
    try:
        payload = download_object("truck-safe-quarantine", quarantine_path)
        digest = validate_payload(payload, job["expected_size"], job["expected_mime"])
        verdict = scan_payload(payload)
        if verdict == "infected":
            finished_state = finish_job(job_id, "infected", digest=digest)
            if finished_state != "infected":
                raise WorkerError("scan_job_state_not_confirmed")
            # Preserve the original legacy object. The later clean-scan RLS
            # gate makes infected evidence unreadable without destroying it.
            # Keep the quarantine copy as well for controlled investigation.
            if job.get("source_type") != "legacy":
                try:
                    delete_object("truck-safe-quarantine", quarantine_path)
                except WorkerError:
                    log.warning("infected quarantine cleanup deferred job_id=%s", job_id)
            log.warning("scan rejected job_id=%s", job_id)
            return "infected"
        upload_final(job["target_bucket"], job["target_path"], payload, job["expected_mime"], digest)
        finished_state = finish_job(job_id, "clean", digest=digest)
        if finished_state != "clean":
            raise WorkerError("scan_job_state_not_confirmed")
        try:
            delete_object("truck-safe-quarantine", quarantine_path)
        except WorkerError:
            # The final object is already clean and released. A private
            # quarantine orphan is safe; cleanup can be retried separately.
            log.warning("clean quarantine cleanup deferred job_id=%s", job_id)
        log.info("scan released job_id=%s", job_id)
        return "clean"
    except WorkerError as exc:
        try:
            finish_job(job_id, "retryable_error", error_code=exc.code)
        except Exception:
            log.error("could not record retryable scan error job_id=%s", job_id)
        log.warning("scan deferred job_id=%s code=%s", job_id, exc.code)
        return "retryable_error"
    except Exception:
        try:
            finish_job(job_id, "retryable_error", error_code="worker_unexpected_error")
        except Exception:
            log.error("could not record unexpected scan error job_id=%s", job_id)
        log.error("unexpected worker error job_id=%s", job_id)
        return "retryable_error"


def run_once():
    jobs = rpc("claim_file_scan_jobs", {"p_worker_id": WORKER_ID, "p_limit": 1, "p_lease_seconds": 600})
    if not isinstance(jobs, list):
        raise WorkerError("invalid_claim_response")
    for job in jobs:
        process_job(job)
    return len(jobs)


def main():
    if not SUPABASE_URL.startswith("https://") or len(SERVICE_ROLE_KEY) < 20 or len(SCAN_TOKEN) < 32:
        raise SystemExit("Set SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY and a 32+ character SCAN_TOKEN")
    if POLL_SECONDS < 1 or REQUEST_TIMEOUT < 10 or MAX_FILE_BYTES < 1:
        raise SystemExit("Worker limits must be positive")
    log.info("worker started")
    while True:
        try:
            count = run_once()
            if count == 0:
                time.sleep(POLL_SECONDS)
        except WorkerError as exc:
            log.error("worker poll failed code=%s", exc.code)
            time.sleep(max(POLL_SECONDS, 10))


if __name__ == "__main__":
    main()
