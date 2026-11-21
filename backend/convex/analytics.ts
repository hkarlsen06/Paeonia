import { vOnCompleteArgs } from "@convex-dev/workpool";
import { v } from "convex/values";
import { internalAction, internalMutation, query } from "./_generated/server";
import { mutation } from "./lib/functions";
import { assertNoPendingAccountDeletion } from "./lib/accountDeletion";
import { deleteAnalyticsPerson, deleteInactiveAnalyticsPersons } from "./lib/accountDeletionProviders";
import { queueAnalyticsDeletion } from "./lib/analyticsDeletions";
import { requireUserId } from "./lib/auth";
import { fail } from "./lib/errors";
import { findProfile, updateProfile } from "./lib/profiles";
import { consumeRateLimit } from "./lib/rateLimits";
import { nowIso } from "./lib/time";

// Usage statistics in PostHog. The app asks each person once whether they share
// them, and starts PostHog only after a yes. The answer is kept on the profile,
// so it is the same on every phone and there is a record of what was agreed to.

/** The person's answer, or null before they have answered. */
export const get_usage_sharing = query({
  args: {},
  handler: async (ctx) => {
    const profile = await findProfile(ctx, await requireUserId(ctx));
    return { shares_usage: profile?.shares_usage ?? null };
  },
});

/**
 * Saves the person's answer. `p_notice` names the version of the question and
 * the privacy policy they saw. Saying no after a yes asks PostHog to delete
 * what it has. A first no sends nothing to PostHog.
 */
export const set_usage_sharing = mutation({
  args: { p_shares: v.boolean(), p_notice: v.string() },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    await assertNoPendingAccountDeletion(ctx, userId);
    const profile = await findProfile(ctx, userId);
    if (!profile || profile.deleted_at !== undefined) {
      return fail("P0002", "active profile was not found");
    }
    const notice = args.p_notice.trim();
    if (notice.length < 1 || notice.length > 64) {
      return fail("23514", "usage sharing notice must be 1 to 64 characters");
    }
    const withdrew = profile.shares_usage === true && !args.p_shares;
    // Limit the yeses, never a no: each yes allows one more withdrawal and so one more PostHog delete.
    if (args.p_shares && profile.shares_usage !== true) {
      await consumeRateLimit(ctx, "usageSharingOptIn", userId);
    }
    await updateProfile(ctx, profile, {
      shares_usage: args.p_shares,
      shares_usage_decided_at: nowIso(),
      shares_usage_notice: notice,
    });
    if (withdrew) await queueAnalyticsDeletion(ctx, userId);
    return { shares_usage: args.p_shares };
  },
});

/** The `analyticsWorkpool` job of `queueAnalyticsDeletion`. It retries on failure. */
export const delete_analytics_person = internalAction({
  args: { p_distinct_id: v.string() },
  handler: async (_ctx, args): Promise<null> => {
    await deleteAnalyticsPerson(args.p_distinct_id);
    return null;
  },
});

/** The stable code in a failed try's message, which holds no secret and no person's data. */
function analyticsErrorCode(message: string): string {
  return /analytics_[a-z0-9_]+/.exec(message)?.[0] ?? "analytics_delete_unexpected";
}

/**
 * The pool calls this when a PostHog delete ends. A request PostHog accepted goes. One that failed
 * every try waits for the operator, who sees it in `admin:operator_inbox`, and is logged with the
 * prefix `PAEONIA_OPERATOR_ALERT` so it shows in the backend log too.
 */
export const analytics_deletion_finished = internalMutation({
  args: vOnCompleteArgs(v.object({ distinct_id: v.string() })),
  handler: async (ctx, { context, result }) => {
    const row = await ctx.db
      .query("analytics_deletions")
      .withIndex("by_distinct_id", (q) => q.eq("distinct_id", context.distinct_id))
      .unique();
    if (!row) return;
    if (result.kind === "success") {
      await ctx.db.delete(row._id);
      return;
    }
    const code = result.kind === "canceled" ? "analytics_delete_canceled" : analyticsErrorCode(result.error);
    await ctx.db.patch(row._id, { status: "attention_required", last_error_code: code, updated_at: nowIso() });
    console.error(
      `PAEONIA_OPERATOR_ALERT a PostHog person deletion failed every try (${code}). Run analytics:retry_analytics_deletions.`,
    );
  },
});

/** Operator retry for the PostHog deletes that ran out of tries. Returns how many it queued again. */
export const retry_analytics_deletions = internalMutation({
  args: {},
  handler: async (ctx): Promise<number> => {
    const rows = await ctx.db
      .query("analytics_deletions")
      .withIndex("by_status_updated_at", (q) => q.eq("status", "attention_required"))
      .take(200);
    for (const row of rows) await queueAnalyticsDeletion(ctx, row.distinct_id);
    return rows.length;
  },
});

/** The monthly cron that keeps usage statistics for a year after someone's last use. */
export const delete_inactive_analytics_persons = internalAction({
  args: {},
  handler: async (): Promise<number> => deleteInactiveAnalyticsPersons(),
});
