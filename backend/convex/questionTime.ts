import { v } from "convex/values";
import type { Doc } from "./_generated/dataModel";
import { internal } from "./_generated/api";
import { internalMutation, type MutationCtx } from "./_generated/server";
import { getEntitledCoupleIdForUser, listActiveMembers } from "./lib/access";
import { chainIsRunning, recordChainPage, runCronItem } from "./lib/cronRuns";
import { optionalTimestampArg } from "./lib/ids";
import { enqueueNotificationForUser } from "./lib/notifications";
import { questionTimeDue } from "./lib/questionTime";
import { scheduleDailyReminders } from "./lib/reminderTimes";
import { resolveMemberStreakTimeZone } from "./lib/streakDeadlines";
import { hasStartedToday } from "./lib/questionTimeStatus";
import { nowIso } from "./lib/time";

const PAGE_SIZE = 50;

/**
 * Queues the opt-in "question time" reminder for each user whose chosen time came in the last
 * `QUESTION_TIME_WINDOW_MINUTES`, in their own time zone (the one the streak reminders use). It
 * skips users who have no entitled couple, have already answered a question today, or have no
 * push device. One reminder per device per local date. It writes no activity event, so it never
 * touches a streak. Returns how many notifications this page queued.
 *
 * It reads only the users whose `question_time_due_at` came (`lib/reminderTimes.ts`), so a run
 * costs the people who are due, not everyone who has the reminder on. Each one is reminded in a
 * transaction of their own (`remind_user_of_question_time`), which also moves their time on to the
 * next window, so one that fails is logged and tried again by the next run. A full page schedules
 * the next one, and a cron start skips while the last run still pages.
 */
export const enqueue_question_time_reminders = internalMutation({
  args: {
    p_now: v.optional(v.union(v.null(), v.string())),
    cursor: v.optional(v.union(v.null(), v.string())),
  },
  handler: async (ctx, args): Promise<number> => {
    const now = optionalTimestampArg(args.p_now) ?? nowIso();
    if (!args.cursor && (await chainIsRunning(ctx, "question_time_reminders"))) return 0;
    const page = await ctx.db
      .query("notification_preferences")
      .withIndex("by_question_time_due_at", (q) => q.gte("question_time_due_at", "").lte("question_time_due_at", now))
      .paginate({ numItems: PAGE_SIZE, cursor: args.cursor ?? null });
    let queued = 0;
    for (const { user_id: userId } of page.page) {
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
        }),
      );
    }
    return queued;
  },
});

/**
 * One user of `enqueue_question_time_reminders`, in its own transaction. Returns how many
 * notifications it queued, and moves the user's question time on to its next window.
 */
export const remind_user_of_question_time = internalMutation({
  args: { user_id: v.string(), p_now: v.string() },
  handler: async (ctx, args): Promise<number> => {
    const preference = await preferenceOf(ctx, args.user_id);
    const queued = preference?.question_time_enabled === true ? await remindUser(ctx, preference, args.p_now) : 0;
    await scheduleDailyReminders(ctx, args.user_id, args.p_now, "question_time_due_at");
    return queued;
  },
});

async function remindUser(ctx: MutationCtx, preference: Doc<"notification_preferences">, now: string): Promise<number> {
  const userId = preference.user_id;
  const timeZone = await resolveMemberStreakTimeZone(ctx, userId);
  const due = questionTimeDue(Date.parse(now), timeZone, preference.question_time_minutes);
  if (due === null) return 0;
  const coupleId = await getEntitledCoupleIdForUser(ctx, userId);
  if (coupleId === null || (await hasStartedToday(ctx, coupleId, userId, now))) return 0;
  const partner = (await listActiveMembers(ctx, coupleId)).find((member) => member.user_id !== userId);
  const partnerAnswered = partner !== undefined && (await hasStartedToday(ctx, coupleId, partner.user_id, now));
  return await enqueueNotificationForUser(ctx, {
    recipient_user_id: userId,
    kind: "question_time_reminder",
    payload: {
      type: "question_time_reminder",
      couple_id: coupleId,
      expires_at: due.expiresAt,
      // The copy says there is an answer to see only when there is one.
      partner_answered: partnerAnswered,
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
