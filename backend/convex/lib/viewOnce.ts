import type { Doc } from "../_generated/dataModel";
import type { WriterCtx } from "./db";
import { withUpdatedAt } from "./db";
import { queueOrphanedMediaAssetForDelete } from "./mediaOrphans";
import { refreshThreadSummary } from "./threadSummary";
import { addMs, addDaysToInstant } from "./time";

/**
 * A view-once photo or video (`thread_messages.view_once`). The partner opens it once, and ten
 * minutes later the server unlinks the media and queues it for storage deletion, unless someone
 * kept it. The window is also how long a keep from the partner still lands, so one queued offline
 * behind the open is not lost.
 */
export const VIEW_ONCE_SAVE_WINDOW_MS = 10 * 60 * 1000;
/** An unopened message expires this long after it was sent. */
export const VIEW_ONCE_UNOPENED_DAYS = 30;

export const viewOnceExpiryOf = (createdAt: string): string => addDaysToInstant(createdAt, VIEW_ONCE_UNOPENED_DAYS);

/** True once the partner can no longer keep an opened message. `finish_view_once` runs at the end. */
export const saveWindowHasEnded = (message: Doc<"thread_messages">, now: string): boolean =>
  message.view_once_opened_at === undefined || addMs(message.view_once_opened_at, VIEW_ONCE_SAVE_WINDOW_MS) <= now;

/** Unlinks the message's media and queues the files for storage deletion. */
export async function removeViewOnceMedia(ctx: WriterCtx, messageId: string): Promise<void> {
  const links = await ctx.db
    .query("thread_message_media")
    .withIndex("by_message_id_sort_order", (q) => q.eq("message_id", messageId))
    .collect();
  for (const link of links) await ctx.db.delete(link._id);
  // After the deletes, so the media no longer counts as shown by a live message.
  for (const link of links) await queueOrphanedMediaAssetForDelete(ctx, link.media_asset_id);
}

/** Expires an unopened message that nobody opened in 30 days, and removes its media. */
export async function expireViewOnceMessage(ctx: WriterCtx, message: Doc<"thread_messages">): Promise<void> {
  await ctx.db.patch(message._id, withUpdatedAt({ view_once: "expired" as const, view_once_expires_at: undefined }));
  await removeViewOnceMedia(ctx, message.id);
  await refreshThreadSummary(ctx, message.thread_id);
}
