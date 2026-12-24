import type { Doc } from "../_generated/dataModel";
import { listActiveMembers } from "./access";
import type { ReaderCtx, WriterCtx } from "./db";
import { withUpdatedAt } from "./db";
import { isPaused, isSharingUnpaused, locationPreference, sharesLocationAsPartnerSees } from "./locationPause";
import { latestPosition, protectedPosition } from "./locationProtection";

// The battery and weather each person shares with their partner (`memberStatus.ts`), and when they
// last left the app (`appPresence.ts`). One row per person in a couple. The partner reads the
// sealed battery and the weather position (`weatherFix`). Phones look up weather locally.

/** Only a stored yes shares the battery. A missing choice stays private, as the first key epoch sets it (`lib/locationEpoch.ts`). */
export const sharesBattery = (profile: Doc<"profiles"> | null) => profile?.shares_battery === true;

export async function findMemberStatus(
  ctx: ReaderCtx,
  coupleId: string,
  userId: string,
): Promise<Doc<"member_status"> | null> {
  return await ctx.db
    .query("member_status")
    .withIndex("by_couple_id_user_id", (q) => q.eq("couple_id", coupleId).eq("user_id", userId))
    .unique();
}

/** A battery this old is asked for again when someone looks. */
export const STATUS_REFRESH_MS = 30 * 60_000;

/**
 * How old a position may be for the weather there to stand for where the person is. A phone that
 * sends moves while Paeonia is closed would have sent a new one after moving, so its position holds
 * longer.
 */
const POSITION_MAX_AGE_MS = 3 * 3_600_000;
const POSITION_MAX_AGE_WHILE_CLOSED_MS = 24 * 3_600_000;

export function isOlderThan(reportedAt: string | undefined, now: string, ageMs: number): boolean {
  return reportedAt === undefined || Date.parse(now) - Date.parse(reportedAt) >= ageMs;
}

/**
 * The position to look up `userId`'s weather at, or null when nobody may see weather from it: the
 * couple is not active, either person does not share their location, the viewer paused it, or the
 * position is too old to say where the person is. A pause of `userId`'s own keeps the position here,
 * so the partner's phone keeps the weather it has, and `weather_position` refuses a new lookup. A
 * pause older than `paused_time_zone_id` hides the weather with the clock until it ends.
 */
async function allowedWeatherPosition(ctx: ReaderCtx, coupleId: string, userId: string, now?: string) {
  const members = await listActiveMembers(ctx, coupleId);
  const partnerId = members.find((member) => member.user_id !== userId)?.user_id;
  if (partnerId === undefined || !members.some((member) => member.user_id === userId)) return null;
  const own = await locationPreference(ctx, coupleId, userId);
  if (!own || !sharesLocationAsPartnerSees(own) || !isSharingUnpaused(await locationPreference(ctx, coupleId, partnerId))) {
    return null;
  }
  if (isPaused(own) && own.paused_time_zone_id === undefined) return null;
  const position = await latestPosition(ctx, coupleId, userId);
  const maxAge = own.updates_while_closed ? POSITION_MAX_AGE_WHILE_CLOSED_MS : POSITION_MAX_AGE_MS;
  return position && (now === undefined || !isOlderThan(position.captured_at, now, maxAge)) ? position : null;
}

/** The subscription only carries an opaque change ID. Recheck age and both permissions before a lookup. */
export async function weatherFix(ctx: ReaderCtx, coupleId: string, partnerId: string, now?: string) {
  return protectedPosition(await allowedWeatherPosition(ctx, coupleId, partnerId, now));
}

/** Stores the person's sealed battery or talk status, or the time they left the app, over what was there. */
export async function writeMemberStatus(
  ctx: WriterCtx,
  coupleId: string,
  userId: string,
  existing: Doc<"member_status"> | null,
  patch: { left_app_at: string }
    | { sealed_battery: NonNullable<Doc<"member_status">["sealed_battery"]> }
    | { sealed_talk: NonNullable<Doc<"member_status">["sealed_talk"]> },
): Promise<void> {
  if (existing) {
    await ctx.db.patch(existing._id, withUpdatedAt(patch));
  } else {
    await ctx.db.insert("member_status", withUpdatedAt({ couple_id: coupleId, user_id: userId, ...patch }));
  }
}

/**
 * Deletes one part of the person's row, and the row once nothing is left in it. Returns whether
 * there was something to delete.
 */
export async function clearMemberStatusPart(
  ctx: WriterCtx,
  coupleId: string,
  userId: string,
  part: "battery" | "left_app_at",
): Promise<boolean> {
  const row = await findMemberStatus(ctx, coupleId, userId);
  const field = part === "battery" ? "sealed_battery" : part;
  if (!row || row[field] === undefined) return false;
  const patch = { [field]: undefined };
  const fields = ["sealed_battery", "left_app_at", "sealed_talk"] as const;
  if (fields.some(name => name !== field && row[name] !== undefined)) {
    await ctx.db.patch(row._id, withUpdatedAt(patch));
  } else {
    await ctx.db.delete(row._id);
  }
  return true;
}

/** Deletes both people's rows. Call when the couple stops being active. Returns the rows deleted. */
export async function deleteMemberStatusForCouple(ctx: WriterCtx, coupleId: string): Promise<number> {
  const rows = await ctx.db
    .query("member_status")
    .withIndex("by_couple_id_user_id", (q) => q.eq("couple_id", coupleId))
    .collect();
  for (const row of rows) await ctx.db.delete(row._id);
  return rows.length;
}

/** Deletes every row of the person, in any couple. Account deletion calls it. */
export async function deleteMemberStatusForUser(ctx: WriterCtx, userId: string): Promise<void> {
  const rows = await ctx.db
    .query("member_status")
    .withIndex("by_user_id", (q) => q.eq("user_id", userId))
    .collect();
  for (const row of rows) await ctx.db.delete(row._id);
}
