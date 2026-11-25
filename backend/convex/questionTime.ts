import { v } from "convex/values";
import type { Doc } from "./_generated/dataModel";
import { internal } from "./_generated/api";
import { internalMutation, type MutationCtx } from "./_generated/server";
import { getEntitledCoupleIdForUser } from "./lib/access";
import { chainIsRunning, recordChainPage, runCronItem } from "./lib/cronRuns";
import { optionalTimestampArg } from "./lib/ids";
import { enqueueNotificationForUser } from "./lib/notifications";
import { questionTimeDue } from "./lib/questionTime";
import { resolveMemberStreakTimeZone } from "./lib/streakDeadlines";
import { hasStartedToday } from "./lib/questionTimeStatus";
import { nowIso } from "./lib/time";

const MEMBER_PAGE_SIZE = 50;

/**
 * Queues the opt-in "question time" reminder for each user whose chosen time came in the last
 * `QUESTION_TIME_WINDOW_MINUTES`, in their own time zone (the one the streak reminders use). It
 * skips users who have no entitled couple, have already answered a question today, or have no
 * push device. One reminder per device per local date. It writes no activity event, so it never
 * touches a streak. Returns how many notifications this page queued.
 *
 * Only a member of a couple can be reminded, so the run pages over active couple members and
 * reads each one's preference, and an account without a couple costs nothing. The index sorts
 * members by user, so a user with two active rows comes twice in a row and `after_user_id` carries
 * the last one across pages: each user is looked at once per run.
 *
 * A member costs two reads to scan and one or two more when question time is on, and a user whose
 * time came about 15 database calls, so one mutation handles a page of members and schedules the
 * next page as its own mutation. A user whose time came is reminded in a transaction of their own
 * (`remind_user_of_question_time`), so one that fails is logged and skipped, and a cron start
 * skips while the last run still pages.
 */
export const enqueue_question_time_reminders = internalMutation({
  args: {
    p_now: v.optional(v.union(v.null(), v.string())),
    cursor: v.optional(v.union(v.null(), v.string())),
    after_user_id: v.optional(v.string()),
  },
  handler: async (ctx, args): Promise<number> => {
    const now = optionalTimestampArg(args.p_now) ?? nowIso();
    if (!args.cursor && (await chainIsRunning(ctx, "question_time_reminders"))) return 0;
    const page = await ctx.db
      .query("couple_members")
      .withIndex("by_status_user_id", (q) => q.eq("status", "active"))
      .paginate({ numItems: MEMBER_PAGE_SIZE, cursor: args.cursor ?? null });
    let lastUserId = args.after_user_id;
    let queued = 0;
    for (const { user_id: userId } of page.page) {
      if (userId === lastUserId) continue;
      lastUserId = userId;
      // Only reads, so a failure here needs no transaction of its own.
      const due = await runCronItem("question_time_reminders", userId, () => dueFor(ctx, userId, now));
      if (!due) continue;
      queued +=
        (await runCronItem("question_time_reminders", userId, () =>
          ctx.runMutation(internal.questionTime.remind_user_of_question_time, { user_id: userId, p_now: now }),
        )) ?? 0;
    }
    if (!page.isDone) {
      await recordChainPage(
        ctx,
        "question_time_reminders",
        await ctx.scheduler.runAfter(0, internal.questionTime.enqueue_question_time_reminders, {
          p_now: now,
          cursor: page.continueCursor,
          after_user_id: lastUserId,
        }),
      );
    }
    return queued;
  },
});

/** Whether `userId` has question time on and its time came, without the couple checks `remindUser` adds. */
async function dueFor(ctx: MutationCtx, userId: string, now: string) {
  const preference = await preferenceOf(ctx, userId);
  return preference?.question_time_enabled === true ? await dueAt(ctx, preference, now) : null;
}

async function dueAt(ctx: MutationCtx, preference: Doc<"notification_preferences">, now: string) {
  return questionTimeDue(Date.parse(now), await resolveMemberStreakTimeZone(ctx, preference.user_id), preference.question_time_minutes);
}

/** One user of `enqueue_question_time_reminders`, in its own transaction. Returns how many notifications it queued. */
export const remind_user_of_question_time = internalMutation({
  args: { user_id: v.string(), p_now: v.string() },
  handler: async (ctx, args): Promise<number> => {
    const preference = await preferenceOf(ctx, args.user_id);
    return preference?.question_time_enabled === true ? await remindUser(ctx, preference, args.p_now) : 0;
  },
});

async function remindUser(ctx: MutationCtx, preference: Doc<"notification_preferences">, now: string): Promise<number> {
  const userId = preference.user_id;
  const due = await dueAt(ctx, preference, now);
  if (due === null) return 0;
  const coupleId = await getEntitledCoupleIdForUser(ctx, userId);
  if (coupleId === null || (await hasStartedToday(ctx, coupleId, userId, now))) return 0;
  return await enqueueNotificationForUser(ctx, {
    recipient_user_id: userId,
    kind: "question_time_reminder",
    payload: {
      type: "question_time_reminder",
      couple_id: coupleId,
      expires_at: due.expiresAt,
      route: "daily",
      deeplink: "paeonia://daily/today",
    },
    dedupe_key: `question_time_reminder:${userId}:${due.localDate}`,
    redaction_level: "private",
    apns_push_type: "alert",
    apns_collapse_id: `question-time:${coupleId}`,
    scheduled_for: now,
  });
}

function preferenceOf(ctx: MutationCtx, userId: string) {
  return ctx.db
    .query("notification_preferences")
    .withIndex("by_user_id", (q) => q.eq("user_id", userId))
    .unique();
}
