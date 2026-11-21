import type { Doc } from "../_generated/dataModel";
import type { WriterCtx } from "./db";
import { fail } from "./errors";

/**
 * The most a person may keep in file storage, counted over every finalized file they own, attached
 * or not. It is a ceiling against abuse, not a plan: the app sends photos of at most 1568 px and
 * 1.5 MB, and a video of at most 80 MiB and 3 minutes, so a person who adds 30 photos a day and 4
 * videos a week stores about 15 GB a year and needs 7 years to reach it. Without it a paying account
 * could add `mediaBytes` every day for ever, and the nightly backup copies every kept file to the
 * server's disk.
 */
export const MEDIA_STORAGE_LIMIT_BYTES = 100 * 1024 ** 3;

/**
 * Adds a finalized file's bytes to its owner's total, or fails with `53300` past
 * `MEDIA_STORAGE_LIMIT_BYTES`. The app keeps a write refused with `53300` on the phone and sends it
 * again later, so nothing is lost while the person deletes something.
 */
export async function addStoredMediaBytes(ctx: WriterCtx, userId: string, bytes: number): Promise<void> {
  const usage = await ctx.db
    .query("media_storage_usage")
    .withIndex("by_user_id", (q) => q.eq("user_id", userId))
    .unique();
  const total = (usage?.byte_size ?? 0) + bytes;
  if (total > MEDIA_STORAGE_LIMIT_BYTES) fail("53300", "media storage limit reached");
  if (usage) await ctx.db.patch(usage._id, { byte_size: total });
  else await ctx.db.insert("media_storage_usage", { user_id: userId, byte_size: total });
}

/**
 * Takes a file's bytes off its owner's total. Call it wherever a `media_assets` row loses its
 * `storage_id`, or is deleted while it still has one. The row goes when it reaches zero. Files
 * finalized before the total existed were never added, so it stops at zero.
 */
export async function releaseStoredMediaBytes(ctx: WriterCtx, asset: Doc<"media_assets">): Promise<void> {
  if (asset.storage_id === undefined || asset.byte_size === undefined) return;
  const usage = await ctx.db
    .query("media_storage_usage")
    .withIndex("by_user_id", (q) => q.eq("user_id", asset.owner_user_id))
    .unique();
  if (!usage) return;
  const left = usage.byte_size - asset.byte_size;
  if (left > 0) await ctx.db.patch(usage._id, { byte_size: left });
  else await ctx.db.delete(usage._id);
}
