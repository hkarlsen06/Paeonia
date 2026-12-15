import { internal } from "../_generated/api";
import type { Doc } from "../_generated/dataModel";
import type { MutationCtx } from "../_generated/server";
import { listActiveMembers } from "./access";
import type { ReaderCtx, WriterCtx } from "./db";
import { withUpdatedAt } from "./db";
import { encryptionRequired } from "./encryption";
import { isSharingUnpaused, locationPreference } from "./locationPause";
import { latestPosition, protectedPosition } from "./locationProtection";
import { hasCoordinates } from "./together";
import { findProfile } from "./profiles";
import { rateLimiter } from "./rateLimits";
import { nowIso } from "./time";

// The battery and weather each person shares with their partner (`memberStatus.ts`), and when they
// last left the app (`appPresence.ts`). One row per person in a couple. The partner reads the
// battery and weather through `partnerStatusFor`, so the app and the widgets apply the same rules.
// Enrolled devices look up weather locally. The old WeatherKit action runs only for legacy accounts.

export type BatteryStatus = NonNullable<Doc<"member_status">["battery"]>;
export type WeatherStatus = NonNullable<Doc<"member_status">["weather"]>;

/** Missing means shared, like `shows_presence`. */
export const sharesBattery = (profile: Doc<"profiles"> | null) => profile?.shares_battery !== false;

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

/**
 * What `userId` sees of the partner right now. The battery shows while the partner shares it. The
 * weather comes from where the partner is, so it shows only while both share their location and
 * neither paused it. A pause or turning sharing off also deletes the person's stored weather.
 */
export async function partnerStatusFor(
  ctx: ReaderCtx,
  coupleId: string,
  userId: string,
  partnerId: string,
): Promise<{ battery: Omit<BatteryStatus, "device"> | null; weather: WeatherStatus | null }> {
  const row = await findMemberStatus(ctx, coupleId, partnerId);
  let battery: Omit<BatteryStatus, "device"> | null = null;
  if (row?.battery !== undefined && sharesBattery(await findProfile(ctx, partnerId))) {
    // Which device read it stays on the server.
    const { device: _device, ...shown } = row.battery;
    battery = shown;
  }
  let weather: WeatherStatus | null = null;
  if (
    row?.weather !== undefined &&
    isSharingUnpaused(await locationPreference(ctx, coupleId, userId)) &&
    isSharingUnpaused(await locationPreference(ctx, coupleId, partnerId))
  ) {
    weather = row.weather;
  }
  return { battery, weather };
}

/** A battery or weather this old is asked for again when someone looks or the person moves. */
export const STATUS_REFRESH_MS = 30 * 60_000;
/** The same while the two have the app open together and see each other there. */
export const TOGETHER_STATUS_REFRESH_MS = 5 * 60_000;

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
 * couple is not active, either person does not share their location or paused it, or the position
 * is too old to say where the person is.
 */
async function allowedWeatherPosition(ctx: ReaderCtx, coupleId: string, userId: string, now?: string) {
  const members = await listActiveMembers(ctx, coupleId);
  const partnerId = members.find((member) => member.user_id !== userId)?.user_id;
  if (partnerId === undefined || !members.some((member) => member.user_id === userId)) return null;
  const own = await locationPreference(ctx, coupleId, userId);
  if (!own || !isSharingUnpaused(own) || !isSharingUnpaused(await locationPreference(ctx, coupleId, partnerId))) {
    return null;
  }
  const position = await latestPosition(ctx, coupleId, userId);
  const maxAge = own.updates_while_closed ? POSITION_MAX_AGE_WHILE_CLOSED_MS : POSITION_MAX_AGE_MS;
  return position && (now === undefined || !isOlderThan(position.captured_at, now, maxAge)) ? position : null;
}

/** Also gate old jobs already queued when a member enrolled, including the result of an in-flight lookup. */
export async function weatherLookupPosition(ctx: ReaderCtx, coupleId: string, userId: string, now: string) {
  if (await encryptionRequired(ctx, userId)) return null;
  const position = await allowedWeatherPosition(ctx, coupleId, userId, now);
  return position && !position.sealed_fix && hasCoordinates(position) ? position : null;
}

/** The subscription only carries an opaque change ID. Recheck age and both permissions before a lookup. */
export async function weatherFix(ctx: ReaderCtx, coupleId: string, partnerId: string, now?: string) {
  return protectedPosition(await allowedWeatherPosition(ctx, coupleId, partnerId, now));
}

/**
 * Looks up `userId`'s weather again when the stored one is missing or `maxAgeMs` old and someone
 * may see it. One lookup per person per five minutes, which also covers a lookup still running or one
 * that failed, and the server's share of Apple's quota (`weatherKitApi`).
 */
export async function requestWeatherLookup(
  ctx: MutationCtx,
  coupleId: string,
  userId: string,
  maxAgeMs = STATUS_REFRESH_MS,
): Promise<void> {
  const now = nowIso();
  const stored = (await findMemberStatus(ctx, coupleId, userId))?.weather;
  if (!isOlderThan(stored?.reported_at, now, maxAgeMs)) return;
  if (!(await weatherLookupPosition(ctx, coupleId, userId, now))) return;
  // A full server bucket must not cost the person their half hour.
  if (!(await rateLimiter.check(ctx, "weatherKitApi")).ok) return;
  if (!(await rateLimiter.limit(ctx, "weatherLookup", { key: userId })).ok) return;
  if (!(await rateLimiter.limit(ctx, "weatherKitApi")).ok) return;
  await ctx.scheduler.runAfter(0, internal.memberStatusWeather.look_up_weather, { couple_id: coupleId, user_id: userId });
}

/**
 * Whether the partner would see a new battery report as a change: charging started or stopped, or
 * the level moved into another ten. The widgets show the level rounded, so smaller moves wait for
 * the next push.
 */
export function batteryChangeIsVisible(before: BatteryStatus | undefined, after: BatteryStatus): boolean {
  return (
    before === undefined ||
    before.charging !== after.charging ||
    Math.floor(before.level / 10) !== Math.floor(after.level / 10)
  );
}

/** Whether the partner would see new weather as a change: another symbol, or a degree or more. */
export function weatherChangeIsVisible(before: WeatherStatus | undefined, after: WeatherStatus): boolean {
  return (
    before === undefined ||
    before.symbol !== after.symbol ||
    Math.abs(before.temperature_c - after.temperature_c) >= 1
  );
}

/** Stores the person's battery, weather or time they left the app over what was there. */
export async function writeMemberStatus(
  ctx: WriterCtx,
  coupleId: string,
  userId: string,
  existing: Doc<"member_status"> | null,
  patch: { battery: BatteryStatus } | { weather: WeatherStatus } | { left_app_at: string }
    | { sealed_battery: NonNullable<Doc<"member_status">["sealed_battery"]>; battery: undefined; weather: undefined }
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
  part: "battery" | "weather" | "left_app_at",
): Promise<boolean> {
  const row = await findMemberStatus(ctx, coupleId, userId);
  if (!row || (row[part] === undefined && !(part === "battery" && row.sealed_battery !== undefined))) return false;
  const patch = part === "battery" ? { battery: undefined, sealed_battery: undefined } : { [part]: undefined };
  const fields = ["battery", "sealed_battery", "weather", "left_app_at", "sealed_talk"] as const;
  if (fields.some(name => !(name in patch) && row[name] !== undefined)) {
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
