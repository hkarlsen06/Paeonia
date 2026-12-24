import type { Doc } from "../_generated/dataModel";
import type { ReaderCtx } from "./db";
import { knownMemberTimeZone, resolveMemberStreakTimeZone } from "./streakDeadlines";

export const MAX_LOCATION_PAUSE_MS = 48 * 3_600_000;

export function isSharingUnpaused(preference: Doc<"location_sharing_preferences"> | null | undefined): boolean {
  return preference?.is_enabled === true && preference.paused_until === undefined;
}

export function isPaused(preference: Doc<"location_sharing_preferences"> | null | undefined): boolean {
  return preference?.is_enabled === true && preference.paused_until !== undefined;
}

export function sharesLocationAsPartnerSees(preference: Doc<"location_sharing_preferences"> | null | undefined): boolean {
  return preference?.is_enabled === true;
}

export async function locationPreference(ctx: ReaderCtx, coupleId: string, userId: string) {
  return await ctx.db
    .query("location_sharing_preferences")
    .withIndex("by_couple_id_user_id", (q) => q.eq("couple_id", coupleId).eq("user_id", userId))
    .unique();
}

/**
 * The zone to keep on the preference while it is paused: the one the partner saw when the pause
 * began, also when the person makes the pause longer. Undefined without a pause.
 */
export async function timeZoneDuringPause(
  ctx: ReaderCtx, userId: string, existing: Doc<"location_sharing_preferences"> | null, pausedUntil: string | undefined,
): Promise<string | undefined> {
  if (pausedUntil === undefined) return undefined;
  if (isPaused(existing)) return existing?.paused_time_zone_id;
  return (await knownMemberTimeZone(ctx, userId)) ?? undefined;
}

/**
 * The partner's zone as the other person may see it, null while the partner does not share their
 * location. A pause keeps the zone from before it, as a phone without signal does, so the clock
 * neither disappears nor follows the partner to a new place. A pause older than
 * `paused_time_zone_id` hides the zone until it ends.
 */
export async function shownPartnerTimeZone(ctx: ReaderCtx, coupleId: string, partnerId: string): Promise<string | null> {
  const preference = await locationPreference(ctx, coupleId, partnerId);
  if (!sharesLocationAsPartnerSees(preference)) return null;
  return isPaused(preference) ? preference?.paused_time_zone_id ?? null : await knownMemberTimeZone(ctx, partnerId);
}

/**
 * The clock a morning letter to `recipientId` follows. Its author sees the time, so a pause keeps
 * the zone from before it here too.
 */
export async function morningLetterTimeZone(ctx: ReaderCtx, coupleId: string, recipientId: string): Promise<string> {
  const preference = await locationPreference(ctx, coupleId, recipientId);
  return (isPaused(preference) ? preference?.paused_time_zone_id : undefined) ?? await resolveMemberStreakTimeZone(ctx, recipientId);
}
