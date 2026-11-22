import type { Doc } from "../_generated/dataModel";
import type { ReaderCtx } from "./db";
import { knownMemberTimeZone } from "./streakDeadlines";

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

export async function shownPartnerTimeZone(ctx: ReaderCtx, coupleId: string, partnerId: string): Promise<string | null> {
  return isSharingUnpaused(await locationPreference(ctx, coupleId, partnerId)) ? await knownMemberTimeZone(ctx, partnerId) : null;
}
