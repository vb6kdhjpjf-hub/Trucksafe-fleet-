const ascii = value => Array.from(value, character => character.charCodeAt(0));

export function hasAllowedFileSignature(mimeType, bytes) {
  const data = bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes || []);
  if (mimeType === "application/pdf") {
    return data.length >= 5 && ascii("%PDF-").every((byte, index) => data[index] === byte);
  }
  if (mimeType === "image/jpeg") {
    return data.length >= 3 && data[0] === 0xff && data[1] === 0xd8 && data[2] === 0xff;
  }
  if (mimeType === "image/png") {
    const signature = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
    return data.length >= signature.length && signature.every((byte, index) => data[index] === byte);
  }
  if (mimeType === "image/webp") {
    return data.length >= 12 &&
      ascii("RIFF").every((byte, index) => data[index] === byte) &&
      ascii("WEBP").every((byte, index) => data[index + 8] === byte);
  }
  return false;
}

export async function validateFileSignature(file) {
  if (!file || typeof file.slice !== "function" || !Number.isFinite(file.size) || file.size < 12) {
    return false;
  }
  try {
    const header = new Uint8Array(await file.slice(0, 12).arrayBuffer());
    return hasAllowedFileSignature(file.type, header);
  } catch {
    return false;
  }
}
