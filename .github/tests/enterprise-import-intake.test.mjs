import test from "node:test";
import assert from "node:assert/strict";
import { validateEnterpriseArchiveEntries, validateEnterpriseUploadBatch } from "../../lib/enterprise-import-intake.mjs";

const csv = { name: "vehicles.csv", mimeType: "text/csv; charset=utf-8", size: 1024 };

test("accepts bounded upload batches and returns safe display metadata", () => {
  const result = validateEnterpriseUploadBatch([csv, { name: "drivers.xlsx", mimeType: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", size: 2048 }]);
  assert.equal(result.ok, true);
  assert.equal(result.fileCount, 2);
  assert.equal(result.totalBytes, 3072);
  assert.equal(result.files[0].displayName, "vehicles.csv");
  assert.equal(Object.isFrozen(result.files), true);
});

test("rejects unsupported types, MIME mismatches, path-bearing names and unsafe sizes", () => {
  assert.equal(validateEnterpriseUploadBatch([{ ...csv, name: "../vehicles.csv" }]).code, "path_in_filename");
  assert.equal(validateEnterpriseUploadBatch([{ ...csv, name: "C:\\vehicles.csv" }]).code, "path_in_filename");
  assert.equal(validateEnterpriseUploadBatch([{ ...csv, name: "vehicles.exe" }]).code, "unsupported_file_type");
  assert.equal(validateEnterpriseUploadBatch([{ ...csv, mimeType: "application/pdf" }]).code, "mime_extension_mismatch");
  assert.equal(validateEnterpriseUploadBatch([{ ...csv, size: 0 }]).code, "file_size_limit");
  assert.equal(validateEnterpriseUploadBatch([{ ...csv, size: 200 }], { maxFileBytes: 100 }).code, "file_size_limit");
  assert.equal(validateEnterpriseUploadBatch([{ ...csv, size: 80 }, { ...csv, name: "more.csv", size: 80 }], { maxTotalBytes: 100 }).code, "batch_size_limit");
});

test("rejects invalid batch descriptors and unsafe policy overrides", () => {
  assert.equal(validateEnterpriseUploadBatch([]).code, "invalid_file_count");
  assert.equal(validateEnterpriseUploadBatch([csv], { maxFiles: 0 }).code, "invalid_upload_limits");
  assert.equal(validateEnterpriseUploadBatch([null]).code, "invalid_file_descriptor");
});

test("rejects archive traversal, absolute paths, symlinks and duplicate paths", () => {
  const base = { expandedBytes: 100, compressedBytes: 100 };
  assert.equal(validateEnterpriseArchiveEntries([{ ...base, path: "../escape.csv" }]).code, "unsafe_archive_path");
  assert.equal(validateEnterpriseArchiveEntries([{ ...base, path: "..／escape.csv" }]).code, "unsafe_archive_path");
  assert.equal(validateEnterpriseArchiveEntries([{ ...base, path: "C:\\temp\\escape.csv" }]).code, "unsafe_archive_path");
  assert.equal(validateEnterpriseArchiveEntries([{ ...base, path: "folder/report.csv:payload" }]).code, "unsafe_archive_path");
  assert.equal(validateEnterpriseArchiveEntries([{ ...base, path: "/root.csv" }]).code, "unsafe_archive_path");
  assert.equal(validateEnterpriseArchiveEntries([{ ...base, path: "folder/trailing. " }]).code, "unsafe_archive_path");
  assert.equal(validateEnterpriseArchiveEntries([{ ...base, path: "folder/" + "a".repeat(256) }]).code, "unsafe_archive_path");
  assert.equal(validateEnterpriseArchiveEntries([{ ...base, path: "folder/CON.txt" }]).code, "unsafe_archive_entry");
  assert.equal(validateEnterpriseArchiveEntries([{ ...base, path: "docs/link", isSymlink: true }]).code, "unsafe_archive_entry");
  assert.equal(validateEnterpriseArchiveEntries([{ ...base, path: "Vehicles.csv" }, { ...base, path: "vehicles.csv" }]).code, "duplicate_archive_path");
});

test("rejects empty archives and archives containing only directories", () => {
  assert.equal(validateEnterpriseArchiveEntries([]).code, "empty_archive");
  assert.equal(validateEnterpriseArchiveEntries([
    { path: "vehicles/", isDirectory: true, expandedBytes: 0, compressedBytes: 0 }
  ]).code, "empty_archive");
});

test("accepts explicit safe directory entries in ordinary ZIP archives", () => {
  const result = validateEnterpriseArchiveEntries([
    { path: "vehicles/", isDirectory: true, expandedBytes: 0, compressedBytes: 0 },
    { path: "vehicles/vehicles.csv", expandedBytes: 100, compressedBytes: 100 }
  ]);
  assert.equal(result.ok, true);
  assert.equal(result.entryCount, 2);
  assert.equal(result.expandedBytes, 100);
});

test("rejects malformed directory entries and file-directory collisions", () => {
  assert.equal(validateEnterpriseArchiveEntries([{ path: "vehicles/", expandedBytes: 0, compressedBytes: 0 }]).code, "unsafe_archive_path");
  assert.equal(validateEnterpriseArchiveEntries([{ path: "vehicles", isDirectory: true, expandedBytes: 0, compressedBytes: 0 }]).code, "invalid_archive_entry");
  assert.equal(validateEnterpriseArchiveEntries([{ path: "vehicles/", isDirectory: true, expandedBytes: 1, compressedBytes: 0 }]).code, "invalid_archive_size");
  assert.equal(validateEnterpriseArchiveEntries([
    { path: "vehicles", expandedBytes: 1, compressedBytes: 1 },
    { path: "vehicles/", isDirectory: true, expandedBytes: 0, compressedBytes: 0 }
  ]).code, "duplicate_archive_path");
});

test("rejects file-as-parent conflicts regardless of archive entry order", () => {
  const file = { expandedBytes: 10, compressedBytes: 10 };
  const directory = { expandedBytes: 0, compressedBytes: 0, isDirectory: true };
  assert.equal(validateEnterpriseArchiveEntries([
    { ...file, path: "vehicles" },
    { ...file, path: "vehicles/vehicles.csv" }
  ]).code, "archive_path_conflict");
  assert.equal(validateEnterpriseArchiveEntries([
    { ...file, path: "vehicles/vehicles.csv" },
    { ...file, path: "vehicles" }
  ]).code, "archive_path_conflict");
  assert.equal(validateEnterpriseArchiveEntries([
    { ...file, path: "vehicles" },
    { ...directory, path: "vehicles/imports/" }
  ]).code, "archive_path_conflict");
});

test("bounds archive expansion, entry count and malformed byte metadata", () => {
  assert.equal(validateEnterpriseArchiveEntries([{ path: "large.csv", expandedBytes: 1000, compressedBytes: 1 }]).code, "archive_expansion_ratio_limit");
  assert.equal(validateEnterpriseArchiveEntries([{ path: "large.csv", expandedBytes: 1000, compressedBytes: 1000 }], { maxExpandedBytes: 500 }).code, "archive_expanded_size_limit");
  assert.equal(validateEnterpriseArchiveEntries([{ path: "a", expandedBytes: -1, compressedBytes: 1 }]).code, "invalid_archive_size");
  assert.equal(validateEnterpriseArchiveEntries([{ path: "a", expandedBytes: 1, compressedBytes: 1 }, { path: "b", expandedBytes: 1, compressedBytes: 1 }], { maxArchiveEntries: 1 }).code, "archive_entry_count_limit");
});

test("bounds total compressed archive bytes", () => {
  assert.equal(validateEnterpriseArchiveEntries([
    { path: "a.csv", expandedBytes: 100, compressedBytes: 60 },
    { path: "b.csv", expandedBytes: 100, compressedBytes: 60 }
  ], { maxCompressedBytes: 100 }).code, "archive_compressed_size_limit");
  assert.equal(validateEnterpriseArchiveEntries([
    { path: "a.csv", expandedBytes: 100, compressedBytes: 60 },
    { path: "b.csv", expandedBytes: 100, compressedBytes: 40 }
  ], { maxCompressedBytes: 100 }).ok, true);
});

test("rejects invalid archive policy overrides instead of bypassing limits", () => {
  assert.equal(validateEnterpriseArchiveEntries([], { maxExpandedBytes: Number.NaN }).code, "invalid_archive_limits");
  assert.equal(validateEnterpriseArchiveEntries([], { maxArchiveEntries: 0 }).code, "invalid_archive_limits");
  assert.equal(validateEnterpriseArchiveEntries([], { maxCompressedBytes: 0 }).code, "invalid_archive_limits");
  assert.equal(validateEnterpriseArchiveEntries([], { maxExpansionRatio: Infinity }).code, "invalid_archive_limits");
  assert.equal(validateEnterpriseArchiveEntries([], { maxExpansionRatio: 0 }).code, "invalid_archive_limits");
});

test("normalizes Unicode filenames before extension validation", () => {
  const result = validateEnterpriseUploadBatch([{ ...csv, name: "vehicles．csv" }]);
  assert.equal(result.ok, true);
  assert.equal(result.files[0].extension, ".csv");
});

test("accepts a safe archive manifest", () => {
  const result = validateEnterpriseArchiveEntries([
    { path: "vehicles/vehicles.csv", expandedBytes: 1000, compressedBytes: 500 },
    { path: "drivers/drivers.csv", expandedBytes: 1000, compressedBytes: 500 }
  ]);
  assert.equal(result.ok, true);
  assert.equal(result.entryCount, 2);
  assert.equal(result.expandedBytes, 2000);
});
