import { fail } from "./errors";

// Kept apart from mediaAssets.ts, whose access checks load the games. Every function loads all it imports on each call.

/**
 * Port of `internal.media_byte_limit`. A profile photo is the one upload an account without a
 * subscription can make, so it gets what the app sends for one: `ImageCompressor.maxUploadBytes`.
 */
export function mediaByteLimit(mediaType: string, uploadPurpose: string): number {
  if (uploadPurpose === "profile_photo") return mediaType === "image" ? 1_500_000 : 0;
  switch (mediaType) {
    case "image":
    case "drawing_payload":
      return 10_485_760;
    case "voice":
    case "report_snapshot":
      return 52_428_800;
    case "video":
      // 80 MiB. Cloudflare in front of the API refuses requests over 100 MB.
      return 83_886_080;
    default:
      return 0;
  }
}

const MIME_TYPES: Record<string, string[]> = {
  image: ["image/jpeg", "image/png", "image/heic", "image/heif", "image/webp", "image/gif"],
  video: ["video/mp4"],
  voice: ["audio/mp4", "audio/mpeg", "audio/aac", "audio/wav", "audio/x-caf"],
  drawing_payload: ["application/octet-stream", "application/x-pkdrawing"],
  report_snapshot: ["image/jpeg", "image/png", "application/pdf", "application/json"],
};

const EXTENSIONS: Record<string, string[]> = {
  image: ["jpg", "png", "heic", "heif", "webp", "gif"],
  video: ["mp4"],
  voice: ["m4a", "mp4", "aac", "caf", "wav", "mp3"],
  drawing_payload: ["pkdrawing"],
  report_snapshot: ["jpg", "png", "pdf", "json"],
};

/** Only chat keeps an animated GIF. Memories, stories and every other place show still photos. */
function isGifOutsideChat(uploadPurpose: string, mimeOrExtension: string): boolean {
  return (mimeOrExtension === "image/gif" || mimeOrExtension === "gif") && uploadPurpose !== "thread_media";
}

/** Port of `internal.media_mime_matches_type`, plus the GIF rule. Expects a trimmed, lowercase mime type. */
export function mediaMimeMatchesType(mediaType: string, mimeType: string, uploadPurpose: string): boolean {
  const normalized = mimeType.trim().toLowerCase();
  return (MIME_TYPES[mediaType] ?? []).includes(normalized) && !isGifOutsideChat(uploadPurpose, normalized);
}

/** Port of `internal.media_extension_matches_type`, plus the GIF rule. */
export function mediaExtensionMatchesType(mediaType: string, extension: string, uploadPurpose: string): boolean {
  return (EXTENSIONS[mediaType] ?? []).includes(extension) && !isGifOutsideChat(uploadPurpose, extension);
}

/** `_storage.sha256` as lowercase hex. The docs say hex, the backend has stored base64, so accept both. */
export function storageSha256Hex(value: string): string {
  if (/^[0-9a-fA-F]{64}$/.test(value)) return value.toLowerCase();
  try {
    return Array.from(atob(value), (char) => char.charCodeAt(0).toString(16).padStart(2, "0")).join("");
  } catch {
    return "";
  }
}

/** Port of `internal.normalize_media_file_extension`. */
export function normalizeMediaFileExtension(extension: string | null | undefined): string {
  let normalized = (extension ?? "").replace(/^ +| +$/g, "").toLowerCase();
  normalized = normalized.replace(/^\.+/, "");
  if (!/^[a-z0-9]{1,16}$/.test(normalized)) {
    fail("22023", "file extension is not supported");
  }
  return normalized === "jpeg" ? "jpg" : normalized;
}
