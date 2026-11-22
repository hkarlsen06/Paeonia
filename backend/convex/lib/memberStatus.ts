import type { Doc } from "../_generated/dataModel";
import type { ReaderCtx, WriterCtx } from "./db";
import { withUpdatedAt } from "./db";
import { isSharingUnpaused } from "./locationPause";
import { findProfile } from "./profiles";

// The battery and weather each person shares with their partner (`memberStatus.ts`). One row per
// person in a couple. The partner reads it through `partnerStatusFor`, so the app and the widgets
// apply the same rules.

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

async function locationPreference(ctx: ReaderCtx, coupleId: string, userId: string) {
  return await ctx.db
    .query("location_sharing_preferences")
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

/** Stores the person's battery or weather over what was there. */
export async function writeMemberStatus(
  ctx: WriterCtx,
  coupleId: string,
  userId: string,
  existing: Doc<"member_status"> | null,
  patch: { battery: BatteryStatus } | { weather: WeatherStatus },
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
  part: "battery" | "weather",
): Promise<boolean> {
  const row = await findMemberStatus(ctx, coupleId, userId);
  if (row?.[part] === undefined) return false;
  const other = part === "battery" ? row.weather : row.battery;
  if (other === undefined) {
    await ctx.db.delete(row._id);
  } else {
    await ctx.db.patch(row._id, withUpdatedAt(part === "battery" ? { battery: undefined } : { weather: undefined }));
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
