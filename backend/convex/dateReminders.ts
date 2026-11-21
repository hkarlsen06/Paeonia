import { v } from "convex/values";
import { internal } from "./_generated/api";
import { internalMutation, type MutationCtx } from "./_generated/server";
import { getEntitledCoupleIdForUser, listActiveMembers } from "./lib/access";
import { chainIsRunning, recordChainPage, runCronItem } from "./lib/cronRuns";
import { getByUuid } from "./lib/db";
import {
  DATE_REMINDER_MINUTES,
  DATE_REMINDER_WINDOW_MINUTES,
  planDateReminders,
  type DateReminder,
} from "./lib/dateReminders";
import { recapDeepLink } from "./lib/deepLinks";
import { optionalTimestampArg } from "./lib/ids";
import { enqueueNotificationForUser } from "./lib/notifications";
import { dueRecapPeriod } from "./lib/recap";
import { resolveMemberStreakTimeZone } from "./lib/streakDeadlines";
import { endOfLocalDay, localTimeWindow, nowIso } from "./lib/time";
import { openVisits } from "./lib/visits";

/** Couples one page reads. A couple has two members, and the morning check costs a few reads each. */
const COUPLE_PAGE_SIZE = 25;
const DATES_ROUTE = { route: "dates", deeplink: "paeonia://dates" };

/**
 * Queues the reminders for the dates the couple keeps (`lib/dateReminders.ts` decides which)
 * for each member of an active couple whose local clock is in the morning window, 09:00 to 09:30
 * in the zone the streak reminders use. It skips members who turned the reminders off, have no
 * entitled couple, or have no push device. A reminder is queued once per device and occurrence.
 * Returns how many notifications this page queued.
 *
 * It pages couples, not accounts, so accounts without a partner cost nothing. The morning check
 * comes first and only reads, so only the few members whose morning it is cost the reads of the
 * couple, each in its own transaction (`remind_member_of_dates`). One mutation handles a page of
 * couples and schedules the next page, and a start skips while the last run still goes.
 */
export const enqueue_date_reminders = internalMutation({
  args: {
    p_now: v.optional(v.union(v.null(), v.string())),
    cursor: v.optional(v.union(v.null(), v.string())),
  },
  handler: async (ctx, args): Promise<number> => {
    const now = optionalTimestampArg(args.p_now) ?? nowIso();
    if (!args.cursor && (await chainIsRunning(ctx, "date_reminders"))) return 0;
    const page = await ctx.db
      .query("couples")
      .withIndex("by_status_purged_at_cleanup_failures_delete_after", (q) => q.eq("status", "active"))
      .paginate({ numItems: COUPLE_PAGE_SIZE, cursor: args.cursor ?? null });
    let queued = 0;
    for (const couple of page.page) {
      for (const member of await listActiveMembers(ctx, couple.id)) {
        const userId = member.user_id;
        const morning = await runCronItem("date_reminders", userId, () => remindersWanted(ctx, userId, now));
        if (!morning) continue;
        queued +=
          (await runCronItem("date_reminders", userId, () =>
            ctx.runMutation(internal.dateReminders.remind_member_of_dates, { user_id: userId, p_now: now }),
          )) ?? 0;
      }
    }
    if (!page.isDone) {
      await recordChainPage(
        ctx,
        "date_reminders",
        await ctx.scheduler.runAfter(0, internal.dateReminders.enqueue_date_reminders, {
          p_now: now,
          cursor: page.continueCursor,
        }),
      );
    }
    return queued;
  },
});

/** True when the member wants date reminders and it is their morning. Reads only. */
async function remindersWanted(ctx: MutationCtx, userId: string, now: string): Promise<boolean> {
  const preference = await ctx.db
    .query("notification_preferences")
    .withIndex("by_user_id", (q) => q.eq("user_id", userId))
    .unique();
  if (preference?.date_reminders_enabled !== true) return false;
  const timeZone = await resolveMemberStreakTimeZone(ctx, userId);
  return localTimeWindow(Date.parse(now), timeZone, DATE_REMINDER_MINUTES, DATE_REMINDER_WINDOW_MINUTES) !== null;
}

/** One member of `enqueue_date_reminders`, in its own transaction. Returns how many notifications it queued. */
export const remind_member_of_dates = internalMutation({
  args: { user_id: v.string(), p_now: v.string() },
  handler: async (ctx, args): Promise<number> => await remindUser(ctx, args.user_id, args.p_now),
});

async function remindUser(ctx: MutationCtx, userId: string, now: string): Promise<number> {
  const timeZone = await resolveMemberStreakTimeZone(ctx, userId);
  const morning = localTimeWindow(Date.parse(now), timeZone, DATE_REMINDER_MINUTES, DATE_REMINDER_WINDOW_MINUTES);
  if (morning === null) return 0;
  const coupleId = await getEntitledCoupleIdForUser(ctx, userId);
  if (coupleId === null) return 0;

  const couple = await getByUuid(ctx, "couples", coupleId);
  const members = await listActiveMembers(ctx, coupleId);
  const countdowns = await ctx.db
    .query("countdowns")
    .withIndex("by_couple_id_deleted_at", (q) => q.eq("couple_id", coupleId).eq("deleted_at", undefined))
    .collect();
  const reminders = planDateReminders({
    user_id: userId,
    today: morning.localDate,
    started_on: couple?.started_on,
    birthdays: new Map(
      members.flatMap((member) => (member.birthday === undefined ? [] : [[member.user_id, member.birthday] as const])),
    ),
    countdowns,
    visits: await openVisits(ctx, coupleId, morning.localDate),
  });
  // A reminder stops being true when the recipient's day ends.
  const expiresAt = endOfLocalDay(morning.localDate, timeZone);
  let queued = 0;
  for (const reminder of reminders) {
    const recap = reminder.extra.milestone === "years" && couple
      ? dueRecapPeriod(couple, morning.localDate, timeZone)
      : null;
    if (recap) {
      // Counted in its own mutations, so a failure there never undoes this reminder.
      await ctx.scheduler.runAfter(0, internal.recap.start_recap, {
        couple_id: coupleId,
        today: morning.localDate,
        time_zone: timeZone,
      });
    }
    const route = recap ? { route: "recap", deeplink: recapDeepLink(recap.anniversary_date) } : DATES_ROUTE;
    queued += await enqueueReminder(ctx, userId, coupleId, reminder, route, expiresAt, now);
  }
  return queued;
}

async function enqueueReminder(
  ctx: MutationCtx,
  userId: string,
  coupleId: string,
  reminder: DateReminder,
  route: { route: string; deeplink: string },
  expiresAt: string,
  now: string,
): Promise<number> {
  const subject = reminder.subject_user_id ?? "couple";
  return await enqueueNotificationForUser(ctx, {
    recipient_user_id: userId,
    kind: "date_reminder",
    payload: {
      type: "date_reminder",
      couple_id: coupleId,
      reminder: reminder.reminder,
      // The title names this partner (`notificationActorDisplayName`).
      ...(reminder.subject_user_id === undefined ? {} : { actor_user_id: reminder.subject_user_id }),
      ...reminder.extra,
      expires_at: expiresAt,
      ...route,
    },
    dedupe_key: `date_reminder:${reminder.reminder}:${subject}:${reminder.occurrence}:${userId}`,
    redaction_level: "private",
    apns_push_type: "alert",
    apns_collapse_id: `date-reminder:${reminder.reminder}:${reminder.occurrence}`,
    scheduled_for: now,
  });
}
