import { internal } from "../_generated/api";
import type { Doc } from "../_generated/dataModel";
import type { WriterCtx } from "./db";
import { fail } from "./errors";
import { addDaysToDate, localDateOf, localWallClockMs, parseDate } from "./time";

// Planned calls (`callPlans.ts`, docs/features/calling.md). A plan is a local time on the clock of the
// person who saved it last, on a weekday every week or on one date. This file holds the time math,
// which is pure and tested on its own, and the writes that an ask and a call make to plans.

const MINUTE_MS = 60_000;
const DAY_MS = 24 * 3_600_000;

/** A weekly plan reminds this long before its time. A plan from an ask reminds at the time itself. */
export const WEEKLY_REMINDER_LEAD_MS = 10 * MINUTE_MS;
/** A call that starts this close to a plan's time, before or after it, is that plan's call. */
export const PLAN_TALK_WINDOW_MS = 60 * MINUTE_MS;
/** A one-off plan goes this long after its time, so the Us tab can say it was talked. */
export const ONE_OFF_KEEP_MS = 3 * 3_600_000;
/** How far ahead `nextOccurrenceMs` looks, past skipped weeks. */
const LOOKAHEAD_DAYS = 7 * 54;

export type PlanTiming = Pick<
  Doc<"call_plans">,
  "repeat" | "local_time" | "time_zone_id" | "weekday" | "date" | "at" | "skipped_dates"
>;

/** "HH:MM" as hour and minute, or null for anything else. */
export function parseLocalTime(value: string): { hour: number; minute: number } | null {
  const match = /^([01][0-9]|2[0-3]):([0-5][0-9])$/.exec(value);
  return match ? { hour: Number(match[1]), minute: Number(match[2]) } : null;
}

/**
 * The instant of a local date and time in a zone. A time that does not exist on a clock change day
 * moves to the next minute that does, and a time that happens twice uses the first, so a plan never
 * rings an hour late. This differs from `zonedLocalToUtcMs`, which follows Postgres.
 */
export function planInstantMs(localDate: string, hour: number, minute: number, timeZone: string): number {
  const [year, month, day] = parseDate(localDate);
  const wall = Date.UTC(year, month - 1, day, hour, minute);
  const offsets = new Set([offsetAt(wall - DAY_MS, timeZone), offsetAt(wall + DAY_MS, timeZone)]);
  const valid = [...offsets]
    .map((offset) => wall - offset)
    .filter((instant) => localWallClockMs(instant, timeZone) === wall);
  if (valid.length > 0) return Math.min(...valid);
  // In a gap: the first minute after it. The wall clock jumps past `wall` somewhere between these.
  let low = wall - Math.max(...offsets);
  let high = wall - Math.min(...offsets);
  while (high - low > MINUTE_MS) {
    const middle = low + Math.floor((high - low) / 2 / MINUTE_MS) * MINUTE_MS;
    if (localWallClockMs(middle, timeZone) < wall) low = middle;
    else high = middle;
  }
  return high;
}

function offsetAt(instantMs: number, timeZone: string): number {
  return localWallClockMs(instantMs, timeZone) - instantMs;
}

/** The weekday of a `YYYY-MM-DD` date, 0 for Sunday to 6 for Saturday. */
export function weekdayOf(localDate: string): number {
  const [year, month, day] = parseDate(localDate);
  return new Date(Date.UTC(year, month - 1, day)).getUTCDay();
}

/**
 * The plan's first time strictly after `afterMs`, as an instant, leaving out skipped dates. Null
 * when a one-off plan's time has passed or was skipped, or when the time is not a valid one.
 */
export function nextOccurrenceMs(plan: PlanTiming, afterMs: number): number | null {
  const time = parseLocalTime(plan.local_time);
  if (!time) return null;
  const skipped = new Set(plan.skipped_dates);
  const at = (date: string) => planInstantMs(date, time.hour, time.minute, plan.time_zone_id);
  if (plan.repeat === "once") {
    if (plan.date === undefined || skipped.has(plan.date)) return null;
    const instant = plan.at !== undefined ? Date.parse(plan.at) : at(plan.date);
    return instant > afterMs ? instant : null;
  }
  // A day back, because the zone's date at `afterMs` may run behind the plan's next date.
  let date = addDaysToDate(localDateOf(afterMs, plan.time_zone_id), -1);
  for (let index = 0; index < LOOKAHEAD_DAYS; index += 1, date = addDaysToDate(date, 1)) {
    if (weekdayOf(date) !== plan.weekday || skipped.has(date)) continue;
    const instant = at(date);
    if (instant > afterMs) return instant;
  }
  return null;
}

/** Whether `occurrenceMs` is still one of the plan's times, as the plan is now. */
export function planOccursAt(plan: PlanTiming, occurrenceMs: number): boolean {
  return nextOccurrenceMs(plan, occurrenceMs - 1) === occurrenceMs;
}

/**
 * A one-off plan at the minute of `instantMs` on the clock of `timeZone`. It keeps the instant, so
 * a time in the hour that happens twice stays the one asked for.
 */
export function oneOffTimingAt(instantMs: number, timeZone: string): PlanTiming {
  const minute = Math.floor(instantMs / MINUTE_MS) * MINUTE_MS;
  const wall = new Date(localWallClockMs(minute, timeZone)).toISOString();
  return {
    repeat: "once",
    local_time: wall.slice(11, 16),
    time_zone_id: timeZone,
    date: wall.slice(0, 10),
    at: new Date(minute).toISOString(),
    skipped_dates: [],
  };
}

/** When the reminder for an occurrence goes: 10 minutes before a weekly plan, at the time of a one-off plan. */
export function reminderAtMs(plan: Pick<Doc<"call_plans">, "repeat">, occurrenceMs: number): number {
  return plan.repeat === "weekly" ? occurrenceMs - WEEKLY_REMINDER_LEAD_MS : occurrenceMs;
}

/** The plan's local date of an occurrence, the form `skipped_dates` keeps. */
export function occurrenceDate(plan: Pick<Doc<"call_plans">, "time_zone_id">, occurrenceMs: number): string {
  return localDateOf(occurrenceMs, plan.time_zone_id);
}

/**
 * Works out the plan's next time from now, stores it, and schedules its reminder with the plan's
 * revision. A one-off plan whose time passed fails the write.
 */
export async function scheduleNext(ctx: WriterCtx, plan: Doc<"call_plans">): Promise<void> {
  const next = nextOccurrenceMs(plan, Date.now());
  if (next === null && plan.repeat === "once") return fail("23514", "the time has passed");
  await ctx.db.patch(plan._id, { next_at: next === null ? undefined : new Date(next).toISOString() });
  if (next !== null) await scheduleReminder(ctx, plan.id, plan.revision, plan.repeat, next);
}

/** Schedules the reminder job for one time of a plan, at once when its reminder time has passed. */
export async function scheduleReminder(
  ctx: WriterCtx,
  planId: string,
  revision: number,
  repeat: Doc<"call_plans">["repeat"],
  occurrenceMs: number,
): Promise<void> {
  await ctx.scheduler.runAt(Math.max(Date.now(), reminderAtMs({ repeat }, occurrenceMs)), internal.callPlans.send_plan_reminder, {
    plan_id: planId,
    revision,
    occurs_at: new Date(occurrenceMs).toISOString(),
  });
}

/**
 * The one-off plan an answer to an ask makes: the call at `plannedFor`, on the clock of the partner
 * who answered, with its reminder at the time itself. The plan keeps `plannedFor` itself
 * (`oneOffTimingAt`).
 */
export async function createPlanFromTalk(
  ctx: WriterCtx,
  message: Doc<"thread_messages">,
  answererId: string,
  timeZone: string,
  plannedFor: string,
): Promise<void> {
  const now = new Date().toISOString();
  const id = crypto.randomUUID();
  await ctx.db.insert("call_plans", {
    id,
    couple_id: message.couple_id,
    ...oneOffTimingAt(Date.parse(plannedFor), timeZone),
    source_message_id: message.id,
    created_by_user_id: answererId,
    saved_by_user_id: answererId,
    revision: 1,
    created_at: now,
    updated_at: now,
  });
  const plan = await ctx.db.query("call_plans").withIndex("by_uuid", (q) => q.eq("id", id)).unique();
  if (plan) await scheduleNext(ctx, plan);
}

/**
 * Marks the couple's plan whose time a completed call started near, so the Us tab can say "Talked ·
 * 42 min". A call shorter than a minute is no plan's call. A reminder still to come for that time
 * then sends nothing.
 */
export async function markPlansTalked(ctx: WriterCtx, coupleId: string, answeredAt: string, seconds: number): Promise<void> {
  if (seconds < 60) return;
  const answered = Date.parse(answeredAt);
  const plans = await ctx.db.query("call_plans").withIndex("by_couple_id", (q) => q.eq("couple_id", coupleId)).collect();
  for (const plan of plans) {
    const near = [plan.last_occurrence_at, plan.next_at].find(
      (time) => time !== undefined && Math.abs(Date.parse(time) - answered) <= PLAN_TALK_WINDOW_MS,
    );
    if (near) await ctx.db.patch(plan._id, { talked_occurrence_at: near, talked_seconds: seconds });
  }
}
