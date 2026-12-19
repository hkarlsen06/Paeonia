import type { Doc } from "../_generated/dataModel";
import { canAccessCoupleContent, listActiveMembers } from "./access";
import type { ReaderCtx } from "./db";
import { currentEncryptionEpoch, encryptionAccount, refuseEncryption, requireSealed, sealedHeader } from "./encryption";
import { fail } from "./errors";
import { mediaByteLimit } from "./mediaAssets";
import { MEDIA_DESCRIPTION_MAX_LENGTH } from "./mediaAssetState";

type Asset = Doc<"media_assets">;
type MediaScope = Pick<Asset, "id" | "owner_user_id" | "reserved_parent_id" | "reserved_by_client_operation_id"> & {
  couple_id?: string;
  upload_purpose: string;
  media_type: string;
};

export const encryptedMediaType = "application/octet-stream";
export const encryptedMediaExtension = "bin";

function audience(media: MediaScope): "s" | "p" | "g" {
  switch (media.upload_purpose) {
    case "profile_photo":
    case "widget_drawing_payload":
      return media.couple_id ? "s" : "p";
    case "memory_photo":
    case "story_photo":
    case "game_drawing_payload":
    case "widget_photo":
      return "s";
    case "daily_answer_media":
    case "thread_media":
    case "voice_note":
    case "letter_image":
    case "guess_my_spot_photo":
    case "exquisite_corpse_drawing":
    case "exquisite_corpse_strip":
      return "g";
    default:
      return refuseEncryption();
  }
}

function mediaObject(media: MediaScope): string {
  return `${media.id}:${media.reserved_parent_id}:${media.media_type}`;
}

function mediaRevision(media: MediaScope, byteSize: number, sha256: string) {
  return `${media.reserved_by_client_operation_id}:${byteSize}:${sha256}`;
}

export async function requireMediaReservation(
  ctx: ReaderCtx, media: MediaScope, reservation: string, rotation?: string,
) {
  const header = await requireSealed(ctx, reservation, {
    userId: media.owner_user_id, coupleId: media.couple_id ?? null,
    kind: `media_reserve_${media.upload_purpose}`, object: mediaObject(media),
    revision: media.reserved_by_client_operation_id, audience: audience(media), maxBytes: 1,
  });
  if (header.size !== 1) return refuseEncryption();
  if (rotation === undefined) return { device: header.device, epoch: header.epoch ?? undefined };
  if (rotation.length > 1_024 || !media.couple_id || !header.epoch) return refuseEncryption();
  const previousEpoch = sealedHeader(rotation).revision.split(":")[1];
  if (!previousEpoch || previousEpoch === header.epoch) return refuseEncryption();
  const proof = await requireSealed(ctx, rotation, {
    userId: media.owner_user_id, coupleId: media.couple_id,
    kind: `media_rotate_${media.upload_purpose}`, object: mediaObject(media),
    revision: `${media.reserved_by_client_operation_id}:${previousEpoch}`, audience: audience(media), maxBytes: 1,
  });
  if (proof.size !== 1 || proof.device !== header.device || proof.epoch !== header.epoch) return refuseEncryption();
  return { device: header.device, epoch: header.epoch, previousEpoch };
}

/** Never trim, index, fingerprint or normalize the contents of an envelope. */
export async function mediaDescription(
  ctx: ReaderCtx, value: string, expected: {
    userId: string; coupleId: string | null; object: string; revision: string;
    maximum?: number;
  },
): Promise<string> {
  const maximum = expected.maximum ?? MEDIA_DESCRIPTION_MAX_LENGTH;
  await requireSealed(ctx, value, {
    userId: expected.userId, coupleId: expected.coupleId, object: expected.object, revision: expected.revision,
    kind: "media_description", audience: expected.coupleId === null ? "p" : "g", maxBytes: maximum * 4,
  });
  return value;
}

/** Tink AES256_GCM_HKDF_1MB RAW has a 40-byte header, then a tag per segment.
 * The last segment must have data. The object store and rate limits charge the whole ciphertext. */
export function validEncryptedMediaLength(bytes: number, limit: number): boolean {
  if (!Number.isSafeInteger(bytes) || bytes <= 56) return false;
  const segments = Math.ceil(bytes / 1_048_576);
  const lastSegment = bytes - (segments - 1) * 1_048_576;
  return lastSegment > 16 && bytes - 40 - 16 * segments <= limit;
}

export async function requireMediaDescriptor(ctx: ReaderCtx, media: Asset, descriptor: string, size: number, sha: string) {
  const limit = media.upload_purpose === "widget_drawing_payload" ? 2_097_152 :
    mediaByteLimit(media.media_type, media.upload_purpose);
  if (!validEncryptedMediaLength(size, limit)) fail("23514", "byte size is out of range");
  const header = await requireSealed(ctx, descriptor, {
    userId: media.owner_user_id, coupleId: media.couple_id ?? null,
    kind: `media_${media.upload_purpose}`, object: mediaObject(media),
    revision: mediaRevision(media, size, sha), audience: audience(media), maxBytes: 1_024,
  });
  if (header.size === 0 || (media.reservation_device_id &&
      (media.reservation_device_id !== header.device || media.reservation_epoch_id !== (header.epoch ?? undefined)))) {
    return refuseEncryption();
  }
}

/** At a new attachment, re-check the signature against the current device and epoch.
 * Authorized historical reads separately verify old signatures and archive keys on device. */
export async function requireMediaProtection(ctx: ReaderCtx, userId: string, asset: Asset) {
  if (!asset.encrypted_descriptor || asset.owner_user_id !== userId || !asset.sha256 || !asset.byte_size ||
      asset.mime_type !== encryptedMediaType || !asset.storage_path.endsWith(".bin")) return refuseEncryption();
  await requireMediaDescriptor(ctx, asset, asset.encrypted_descriptor, asset.byte_size, asset.sha256);
}

export async function requireMediaTransfer(ctx: ReaderCtx, media: Asset, shared: string, size: number, sha: string) {
  if (media.upload_purpose !== "profile_photo" && media.upload_purpose !== "widget_drawing_payload") {
    return refuseEncryption();
  }
  const { couple, epoch } = sealedHeader(shared);
  if (!couple || !epoch || (media.couple_id !== undefined && media.couple_id !== couple) ||
      !(await canAccessCoupleContent(ctx, media.owner_user_id, couple))) return refuseEncryption();
  const header = await requireSealed(ctx, shared, {
    userId: media.owner_user_id, coupleId: couple, kind: `media_share_${media.upload_purpose}`,
    object: mediaObject(media), revision: `${mediaRevision(media, size, sha)}:${epoch}`, audience: "s", maxBytes: 1_024,
  });
  if (header.size === 0) return refuseEncryption();
}

export function mediaReference(asset: Asset, descriptor: string) {
  if (!asset.byte_size || !asset.sha256) return refuseEncryption();
  return {
    id: asset.id,
    owner_user_id: asset.owner_user_id,
    reserved_parent_id: asset.reserved_parent_id,
    reserved_by_client_operation_id: asset.reserved_by_client_operation_id,
    upload_purpose: asset.upload_purpose,
    media_type: asset.media_type,
    byte_size: asset.byte_size,
    sha256: asset.sha256,
    encrypted_descriptor: descriptor,
  };
}

/** The owner has not yet wrapped this personal media for the couple. */
export const mediaNotSharedYet = { code: "55000", message: "media is not shared yet" } as const;

/** Invoke only after canReadMediaAsset succeeds. A personal envelope never leaves its owner.
 * A superseded partner never receives the new couple's wrapping, or vice versa. */
export async function authorizedMediaReference(ctx: ReaderCtx, userId: string, asset: Asset) {
  if (!asset.encrypted_descriptor) {
    // Only a screenshot the person attached to a problem report is stored without a descriptor.
    if (asset.upload_purpose === "problem_report_screenshot") return undefined;
    return refuseEncryption();
  }
  if (asset.owner_user_id === userId || sealedHeader(asset.encrypted_descriptor).audience !== "p") {
    return mediaReference(asset, asset.encrypted_descriptor);
  }
  const shared = asset.shared_encrypted_descriptor;
  const header = shared ? sealedHeader(shared) : undefined;
  // Right after pairing, the owner's phone still has to wrap its personal photo or first drawing
  // for the couple, also a photo it wrapped for an earlier couple. Say so apart from a refusal, so
  // the partner's phone asks again shortly. Once the owner has replaced their keys, nothing can
  // wrap it any more.
  if (!shared || (header?.couple && !(await canAccessCoupleContent(ctx, userId, header.couple)))) {
    const owner = await encryptionAccount(ctx, asset.owner_user_id);
    return owner?.archive_id === sealedHeader(asset.encrypted_descriptor).archive
      ? fail(mediaNotSharedYet.code, mediaNotSharedYet.message)
      : refuseEncryption();
  }
  if (!header?.couple || header.author !== asset.owner_user_id ||
      (asset.couple_id !== undefined && asset.couple_id !== header.couple) ||
      !(await canAccessCoupleContent(ctx, asset.owner_user_id, header.couple))) return refuseEncryption();
  return mediaReference(asset, shared);
}

export async function hasCurrentTransfer(ctx: ReaderCtx, asset: Asset, coupleId: string) {
  if (!asset.shared_encrypted_descriptor) return false;
  const header = sealedHeader(asset.shared_encrypted_descriptor);
  return header.couple === coupleId && (await currentEncryptionEpoch(ctx, coupleId))?.id === header.epoch;
}

export type MediaRole = "owner" | "partner";

/** Re-check a signed URL against the live attachment at GET, without putting a user id in the URL. */
export async function mediaReader(ctx: ReaderCtx, asset: Asset, role: MediaRole): Promise<string | undefined> {
  if (role === "owner") return asset.owner_user_id;
  const wire = asset.shared_encrypted_descriptor ?? asset.encrypted_descriptor;
  const coupleId = wire && sealedHeader(wire).couple;
  if (!coupleId || (asset.couple_id && asset.couple_id !== coupleId)) return undefined;
  const members = await listActiveMembers(ctx, coupleId);
  if (!members.some((member) => member.user_id === asset.owner_user_id)) return undefined;
  return members.find((member) => member.user_id !== asset.owner_user_id)?.user_id;
}
