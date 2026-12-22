import { internal } from "../_generated/api";
import type { WriterCtx, ReaderCtx } from "./db";
import { getByUuid, withUpdatedAt } from "./db";
import { fail } from "./errors";
import { isCorpseAssetReferenced, roundWithPhoto } from "./gameMediaReferences";
import { addMs, nowIso } from "./time";
import type { Doc, Id } from "../_generated/dataModel";

/**
 * Orphan queueing replaces deferred constraint triggers. Postgres ran them at
 * commit time, after every write in the transaction. Call these helpers after
 * the mutation's last write to the referencing rows so liveness is judged on
 * the final state.
 */

/** True when a profile that is not deleted shows the asset, as its photo or its provider photo. */
export async function profileShowsPhoto(ctx: ReaderCtx, assetId: string, scope: "live" | "all" = "live"): Promise<boolean> {
  const byPhoto = await ctx.db
    .query("profiles")
    .withIndex("by_profile_photo_asset_id", (q) => q.eq("profile_photo_asset_id", assetId))
    .collect();
  const byProvider = await ctx.db
    .query("profiles")
    .withIndex("by_provider_profile_photo_asset_id", (q) => q.eq("provider_profile_photo_asset_id", assetId))
    .collect();
  return [...byPhoto, ...byProvider].some((profile) => scope === "all" || profile.deleted_at === undefined);
}

/**
 * Whether a row still shows its file: nobody deleted it and moderation did not remove it. A removal
 * queues the row's files for deletion, which blocks a restore, and the report keeps its own copy.
 */
function showsMedia<Row extends { deleted_at?: string; moderation_status?: Doc<"media_assets">["moderation_status"] }>(
  row: Row | null,
): row is Row {
  return row !== null && row.deleted_at === undefined && row.moderation_status !== "removed";
}

/**
 * Port of `internal.media_asset_has_live_reference`. A report's own copy of a file is no reference to
 * the original: the reporter's phone made it. Nothing else holds a file that moderation removed.
 */
export async function mediaAssetHasLiveReference(ctx: ReaderCtx, assetId: string): Promise<boolean> {
  return mediaAssetHasReference(ctx, assetId, "live");
}

/** An upload may be superseded only if it was never attached. Even a
 * historical link whose parent is gone protects that attachment's identity. */
export async function mediaAssetHasReference(ctx: ReaderCtx, assetId: string, scope: "live" | "all"): Promise<boolean> {
  const all = scope === "all";
  if (all && (await ctx.db.query("report_snapshot_assets").withIndex("by_source_media_asset_id", (q) => q.eq("source_media_asset_id", assetId)).first())) {
    return true;
  }
  if (!all && (await getByUuid(ctx, "media_assets", assetId))?.moderation_status === "removed") return false;
  if (await profileShowsPhoto(ctx, assetId, scope)) return true;

  const answerMedia = await ctx.db
    .query("daily_answer_media")
    .withIndex("by_media_asset_id", (q) => q.eq("media_asset_id", assetId))
    .collect();
  for (const link of answerMedia) {
    if (all || showsMedia(await getByUuid(ctx, "daily_question_answers", link.answer_id))) return true;
  }

  const memoryMedia = await ctx.db
    .query("memory_media")
    .withIndex("by_media_asset_id", (q) => q.eq("media_asset_id", assetId))
    .collect();
  const memoryMotion = await ctx.db
    .query("memory_media")
    .withIndex("by_motion_media_asset_id", (q) => q.eq("motion_media_asset_id", assetId))
    .collect();
  for (const link of [...memoryMedia, ...memoryMotion]) {
    if (all || (showsMedia(link) && showsMedia(await getByUuid(ctx, "memories", link.memory_id)))) return true;
  }

  const stories = await ctx.db
    .query("stories")
    .withIndex("by_media_asset_id", (q) => q.eq("media_asset_id", assetId))
    .collect();
  if (stories.some(row => all || showsMedia(row))) return true;

  const widgetPhoto = await ctx.db
    .query("widget_photos")
    .withIndex("by_media_asset_id", (q) => q.eq("media_asset_id", assetId))
    .first();
  if (widgetPhoto !== null) return true;

  const screenshot = await ctx.db
    .query("problem_report_screenshots")
    .withIndex("by_media_asset_id", (q) => q.eq("media_asset_id", assetId))
    .first();
  if (screenshot !== null) return true;

  const letters = await ctx.db
    .query("letters")
    .withIndex("by_media_asset_id", (q) => q.eq("media_asset_id", assetId))
    .collect();
  if (letters.some(row => all || showsMedia(row))) return true;

  const messageMedia = await ctx.db
    .query("thread_message_media")
    .withIndex("by_media_asset_id", (q) => q.eq("media_asset_id", assetId))
    .collect();
  for (const link of messageMedia) {
    if (all) return true;
    const message = await getByUuid(ctx, "thread_messages", link.message_id);
    if (!showsMedia(message)) continue;
    if (showsMedia(await getByUuid(ctx, "conversation_threads", message.thread_id))) return true;
  }

  const revisions = await ctx.db
    .query("widget_drawing_revisions")
    .withIndex("by_payload_media_asset_id", (q) => q.eq("payload_media_asset_id", assetId))
    .collect();
  for (const revision of revisions) {
    if (all || (showsMedia(revision) && showsMedia(await getByUuid(ctx, "widget_canvases", revision.canvas_id)))) return true;
  }

  const draft = await ctx.db
    .query("first_day_drafts")
    .withIndex("by_drawing_media_asset_id", (q) => q.eq("drawing.media_asset_id", assetId))
    .first();
  if (draft !== null) return true;

  const moves = await ctx.db
    .query("game_moves")
    .withIndex("by_drawing_media_asset_id", (q) => q.eq("drawing_media_asset_id", assetId))
    .first();
  if (moves !== null) return true;
  if ((await roundWithPhoto(ctx, assetId, scope)) !== null) return true;
  return await isCorpseAssetReferenced(ctx, assetId);
}

/**
 * Whether the memory, chat or message this file was attached to is deleted. Those deletions check
 * their files in later pages (`queueMemoryMediaAssetsIfOrphaned`, `purgeDeletedThreadPage`), so
 * a read that only checks the file must ask this too. An upload that was never attached is not hidden.
 */
export async function parentHidesFile(ctx: ReaderCtx, asset: Doc<"media_assets">): Promise<boolean> {
  if (asset.reserved_parent_kind === "memory_media") {
    const link = await getByUuid(ctx, "memory_media", asset.reserved_parent_id);
    if (!link || (link.media_asset_id !== asset.id && link.motion_media_asset_id !== asset.id)) return false;
    return (await getByUuid(ctx, "memories", link.memory_id))?.deleted_at !== undefined;
  }
  if (asset.reserved_parent_kind !== "thread_message_media") return false;
  const message = await getByUuid(ctx, "thread_messages", asset.reserved_parent_id);
  if (!message || (message.deleted_at === undefined &&
      (await getByUuid(ctx, "conversation_threads", message.thread_id))?.deleted_at === undefined)) return false;
  return (await ctx.db.query("thread_message_media")
    .withIndex("by_message_id_media_asset_id", (q) => q.eq("message_id", message.id).eq("media_asset_id", asset.id))
    .first()) !== null;
}

/**
 * True when a media asset, a report snapshot copy or a "Download my data" file holds the blob. Any
 * other blob is an upload nobody finalized, or a copy whose record failed.
 */
export async function blobIsReferenced(ctx: ReaderCtx, storageId: Id<"_storage">): Promise<boolean> {
  return (
    (await blobHoldsContent(ctx, storageId)) ||
    (await ctx.db.query("data_export_parts").withIndex("by_storage_id", (q) => q.eq("storage_id", storageId)).first()) !== null ||
    (await ctx.db.query("data_export_chunks").withIndex("by_storage_id", (q) => q.eq("storage_id", storageId)).first()) !== null
  );
}

/** `blobIsReferenced` without "Download my data" files, which only repackage the others. */
export async function blobHoldsContent(ctx: ReaderCtx, storageId: Id<"_storage">): Promise<boolean> {
  return (
    (await ctx.db.query("media_assets").withIndex("by_storage_id", (q) => q.eq("storage_id", storageId)).first()) !== null ||
    (await ctx.db
      .query("report_snapshot_assets")
      .withIndex("by_storage_id", (q) => q.eq("storage_id", storageId))
      .first()) !== null
  );
}

function isQueueable(asset: Doc<"media_assets">): boolean {
  return (
    asset.bucket !== "report-snapshots" &&
    asset.upload_status === "finalized" &&
    asset.upload_finalized_at !== undefined &&
    (asset.storage_delete_status === "none" || asset.storage_delete_status === "failed")
  );
}

async function queueForDelete(ctx: WriterCtx, asset: Doc<"media_assets">): Promise<void> {
  await ctx.db.patch(
    asset._id,
    withUpdatedAt({
      deleted_at: asset.deleted_at ?? nowIso(),
      storage_delete_status: "pending" as const,
      last_storage_delete_error: undefined,
      orphan_check_at: undefined,
    }),
  );
}

/**
 * Port of `internal.queue_orphaned_media_asset_for_delete`. Marks a finalized
 * asset for storage deletion when nothing live references it. Returns true when
 * the asset was queued. Every write that takes away a reference `mediaAssetHasLiveReference`
 * counts calls this, or one of the helpers below, after its last write: the sweep never looks
 * at a file again once its upload grace is over.
 */
export async function queueOrphanedMediaAssetForDelete(
  ctx: WriterCtx,
  assetId: string | null | undefined,
): Promise<boolean> {
  const asset = await getByUuid(ctx, "media_assets", assetId);
  if (!asset || !isQueueable(asset) || (await mediaAssetHasLiveReference(ctx, asset.id))) {
    return false;
  }
  await queueForDelete(ctx, asset);
  return true;
}

// A client uploads media first and attaches it in a later write, which can wait
// in the device's offline queue for days. The sweep leaves recent uploads alone
// so that write still finds its media.
const UNATTACHED_UPLOAD_GRACE_MS = 7 * 24 * 3_600_000;
// The app sets a profile photo right after its upload, and an account without a subscription can
// upload them, so an unused one goes after a day.
const UNATTACHED_PROFILE_PHOTO_GRACE_MS = 24 * 3_600_000;
// A deletion that ran out of tries, or found the file still shown, is looked at again this much later.
const FAILED_DELETE_RECHECK_MS = 6 * 3_600_000;

/** `orphan_check_at` for an upload finalized at `finalizedAt`: the end of its grace. */
export function orphanCheckAfterUpload(purpose: Doc<"media_assets">["upload_purpose"], finalizedAt: string): string {
  return addMs(finalizedAt, purpose === "profile_photo" ? UNATTACHED_PROFILE_PHOTO_GRACE_MS : UNATTACHED_UPLOAD_GRACE_MS);
}

/** `orphan_check_at` for a deletion that failed at `now`. */
export function orphanCheckAfterFailedDelete(now: string): string {
  return addMs(now, FAILED_DELETE_RECHECK_MS);
}

/**
 * Port of `internal.queue_orphaned_media_assets_for_delete`, narrowed to the files no write path
 * can queue: an upload nobody attached by the end of its grace, and a failed deletion due another
 * try. Checks up to `limit` assets whose `orphan_check_at` has come, queues those nothing shows,
 * and clears the check on the rest, so each check runs once and leaves the range. Returns whether
 * a full page came back.
 */
export async function queueDueOrphanedMediaAssets(
  ctx: WriterCtx,
  limit = 200,
): Promise<{ queued: number; more: boolean }> {
  if (!Number.isInteger(limit) || limit < 1 || limit > 1000) {
    return fail("23514", "orphaned media queue limit is out of range");
  }
  const due = await ctx.db
    .query("media_assets")
    .withIndex("by_orphan_check_at", (q) => q.gt("orphan_check_at", undefined).lte("orphan_check_at", nowIso()))
    .take(limit);
  let queued = 0;
  for (const asset of due) {
    if (isQueueable(asset) && !(await mediaAssetHasLiveReference(ctx, asset.id))) {
      await queueForDelete(ctx, asset);
      queued += 1;
    } else {
      // Shown, or already queued: whatever takes its last reference away queues it.
      await ctx.db.patch(asset._id, { orphan_check_at: undefined });
    }
  }
  return { queued, more: due.length === limit };
}

/**
 * Port of `queue_old_media_asset_if_orphaned`. Call after a link row is deleted
 * or repointed, with the old media asset id. Covers daily_answer_media,
 * memory_media, thread_message_media, widget_drawing_revisions (payload asset),
 * and profile photos (pass both old photo ids).
 */
export async function queueOldMediaAssetIfOrphaned(
  ctx: WriterCtx,
  ...oldAssetIds: (string | null | undefined)[]
): Promise<void> {
  for (const assetId of oldAssetIds) {
    await queueOrphanedMediaAssetForDelete(ctx, assetId);
  }
}

// A Live Photo needs two orphan checks. The thread cleanup already uses
// paginate in hide_memory, so resume on the unique (memory, asset) key.
export async function queueMemoryMediaAssetsIfOrphaned(ctx: WriterCtx, memoryId: string, after = ""): Promise<void> {
  const links = await ctx.db.query("memory_media")
    .withIndex("by_memory_id_media_asset_id", q => q.eq("memory_id", memoryId).gt("media_asset_id", after))
    .take(20);
  for (const link of links) await queueOldMediaAssetIfOrphaned(ctx, link.media_asset_id, link.motion_media_asset_id);
  if (links.length === 20) {
    await ctx.scheduler.runAfter(1000, internal.memories.purge_hidden_memory_media, {
      memory_id: memoryId, after: links.at(-1)!.media_asset_id,
    });
  }
}

/** Port of `queue_thread_message_media_assets_if_orphaned`. Call after soft deleting a message. */
export async function queueThreadMessageMediaAssetsIfOrphaned(ctx: WriterCtx, messageId: string): Promise<void> {
  const links = await ctx.db
    .query("thread_message_media")
    .withIndex("by_message_id_sort_order", (q) => q.eq("message_id", messageId))
    .collect();
  for (const link of links) await queueOrphanedMediaAssetForDelete(ctx, link.media_asset_id);
}
