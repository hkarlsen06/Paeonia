import type { Doc } from "../_generated/dataModel";
import type { ReaderCtx, WriterCtx } from "./db";
import { resolveMemberStreakTimeZone } from "./streakDeadlines";
import { addDaysToDate, addMs, localDateOf, startOfLocalDay } from "./time";
import { earliestLocalDate, openVisits } from "./visits";

// A together day is a date on the streak's clock (`StreakClock`) on which the partners are
// together: a `together_days` row spans it, or a visit covers it from the visit's `together_from`.
//
// A day that ended on that clock keeps what it was. Writes reach only today and later: a visit
// counts from the day its dates were saved, and `keepVisitDays` stores the ended days a visit
// covered before its dates change or it goes.
//
// Before the date in streak_rest_retirement, the first MAX_TOGETHER_PAUSE_DAYS together days in
// a row rest the streak. From that date on each day needs both partners wherever they are.
// Letters still ask whether the partners are together today (`isCoupleTogetherAt`).

/** Together days in a row that rest the streak. */
export const MAX_TOGETHER_PAUSE_DAYS = 14;
/**
 * How long a date in `together_days` is kept. The streak reads back to 16 days before its last
 * qualified day, which a live streak reached at most 16 days ago.
 */
export const TOGETHER_DAYS_KEPT = 45;
/** Days before a streak's last qualified date that its read covers: the pause before it, and the clock's slack. */
export const TOGETHER_LOOKBACK_DAYS = MAX_TOGETHER_PAUSE_DAYS + 2;

const later = (a: string, b: string) => (b > a ? b : a);

/** No cutoff until the first break scan. Even a late rollout leaves earned rest intact. */
export async function restRetiredOn(ctx: ReaderCtx): Promise<string | null> {
  return (await ctx.db.query("streak_rest_retirement").unique())?.retired_on ?? null;
}

/** A fix this old or newer can authorize a meeting. */
const FIX_MAX_AGE_MS = 60 * 60_000;
/** The partner's latest fix can be this old, since a phone at rest sends nothing. */
const PARTNER_FIX_MAX_AGE_MS = 12 * 3_600_000;

export function fixesAreRecent(capturedAt: string, partnerCapturedAt: string, now: string): boolean {
  return capturedAt >= addMs(now, -FIX_MAX_AGE_MS) && partnerCapturedAt >= addMs(now, -PARTNER_FIX_MAX_AGE_MS);
}

/**
 * The streak's clock: the zones its deadline uses, one per partner (`resolveMemberStreakTimeZone`).
 * A date ends at its latest local midnight among them, so an instant is on the earliest of the
 * partners' local dates. `dayOf` and `dayEnd` answer, for everything about together days, which
 * day an instant is on and when a day has ended.
 */
export type StreakClock = readonly string[];

/** The couple's streak clock. A couple without active members reads UTC, so nothing here throws. */
export async function streakClock(ctx: ReaderCtx, coupleId: string): Promise<StreakClock> {
  const members = await ctx.db
    .query("couple_members")
    .withIndex("by_couple_id_status", (q) => q.eq("couple_id", coupleId).eq("status", "active"))
    .collect();
  const zones = await Promise.all(members.map((member) => resolveMemberStreakTimeZone(ctx, member.user_id)));
  return zones.length > 0 ? zones : ["UTC"];
}

/** The date `at` falls on: the earliest local date among the clock's zones. */
export function dayOf(clock: StreakClock, at: string): string {
  return clock.map((zone) => localDateOf(at, zone)).reduce((a, b) => (b < a ? b : a));
}

/** When `date` ends: its latest local midnight among the clock's zones. `date` has ended once `dayOf` is past it. */
export function dayEnd(clock: StreakClock, date: string): string {
  return clock.map((zone) => startOfLocalDay(addDaysToDate(date, 1), zone)).reduce(later);
}

/** Together days in a row, `start_date` to `end_date`, both dates on the streak's clock. */
type Span = { start_date: string; end_date: string };

/** The couple's together days from `from` on, read once, with the clock their dates are on. */
export type TogetherDays = {
  clock: StreakClock;
  restRetiredOn: string | null;
  /** A date before this was not read and counts as a day apart. */
  from: string;
  spans: readonly Span[];
};

/**
 * The couple's together days from `from` on: its `together_days` rows, and its visits from each
 * one's `together_from`. Null when it has none, which costs two empty index reads and no document,
 * so a couple that is never together reads what it did before.
 */
export async function readTogetherDays(
  ctx: ReaderCtx,
  coupleId: string,
  from: string,
  retiredOn: string | null,
): Promise<TogetherDays | null> {
  const rows = await ctx.db
    .query("together_days")
    .withIndex("by_couple_id_end_date", (q) => q.eq("couple_id", coupleId).gte("end_date", from))
    .collect();
  const visits = await ctx.db
    .query("visits")
    .withIndex("by_couple_id_deleted_at_end_date", (q) =>
      q.eq("couple_id", coupleId).eq("deleted_at", undefined).gte("end_date", from),
    )
    .collect();
  if (rows.length === 0 && visits.length === 0) return null;
  const spans = [
    ...rows,
    ...visits.map((visit) => ({ ...visit, start_date: later(visit.start_date, visit.together_from) })),
  ];
  return { clock: await streakClock(ctx, coupleId), restRetiredOn: retiredOn, from, spans };
}

export function isTogether(days: TogetherDays, date: string): boolean {
  return date >= days.from && days.spans.some((span) => span.start_date <= date && date <= span.end_date);
}

/**
 * True when `date` rests the streak: a together day before retirement among the first
 * MAX_TOGETHER_PAUSE_DAYS of its run.
 */
export function pausesOn(days: TogetherDays, date: string): boolean {
  if ((days.restRetiredOn !== null && date >= days.restRetiredOn) || !isTogether(days, date)) return false;
  for (let back = 1; back <= MAX_TOGETHER_PAUSE_DAYS; back++) {
    if (!isTogether(days, addDaysToDate(date, -back))) return true;
  }
  return false;
}

/** The first day after `date` that does not rest the streak. It is at most MAX_TOGETHER_PAUSE_DAYS + 1 days on. */
export function nextNeededDay(days: TogetherDays, date: string): string {
  let next = addDaysToDate(date, 1);
  while (pausesOn(days, next)) next = addDaysToDate(next, 1);
  return next;
}

/** Days in a row that rest the streak, `from` to `until`, both dates on the streak's clock. */
export type RestSpan = { from: string; until: string };

/**
 * The resting days after `after` that hold `today`, or else the next ones, or null. Days after
 * today rest only by a visit, since location stores today at the latest.
 */
export function restSpan(days: TogetherDays, after: string, today: string): RestSpan | null {
  let from: string | undefined;
  const first = today > after ? today : addDaysToDate(after, 1);
  if (pausesOn(days, first)) {
    from = first;
    while (from > addDaysToDate(after, 1) && pausesOn(days, addDaysToDate(from, -1))) from = addDaysToDate(from, -1);
  } else {
    from = days.spans
      .map((span) => later(span.start_date, addDaysToDate(first, 1)))
      .filter((start) => pausesOn(days, start))
      .sort()[0];
  }
  if (from === undefined) return null;
  let until = from;
  while (pausesOn(days, addDaysToDate(until, 1))) until = addDaysToDate(until, 1);
  return { from, until };
}

/**
 * True when the partners are together on the day `at` is on, by a visit or by location. Reads the
 * stored days that reach that day and the visits that are not over, and the clock only when one of
 * them reaches it.
 */
export async function isCoupleTogetherAt(ctx: ReaderCtx, coupleId: string, at: string): Promise<boolean> {
  // The day `at` is on is within a day of its UTC date in every time zone.
  const first = earliestLocalDate(at);
  const last = addDaysToDate(at.slice(0, 10), 1);
  const visits = (await openVisits(ctx, coupleId, first)).map((visit) => ({
    start_date: later(visit.start_date, visit.together_from),
    end_date: visit.end_date,
  }));
  const spans = [...(await rowsEndingFrom(ctx, coupleId, first).collect()), ...visits].filter((span) => span.start_date <= last);
  if (spans.length === 0) return false;
  const today = dayOf(await streakClock(ctx, coupleId), at);
  return spans.some((span) => span.start_date <= today && today <= span.end_date);
}

/** The date `now` is on, on the couple's streak clock. */
export async function todayOnStreakClock(ctx: ReaderCtx, coupleId: string, now: string): Promise<string> {
  return dayOf(await streakClock(ctx, coupleId), now);
}

/** The couple's `together_days` rows that end on `date` or later, latest end first. */
const rowsEndingFrom = (ctx: ReaderCtx, coupleId: string, date: string) =>
  ctx.db
    .query("together_days")
    .withIndex("by_couple_id_end_date", (q) => q.eq("couple_id", coupleId).gte("end_date", date))
    .order("desc");

/**
 * Keeps the together days that `visit` made of days that ended before `today` and before
 * retirement, so changing its dates or deleting it takes no rest the streak had. Call before
 * every such change. The days join a row the visit's earlier change kept when they follow it.
 */
export async function keepVisitDays(ctx: WriterCtx, visit: Doc<"visits">, today: string, now: string): Promise<void> {
  const firstDay = [visit.start_date, visit.together_from, addDaysToDate(today, -TOGETHER_DAYS_KEPT)].reduce(later);
  const retiredOn = await restRetiredOn(ctx);
  const until = retiredOn !== null && retiredOn < today ? retiredOn : today;
  const lastDay = visit.end_date < until ? visit.end_date : addDaysToDate(until, -1);
  if (lastDay < firstDay) return;
  const kept = (await rowsEndingFrom(ctx, visit.couple_id, addDaysToDate(firstDay, -1)).collect()).find(
    (row) => row.source === "visit" && row.start_date <= firstDay,
  );
  if (kept === undefined) {
    const row = { couple_id: visit.couple_id, start_date: firstDay, end_date: lastDay, source: "visit" as const };
    await ctx.db.insert("together_days", { ...row, created_at: now, updated_at: now });
  } else if (kept.end_date < lastDay) {
    await ctx.db.patch(kept._id, { end_date: lastDay, updated_at: now });
  }
}
