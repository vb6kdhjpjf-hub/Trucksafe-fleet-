import hashlib
import logging
import os
import uuid

from worker import (
    MAX_FILE_BYTES,
    SUPABASE_URL,
    SERVICE_ROLE_KEY,
    WorkerError,
    api_headers,
    download_object,
    http_request,
    rpc,
    sniff_mime,
    storage_url,
)

BUCKETS = {
    "vehicle-registrations",
    "fleet-compliance-documents",
    "incident-photos",
    "delivery-proof-private",
}
PAGE_SIZE = 100
log = logging.getLogger("trucksafe-scan-backfill")


def deterministic_request_id(bucket, path):
    return str(uuid.uuid5(uuid.NAMESPACE_URL, "trucksafe-legacy:" + bucket + ":" + path))


def validate_legacy_object(payload, expected_size, expected_mime):
    if not payload or len(payload) > MAX_FILE_BYTES or len(payload) != int(expected_size):
        raise WorkerError("legacy_size_mismatch")
    if sniff_mime(payload) != expected_mime:
        raise WorkerError("legacy_mime_mismatch")
    return hashlib.sha256(payload).hexdigest()


def upload_quarantine(path, payload, mime, digest):
    headers = api_headers(mime)
    headers["x-upsert"] = "false"
    status, _, _ = http_request(
        "POST",
        storage_url("truck-safe-quarantine", path),
        body=payload,
        headers=headers,
    )
    if 200 <= status < 300:
        return
    if status in (400, 409):
        existing = download_object("truck-safe-quarantine", path)
        if hashlib.sha256(existing).hexdigest() == digest:
            return
        raise WorkerError("quarantine_object_conflict")
    raise WorkerError("quarantine_upload_failed")


def queue_legacy_object(item):
    bucket = item["bucket_id"]
    path = item["object_path"]
    if bucket not in BUCKETS:
        raise WorkerError("unsupported_legacy_bucket")
    payload = download_object(bucket, path)
    digest = validate_legacy_object(payload, item["expected_size"], item["expected_mime"])
    request_id = deterministic_request_id(bucket, path)
    jobs = rpc("create_legacy_file_scan_job", {
        "p_fleet_id": item["fleet_id"],
        "p_created_by": item["created_by"],
        "p_request_id": request_id,
        "p_target_bucket": bucket,
        "p_target_path": path,
        "p_expected_size": int(item["expected_size"]),
        "p_expected_mime": item["expected_mime"],
    })
    job = jobs[0] if isinstance(jobs, list) and jobs else jobs
    if not isinstance(job, dict) or not job.get("job_id"):
        raise WorkerError("invalid_backfill_job")
    state = job.get("state")
    if state not in ("pending_upload", "uploaded", "scanning", "retryable_error"):
        return "already_queued"
    quarantine_path = item["fleet_id"] + "/" + job["job_id"] + "/legacy"
    upload_quarantine(quarantine_path, payload, item["expected_mime"], digest)
    if state == "pending_upload":
        marked = rpc("mark_file_scan_uploaded", {
            "p_job_id": job["job_id"],
            "p_created_by": item["created_by"],
        })
        if marked not in ("uploaded", "scanning"):
            raise WorkerError("legacy_upload_state_not_confirmed")
    return "uploaded"


def main():
    if not SUPABASE_URL.startswith("https://") or len(SERVICE_ROLE_KEY) < 20:
        raise SystemExit("Set the Supabase Test URL and service-role key")
    after_bucket = ""
    after_path = ""
    queued = 0
    skipped = 0
    failed = 0
    while True:
        items = rpc("list_legacy_file_scan_objects", {
            "p_after_bucket": after_bucket,
            "p_after_path": after_path,
            "p_limit": PAGE_SIZE,
        })
        if not isinstance(items, list):
            raise SystemExit("Invalid legacy-object listing response")
        if not items:
            break
        for item in items:
            after_bucket = item["bucket_id"]
            after_path = item["object_path"]
            try:
                result = queue_legacy_object(item)
                if result == "already_queued":
                    skipped += 1
                else:
                    queued += 1
            except WorkerError as exc:
                failed += 1
                log.error("legacy object not queued bucket=%s code=%s", item.get("bucket_id"), exc.code)
        if len(items) < PAGE_SIZE:
            break
    log.info("backfill complete queued=%s already_queued=%s failed=%s", queued, skipped, failed)
    if failed:
        raise SystemExit(2)


if __name__ == "__main__":
    logging.basicConfig(level=os.getenv("LOG_LEVEL", "INFO"), format="%(asctime)s %(levelname)s %(message)s")
    main()
