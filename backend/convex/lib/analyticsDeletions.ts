import { internal } from "../_generated/api";
import type { MutationCtx } from "../_generated/server";
import { backgroundWorkpool } from "./backgroundWorkpool";
import { nowIso } from "./time";

/** About 8.5 hours of tries, like the Clerk delete of an account. */
const ANALYTICS_DELETE_RETRY = { maxAttempts: 10, initialBackoffMs: 60_000, base: 2 };

/**
 * Asks PostHog, on `backgroundWorkpool`, to delete the person the app identified as `distinctId`.
 * Nothing waits on it: `analytics:analytics_deletion_finished` deletes the row once PostHog accepted
 * the request, or leaves it for the operator after the last try. A request already queued is not
 * queued twice.
 */
export async function queueAnalyticsDeletion(ctx: MutationCtx, distinctId: string): Promise<void> {
  const existing = await ctx.db
    .query("analytics_deletions")
    .withIndex("by_distinct_id", (q) => q.eq("distinct_id", distinctId))
    .unique();
  if (existing?.status === "queued") return;
  const now = nowIso();
  if (existing) {
    await ctx.db.patch(existing._id, { status: "queued", updated_at: now });
  } else {
    await ctx.db.insert("analytics_deletions", { distinct_id: distinctId, status: "queued", created_at: now, updated_at: now });
  }
  await backgroundWorkpool.enqueueAction(
    ctx,
    internal.analytics.delete_analytics_person,
    { p_distinct_id: distinctId },
    {
      retry: ANALYTICS_DELETE_RETRY,
      onComplete: internal.analytics.analytics_deletion_finished,
      context: { distinct_id: distinctId },
    },
  );
}
