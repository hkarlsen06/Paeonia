import type { Doc } from "../_generated/dataModel";
import { MAX_ACTIVE_DEVICES_PER_USER } from "./apns";
import { getByUuid, type ReaderCtx } from "./db";
import { fail } from "./errors";
import {
  addDaysToDate,
  addDaysToInstant,
  addHours,
  isValidTimeZone,
  localDateOf,
  localMidnightAfter,
  localWallClockMs,
  zonedLocalToUtcMs,
} from "./time";

/** Streaks shorter than this restart when they break: no freeze, no free save and no restore offer. */
export const MIN_PROTECTED_STREAK = 3;
/** Days between the couple's free streak freezes. */
export const FREEZE_COOLDOWN_DAYS = 30;
/** Local hour of the evening streak reminder, in the partner's own zone. */
const EVENING_REMINDER_HOUR = 19;
/** The evening reminder comes at least this long before the deadline, ahead of the last-hour reminder. */
const EVENING_REMINDER_LEAD_HOURS = 2;
/**
 * No last-hour reminder before this local hour. When partners live in different zones, the deadline can
 * fall in one partner's night; that partner already had the evening reminder the day before.
 */
const LAST_HOUR_REMINDER_EARLIEST_HOUR = 8;

/**
 * When to send one partner the evening streak reminder: the latest 19:00 in their
 * zone that is at least two hours before the deadline. When the deadline falls in
 * the partner's early morning, that is the evening before, not the next evening.
 */
export function eveningReminderAt(deadline: string, timeZone: string): string {
  const latest = addHours(deadline, -EVENING_REMINDER_LEAD_HOURS);
  const date = localDateOf(latest, timeZone);
  const sameDay = new Date(zonedLocalToUtcMs(date, timeZone, EVENING_REMINDER_HOUR)).toISOString();
  if (sameDay <= latest) {
    return sameDay;
  }
  return new Date(zonedLocalToUtcMs(addDaysToDate(date, -1), timeZone, EVENING_REMINDER_HOUR)).toISOString();
}

/** Question time this soon before the evening streak reminder also stands in for it. */
const QUESTION_TIME_LEAD_HOURS = 1;

/**
 * True when the member's question time falls on the evening of the streak reminder: up to an hour
 * before `eveningReminderAt`, or later but before the deadline. Its reminder asks for an answer, which
 * keeps the streak too, so the streak reminders stay quiet instead of asking for the same thing.
 */
export function questionTimeCoversEvening(
  preference: Pick<Doc<"notification_preferences">, "question_time_enabled" | "question_time_minutes"> | null,
  deadline: string,
  timeZone: string,
): boolean {
  if (preference?.question_time_enabled !== true) return false;
  const eveningAt = eveningReminderAt(deadline, timeZone);
  const minutes = preference.question_time_minutes;
  const questionAt = new Date(
    zonedLocalToUtcMs(localDateOf(eveningAt, timeZone), timeZone, Math.floor(minutes / 60), minutes % 60),
  ).toISOString();
  return questionAt >= addHours(eveningAt, -QUESTION_TIME_LEAD_HOURS) && questionAt < deadline;
}

/** A late run still sends the evening reminder up to this long after `eveningReminderAt`. */
export const EVENING_REMINDER_WINDOW_HOURS = 1;

type OfferedStreak = Pick<
  Doc<"streak_states">,
  "restorable_count" | "restorable_through_date" | "restore_deadline" | "last_qualified_date"
>;

/**
 * True when no reminder goes out at `at`: the streak is broken, or the couple started a new one while the
 * old one can still come back. An offer that closed since stays on the row for a late payment
 * (`applyStreakRestore`), and says nothing about the new streak.
 */
export function offerSilencesReminders(state: OfferedStreak, at: string): boolean {
  if (state.restorable_count === 0) return false;
  if (state.last_qualified_date === state.restorable_through_date) return true;
  return state.restore_deadline === undefined || at < state.restore_deadline;
}

/**
 * When the streak's next evening reminder is due: the earliest active partner's
 * `eveningReminderAt` for its deadline whose window is not over at `now`, or the first one after
 * `now` once a run has handled `now`. Undefined for a broken streak, a streak without a deadline,
 * and once every partner's evening before the deadline has passed.
 */
export async function nextEveningReminderAt(
  ctx: ReaderCtx,
  state: Pick<Doc<"streak_states">, "couple_id" | "next_activity_deadline_at"> & OfferedStreak,
  now: string,
  handled = false,
): Promise<string | undefined> {
  const deadline = state.next_activity_deadline_at;
  if (offerSilencesReminders(state, now) || deadline === undefined) return undefined;
  const members = await ctx.db
    .query("couple_members")
    .withIndex("by_couple_id_status", (q) => q.eq("couple_id", state.couple_id).eq("status", "active"))
    .collect();
  let next: string | undefined;
  for (const member of members) {
    const at = eveningReminderAt(deadline, await resolveMemberStreakTimeZone(ctx, member.user_id));
    const over = handled ? at : addHours(at, EVENING_REMINDER_WINDOW_HOURS);
    if (over > now && (next === undefined || at < next)) next = at;
  }
  return next;
}

/** True when the last-hour streak reminder may reach someone in `timeZone` at `now`. */
export function lastHourReminderAllowed(now: string, timeZone: string): boolean {
  return new Date(localWallClockMs(Date.parse(now), timeZone)).getUTCHours() >= LAST_HOUR_REMINDER_EARLIEST_HOUR;
}

/**
 * The zone that protects one member's streak: the newest active device with a
 * valid zone, else the profile zone, else UTC.
 */
export async function resolveMemberStreakTimeZone(ctx: ReaderCtx, userId: string): Promise<string> {
  return (await knownMemberTimeZone(ctx, userId)) ?? "UTC";
}

/** The member's zone from their newest active device with a valid zone, else their profile, else null. */
export async function knownMemberTimeZone(ctx: ReaderCtx, userId: string): Promise<string | null> {
  const devices = await ctx.db
    .query("user_devices")
    .withIndex("by_user_id_disabled_at", (q) => q.eq("user_id", userId).eq("disabled_at", undefined))
    .order("desc")
    .take(MAX_ACTIVE_DEVICES_PER_USER);
  const latest = devices
    .filter((device) => isValidTimeZone(device.time_zone_id))
    .sort((a, b) => {
      if (a.last_seen_at !== b.last_seen_at) return a.last_seen_at < b.last_seen_at ? 1 : -1;
      if (a.updated_at !== b.updated_at) return a.updated_at < b.updated_at ? 1 : -1;
      return a.id < b.id ? -1 : a.id > b.id ? 1 : 0;
    })[0];
  if (latest?.time_zone_id) {
    return latest.time_zone_id;
  }
  const profile = await ctx.db
    .query("profiles")
    .withIndex("by_user_id", (q) => q.eq("user_id", userId))
    .unique();
  return isValidTimeZone(profile?.time_zone_id) ? profile.time_zone_id : null;
}

/**
 * Local midnight, `localDaysAfter`
 * days after the observed local date, in each active member's zone. The latest
 * of those instants wins, so the streak waits for the last partner to reach midnight.
 */
export async function resolveStreakDeadlineAt(
  ctx: ReaderCtx,
  coupleId: string | null | undefined,
  observedAt: string | null | undefined,
  localDaysAfter: number,
): Promise<string> {
  if (!coupleId || !observedAt) {
    return fail("23514", "couple and observed timestamp are required");
  }
  if (localDaysAfter < 1 || localDaysAfter > 2) {
    return fail("23514", "local deadline offset must be one or two days");
  }
  const members = await ctx.db
    .query("couple_members")
    .withIndex("by_couple_id_status", (q) => q.eq("couple_id", coupleId).eq("status", "active"))
    .collect();
  if (members.length === 0) {
    return fail("23514", "active couple members are required");
  }
  let deadline: string | null = null;
  for (const member of members) {
    const timeZone = await resolveMemberStreakTimeZone(ctx, member.user_id);
    const candidate = localMidnightAfter(observedAt, timeZone, localDaysAfter);
    if (deadline === null || candidate > deadline) {
      deadline = candidate;
    }
  }
  return deadline as string;
}

/** When the couple's next free freeze is ready, or null when one is ready now. */
export function freezeReadyAt(state: Pick<Doc<"streak_states">, "freeze_used_at">): string | null {
  return state.freeze_used_at === undefined ? null : addDaysToInstant(state.freeze_used_at, FREEZE_COOLDOWN_DAYS);
}

/** True when a free freeze is ready at `at`. */
export function freezeReadyBy(state: Pick<Doc<"streak_states">, "freeze_used_at">, at: string): boolean {
  const readyAt = freezeReadyAt(state);
  return readyAt === null || readyAt <= at;
}

/**
 * True when the stored freeze covers the missed day after the streak last qualified at `qualifiedAt`.
 * A freeze is stamped with the deadline it covered, which is always after the qualifying moment.
 */
export function freezeCoversGap(state: Pick<Doc<"streak_states">, "freeze_used_at">, qualifiedAt: string): boolean {
  return state.freeze_used_at !== undefined && state.freeze_used_at > qualifiedAt;
}

/** The deadline after a freeze adds one day: the next local midnight in each partner's zone. */
export function frozenDeadlineAt(ctx: ReaderCtx, coupleId: string, deadline: string): Promise<string> {
  return resolveStreakDeadlineAt(ctx, coupleId, deadline, 1);
}

/**
 * When a streak that broke at `breakDeadline` can come back. It is free until the end of the next
 * couple day (`saveDeadline`), when both partners show up on it, and by purchase until the end of
 * the two days after that (`restoreDeadline`). Each end is local midnight in every partner's zone,
 * and the latest one wins, like every other streak deadline.
 */
export async function brokenStreakDeadlines(
  ctx: ReaderCtx,
  coupleId: string,
  breakDeadline: string,
): Promise<{ saveDeadline: string; restoreDeadline: string }> {
  const saveDeadline = await resolveStreakDeadlineAt(ctx, coupleId, breakDeadline, 1);
  return { saveDeadline, restoreDeadline: await resolveStreakDeadlineAt(ctx, coupleId, saveDeadline, 2) };
}

export function resolveNextActivityDeadlineAt(
  ctx: ReaderCtx,
  coupleId: string,
  observedAt: string,
): Promise<string> {
  return resolveStreakDeadlineAt(ctx, coupleId, observedAt, 2);
}

/**
 * When every active partner first had an event in the couple day, or null until both contributed.
 */
export async function getCoupleDayStreakQualifiedAt(
  ctx: ReaderCtx,
  coupleId: string,
  coupleDayId: string | null | undefined,
): Promise<string | null> {
  const couple = await getByUuid(ctx, "couples", coupleId);
  if (!couple || couple.status !== "active" || !coupleDayId) {
    return null;
  }
  const members = await ctx.db
    .query("couple_members")
    .withIndex("by_couple_id_status", (q) => q.eq("couple_id", coupleId).eq("status", "active"))
    .collect();
  if (members.length < 2) {
    return null;
  }
  let latest: string | null = null;
  for (const member of members) {
    const first = (await firstActivityOfDay(ctx, coupleDayId, member.user_id))?.occurred_at;
    if (first === undefined) {
      return null;
    }
    if (latest === null || first > latest) {
      latest = first;
    }
  }
  return latest;
}

/**
 * The person's earliest activity event of one couple day, or null. A couple day belongs to one
 * couple, and a chat day can hold thousands of events, so every reader of "who showed up today"
 * reads this one row per person instead of the day's events.
 */
export async function firstActivityOfDay(
  ctx: ReaderCtx,
  coupleDayId: string,
  userId: string,
): Promise<Doc<"couple_activity_events"> | null> {
  return await ctx.db
    .query("couple_activity_events")
    .withIndex("by_couple_day_id_user_id_occurred_at", (q) => q.eq("couple_day_id", coupleDayId).eq("user_id", userId))
    .first();
}
