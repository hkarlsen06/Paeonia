import { api } from "./_generated/api";
import type { encryptedPair } from "./encryption.testHelpers";
import { sha256Hex } from "./lib/crypto";
import { newUuid } from "./lib/ids";
import { op, storeBlob, type UploadSpec } from "./media.testing";

export type ProtectedPair = Awaited<ReturnType<typeof encryptedPair>>;

/** The server is intentionally blind to file contents. Supply opaque storage bytes and sign
 * the same independent identities, ciphertext checksum and length as the Swift client. */
export async function protectedUpload(
  pair: ProtectedPair,
  options: {
    purpose?: UploadSpec["purpose"]; type?: UploadSpec["mediaType"]; kind?: UploadSpec["kind"];
    parentId?: string; audience?: "s" | "p" | "g"; pathContext?: Record<string, unknown>;
    description?: string; bytes?: Uint8Array; marker?: string;
  } = {},
) {
  const { alice, t, coupleId } = pair;
  const purpose = options.purpose ?? "story_photo";
  const type = options.type ?? "image";
  const parentId = options.parentId ?? newUuid();
  const kind = options.kind ?? "story";
  const audience = options.audience ?? "s";
  const assetId = newUuid();
  const reserveId = newUuid();
  const object = `${assetId}:${parentId}:${type}`;
  const reserve = {
    ...op(reserveId), p_media_asset_id: assetId,
    p_reserved_parent_kind: kind, p_reserved_parent_id: parentId,
    p_upload_purpose: purpose, p_media_type: type, p_file_extension: "bin",
    p_encrypted_reservation: await alice.seal(`media_reserve_${purpose}`, object, reserveId, "1", audience),
    ...(audience === "p" ? {} : { p_couple_id: coupleId }),
    ...(options.pathContext ? { p_path_context: options.pathContext } : {}),
    ...(options.description ? {
      p_accessibility_text: await alice.seal(
        "media_description", ["thread_message_media", "memory_media"].includes(kind) ? assetId : parentId,
        reserveId, options.description, "g",
      ),
    } : {}),
  };
  const [row] = await alice.as.mutation(api.media.create_pending_media_upload, reserve);
  const bytes = options.bytes ?? crypto.getRandomValues(new Uint8Array(512));
  const mime = "application/octet-stream";
  const storageId = await storeBlob(t, bytes, mime);
  const sha = await sha256Hex(bytes);
  const revision = `${reserveId}:${bytes.byteLength}:${sha}`;
  const descriptor = await alice.seal(`media_${purpose}`, object, revision, options.marker ?? "private descriptor", audience);
  const finalize = {
    ...op(), p_media_asset_id: assetId, p_reserved_by_client_operation_id: reserveId,
    p_bucket: row.bucket, p_storage_path: row.storage_path, p_storage_id: storageId,
    p_reserved_parent_kind: kind, p_reserved_parent_id: parentId, p_upload_purpose: purpose,
    p_media_type: type, p_mime_type: mime, p_byte_size: bytes.byteLength, p_sha256_hex: sha,
    p_encrypted_descriptor: descriptor,
  };
  const finish = () => alice.as.mutation(api.media.finalize_media_upload, finalize);
  return { assetId, parentId, reserveId, object, revision, bytes, sha, descriptor, reserve, finalize, finish };
}
