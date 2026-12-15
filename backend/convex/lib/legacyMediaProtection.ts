import type { Doc, Id } from "../_generated/dataModel";
import { sha256Hex } from "./crypto";
import type { ReaderCtx, WriterCtx } from "./db";
import { refuseEncryption, requireSealed } from "./encryption";
import type { LegacyMediaSource } from "./legacyMediaSource";
import { storageSha256Hex } from "./mediaAssets";
import { encryptedMediaType, validEncryptedMediaLength } from "./mediaEncryption";
import { blobIsReferenced } from "./mediaOrphans";
import { addStoredMediaBytes } from "./mediaStorage";

export type Ticket = Doc<"legacy_media_uploads">;
export type Replacement = {
  storage_id: Id<"_storage">;
  sha256: string;
  byte_size: number;
  encrypted_descriptor: string;
  shared_encrypted_descriptor?: string;
  accessibility_text?: string;
  sealed_bounds?: string;
};

export function staged(ticket: Ticket): Replacement | null {
  if (!ticket.storage_id || !ticket.sha256 || !ticket.byte_size || !ticket.encrypted_descriptor) return null;
  return {
    storage_id: ticket.storage_id, byte_size: ticket.byte_size, sha256: ticket.sha256,
    encrypted_descriptor: ticket.encrypted_descriptor, shared_encrypted_descriptor: ticket.shared_encrypted_descriptor,
    accessibility_text: ticket.accessibility_text, sealed_bounds: ticket.sealed_bounds,
  };
}

export async function stageAction(ticket: Ticket, value: Replacement) {
  const digest = await sha256Hex([
    ticket.source_challenge, value.storage_id, value.byte_size, value.sha256, value.encrypted_descriptor,
    value.shared_encrypted_descriptor ?? "", value.accessibility_text ?? "", value.sealed_bounds ?? "",
  ].join("\n"));
  return `media-stage:${ticket.id}:${digest}`;
}

export async function commitAction(id: string, asset: string, challenge: string, sha: string) {
  return `media-commit:${id}:${await sha256Hex([asset, challenge, sha].join("\n"))}`;
}

async function validateEnvelopes(ctx: ReaderCtx, ticket: Ticket, source: LegacyMediaSource, value: Replacement) {
  const { asset, attachment } = source;
  const personal = !asset.couple_id;
  const object = `${asset.id}:${asset.reserved_parent_id}:${asset.media_type}`;
  const revision = `${asset.reserved_by_client_operation_id}:${value.byte_size}:${value.sha256}`;
  const shared = ["story_photo", "memory_photo", "game_drawing_payload", "widget_photo", "widget_drawing_payload"];
  const expected = { userId: ticket.owner_user_id, coupleId: asset.couple_id ?? null, imported: true };
  const descriptor = await requireSealed(ctx, value.encrypted_descriptor, {
    ...expected, object, revision, kind: `media_${asset.upload_purpose}`,
    audience: personal ? "p" : shared.includes(asset.upload_purpose) ? "s" : "g", maxBytes: 1024,
  });
  if (descriptor.device !== ticket.device_id || !descriptor.size) return refuseEncryption();
  if (!!attachment.shareProfile !== (value.shared_encrypted_descriptor !== undefined)) return refuseEncryption();
  if (value.shared_encrypted_descriptor !== undefined) {
    const epoch = ticket.epoch_id;
    if (!ticket.couple_id || !epoch || asset.upload_purpose !== "profile_photo") return refuseEncryption();
    const grant = await requireSealed(ctx, value.shared_encrypted_descriptor, {
      ...expected, coupleId: ticket.couple_id, kind: "media_share_profile_photo", object,
      revision: `${revision}:${epoch}`, audience: "s", maxBytes: 1024,
    });
    if (grant.device !== ticket.device_id || grant.size !== descriptor.size) return refuseEncryption();
  }
  if (!!attachment.drawing !== (value.sealed_bounds !== undefined)) return refuseEncryption();
  if (value.sealed_bounds !== undefined) {
    const bounds = await requireSealed(ctx, value.sealed_bounds, {
      ...expected, kind: personal ? "widget_draft_bounds" : "widget_bounds", object: asset.id,
      revision: asset.id, audience: personal ? "p" : "s", maxBytes: 512,
    });
    if (bounds.device !== ticket.device_id || bounds.size === 0) return refuseEncryption();
  }
  if ((source.description !== undefined) !== (value.accessibility_text !== undefined)) return refuseEncryption();
  if (value.accessibility_text !== undefined) {
    const byAsset = ["memory_media", "thread_message_media"].includes(asset.reserved_parent_kind);
    const description = await requireSealed(ctx, value.accessibility_text, {
      ...expected, kind: "media_description", object: byAsset ? asset.id : asset.reserved_parent_id,
      revision: ticket.id, audience: personal ? "p" : "g", maxBytes: attachment.drawing ? 2000 : 8000,
    });
    if (description.device !== ticket.device_id ||
        description.size !== new TextEncoder().encode(source.description).length) return refuseEncryption();
  }
}

export async function validateReplacement(
  ctx: ReaderCtx, ticket: Ticket, source: LegacyMediaSource, value: Replacement,
) {
  const size = source.asset.byte_size;
  const segments = Math.ceil((size + 40) / (1_048_576 - 16));
  if (value.byte_size !== size + 40 + 16 * segments || !validEncryptedMediaLength(value.byte_size, size) ||
      !/^[0-9a-f]{64}$/.test(value.sha256) || value.sha256 === source.asset.sha256 ||
      value.storage_id === source.asset.storage_id) return refuseEncryption();
  await validateEnvelopes(ctx, ticket, source, value);
  const blob = await ctx.db.system.get(value.storage_id);
  if (!blob || blob._creationTime < ticket._creationTime || blob.size !== value.byte_size ||
      blob.contentType?.split(";")[0]?.trim().toLowerCase() !== encryptedMediaType ||
      storageSha256Hex(blob.sha256) !== value.sha256 || await blobIsReferenced(ctx, value.storage_id)) {
    return refuseEncryption();
  }
  const claimed = await ctx.db.query("legacy_media_uploads").withIndex(
    "by_storage_id", q => q.eq("storage_id", value.storage_id),
  ).first();
  if (claimed && claimed._id !== ticket._id) return refuseEncryption();
}

/** Never delete a shared object, evidence, an export, or a staged backup. */
export async function discardUnreferenced(ctx: WriterCtx, id: Id<"_storage">) {
  if (await blobIsReferenced(ctx, id) || await ctx.db.query("legacy_media_uploads").withIndex(
    "by_storage_id", q => q.eq("storage_id", id),
  ).first()) return;
  if (await ctx.db.system.get(id)) await ctx.storage.delete(id);
}

export async function swapMedia(ctx: WriterCtx, ticket: Ticket, source: LegacyMediaSource, value: Replacement) {
  const { asset, attachment } = source;
  // An old first-day gift on the couple canvas is already shared. Give it the same path and
  // descriptor as every other shared drawing. Only an unpaired draft awaits a personal grant.
  const path = attachment.drawing && "revision" in attachment.drawing
    ? `${asset.couple_id}/${attachment.drawing.revision.canvas_id}/revisions/${asset.reserved_parent_id}/drawing.bin`
    : asset.storage_path.replace(/\.[a-zA-Z0-9]{1,16}$/, ".bin");
  const conflict = await ctx.db.query("media_assets").withIndex(
    "by_bucket_storage_path", q => q.eq("bucket", asset.bucket).eq("storage_path", path),
  ).first();
  if (conflict) return refuseEncryption();
  // The old bytes were already attributed to this user. Only add stream framing.
  await addStoredMediaBytes(ctx, asset.owner_user_id, value.byte_size - asset.byte_size);
  await ctx.db.patch(asset._id, {
    storage_id: value.storage_id, byte_size: value.byte_size, mime_type: encryptedMediaType, sha256: value.sha256,
    storage_path: path, encrypted_descriptor: value.encrypted_descriptor,
    shared_encrypted_descriptor: value.shared_encrypted_descriptor,
    accessibility_text: attachment.drawing ? undefined : value.accessibility_text,
    width: undefined, height: undefined, duration_ms: undefined,
  });
  if (attachment.widgetPhoto) {
    await ctx.db.patch(attachment.widgetPhoto._id, { width: undefined, height: undefined });
  }
  if (attachment.drawing) {
    const bounds = { sealed: value.sealed_bounds, accessibilityText: value.accessibility_text };
    const replacement = {
      bounds, payload_bytes: value.byte_size, uncompressed_bytes: value.byte_size,
      stroke_count: undefined, point_count: undefined,
    };
    if ("revision" in attachment.drawing) {
      await ctx.db.patch(attachment.drawing.revision._id, replacement);
    } else {
      const { draft } = attachment.drawing;
      if (!draft.drawing) return refuseEncryption();
      await ctx.db.patch(draft._id, { drawing: { ...draft.drawing, ...replacement, sha256: value.sha256 } });
    }
  }
  await ctx.db.delete(ticket._id);
  await discardUnreferenced(ctx, asset.storage_id);
}
