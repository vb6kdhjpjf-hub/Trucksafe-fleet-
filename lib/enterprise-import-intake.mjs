const DEFAULT_LIMITS = Object.freeze({
  maxFiles: 10_000,
  maxFileBytes: 1_073_741_824,
  maxTotalBytes: 21_474_836_480,
  maxArchiveEntries: 100_000,
  maxCompressedBytes: 1_073_741_824,
  maxExpandedBytes: 53_687_091_200,
  maxExpansionRatio: 100
});

const EXTENSIONS = Object.freeze({
  ".csv": new Set(["text/csv", "application/csv", "application/octet-stream"]),
  ".json": new Set(["application/json", "text/json", "application/octet-stream"]),
  ".ndjson": new Set(["application/x-ndjson", "application/ndjson", "application/octet-stream"]),
  ".xlsx": new Set(["application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", "application/octet-stream"]),
  ".zip": new Set(["application/zip", "application/x-zip-compressed", "application/octet-stream"])
});

const CONTROL_CHARS = /[\u0000-\u001f\u007f]/u;
const WINDOWS_DRIVE = /^[a-z]:/iu;

function fail(code, details = {}) {
  return { ok: false, code, ...details };
}

function validArchivePolicy(policy) {
  return Number.isSafeInteger(policy.maxArchiveEntries) && policy.maxArchiveEntries >= 1 &&
    Number.isSafeInteger(policy.maxCompressedBytes) && policy.maxCompressedBytes >= 1 &&
    Number.isSafeInteger(policy.maxExpandedBytes) && policy.maxExpandedBytes >= 1 &&
    typeof policy.maxExpansionRatio === "number" &&
    Number.isFinite(policy.maxExpansionRatio) && policy.maxExpansionRatio > 0;
}

function validUploadPolicy(policy) {
  return Number.isSafeInteger(policy.maxFiles) && policy.maxFiles >= 1 &&
    Number.isSafeInteger(policy.maxFileBytes) && policy.maxFileBytes >= 1 &&
    Number.isSafeInteger(policy.maxTotalBytes) && policy.maxTotalBytes >= 1 &&
    validArchivePolicy(policy);
}

export function validateEnterpriseUploadBatch(files, limits = {}) {
  const policy = { ...DEFAULT_LIMITS, ...limits };
  if (!validUploadPolicy(policy)) return fail("invalid_upload_limits");
  if (!Array.isArray(files) || files.length < 1 || files.length > policy.maxFiles) return fail("invalid_file_count");

  let totalBytes = 0;
  const normalized = [];
  for (const file of files) {
    if (!file || typeof file !== "object" || Array.isArray(file)) return fail("invalid_file_descriptor");
    const name = file.name;
    if (typeof name !== "string" || !name.trim() || name.length > 240 || CONTROL_CHARS.test(name)) return fail("invalid_filename");
    const normalizedName = name.normalize("NFKC");
    if (normalizedName.includes("/") || normalizedName.includes("\\") || normalizedName === "." || normalizedName === "..") return fail("path_in_filename");
    const dot = normalizedName.lastIndexOf(".");
    if (dot <= 0) return fail("unsupported_file_type");
    const extension = normalizedName.slice(dot).toLowerCase();
    const allowedMime = EXTENSIONS[extension];
    if (!allowedMime) return fail("unsupported_file_type");
    const mime = typeof file.mimeType === "string" ? file.mimeType.toLowerCase().split(";")[0].trim() : "";
    if (!allowedMime.has(mime)) return fail("mime_extension_mismatch");
    if (!Number.isSafeInteger(file.size) || file.size < 1 || file.size > policy.maxFileBytes) return fail("file_size_limit");
    totalBytes += file.size;
    if (!Number.isSafeInteger(totalBytes) || totalBytes > policy.maxTotalBytes) return fail("batch_size_limit");
    normalized.push(Object.freeze({
      displayName: name.trim(),
      extension,
      mimeType: mime,
      size: file.size
    }));
  }
  return { ok: true, files: Object.freeze(normalized), totalBytes, fileCount: normalized.length };
}

export function validateEnterpriseArchiveEntries(entries, limits = {}) {
  const policy = { ...DEFAULT_LIMITS, ...limits };
  if (!validArchivePolicy(policy)) return fail("invalid_archive_limits");
  if (!Array.isArray(entries) || entries.length > policy.maxArchiveEntries) return fail("archive_entry_count_limit");
  let expandedBytes = 0;
  let compressedBytes = 0;
  let fileCount = 0;
  const seen = new Set();
  const filePaths = new Set();
  for (const entry of entries) {
    if (!entry || typeof entry !== "object" || Array.isArray(entry) || typeof entry.path !== "string" || !entry.path) return fail("invalid_archive_entry");
    const rawPath = entry.path.normalize("NFKC").replace(/\\/gu, "/");
    const isDirectory = entry.isDirectory === true;
    const hasDirectorySuffix = rawPath.endsWith("/");
    if (hasDirectorySuffix && !isDirectory) return fail("unsafe_archive_path", { path: entry.path });
    if (isDirectory && !hasDirectorySuffix) return fail("invalid_archive_entry");
    const path = isDirectory ? rawPath.slice(0, -1) : rawPath;
    const segments = path.split("/");
    if (path.length > 4096 || path.startsWith("/") || WINDOWS_DRIVE.test(path) ||
        segments.some(part => part === ".." || part === "." || part === "" || part.length > 255 || part.includes(":") || /[. ]$/u.test(part))) {
      return fail("unsafe_archive_path", { path: entry.path });
    }
    if (CONTROL_CHARS.test(path) || entry.isSymlink === true ||
        segments.some(part => /^(con|prn|aux|nul|com[1-9]|lpt[1-9])(?:\.|$)/iu.test(part))) {
      return fail("unsafe_archive_entry");
    }
    if (isDirectory && (entry.expandedBytes !== 0 || entry.compressedBytes !== 0)) return fail("invalid_archive_size");
    const normalizedPath = path.normalize("NFKC").toLowerCase();
    if (seen.has(normalizedPath)) return fail("duplicate_archive_path", { path: entry.path });
    const parentSegments = normalizedPath.split("/");
    parentSegments.pop();
    let parentPath = "";
    for (const segment of parentSegments) {
      parentPath = parentPath ? `${parentPath}/${segment}` : segment;
      if (filePaths.has(parentPath)) return fail("archive_path_conflict", { path: entry.path });
    }
    if (!isDirectory) {
      fileCount += 1;
      const descendantPrefix = `${normalizedPath}/`;
      for (const existingPath of seen) {
        if (existingPath.startsWith(descendantPrefix)) return fail("archive_path_conflict", { path: entry.path });
      }
      filePaths.add(normalizedPath);
    }
    seen.add(normalizedPath);
    if (!Number.isSafeInteger(entry.expandedBytes) || entry.expandedBytes < 0 ||
        !Number.isSafeInteger(entry.compressedBytes) || entry.compressedBytes < 0) return fail("invalid_archive_size");
    expandedBytes += entry.expandedBytes;
    compressedBytes += entry.compressedBytes;
    if (!Number.isSafeInteger(expandedBytes) || expandedBytes > policy.maxExpandedBytes) return fail("archive_expanded_size_limit");
    if (!Number.isSafeInteger(compressedBytes)) return fail("invalid_archive_size");
    if (compressedBytes > policy.maxCompressedBytes) return fail("archive_compressed_size_limit");
  }
  if (fileCount === 0) return fail("empty_archive");
  const ratio = compressedBytes === 0 ? (expandedBytes === 0 ? 1 : Infinity) : expandedBytes / compressedBytes;
  if (ratio > policy.maxExpansionRatio) return fail("archive_expansion_ratio_limit");
  return { ok: true, entryCount: entries.length, expandedBytes, compressedBytes, expansionRatio: ratio };
}
