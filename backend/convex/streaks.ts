import { v } from "convex/values";
import { internal } from "./_generated/api";
import type { Doc } from "./_generated/dataModel";
import { internalMutation, type MutationCtx, query } from "./_generated/server";
import { coupleHasEntitledMember, getCurrentEntitledCoupleId } from "./lib/access";
import { requireUserId } from "./lib/auth";
import { getOrCreateCoupleDayAt } from "./lib/coupleDays";
import { getByUuid } from "./lib/db";
import { optionalTimestampArg } from "./lib/ids";
import { enqueueNotificationForUser } from "./lib/notifications";
import {
  EVENING_REMINDER_WINDOW_HOURS,
  eveningReminderAt,
  firstActivityOfDay,
  lastHourReminderAllowed,
  questionTimeCoversEvening,
  resolveMemberStreakTimeZone,
} from "./lib/streakDeadlines";
import {
  detectStreakBreak,
  getCoupleStreakParticipationForUser,
  isStoredBreak,
  readCoupleStreak,
  scheduleEveningReminder,
  streakReminderDay,
} from "./lib/streaks";
import { addDaysToDate, addHours, endOfLocalDay, localDateOf, nowIso } from "./lib/time";
import { pushStatus } from "./lib/pushStatus";
import { chainIsRunning, recordChainPage, runCronItem } from "./lib/cronRuns";

/**
 * The streak card: counts, the free save or paid restore of a broken streak, and who has contributed today.
 * Returns one row, like the SQL function. A query cannot store a break. It reports a just-broken streak from the
 * clock and the stored deadline, and `detect_streak_breaks` persists the same state within one cron interval.
 * Nothing is stored when the free save day ends or the restore days run out, so the app moves on at
 * `save_deadline` and `restore_deadline` by its own clock.
 * The result depends on the clock, and Convex reruns a query only when data it read changes. `p_day_key` is
 * ignored. A one-shot caller passes a fresh value so a result cached before midnight is never served.
 */
export const get_couple_streak = query({
  args: { p_day_key: v.optional(v.string()) },
  handler: async (ctx) => {
    const userId = await requireUserId(ctx);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    const streak = await readCoupleStreak(ctx, coupleId);
    const participation = await getCoupleStreakParticipationForUser(ctx, coupleId, userId, nowIso());
    return [{ ...streak, ...participation }];
  },
});

/**
 * Streaks whose deadline passed longer ago than this can no longer come back (one free save day and two
 * restore days, each at most 25 hours long), so the cron skips them.
 */
const BREAK_LOOKBACK_HOURS = 75;
/**
 * Streaks one cron mutation handles. Each streak costs about 15 database calls, and a mutation
 * may make 4096. A page that is not the last schedules the next one as its own mutation, so
 * deadlines that cluster at local midnight never add up to one oversized transaction.
 */
const STREAK_PAGE_SIZE = 50;

const cronArgs = {
  p_now: v.optional(v.union(v.null(), v.string())),
  cursor: v.optional(v.union(v.null(), v.string())),
};

const FIRST_ZONE = "Pacific/Kiritimati"; // UTC+14

async function scheduleRefresh(ctx: MutationCtx, cursor: string | null, failedPass?: number): Promise<void> {
  await ctx.scheduler.runAfter(0, internal.streaks.refresh_streak_rest_deadlines, { cursor, failed_refresh_pass: failedPass });
}

/** The next date in UTC+14 has not started anywhere. A replayed scan's p_now cannot backdate it. */
async function retireStreakRest(ctx: MutationCtx): Promise<void> {
  const row = await ctx.db.query("streak_rest_retirement").unique();
  if (!row) {
    await ctx.db.insert("streak_rest_retirement", {
      retired_on: addDaysToDate(localDateOf(nowIso(), FIRST_ZONE), 1),
      pending_refresh: {},
    });
  }
  if (!row || row.pending_refresh) {
    await scheduleRefresh(ctx, row?.pending_refresh?.cursor ?? null, row?.failed_refresh_pass);
  }
}

/** An operator can request one new pass after repair. A duplicate request cannot start another pass. */
export const retry_streak_rest_deadlines = internalMutation({
  args: { failed_refresh_pass: v.number() },
  handler: async (ctx, { failed_refresh_pass }): Promise<boolean> => {
    const row = await ctx.db.query("streak_rest_retirement").unique();
    if (row?.failed_refresh_pass !== failed_refresh_pass || row.pending_refresh) return false;
    await ctx.db.patch(row._id, { pending_refresh: {} });
    await scheduleRefresh(ctx, null, failed_refresh_pass);
    return true;
  },
});

/**
 * A visit could have put the stored deadline and reminders weeks past the first required day.
 * Refresh only deadlines later than the earliest end of that day. Commit each page with its
 * cursor and successor. A later break scan resumes an interrupted page, and stale jobs do nothing.
 */
export const refresh_streak_rest_deadlines = internalMutation({
  args: { cursor: v.union(v.null(), v.string()), failed_refresh_pass: v.optional(v.number()) },
  handler: async (ctx, { cursor, failed_refresh_pass }): Promise<void> => {
    const row = await ctx.db.query("streak_rest_retirement").unique();
    if (!row?.pending_refresh || row.failed_refresh_pass !== failed_refresh_pass) return;
    if ((row.pending_refresh.cursor ?? null) !== cursor) return;
    let hadFailures = row.pending_refresh.had_failures;
    const earliest = endOfLocalDay(row.retired_on, FIRST_ZONE);
    const page = await ctx.db
      .query("streak_states")
      .withIndex("by_next_activity_deadline_at", (q) => q.gt("next_activity_deadline_at", earliest))
      .paginate({ numItems: STREAK_PAGE_SIZE, cursor });
    for (const state of page.page) {
      if (state.current_count <= 0 || isStoredBreak(state)) continue;
      const args = { couple_id: state.couple_id };
      const result = await runCronItem("streak_breaks", state.couple_id, () =>
        ctx.runMutation(internal.streaks.detect_couple_streak_break, args),
      );
      if (result === null) {
        hadFailures = true;
        // Give the couple one quick retry. It cannot certify the entire pass or clear another failure.
        if (failed_refresh_pass === undefined) {
          await ctx.scheduler.runAfter(60_000, internal.streaks.detect_couple_streak_break, args);
        }
      }
    }
    if (page.isDone) {
      await ctx.db.patch(row._id, {
        pending_refresh: undefined,
        failed_refresh_pass: hadFailures ? (failed_refresh_pass ?? 0) + 1 : undefined,
      });
    } else {
      await ctx.db.patch(row._id, { pending_refresh: { cursor: page.continueCursor, had_failures: hadFailures } });
      await scheduleRefresh(ctx, page.continueCursor, failed_refresh_pass);
    }
  },
});

/**
 * Stores what happened to streaks whose deadline just passed: a used freeze, a restarted short
 * streak, or an open save and restore offer. `get_couple_streak` is a query and cannot write, so this run
 * is what makes a subscribed streak card flip. Returns how many streaks it inspected on this page.
 */
export const detect_streak_breaks = internalMutation({
  args: cronArgs,
  handler: async (ctx, args): Promise<number> => {
    const now = optionalTimestampArg(args.p_now) ?? nowIso();
    if (!args.cursor) {
      await retireStreakRest(ctx);
      if (await chainIsRunning(ctx, "streak_breaks")) return 0;
    }
    // The index range holds only deadlines that passed in the lookback window.
    // Already-broken rows and ended couples keep their deadline, so skip them.
    const page = await ctx.db
      .query("streak_states")
      .withIndex("by_next_activity_deadline_at", (q) =>
        q.gt("next_activity_deadline_at", addHours(now, -BREAK_LOOKBACK_HOURS)).lte("next_activity_deadline_at", now),
      )
      .paginate({ numItems: STREAK_PAGE_SIZE, cursor: args.cursor ?? null });
    let broken = 0;
    for (const state of page.page) {
      if (state.current_count <= 0 || isStoredBreak(state)) continue;
      const coupleId = state.couple_id;
      broken += (await runCronItem("streak_breaks", coupleId, () => ctx.runMutation(internal.streaks.detect_couple_streak_break, { couple_id: coupleId }))) ?? 0;
    }
    if (!page.isDone) {
      await recordChainPage(
        ctx,
        "streak_breaks",
        await ctx.scheduler.runAfter(0, internal.streaks.detect_streak_breaks, { p_now: now, cursor: page.continueCursor }),
      );
    }
    return broken;
  },
});

/** One streak of `detect_streak_breaks`, in its own transaction. Returns 1 when it inspected an active couple's streak. */
export const detect_couple_streak_break = internalMutation({
  args: { couple_id: v.string() },
  handler: async (ctx, args): Promise<number> => {
    const couple = await getByUuid(ctx, "couples", args.couple_id);
    if (couple?.status !== "active") return 0;
    await detectStreakBreak(ctx, args.couple_id);
    return 1;
  },
});

/**
 * Port of `internal.enqueue_due_streak_reminders`. Queues a check-in reminder for
 * each partner who has not contributed today, for streaks whose deadline falls
 * within the next hour. It skips a partner for whom it is night
 * (`lastHourReminderAllowed`) and a partner who already got the evening reminder
 * for this streak day, so nobody gets both. Returns how many notifications this page queued.
 */
export const enqueue_due_streak_reminders = internalMutation({
  args: cronArgs,
  handler: async (ctx, args): Promise<number> => {
    const now = optionalTimestampArg(args.p_now) ?? nowIso();
    if (!args.cursor && (await chainIsRunning(ctx, "streak_reminders"))) return 0;
    const page = await ctx.db
      .query("streak_states")
      .withIndex("by_next_activity_deadline_at", (q) =>
        q.gt("next_activity_deadline_at", now).lte("next_activity_deadline_at", addHours(now, 1)),
      )
      .paginate({ numItems: STREAK_PAGE_SIZE, cursor: args.cursor ?? null });
    const queued = await remindPage(ctx, page.page, now);
    if (!page.isDone) {
      await recordChainPage(
        ctx,
        "streak_reminders",
        await ctx.scheduler.runAfter(0, internal.streaks.enqueue_due_streak_reminders, {
          p_now: now,
          cursor: page.continueCursor,
        }),
      );
    }
    return queued;
  },
});

/**
 * Queues the evening check-in reminder: 19:00 in each partner's own zone on the
 * last day before the deadline (see `eveningReminderAt`), for partners who have
 * not contributed today. A separate job from the break scan, so a slow run here
 * never holds up breaks or the last-hour reminder. Returns how many this page queued.
 *
 * It reads only the streaks whose `evening_reminder_at` came, which each write of the row and
 * each zone change keep in step (`lib/streaks.ts`). Each streak is handled in a transaction of
 * its own, which moves the time on to the other partner's evening or clears it.
 */
export const enqueue_evening_streak_reminders = internalMutation({
  args: cronArgs,
  handler: async (ctx, args): Promise<number> => {
    const now = optionalTimestampArg(args.p_now) ?? nowIso();
    if (!args.cursor && (await chainIsRunning(ctx, "evening_streak_reminders"))) return 0;
    const page = await ctx.db
      .query("streak_states")
      .withIndex("by_evening_reminder_at", (q) => q.gte("evening_reminder_at", "").lte("evening_reminder_at", now))
      .paginate({ numItems: STREAK_PAGE_SIZE, cursor: args.cursor ?? null });
    let queued = 0;
    for (const state of page.page) {
      const stateId = state._id;
      queued +=
        (await runCronItem("evening_streak_reminders", state.couple_id, () =>
          ctx.runMutation(internal.streaks.remind_streak_partners, { state_id: stateId, p_now: now, reminder: "evening" }),
        )) ?? 0;
    }
    if (!page.isDone) {
      await recordChainPage(
        ctx,
        "evening_streak_reminders",
        await ctx.scheduler.runAfter(0, internal.streaks.enqueue_evening_streak_reminders, {
          p_now: now,
          cursor: page.continueCursor,
        }),
      );
    }
    return queued;
  },
});

type StreakReminder = "last_hour" | "evening";

/**
 * Runs `remind_streak_partners` for each streak of a last-hour page with a partner who may get the
 * reminder now. That check only reads, so most streaks of a page cost no transaction of their own.
 * Returns how many notifications the page queued.
 */
async function remindPage(ctx: MutationCtx, states: Doc<"streak_states">[], now: string) {
  let queued = 0;
  for (const state of states) {
    const stateId = state._id;
    if (!(await runCronItem("streak_reminders", state.couple_id, () => partnerDue(ctx, state, now)))) continue;
    queued +=
      (await runCronItem("streak_reminders", state.couple_id, () =>
        ctx.runMutation(internal.streaks.remind_streak_partners, { state_id: stateId, p_now: now, reminder: "last_hour" }),
      )) ?? 0;
  }
  return queued;
}

/**
 * Whether the reminder is due for the member at `now`, in the zone the streak reminders use. A member
 * whose question time comes that evening gets that one reminder instead (`questionTimeCoversEvening`).
 */
async function reminderDue(ctx: MutationCtx, reminder: StreakReminder, userId: string, deadline: string, now: string) {
  const timeZone = await resolveMemberStreakTimeZone(ctx, userId);
  const preference = await ctx.db
    .query("notification_preferences")
    .withIndex("by_user_id", (q) => q.eq("user_id", userId))
    .unique();
  if (questionTimeCoversEvening(preference, deadline, timeZone)) return false;
  if (reminder === "last_hour") return lastHourReminderAllowed(now, timeZone);
  const eveningAt = eveningReminderAt(deadline, timeZone);
  return eveningAt <= now && now < addHours(eveningAt, EVENING_REMINDER_WINDOW_HOURS);
}

/** True when an active member of the streak's couple may get the last-hour reminder. Reads only. */
async function partnerDue(ctx: MutationCtx, state: Doc<"streak_states">, now: string) {
  const deadline = state.next_activity_deadline_at;
  if (state.restorable_count !== 0 || deadline === undefined) return false;
  for (const member of await ctx.db
    .query("couple_members")
    .withIndex("by_couple_id_status", (q) => q.eq("couple_id", state.couple_id).eq("status", "active"))
    .collect()) {
    if (await reminderDue(ctx, "last_hour", member.user_id, deadline, now)) return true;
  }
  return false;
}

/**
 * One streak of a reminder page, in its own transaction. Returns how many notifications it queued.
 * An evening run moves the streak's evening reminder on to the next partner's evening, if any.
 */
export const remind_streak_partners = internalMutation({
  args: { state_id: v.id("streak_states"), p_now: v.string(), reminder: v.union(v.literal("last_hour"), v.literal("evening")) },
  handler: async (ctx, args): Promise<number> => {
    const state = await ctx.db.get(args.state_id);
    if (!state) return 0;
    const queued = await remindPartners(ctx, state, args.p_now, args.reminder, (userId, deadline) =>
      reminderDue(ctx, args.reminder, userId, deadline, args.p_now),
    );
    if (args.reminder === "evening") await scheduleEveningReminder(ctx, state.couple_id, args.p_now, true);
    return queued;
  },
});

/**
 * Queues one streak reminder for each active partner of a live streak who is due
 * and has not contributed to today's couple day. Deduped per partner, reminder
 * kind, and streak day. A freeze starts a new streak day without a newly
 * qualified date, so its stamp is part of the key, and so is the day together
 * days moved it to (`streakReminderDay`). The last-hour reminder goes only to a
 * partner without an evening reminder for the same streak day.
 */
async function remindPartners(
  ctx: MutationCtx,
  state: Doc<"streak_states">,
  now: string,
  reminder: StreakReminder,
  isDue: (userId: string, deadline: string) => Promise<boolean>,
): Promise<number> {
  const deadline = state.next_activity_deadline_at;
  const couple = await getByUuid(ctx, "couples", state.couple_id);
  if (couple?.status !== "active" || state.restorable_count !== 0 || deadline === undefined) {
    return 0;
  }
  // A couple without a subscription sees only the paywall, so it cannot keep the streak going.
  if (!(await coupleHasEntitledMember(ctx, state.couple_id))) return 0;
  const members = await ctx.db
    .query("couple_members")
    .withIndex("by_couple_id_status", (q) => q.eq("couple_id", state.couple_id).eq("status", "active"))
    .collect();
  const { moved, day: streakDay } = await streakReminderDay(ctx, state);
  if (moved) return 0;
  let contributed: Set<string> | null = null;
  let queued = 0;
  for (const member of members) {
    if (!(await isDue(member.user_id, deadline))) continue;
    contributed ??= await contributorsToday(ctx, state.couple_id, members, now);
    if (contributed.has(member.user_id)) continue;
    if (
      reminder === "last_hour" &&
      streakDay !== null &&
      (await gotReminder(ctx, reminderKey("evening", state.couple_id, streakDay, member.user_id)))
    ) {
      continue;
    }
    // The copy names the partner and says when they already did their part today (notificationCopy.ts).
    const partner = members.find((other) => other.user_id !== member.user_id);
    queued += await enqueueNotificationForUser(ctx, {
      recipient_user_id: member.user_id,
      kind: "streak_reminder",
      payload: {
        type: "streak_reminder",
        couple_id: state.couple_id,
        ...(partner ? { actor_user_id: partner.user_id, partner_checked_in: contributed.has(partner.user_id) } : {}),
        current_count: state.current_count,
        last_qualified_date: state.last_qualified_date ?? null,
        next_activity_deadline_at: deadline,
        contribution_needed: true,
        route: "streak",
        deeplink: "paeonia://streak",
      },
      dedupe_key: streakDay === null ? null : reminderKey(reminder, state.couple_id, streakDay, member.user_id),
      redaction_level: "private",
      apns_push_type: "alert",
      apns_collapse_id: `streak:${state.couple_id}`,
      scheduled_for: now,
    });
  }
  return queued;
}

/** The dedupe key of one partner's streak reminder. The outbox adds the device id to it. */
function reminderKey(reminder: "last_hour" | "evening", coupleId: string, streakDay: string, userId: string): string {
  return reminder === "evening"
    ? `streak_reminder:evening:${coupleId}:${streakDay}:${userId}`
    : `streak_reminder:${coupleId}:${streakDay}:${userId}`;
}

/** True when a reminder with this key went out, or still waits to, on any of the partner's phones. */
async function gotReminder(ctx: MutationCtx, key: string): Promise<boolean> {
  // Every device row is `${key}:${deviceId}`, and ";" is the character after ":".
  const rows = await ctx.db
    .query("notification_outbox")
    .withIndex("by_dedupe_key", (q) => q.gte("dedupe_key", `${key}:`).lt("dedupe_key", `${key};`))
    .collect();
  return rows.some((row) => pushStatus(row) !== "failed");
}

/** Which of `members` have contributed to the couple day running at `now`. */
async function contributorsToday(
  ctx: MutationCtx,
  coupleId: string,
  members: Doc<"couple_members">[],
  now: string,
): Promise<Set<string>> {
  const currentDayId = await getOrCreateCoupleDayAt(ctx, coupleId, now);
  const contributed = new Set<string>();
  for (const member of members) {
    if (await firstActivityOfDay(ctx, currentDayId, member.user_id)) contributed.add(member.user_id);
  }
  return contributed;
}
