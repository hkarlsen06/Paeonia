import type { Doc, Id } from "../_generated/dataModel";
import { sha256Hex } from "./crypto";
import { getByUuid, type ReaderCtx } from "./db";
import { currentEncryptionEpoch } from "./encryption";
import { activeImportCouple, type ImportScope, unsupportedImport } from "./legacySource";
import { isUsableMediaAsset, MEDIA_DESCRIPTION_MAX_LENGTH } from "./mediaAssetState";
import { canReadMediaAsset, mediaByteLimit, mediaMimeMatchesType, storageSha256Hex } from "./mediaAssets";
import { isChatSubjectAvailable, subjectOfThread } from "./threadSubjects";

type Asset = Doc<"media_assets">;
type Drawing = { revision: Doc<"widget_drawing_revisions"> } | { draft: Doc<"first_day_drafts"> };
type Attachment = { drawing?: Drawing; widgetPhoto?: Doc<"widget_photos">; shareProfile?: boolean };

export type LegacyMediaSource = {
  asset: Asset & { storage_id: Id<"_storage">; byte_size: number; sha256: string; mime_type: string };
  attachment: Attachment;
  version: string;
  geometry?: Record<string, number>;
  description?: string;
  extension: string;
};

function validKind(asset: Asset) {
  const type = asset.media_type;
  const visual = type === "image" || type === "video";
  const kind = asset.reserved_parent_kind;
  switch (asset.upload_purpose) {
    case "profile_photo": return kind === "profile_photo" && type === "image" && asset.bucket === "profile-photos";
    case "widget_drawing_payload": return kind === "widget_drawing_revision" && type === "drawing_payload" &&
      asset.bucket === "widget-drawings";
    case "game_drawing_payload": return kind === "game_move" && type === "drawing_payload" && asset.bucket === "game-drawings";
    case "exquisite_corpse_strip":
    case "exquisite_corpse_drawing": return kind === "exquisite_corpse_part" && type === "drawing_payload" &&
      asset.bucket === "game-drawings";
  }
  if (asset.bucket !== "couple-media") return false;
  switch (asset.upload_purpose) {
    case "story_photo": return kind === "story" && visual;
    case "memory_photo": return kind === "memory_media" && visual;
    case "thread_media": return kind === "thread_message_media" && visual;
    case "daily_answer_media": return kind === "daily_answer_media" && type === "image";
    case "voice_note": return ["memory_media", "daily_answer_media", "thread_message_media"].includes(kind) && type === "voice";
    case "widget_photo": return kind === "widget_photo" && type === "image";
    case "letter_image": return kind === "letter" && type === "image";
    case "guess_my_spot_photo": return kind === "guess_my_spot_round" && type === "image";
    default: return false;
  }
}

// Ordinary read access alone is insufficient. In particular a partner can see a
// revealed answer but only the answer's actual author can import its attachment.
async function attachmentFor(ctx: ReaderCtx, scope: ImportScope, asset: Asset): Promise<Attachment | null> {
  if (!await canReadMediaAsset(ctx, scope.userId, asset)) return null;
  const parent = asset.reserved_parent_id;
  const owner = scope.userId;
  switch (asset.reserved_parent_kind) {
    case "profile_photo": {
      const profile = await ctx.db.query("profiles").withIndex("by_user_id", q => q.eq("user_id", owner)).unique();
      if (parent !== owner || asset.couple_id || !profile || profile.deleted_at || profile.moderation_status !== "visible" ||
          (profile.profile_photo_asset_id !== asset.id && profile.provider_profile_photo_asset_id !== asset.id)) return null;
      const selected = (profile.profile_photo_asset_id ?? profile.provider_profile_photo_asset_id) === asset.id;
      return { shareProfile: selected && !!scope.coupleId };
    }
    case "widget_drawing_revision": {
      if (!asset.couple_id) {
        const draft = await ctx.db.query("first_day_drafts").withIndex("by_user_id", q => q.eq("user_id", owner)).unique();
        return !scope.coupleId && draft && !draft.gift_couple_id && draft.drawing?.media_asset_id === asset.id &&
          draft.drawing.revision_id === parent ? { drawing: { draft } } : null;
      }
      const revision = await getByUuid(ctx, "widget_drawing_revisions", parent);
      return revision?.author_user_id === owner && revision.payload_media_asset_id === asset.id
        ? { drawing: { revision } } : null;
    }
    case "widget_photo": {
      const widgetPhoto = await ctx.db.query("widget_photos").withIndex(
        "by_media_asset_id", q => q.eq("media_asset_id", asset.id),
      ).first();
      return widgetPhoto?.sender_user_id === owner && widgetPhoto.couple_id === scope.coupleId ? { widgetPhoto } : null;
    }
    case "story": {
      const story = await getByUuid(ctx, "stories", parent);
      return story?.author_user_id === owner && story.media_asset_id === asset.id ? {} : null;
    }
    case "letter": {
      const letter = await getByUuid(ctx, "letters", parent);
      return letter?.author_user_id === owner && letter.recipient_user_id === scope.partnerId &&
        letter.media_asset_id === asset.id ? {} : null;
    }
    case "memory_media": {
      const row = await getByUuid(ctx, "memory_media", parent);
      return row?.owner_user_id === owner && (row.media_asset_id === asset.id || row.motion_media_asset_id === asset.id)
        ? {} : null;
    }
    case "daily_answer_media": {
      const answer = await getByUuid(ctx, "daily_question_answers", parent);
      if (!answer || answer.user_id !== owner || answer.deleted_at || answer.moderation_status !== "visible") return null;
      const link = await ctx.db.query("daily_answer_media").withIndex(
        "by_answer_id_media_asset_id", q => q.eq("answer_id", parent).eq("media_asset_id", asset.id),
      ).first();
      const instance = await getByUuid(ctx, "daily_question_instances", answer.instance_id);
      return link && instance?.status === "active" && instance.couple_id === scope.coupleId ? {} : null;
    }
    case "thread_message_media": {
      const message = await getByUuid(ctx, "thread_messages", parent);
      if (!message || message.sender_user_id !== owner || message.view_once || message.view_once_expires_at ||
          message.view_once_opened_at || message.saved_by_user_id || message.screenshot_at) return null;
      const thread = await getByUuid(ctx, "conversation_threads", message.thread_id);
      const subject = thread && await subjectOfThread(ctx, thread);
      return thread && subject && await isChatSubjectAvailable(ctx, thread.couple_id, subject) ? {} : null;
    }
    case "game_move": {
      const move = await getByUuid(ctx, "game_moves", parent);
      return move?.drawer_user_id === owner && move.drawing_media_asset_id === asset.id ? {} : null;
    }
    // These two rules in canReadMediaAsset already check the sender, part, file and current game.
    case "guess_my_spot_round":
    case "exquisite_corpse_part": return {};
    default: return null;
  }
}

function geometryFor(drawing: Drawing, asset: Asset) {
  const row = "revision" in drawing ? drawing.revision : drawing.draft.drawing;
  if (!row || row.payload_bytes !== asset.byte_size || row.compression !== "none" ||
      row.uncompressed_bytes !== row.payload_bytes || ("sha256" in row && row.sha256 !== asset.sha256)) return null;
  const bounds: unknown = row.bounds;
  if (!bounds || typeof bounds !== "object" || Array.isArray(bounds)) return null;
  const values = bounds as Record<string, unknown>;
  if (Object.keys(values).some(key => !["x", "y", "width", "height", "canvasSide", "accessibilityText"].includes(key))) {
    return null;
  }
  const { x, y, width, height, canvasSide, accessibilityText } = values;
  if (typeof x !== "number" || typeof y !== "number" || typeof width !== "number" || typeof height !== "number" ||
      typeof canvasSide !== "number" || !(canvasSide >= 1 && canvasSide <= 4096) ||
      ![x, y, width, height].every(n => Number.isFinite(n) && Math.abs(n) <= 65_536) || width < 0 || height < 0) return null;
  if (accessibilityText !== undefined && (typeof accessibilityText !== "string" ||
      Array.from(accessibilityText).length > 500 || accessibilityText.trimStart().startsWith("p1."))) return null;
  const strokeCount = row.stroke_count ?? 0;
  const pointCount = row.point_count ?? 0;
  if (!Number.isSafeInteger(strokeCount) || !Number.isSafeInteger(pointCount) ||
      strokeCount < 0 || strokeCount > 5000 || pointCount < 0 || pointCount > 200_000) return null;
  return { geometry: { x, y, width, height, canvasSide, strokeCount, pointCount }, description: accessibilityText };
}

const formats: Record<string, string> = {
  "image/jpeg": "jpg", "image/png": "png", "image/heic": "heic", "image/heif": "heif",
  "image/gif": "gif", "image/webp": "webp", "video/mp4": "mp4", "audio/mp4": "m4a",
  "application/octet-stream": "pkdrawing", "application/x-pkdrawing": "pkdrawing",
};

/** Used on discovery, reserve, both HTTP downloads, staging, and immediately before the swap. */
export async function legacyMediaSource(
  ctx: ReaderCtx, scope: ImportScope, asset: Asset | null,
): Promise<LegacyMediaSource | typeof unsupportedImport | null> {
  if (!asset || asset.owner_user_id !== scope.userId || !isUsableMediaAsset(asset) ||
      asset.encrypted_descriptor !== undefined || asset.shared_encrypted_descriptor !== undefined ||
      asset.storage_path.endsWith(".bin") ||
      !validKind(asset) || asset.expected_bucket !== asset.bucket || asset.expected_media_type !== asset.media_type) return null;
  if (asset.couple_id ? !await activeImportCouple(ctx, scope, asset.couple_id) :
      !["profile_photo", "widget_drawing_payload"].includes(asset.upload_purpose)) return null;
  const attachment = await attachmentFor(ctx, scope, asset);
  if (!attachment || await ctx.db.query("report_snapshot_assets").withIndex(
    "by_source_media_asset_id", q => q.eq("source_media_asset_id", asset.id),
  ).first()) return null;
  const limit = asset.upload_purpose === "widget_drawing_payload" ? 2_097_152 :
    mediaByteLimit(asset.media_type, asset.upload_purpose);
  const { storage_id, byte_size, sha256, mime_type, accessibility_text } = asset;
  const metadata = [asset.width, asset.height, asset.duration_ms];
  if (!asset.upload_finalized_at || !storage_id || !byte_size || !Number.isSafeInteger(byte_size) ||
      byte_size < 1 || byte_size > limit || metadata.some(n => n !== undefined && (!Number.isSafeInteger(n) || n < 1)) ||
      !sha256 || !/^[a-f0-9]{64}$/.test(sha256) || !mime_type || !formats[mime_type] ||
      !mediaMimeMatchesType(asset.media_type, mime_type, asset.upload_purpose) ||
      !/\.[a-zA-Z0-9]{1,16}$/.test(asset.storage_path) || (accessibility_text !== undefined &&
        (accessibility_text.trimStart().startsWith("p1.") || Array.from(accessibility_text).length > MEDIA_DESCRIPTION_MAX_LENGTH))) {
    return unsupportedImport;
  }
  if (await ctx.db.query("report_snapshot_assets").withIndex("by_storage_id", q => q.eq("storage_id", storage_id)).first()) {
    return null;
  }
  const blob = await ctx.db.system.get(storage_id);
  if (!blob || blob.size !== byte_size || storageSha256Hex(blob.sha256) !== sha256 ||
      (blob.contentType && blob.contentType.split(";")[0]?.trim().toLowerCase() !== mime_type)) return unsupportedImport;
  const drawing = attachment.drawing && geometryFor(attachment.drawing, asset);
  if (drawing === null || (drawing && accessibility_text !== undefined)) return unsupportedImport;
  const epoch = scope.coupleId ? (await currentEncryptionEpoch(ctx, scope.coupleId))?.id : null;
  const version = await sha256Hex(JSON.stringify([
    scope.userId, scope.coupleId, scope.partnerId, epoch, asset.id, asset.reserved_parent_id, asset.reserved_parent_kind,
    asset.reserved_by_client_operation_id, asset.couple_id, asset.upload_purpose, asset.media_type, asset.storage_path,
    storage_id, byte_size, sha256, mime_type, asset.width, asset.height, asset.duration_ms, accessibility_text,
    asset.updated_at, drawing, attachment.shareProfile, attachment.widgetPhoto?.id,
    attachment.drawing && "revision" in attachment.drawing ? attachment.drawing.revision.canvas_id : null,
  ]));
  return {
    asset: { ...asset, storage_id, byte_size, sha256, mime_type }, attachment, version,
    geometry: drawing?.geometry, description: drawing?.description ?? accessibility_text, extension: formats[mime_type],
  };
}

export async function discoverMedia(ctx: ReaderCtx, scope: ImportScope, cursor: string | null) {
  const page = await ctx.db.query("media_assets").withIndex(
    "by_owner_user_id_created_at", q => q.eq("owner_user_id", scope.userId),
  ).paginate({ cursor, numItems: 12 });
  const items: { asset_id: string; version: string }[] = [];
  let unsupported = 0;
  for (const row of page.page) {
    const source = await legacyMediaSource(ctx, scope, row);
    if (!source) continue;
    if ("unsupported" in source) unsupported++;
    else items.push({ asset_id: row.id, version: source.version });
  }
  return { items, cursor: page.isDone ? null : page.continueCursor, unsupported };
}
