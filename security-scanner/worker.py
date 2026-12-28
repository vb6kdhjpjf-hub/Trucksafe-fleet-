import hashlib
import json
import os
import time
import uuid
from urllib.error import HTTPError, URLError
from urllib.parse import quote
from urllib.request import Request, urlopen

SUPABASE_URL = os.getenv("SUPABASE_URL", "").rstrip("/")
SERVICE_KEY = os.getenv("SUPABASE_SERVICE_ROLE_KEY", "")
SCANNER_URL = os.getenv("SCANNER_URL", "http://scanner_api:8080").rstrip("/")
SCAN_TOKEN = os.getenv("SCAN_TOKEN", "")
WORKER_ID = os.getenv("WORKER_ID") or str(uuid.uuid4())
POLL_SECONDS = max(2, int(os.getenv("POLL_SECONDS", "5")))
REQUEST_TIMEOUT = max(5, int(os.getenv("REQUEST_TIMEOUT_SECONDS", "45")))
QUARANTINE_BUCKET = "truck-safe-quarantine"
MAX_FILE_BYTES = 10 * 1024 * 1024


class WorkerError(Exception):
    def __init__(self, code, status=None):
        super().__init__(code)
        self.code = code
        self.status = status


class ObjectAlreadyExists(WorkerError):
    pass


def _request(method, url, body=None, headers=None, timeout=REQUEST_TIMEOUT):
    request = Request(url, data=body, headers=headers or {}, method=method)
    try:
        with urlopen(request, timeout=timeout) as response:
            return response.status, response.read()
    except HTTPError as error:
        return error.code, error.read()
    except (URLError, TimeoutError, OSError) as error:
        raise WorkerError("upstream_unavailable") from error


def _auth_headers(content_type=None):
    if not SERVICE_KEY:
        raise WorkerError("service_credentials_missing")
    headers = {
        "apikey": SERVICE_KEY,
        "Authorization": "Bearer " + SERVICE_KEY,
    }
    if content_type:
        headers["Content-Type"] = content_type
    return headers


def _encoded_object_path(path):
    if not isinstance(path, str) or not path or path.startswith("/") or "\\" in path:
        raise WorkerError("invalid_object_path")
    parts = path.split("/")
    if any(part in ("", ".", "..") for part in parts):
        raise WorkerError("invalid_object_path")
    return "/".join(quote(part, safe="") for part in parts)


def rpc(name, payload):
    body = json.dumps(payload, separators=(",", ":")).encode()
    status, response = _request(
        "POST",
        SUPABASE_URL + "/rest/v1/rpc/" + quote(name, safe=""),
        body,
        _auth_headers("application/json"),
    )
    if status < 200 or status >= 300:
        raise WorkerError("rpc_" + name + "_failed", status)
    if not response:
        return None
    try:
        return json.loads(response.decode("utf-8"))
    except (ValueError, UnicodeDecodeError):
        return response.decode("utf-8", "replace")


def storage_download(bucket, path):
    url = SUPABASE_URL + "/storage/v1/object/" + quote(bucket, safe="") + "/" + _encoded_object_path(path)
    status, body = _request("GET", url, headers=_auth_headers())
    if status == 404:
        raise WorkerError("object_not_found", status)
    if status < 200 or status >= 300:
        raise WorkerError("storage_download_failed", status)
    if not body or len(body) > MAX_FILE_BYTES:
        raise WorkerError("invalid_object_size")
    return body


def storage_upload(bucket, path, payload, mime):
    url = SUPABASE_URL + "/storage/v1/object/" + quote(bucket, safe="") + "/" + _encoded_object_path(path)
    headers = _auth_headers(mime)
    headers["x-upsert"] = "false"
    headers["Cache-Control"] = "no-store"
    status, body = _request("POST", url, payload, headers)
    if status in (409, 400) and (b"already exists" in body.lower() or b"duplicate" in body.lower()):
        raise ObjectAlreadyExists("object_already_exists", status)
    if status < 200 or status >= 300:
        raise WorkerError("storage_upload_failed", status)
    return True


def storage_delete(bucket, path):
    url = SUPABASE_URL + "/storage/v1/object/" + quote(bucket, safe="")
    body = json.dumps({"prefixes": [path]}, separators=(",", ":")).encode()
    status, response = _request("DELETE", url, body, _auth_headers("application/json"))
    if status == 404:
        return True
    if status < 200 or status >= 300:
        raise WorkerError("storage_delete_failed", status)
    return True


def sniff_mime(payload):
    if payload.startswith(b"%PDF-"):
        return "application/pdf"
    if payload.startswith(b"\x89PNG\r\n\x1a\n"):
        return "image/png"
    if payload.startswith(b"\xff\xd8\xff"):
        return "image/jpeg"
    if len(payload) >= 12 and payload[:4] == b"RIFF" and payload[8:12] == b"WEBP":
        return "image/webp"
    return None


def digest(payload):
    return hashlib.sha256(payload).hexdigest()


def scan_payload(payload):
    headers = {
        "Authorization": "Bearer " + SCAN_TOKEN,
        "Content-Type": "application/octet-stream",
        "Content-Length": str(len(payload)),
    }
    status, body = _request(
        "POST",
        SCANNER_URL + "/scan",
        payload,
        headers,
        timeout=max(30, REQUEST_TIMEOUT),
    )
    if status != 200:
        raise WorkerError("scanner_unavailable", status)
    try:
        verdict = json.loads(body.decode("utf-8")).get("verdict")
    except (ValueError, AttributeError, UnicodeDecodeError) as error:
        raise WorkerError("scanner_invalid_response") from error
    if verdict not in ("clean", "infected"):
        raise WorkerError("scanner_invalid_verdict")
    return verdict


def finish_job(job, verdict, sha256_value, error_code=None):
    return rpc("finish_file_scan_job", {
        "p_job_id": job["id"],
        "p_worker_id": WORKER_ID,
        "p_verdict": verdict,
        "p_sha256": sha256_value,
        "p_scanner_version": "TruckSafe-ClamAV-worker/1",
        "p_error_code": error_code,
    })


def _ensure_final_upload(job, payload, sha256_value):
    try:
        storage_upload(job["target_bucket"], job["target_path"], payload, job["expected_mime"])
    except ObjectAlreadyExists:
        existing = storage_download(job["target_bucket"], job["target_path"])
        if digest(existing) != sha256_value:
            raise WorkerError("target_path_collision")


def _archive_infected_legacy(job, payload, sha256_value):
    try:
        storage_upload(QUARANTINE_BUCKET, job["quarantine_path"], payload, job["expected_mime"])
    except ObjectAlreadyExists:
        existing = storage_download(QUARANTINE_BUCKET, job["quarantine_path"])
        if digest(existing) != sha256_value:
            raise WorkerError("quarantine_path_collision")
    try:
        storage_delete(job["target_bucket"], job["target_path"])
    except WorkerError as error:
        if error.status != 404:
            raise


def process_job(job):
    source_type = job.get("source_type", "upload")
    try:
        if source_type == "legacy":
            try:
                payload = storage_download(job["target_bucket"], job["target_path"])
            except WorkerError as error:
                if error.code != "object_not_found":
                    raise
                # A prior attempt may already have moved an infected legacy file
                # into quarantine before its final verdict was committed.
                payload = storage_download(QUARANTINE_BUCKET, job["quarantine_path"])
        elif source_type == "upload":
            payload = storage_download(QUARANTINE_BUCKET, job["quarantine_path"])
        else:
            raise WorkerError("unknown_source_type")

        actual_hash = digest(payload)
        if len(payload) != int(job["expected_size"]):
            if source_type == "legacy":
                _archive_infected_legacy(job, payload, actual_hash)
            finish_job(job, "infected", actual_hash)
            return "infected"

        actual_mime = sniff_mime(payload)
        if actual_mime != job["expected_mime"]:
            if source_type == "legacy":
                _archive_infected_legacy(job, payload, actual_hash)
            finish_job(job, "infected", actual_hash)
            return "infected"

        verdict = scan_payload(payload)
        if verdict == "infected":
            if source_type == "legacy":
                _archive_infected_legacy(job, payload, actual_hash)
            finish_job(job, "infected", actual_hash)
            return "infected"

        if source_type == "upload":
            _ensure_final_upload(job, payload, actual_hash)

        finish_job(job, "clean", actual_hash)

        if source_type == "upload":
            try:
                storage_delete(QUARANTINE_BUCKET, job["quarantine_path"])
            except WorkerError:
                # The final object is clean and the quarantine bucket remains
                # private. A later cleanup pass can remove this orphan safely.
                pass
        return "clean"
    except WorkerError as error:
        finish_job(job, "retryable_error", None, error.code[:80])
        return "retryable_error"


def enqueue_legacy_objects():
    items = rpc("list_legacy_file_scan_objects", {
        "p_after_bucket": "",
        "p_after_path": "",
        "p_limit": 100,
    }) or []
    created = 0
    for item in items:
        if not item.get("created_by") or not item.get("expected_size") or not item.get("expected_mime"):
            continue
        request_key = str(uuid.uuid5(
            uuid.NAMESPACE_URL,
            "trucksafe-file-scan:" + item["bucket_id"] + ":" + item["object_path"],
        ))
        rpc("create_legacy_file_scan_job", {
            "p_fleet_id": item["fleet_id"],
            "p_created_by": item["created_by"],
            "p_request_id": request_key,
            "p_target_bucket": item["bucket_id"],
            "p_target_path": item["object_path"],
            "p_expected_size": item["expected_size"],
            "p_expected_mime": item["expected_mime"],
        })
        created += 1
    return created


def run_once():
    enqueue_legacy_objects()
    jobs = rpc("claim_file_scan_jobs", {
        "p_worker_id": WORKER_ID,
        "p_limit": 5,
        "p_lease_seconds": 180,
    }) or []
    results = {"claimed": len(jobs), "clean": 0, "infected": 0, "retryable_error": 0}
    for job in jobs:
        verdict = process_job(job)
        results[verdict] = results.get(verdict, 0) + 1
    return results


def main():
    if not SUPABASE_URL.startswith("https://") or len(SERVICE_KEY) < 32:
        raise SystemExit("SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY are required")
    if len(SCAN_TOKEN) < 32:
        raise SystemExit("SCAN_TOKEN must contain at least 32 characters")
    while True:
        try:
            result = run_once()
            if result["claimed"] or result["clean"] or result["infected"]:
                print(json.dumps(result, separators=(",", ":")))
        except WorkerError as error:
            print(json.dumps({"worker_error": error.code, "status": error.status}, separators=(",", ":")))
        except Exception:
            print(json.dumps({"worker_error": "unexpected_failure"}, separators=(",", ":")))
        time.sleep(POLL_SECONDS)


if __name__ == "__main__":
    main()
