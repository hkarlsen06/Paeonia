import { api } from "./_generated/api";
import type { encryptedPair } from "./encryption.testHelpers";
import { sha256Hex } from "./lib/crypto";
import { newUuid } from "./lib/ids";
import { op, storeBlob } from "./media.testing";

export type EncryptedPair = Awaited<ReturnType<typeof encryptedPair>>;
export type Member = EncryptedPair["alice"];

/** Real reservation, finalize and signed descriptor, with a synthetic opaque file in convex-test storage. */
export async function attachProtectedFile(
  { t, alice, coupleId }: EncryptedPair, parentId: string, purpose: "daily_answer_media" | "letter_image" | "voice_note",
) {
  const id = newUuid();
  const operation = op();
  const type = purpose === "voice_note" ? "voice" : "image";
  const scope = {
    p_media_asset_id: id, p_reserved_parent_id: parentId, p_upload_purpose: purpose,
    p_reserved_parent_kind: purpose === "letter_image" ? "letter" : "daily_answer_media", p_media_type: type,
  };
  const revision = operation.p_client_operation_id;
  const object = `${id}:${parentId}:${type}`;
  const [reserved] = await alice.as.mutation(api.media.create_pending_media_upload, {
    ...scope, ...operation, p_file_extension: "bin", p_couple_id: coupleId,
    p_encrypted_reservation: await alice.seal(`media_reserve_${purpose}`, object, revision, "1", "g"),
  });
  const file = crypto.getRandomValues(new Uint8Array(97));
  const mime = "application/octet-stream";
  const sha = await sha256Hex(file);
  const descriptor = await alice.seal(`media_${purpose}`, object, `${revision}:${file.length}:${sha}`, "descriptor", "g");
  await alice.as.mutation(api.media.finalize_media_upload, {
    ...scope, ...op(), p_reserved_by_client_operation_id: revision, p_bucket: reserved.bucket,
    p_storage_path: reserved.storage_path, p_storage_id: await storeBlob(t, file, mime),
    p_byte_size: file.length, p_sha256_hex: sha, p_mime_type: mime, p_encrypted_descriptor: descriptor,
  });
  return { id, descriptor };
}
