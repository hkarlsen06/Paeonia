import type { Doc } from "../_generated/dataModel";
import { canAccessCoupleContent } from "./access";
import type { ReaderCtx } from "./db";
import { getByUuid } from "./db";
import { fail } from "./errors";
import { canReadCorpseAsset } from "./exquisiteCorpse"; // Exquisite corpse
import { canReadGuessMySpotPhoto } from "./guessMySpot"; // Guess my spot
import { isUsableMediaAsset } from "./mediaAssetState";
import { isAskedToRestoreBy } from "./relationshipRestore";
import { isChatSubjectAvailable, subjectOfThread } from "./threadSubjects";
import { nowIso } from "./time";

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

/** Port of `internal.can_view_daily_answer` for `userId`. */
export async function canViewDailyAnswer(
  ctx: ReaderCtx, userId: string, answerId: string, media?: Doc<"media_assets">,
): Promise<boolean> {
  const answer = await getByUuid(ctx, "daily_question_answers", answerId);
  if (!answer || answer.deleted_at !== undefined || answer.moderation_status !== "visible") return false;
  const instance = await getByUuid(ctx, "daily_question_instances", answer.instance_id);
  if (!instance || !(await canAccessCoupleContent(ctx, userId, instance.couple_id))) return false;
  if (media?.encrypted_descriptor && (instance.status !== "active" || media.couple_id !== instance.couple_id ||
      media.reserved_parent_id !== answerId || answer.user_id !== media.owner_user_id)) return false;
  if (answer.user_id === userId) return true;
  const own = await ctx.db
    .query("daily_question_answers")
    .withIndex("by_instance_id_user_id", (q) => q.eq("instance_id", answer.instance_id).eq("user_id", userId))
    .unique();
  return own !== null && own.deleted_at === undefined && own.moderation_status === "visible";
}

async function canReadProfilePhoto(ctx: ReaderCtx, userId: string, asset: Doc<"media_assets">): Promise<boolean> {
  // An old signed link must stop working before the photo's purge page runs.
  if (asset.owner_user_id === userId) {
    return !(await ctx.db.query("account_deletion_jobs").withIndex("by_user_id", q => q.eq("user_id", userId)).first());
  }
  const profile = await ctx.db
    .query("profiles")
    .withIndex("by_user_id", (q) => q.eq("user_id", asset.owner_user_id))
    .unique();
  if (
    !profile ||
    (profile.profile_photo_asset_id !== asset.id && profile.provider_profile_photo_asset_id !== asset.id) ||
    (asset.encrypted_descriptor && (profile.profile_photo_asset_id ?? profile.provider_profile_photo_asset_id) !== asset.id) ||
    profile.moderation_status !== "visible" ||
    profile.deleted_at !== undefined
  ) {
    return false;
  }
  const memberships = await ctx.db
    .query("couple_members")
    .withIndex("by_user_id_status_couple_id", (q) => q.eq("user_id", asset.owner_user_id).eq("status", "active"))
    .collect();
  for (const membership of memberships) {
    if (await canAccessCoupleContent(ctx, userId, membership.couple_id)) return true;
  }
  // A former partner who asked to bring the relationship back shows their photo to the person
  // who answers, while the request stands.
  return await isAskedToRestoreBy(ctx, userId, asset.owner_user_id);
}

async function canReadDailyAnswerMedia(ctx: ReaderCtx, userId: string, asset: Doc<"media_assets">): Promise<boolean> {
  const links = await ctx.db
    .query("daily_answer_media")
    .withIndex("by_media_asset_id", (q) => q.eq("media_asset_id", asset.id))
    .collect();
  for (const link of links) {
    if (await canViewDailyAnswer(ctx, userId, link.answer_id, asset)) return true;
  }
  return false;
}

async function canReadThreadMessageMedia(ctx: ReaderCtx, userId: string, asset: Doc<"media_assets">): Promise<boolean> {
  const links = await ctx.db
    .query("thread_message_media")
    .withIndex("by_media_asset_id", (q) => q.eq("media_asset_id", asset.id))
    .collect();
  for (const link of links) {
    const message = await getByUuid(ctx, "thread_messages", link.message_id);
    if (
      !message ||
      asset.reserved_parent_id !== message.id ||
      (asset.encrypted_descriptor && message.sender_user_id !== asset.owner_user_id) ||
      message.deleted_at !== undefined ||
      message.moderation_status !== "visible" ||
      // A view-once file is seen once on the partner's phone, which downloads it before the open.
      message.view_once === "opened" ||
      message.view_once === "expired" ||
      (message.view_once === "unopened" &&
        // Past 30 days it is gone, though the hourly cron may not have marked it yet.
        (message.sender_user_id === userId || (message.view_once_expires_at ?? "") <= nowIso()))
    ) {
      continue;
    }
    const thread = await getByUuid(ctx, "conversation_threads", message.thread_id);
    if (
      !thread ||
      thread.deleted_at !== undefined ||
      thread.moderation_status !== "visible" ||
      thread.couple_id !== asset.couple_id ||
      !(await canAccessCoupleContent(ctx, userId, thread.couple_id))
    ) {
      continue;
    }
    if (asset.encrypted_descriptor) {
      const subject = await subjectOfThread(ctx, thread);
      return !!subject && await isChatSubjectAvailable(ctx, thread.couple_id, subject);
    }
    if (thread.kind !== "memory") return true;
    const memoryLink = await ctx.db
      .query("memory_threads")
      .withIndex("by_thread_id", (q) => q.eq("thread_id", thread.id))
      .unique();
    const memory = memoryLink ? await getByUuid(ctx, "memories", memoryLink.memory_id) : null;
    if (memory && memory.deleted_at === undefined && memory.moderation_status === "visible") return true;
  }
  return false;
}

/** A memory photo, or the clip of a Live Photo. */
async function canReadMemoryMedia(ctx: ReaderCtx, userId: string, asset: Doc<"media_assets">): Promise<boolean> {
  const stills = await ctx.db
    .query("memory_media")
    .withIndex("by_media_asset_id", (q) => q.eq("media_asset_id", asset.id))
    .collect();
  const motions = await ctx.db
    .query("memory_media")
    .withIndex("by_motion_media_asset_id", (q) => q.eq("motion_media_asset_id", asset.id))
    .collect();
  for (const link of [...stills, ...motions]) {
    if (asset.encrypted_descriptor && link.owner_user_id !== asset.owner_user_id) continue;
    if (asset.reserved_parent_id !== link.id || link.deleted_at !== undefined || link.moderation_status !== "visible") {
      continue;
    }
    // A clip is readable only while its photo is, so a moderator who hides the photo hides the clip too.
    if (link.media_asset_id !== asset.id) {
      const still = await getByUuid(ctx, "media_assets", link.media_asset_id);
      if (!still || still.reserved_parent_id !== link.id || !isUsableMediaAsset(still)) continue;
    }
    const memory = await getByUuid(ctx, "memories", link.memory_id);
    if (
      memory &&
      memory.deleted_at === undefined &&
      memory.moderation_status === "visible" &&
      memory.couple_id === asset.couple_id &&
      (await canAccessCoupleContent(ctx, userId, memory.couple_id))
    ) {
      return true;
    }
  }
  return false;
}

async function canReadWidgetPayload(ctx: ReaderCtx, userId: string, asset: Doc<"media_assets">): Promise<boolean> {
  const revisions = await ctx.db
    .query("widget_drawing_revisions")
    .withIndex("by_payload_media_asset_id", (q) => q.eq("payload_media_asset_id", asset.id))
    .collect();
  for (const revision of revisions) {
    if (asset.encrypted_descriptor && revision.author_user_id !== asset.owner_user_id) continue;
    if (asset.reserved_parent_id !== revision.id || revision.deleted_at !== undefined || revision.moderation_status !== "visible") {
      continue;
    }
    const canvas = await getByUuid(ctx, "widget_canvases", revision.canvas_id);
    if (
      canvas &&
      canvas.deleted_at === undefined &&
      canvas.couple_id === asset.couple_id &&
      (await canAccessCoupleContent(ctx, userId, canvas.couple_id))
    ) {
      return true;
    }
  }
  return false;
}

async function canReadGameDrawing(ctx: ReaderCtx, userId: string, asset: Doc<"media_assets">): Promise<boolean> {
  const moves = await ctx.db
    .query("game_moves")
    .withIndex("by_drawing_media_asset_id", (q) => q.eq("drawing_media_asset_id", asset.id))
    .collect();
  return moves.some((move) => move.id === asset.reserved_parent_id && move.couple_id === asset.couple_id &&
      (!asset.encrypted_descriptor || move.drawer_user_id === asset.owner_user_id)) &&
    (await canAccessCoupleContent(ctx, userId, asset.couple_id!));
}

async function canReadStoryPhoto(ctx: ReaderCtx, userId: string, asset: Doc<"media_assets">): Promise<boolean> {
  const stories = await ctx.db
    .query("stories")
    .withIndex("by_media_asset_id", (q) => q.eq("media_asset_id", asset.id))
    .collect();
  return (
    stories.some((story) => story.id === asset.reserved_parent_id && story.deleted_at === undefined &&
      story.couple_id === asset.couple_id && (!asset.encrypted_descriptor || story.author_user_id === asset.owner_user_id)) &&
    (await canAccessCoupleContent(ctx, userId, asset.couple_id!))
  );
}

/** The author reads a letter's image from the start. The recipient reads it only once they opened the letter. */
async function canReadLetterImage(ctx: ReaderCtx, userId: string, asset: Doc<"media_assets">): Promise<boolean> {
  const letters = await ctx.db
    .query("letters")
    .withIndex("by_media_asset_id", (q) => q.eq("media_asset_id", asset.id))
    .collect();
  const letter = letters.find((row) =>
    row.id === asset.reserved_parent_id && row.deleted_at === undefined && row.couple_id === asset.couple_id &&
    row.moderation_status === "visible");
  if (!letter || (asset.encrypted_descriptor && letter.author_user_id !== asset.owner_user_id)) return false;
  const mayRead = userId === letter.author_user_id || (userId === letter.recipient_user_id && letter.state === "opened");
  return mayRead && (await canAccessCoupleContent(ctx, userId, letter.couple_id));
}

/** Both people of the couple read a photo while it is on a widget. */
async function canReadWidgetPhoto(ctx: ReaderCtx, userId: string, asset: Doc<"media_assets">): Promise<boolean> {
  const photo = await ctx.db
    .query("widget_photos")
    .withIndex("by_media_asset_id", (q) => q.eq("media_asset_id", asset.id))
    .first();
  return photo !== null && photo.couple_id === asset.couple_id &&
    (!asset.encrypted_descriptor || photo.sender_user_id === asset.owner_user_id) &&
    (await canAccessCoupleContent(ctx, userId, photo.couple_id));
}

/** Before pairing, only the inviter reads the drawing their first day draft holds. */
async function canReadFirstDayDrawing(ctx: ReaderCtx, userId: string, asset: Doc<"media_assets">): Promise<boolean> {
  if (asset.owner_user_id !== userId || asset.reserved_parent_kind !== "widget_drawing_revision" || asset.bucket !== "widget-drawings") {
    return false;
  }
  const draft = await ctx.db
    .query("first_day_drafts")
    .withIndex("by_drawing_media_asset_id", (q) => q.eq("drawing.media_asset_id", asset.id))
    .first();
  return draft?.user_id === userId && (!asset.encrypted_descriptor || draft.drawing?.revision_id === asset.reserved_parent_id);
}

/**
 * Port of `internal.can_read_media_object`, which backed both the
 * `storage.objects` select policy and `get_media_signed_url`.
 */
export async function canReadMediaAsset(ctx: ReaderCtx, userId: string, asset: Doc<"media_assets">): Promise<boolean> {
  if (
    asset.bucket === "report-snapshots" ||
    !isUsableMediaAsset(asset) ||
    asset.upload_finalized_at === undefined
  ) {
    return false;
  }
  if (asset.bucket === "profile-photos" && asset.couple_id === undefined && asset.reserved_parent_kind === "profile_photo") {
    if (await canReadProfilePhoto(ctx, userId, asset)) return true;
  }
  if (asset.couple_id === undefined) return await canReadFirstDayDrawing(ctx, userId, asset);
  switch (asset.reserved_parent_kind) {
    case "daily_answer_media":
      return await canReadDailyAnswerMedia(ctx, userId, asset);
    case "thread_message_media":
      return await canReadThreadMessageMedia(ctx, userId, asset);
    case "memory_media":
      return await canReadMemoryMedia(ctx, userId, asset);
    case "story":
      return await canReadStoryPhoto(ctx, userId, asset);
    case "letter":
      return asset.bucket === "couple-media" && (await canReadLetterImage(ctx, userId, asset));
    case "widget_photo":
      return asset.bucket === "couple-media" && (await canReadWidgetPhoto(ctx, userId, asset));
    case "widget_drawing_revision":
      return asset.bucket === "widget-drawings" && (await canReadWidgetPayload(ctx, userId, asset));
    case "game_move":
      return asset.bucket === "game-drawings" && (await canReadGameDrawing(ctx, userId, asset));
    case "guess_my_spot_round": // Guess my spot
      return asset.bucket === "couple-media" && (await canReadGuessMySpotPhoto(ctx, userId, asset));
    case "exquisite_corpse_part": // Exquisite corpse
      return asset.bucket === "game-drawings" && (await canReadCorpseAsset(ctx, userId, asset));
    default:
      return false;
  }
}
