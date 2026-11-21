import type { Doc } from "../_generated/dataModel";
import type { ReaderCtx } from "./db";
import { knownMemberTimeZone } from "./streakDeadlines";

/**
 * The longest pause a phone can ask for. The app offers at most "until morning", so this only
 * stops a broken or hostile client from hiding someone's location for months.
 */
export const MAX_LOCATION_PAUSE_MS = 48 * 3_600_000;

/**
 * Whether the person shares at all right now: sharing is on and not paused. This reads the stored
 * pause and not the clock. The `resume_paused_location_sharing` cron clears a pause when its time
 * passes, so queries that call this re-run then. A mutation that must act on the exact moment
 * compares `paused_until` with `nowIso()` itself.
 */
export function isSharingNow(preference: Doc<"location_sharing_preferences"> | null | undefined): boolean {
  return preference?.is_enabled === true && preference.paused_until === undefined;
}

/**
 * Whether the person has sharing on and paused. Like `isSharingNow`, this reads the stored pause and
 * not the clock.
 */
export function isPaused(preference: Doc<"location_sharing_preferences"> | null | undefined): boolean {
  return preference?.is_enabled === true && preference.paused_until !== undefined;
}

/**
 * Whether the person shares as their partner sees it: sharing is on, paused or not. The partner
 * is never told of a pause (`get_partner_location_visibility`), so anything the partner can see
 * reads this and not `isSharingNow`.
 */
export function sharesLocation(preference: Doc<"location_sharing_preferences"> | null | undefined): boolean {
  return preference?.is_enabled === true;
}

/** The location sharing choice of `userId` in the couple, or null when they never set one up. */
export async function locationPreference(ctx: ReaderCtx, coupleId: string, userId: string) {
  return await ctx.db
    .query("location_sharing_preferences")
    .withIndex("by_couple_id_user_id", (q) => q.eq("couple_id", coupleId).eq("user_id", userId))
    .unique();
}

/**
 * The partner's time zone as the call screen and the "Their time" widget show it, or null when it is
 * not really known. Also null while the partner does not share their location (off or paused), since
 * a time zone says roughly where they are.
 */
export async function shownPartnerTimeZone(ctx: ReaderCtx, coupleId: string, partnerId: string): Promise<string | null> {
  return isSharingNow(await locationPreference(ctx, coupleId, partnerId)) ? await knownMemberTimeZone(ctx, partnerId) : null;
}
