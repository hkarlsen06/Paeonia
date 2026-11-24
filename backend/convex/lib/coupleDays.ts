import type { Doc } from "../_generated/dataModel";
import type { ReaderCtx, WriterCtx } from "./db";
import { fail } from "./errors";
import { newUuid } from "./ids";
import {
  addDaysToDate,
  endOfLocalDay,
  isValidTimeZone,
  localDateOf,
  localWallClockMs,
  nowIso,
  startOfLocalDay,
  validTimeZoneOrUtc,
} from "./time";

export type CoupleDayAnchor = {
  local_date: string;
  anchor_time_zone_id: string;
  starts_at: string;
  ends_at: string;
};

/**
 * Port of `internal.resolve_couple_day_anchor_at`.
 *
 * The couple day follows the active member whose local wall clock is earliest
 * (the westmost zone), ties broken by zone name. Members without a valid
 * profile zone count as UTC.
 */
export async function resolveCoupleDayAnchorAt(
  ctx: ReaderCtx,
  coupleId: string,
  observedAt: string | null | undefined,
): Promise<CoupleDayAnchor> {
  if (!observedAt) {
    return fail("23514", "daily operation timestamp is required");
  }
  const members = await ctx.db
    .query("couple_members")
    .withIndex("by_couple_id_status", (q) => q.eq("couple_id", coupleId).eq("status", "active"))
    .collect();
  if (members.length === 0) {
    return fail("23514", "active couple members are required");
  }
  const observedMs = Date.parse(observedAt);
  const candidates: { timeZone: string; wallMs: number }[] = [];
  for (const member of members) {
    const profile = await ctx.db
      .query("profiles")
      .withIndex("by_user_id", (q) => q.eq("user_id", member.user_id))
      .unique();
    const timeZone = validTimeZoneOrUtc(profile?.time_zone_id);
    candidates.push({ timeZone, wallMs: localWallClockMs(observedMs, timeZone) });
  }
  candidates.sort((a, b) =>
    a.wallMs !== b.wallMs ? a.wallMs - b.wallMs : a.timeZone < b.timeZone ? -1 : a.timeZone > b.timeZone ? 1 : 0,
  );
  const anchor = candidates[0];
  const localDate = localDateOf(observedMs, anchor.timeZone);
  return {
    local_date: localDate,
    anchor_time_zone_id: anchor.timeZone,
    starts_at: startOfLocalDay(localDate, anchor.timeZone),
    ends_at: endOfLocalDay(localDate, anchor.timeZone),
  };
}

/** Port of `internal.resolve_couple_day_anchor`. */
export function resolveCoupleDayAnchor(ctx: ReaderCtx, coupleId: string): Promise<CoupleDayAnchor> {
  return resolveCoupleDayAnchorAt(ctx, coupleId, nowIso());
}

/** The couple's latest day that starts at or before `at`, ended or not. */
function lastDayStartedBy(ctx: ReaderCtx, coupleId: string, at: string): Promise<Doc<"couple_days"> | null> {
  return ctx.db
    .query("couple_days")
    .withIndex("by_couple_id_starts_at", (q) => q.eq("couple_id", coupleId).lte("starts_at", at))
    .order("desc")
    .first();
}

/** The couple day whose window contains `observedAt`, or null. Days never overlap, so only the last to start can. */
export async function findCoupleDayAt(
  ctx: ReaderCtx,
  coupleId: string,
  observedAt: string,
): Promise<Doc<"couple_days"> | null> {
  const day = await lastDayStartedBy(ctx, coupleId, observedAt);
  return day !== null && observedAt < day.ends_at ? day : null;
}

/**
 * The couple day that covers `observedAt`: the stored one, or the one `getOrCreateCoupleDayAt` would
 * store, which has no `id` yet.
 *
 * A day keeps its window when a partner changes time zone, so the anchor's local day can reach into a
 * stored neighbour. The new day then gets only the part the neighbours leave free. After the anchor
 * moves west, that is the rest of a date that already had a day, so two days can share a `local_date`.
 */
export async function coupleDayAt(
  ctx: ReaderCtx,
  coupleId: string,
  observedAt: string,
): Promise<Doc<"couple_days"> | CoupleDayAnchor> {
  const before = await lastDayStartedBy(ctx, coupleId, observedAt);
  if (before !== null && observedAt < before.ends_at) {
    return before;
  }
  const after = await ctx.db
    .query("couple_days")
    .withIndex("by_couple_id_starts_at", (q) => q.eq("couple_id", coupleId).gt("starts_at", observedAt))
    .first();
  const anchor = await resolveCoupleDayAnchorAt(ctx, coupleId, observedAt);
  return {
    ...anchor,
    starts_at: before !== null && before.ends_at > anchor.starts_at ? before.ends_at : anchor.starts_at,
    ends_at: after !== null && after.starts_at < anchor.ends_at ? after.starts_at : anchor.ends_at,
  };
}

/** Port of `internal.get_or_create_couple_day_at`. Returns the couple day id. */
export async function getOrCreateCoupleDayAt(
  ctx: WriterCtx,
  coupleId: string,
  observedAt: string | null | undefined,
): Promise<string> {
  if (!observedAt) {
    return fail("23514", "daily operation timestamp is required");
  }
  const day = await coupleDayAt(ctx, coupleId, observedAt);
  if ("id" in day) {
    return day.id;
  }
  const id = newUuid();
  await ctx.db.insert("couple_days", { id, couple_id: coupleId, ...day, created_at: nowIso() });
  return id;
}

/** Port of `internal.get_or_create_today_couple_day`. */
export function getOrCreateTodayCoupleDay(ctx: WriterCtx, coupleId: string): Promise<string> {
  return getOrCreateCoupleDayAt(ctx, coupleId, nowIso());
}

/** Port of `internal.user_local_date`: the user's local calendar date, or the UTC date without a valid profile zone. */
export async function userLocalDate(
  ctx: ReaderCtx,
  userId: string,
  observedAt: string,
): Promise<string> {
  const profile = await ctx.db
    .query("profiles")
    .withIndex("by_user_id", (q) => q.eq("user_id", userId))
    .unique();
  const timeZone = isValidTimeZone(profile?.time_zone_id) ? profile.time_zone_id : "UTC";
  return localDateOf(observedAt, timeZone);
}

/**
 * Fails unless a relationship start date is on or before the user's local today. Before
 * onboarding saves a time zone, the user's today can be one day past UTC's, so that day passes too.
 */
export async function assertStartedOnNotInFuture(ctx: ReaderCtx, userId: string, startedOn: string): Promise<void> {
  const profile = await ctx.db
    .query("profiles")
    .withIndex("by_user_id", (q) => q.eq("user_id", userId))
    .unique();
  const now = nowIso();
  const latest = isValidTimeZone(profile?.time_zone_id)
    ? localDateOf(now, profile.time_zone_id)
    : addDaysToDate(localDateOf(now, "UTC"), 1);
  if (startedOn > latest) {
    fail("23514", "relationship start date must be today or earlier");
  }
}
