import { v } from "convex/values";
import { internal } from "./_generated/api";
import { internalMutation } from "./_generated/server";
import { chainIsRunning, recordChainPage } from "./lib/cronRuns";
import { getByUuid } from "./lib/db";
import { nowIso } from "./lib/time";
import { expireViewOnceMessage, removeViewOnceMedia } from "./lib/viewOnce";

// The server half of view-once photos and videos. The writes that the phones call are
// `threads:send_thread_message` and `threads:act_on_view_once_message`.

const EXPIRY_BATCH = 50;
const PAGE_WAIT_MS = 1000;

/**
 * Scheduled by an open, once the save window ends. A message that is still opened loses its media.
 * A kept, expired or taken back message has nothing left to do.
 */
export const finish_view_once = internalMutation({
  args: { message_id: v.string() },
  handler: async (ctx, args) => {
    const message = await getByUuid(ctx, "thread_messages", args.message_id);
    if (message?.view_once === "opened") await removeViewOnceMedia(ctx, message.id);
    return null;
  },
});

/** Hourly. Expires the messages that stayed unopened for 30 days, `EXPIRY_BATCH` at a time. */
export const expire_view_once_messages = internalMutation({
  args: { continued: v.optional(v.boolean()) },
  handler: async (ctx, args) => {
    if (!args.continued && (await chainIsRunning(ctx, "view_once_expiry"))) return null;
    // `undefined` sorts first in an index, so the range starts above every string.
    const due = await ctx.db
      .query("thread_messages")
      .withIndex("by_view_once_expires_at", (q) => q.gt("view_once_expires_at", "").lt("view_once_expires_at", nowIso()))
      .take(EXPIRY_BATCH);
    for (const message of due) await expireViewOnceMessage(ctx, message);
    if (due.length === EXPIRY_BATCH) {
      await recordChainPage(
        ctx,
        "view_once_expiry",
        await ctx.scheduler.runAfter(PAGE_WAIT_MS, internal.viewOnce.expire_view_once_messages, { continued: true }),
      );
    }
    return null;
  },
});
