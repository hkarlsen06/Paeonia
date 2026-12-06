import { v } from "convex/values";
import { query } from "./_generated/server";
import { mutation } from "./lib/functions";
import { requireUserId } from "./lib/auth";
import { badgeCountsForUser, queueBadgeUpdate } from "./lib/badges";
import { nowIso } from "./lib/time";

// The app icon badge (lib/badges.ts). The app subscribes to `get_badges` while it runs, sets its
// own icon, and shows the same counts on its tabs. When the icon number changes it calls
// `sync_badge`, so the person's other phones get the new number in a badge-only push.

/**
 * What waits for the caller, by tab, and the icon number. All zero without an entitled couple.
 * `next_change_in_ms` is how long until the clock alone can change the counts, or null when only a
 * write can. It counts on the server's clock, so a phone whose clock is off still asks again at the
 * right moment. A new `p_refresh_key` makes the server count again.
 */
export const get_badges = query({
  args: { p_refresh_key: v.optional(v.string()) },
  handler: async (ctx) => {
    const userId = await requireUserId(ctx);
    const now = nowIso();
    const { changes_at: changesAt, ...counts } = await badgeCountsForUser(ctx, userId, now);
    return { ...counts, next_change_in_ms: changesAt === null ? null : Date.parse(changesAt) - Date.parse(now) };
  },
});

/**
 * Sends the caller's current number to each of their phones, after a short wait. A phone that
 * already has one on the way gets no second one, so calling it often is cheap.
 */
export const sync_badge = mutation({
  args: {},
  handler: async (ctx) => {
    const userId = await requireUserId(ctx);
    await queueBadgeUpdate(ctx, userId);
    return null;
  },
});
