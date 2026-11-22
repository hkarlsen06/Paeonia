import { v } from "convex/values";
import { internal } from "./_generated/api";
import { internalMutation, query } from "./_generated/server";
import { getCurrentEntitledCoupleId, listActiveMembers } from "./lib/access";
import { assertNoPendingAccountDeletion } from "./lib/accountDeletion";
import { requireUserId } from "./lib/auth";
import type { ReaderCtx } from "./lib/db";
import { fail } from "./lib/errors";
import { mutation } from "./lib/functions";
import { timestampArg } from "./lib/ids";
import { isSharingUnpaused, shownPartnerTimeZone } from "./lib/locationPause";
import { MAX_BUSY_MS, talkStatusView } from "./lib/talkStatus";
import {
  batteryChangeIsVisible,
  clearMemberStatusPart,
  findMemberStatus,
  partnerStatusFor,
  sharesBattery,
  weatherChangeIsVisible,
  writeMemberStatus,
} from "./lib/memberStatus";
import {
  enqueueLockScreenRefreshForPartner,
  LOCK_SCREEN_REFRESH_DELAY_SECONDS,
  LOCK_SCREEN_STATUS_DELAY_SECONDS,
} from "./lib/notifications";
import { findProfile, updateProfile } from "./lib/profiles";
import { consumeRateLimit } from "./lib/rateLimits";
import { addMs, nowIso } from "./lib/time";

// Each phone shares its battery and the weather where it is with the partner. The battery is on
// until the person turns it off. The weather comes only while the person shares their location and
// has not paused it, and it carries no place. A report older than the stored one changes nothing.

/** The caller's entitled couple and their active partner, or a refusal. */
async function coupleAndPartner(ctx: ReaderCtx, userId: string) {
  const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
  const partnerId = (await listActiveMembers(ctx, coupleId)).find((member) => member.user_id !== userId)?.user_id;
  if (partnerId === undefined) {
    return fail("42501", "an active partner is required");
  }
  return { coupleId, partnerId };
}

/** A phone's time for its reading. A phone clock a few minutes ahead still counts. */
function reportedAtArg(value: string): string {
  const reportedAt = timestampArg(value);
  if (reportedAt > addMs(nowIso(), 5 * 60_000)) {
    fail("23514", "status report time is out of range");
  }
  return reportedAt;
}

/**
 * A person's battery means their phone. Someone with an iPhone and an iPad reports from both, so an
 * iPad's reading is kept only once the phone's is as old as the app stops showing (12 hours).
 */
const PHONE_BATTERY_WINS_MS = 12 * 60 * 60 * 1000;

function phoneReadingStillCurrent(battery: { device: "phone" | "pad"; reported_at: string } | undefined, now: string) {
  return battery?.device === "phone" && Date.parse(now) - Date.parse(battery.reported_at) < PHONE_BATTERY_WINS_MS;
}

/**
 * The phone's battery level in whole percent and whether it is charging. Stores nothing while the
 * caller keeps their battery to themselves. Returns whether it was stored.
 */
export const report_battery = mutation({
  args: {
    p_level: v.number(),
    p_charging: v.boolean(),
    p_reported_at: v.string(),
    p_device: v.union(v.literal("phone"), v.literal("pad")),
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const { coupleId } = await coupleAndPartner(ctx, userId);
    if (!Number.isInteger(args.p_level) || args.p_level < 0 || args.p_level > 100) {
      fail("23514", "battery level is out of range");
    }
    const reportedAt = reportedAtArg(args.p_reported_at);
    await assertNoPendingAccountDeletion(ctx, userId);
    if (!sharesBattery(await findProfile(ctx, userId))) {
      return { stored: false };
    }
    const existing = await findMemberStatus(ctx, coupleId, userId);
    if (existing?.battery !== undefined && existing.battery.reported_at >= reportedAt) {
      return { stored: false };
    }
    if (args.p_device === "pad" && phoneReadingStillCurrent(existing?.battery, reportedAt)) {
      return { stored: false };
    }
    await consumeRateLimit(ctx, "statusReport", userId);
    const battery = { level: args.p_level, charging: args.p_charging, reported_at: reportedAt, device: args.p_device };
    await writeMemberStatus(ctx, coupleId, userId, existing, { battery });
    if (batteryChangeIsVisible(existing?.battery, battery)) {
      await enqueueLockScreenRefreshForPartner(ctx, {
        couple_id: coupleId,
        actor_user_id: userId,
        delay_seconds: LOCK_SCREEN_STATUS_DELAY_SECONDS,
        lane: "status",
      });
    }
    return { stored: true };
  },
});

/**
 * The current weather where the phone is, as WeatherKit gave it: the temperature, the condition and
 * its symbol. No place comes with it. Refused, storing nothing, while the caller's location sharing
 * is off or paused. Returns whether it was stored.
 */
export const report_weather = mutation({
  args: {
    p_temperature_c: v.number(),
    p_condition: v.string(),
    p_symbol: v.string(),
    p_is_daylight: v.boolean(),
    p_reported_at: v.string(),
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const { coupleId, partnerId } = await coupleAndPartner(ctx, userId);
    if (
      !Number.isFinite(args.p_temperature_c) ||
      args.p_temperature_c < -90 ||
      args.p_temperature_c > 60 ||
      !/^[A-Za-z]{1,40}$/.test(args.p_condition) ||
      !/^[a-z0-9.]{1,64}$/.test(args.p_symbol)
    ) {
      fail("23514", "weather report is out of range");
    }
    const reportedAt = reportedAtArg(args.p_reported_at);
    await assertNoPendingAccountDeletion(ctx, userId);

    const preferenceOf = (id: string) =>
      ctx.db
        .query("location_sharing_preferences")
        .withIndex("by_couple_id_user_id", (q) => q.eq("couple_id", coupleId).eq("user_id", id))
        .unique();
    const preference = await preferenceOf(userId);
    // A pause whose time has passed counts as over, as it does for a location update.
    if (!preference?.is_enabled || (preference.paused_until !== undefined && preference.paused_until > nowIso())) {
      return { stored: false };
    }
    const existing = await findMemberStatus(ctx, coupleId, userId);
    if (existing?.weather !== undefined && existing.weather.reported_at >= reportedAt) {
      return { stored: false };
    }
    await consumeRateLimit(ctx, "statusReport", userId);
    const weather = {
      temperature_c: Math.round(args.p_temperature_c * 10) / 10,
      condition: args.p_condition,
      symbol: args.p_symbol,
      is_daylight: args.p_is_daylight,
      reported_at: reportedAt,
    };
    await writeMemberStatus(ctx, coupleId, userId, existing, { weather });
    // The partner sees the weather only while they share too.
    if (weatherChangeIsVisible(existing?.weather, weather) && isSharingUnpaused(await preferenceOf(partnerId))) {
      await enqueueLockScreenRefreshForPartner(ctx, {
        couple_id: coupleId,
        actor_user_id: userId,
        delay_seconds: LOCK_SCREEN_STATUS_DELAY_SECONDS,
        lane: "status",
      });
    }
    return { stored: true };
  },
});

/** Turns "Share my battery" on or off. Off deletes the stored battery at once. */
export const set_shares_battery = mutation({
  args: { p_shares: v.boolean() },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    await assertNoPendingAccountDeletion(ctx, userId);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    const profile = await findProfile(ctx, userId);
    if (!profile || profile.deleted_at !== undefined) {
      return fail("P0002", "active profile was not found");
    }
    if (sharesBattery(profile) !== args.p_shares) {
      await updateProfile(ctx, profile, { shares_battery: args.p_shares });
    }
    if (!args.p_shares && (await clearMemberStatusPart(ctx, coupleId, userId, "battery"))) {
      await enqueueLockScreenRefreshForPartner(ctx, {
        couple_id: coupleId,
        actor_user_id: userId,
        delay_seconds: LOCK_SCREEN_REFRESH_DELAY_SECONDS,
      });
    }
    return { shares_battery: args.p_shares };
  },
});

/**
 * Shows the caller as busy to their partner, or free again. By hand it lasts an hour, until 07:00 or
 * until turned off (no `p_until`), and a Focus filter sets it while its Focus runs. `p_set_at` is
 * the phone's time of the change: a Focus that ended while the phone was offline sends its change
 * later, and a change older than the stored one changes nothing. A busy time ends by itself at
 * `p_until` (`expire_talk_status`). Returns the caller's status as stored.
 */
export const set_talk_status = mutation({
  args: {
    p_busy: v.boolean(),
    p_until: v.optional(v.union(v.null(), v.string())),
    p_source: v.union(v.literal("manual"), v.literal("focus")),
    p_set_at: v.string(),
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    await assertNoPendingAccountDeletion(ctx, userId);
    await getCurrentEntitledCoupleId(ctx, userId);
    const profile = await findProfile(ctx, userId);
    if (!profile || profile.deleted_at !== undefined) {
      return fail("P0002", "active profile was not found");
    }
    const setAt = reportedAtArg(args.p_set_at);
    if (profile.talk_status !== undefined && profile.talk_status.set_at > setAt) {
      return talkStatusView(profile.talk_status);
    }
    const until = args.p_until == null ? undefined : timestampArg(args.p_until);
    if (args.p_busy && until !== undefined && (until <= nowIso() || until > addMs(nowIso(), MAX_BUSY_MS))) {
      return fail("23514", "busy time is out of range");
    }
    // Free keeps `set_at`, so a busy change made earlier but sent later cannot replace it.
    const status = { busy: args.p_busy, busy_until: args.p_busy ? until : undefined, source: args.p_source, set_at: setAt };
    await updateProfile(ctx, profile, { talk_status: status });
    if (status.busy_until !== undefined) {
      await ctx.scheduler.runAt(Date.parse(status.busy_until), internal.memberStatus.expire_talk_status, {
        user_id: userId,
        set_at: setAt,
      });
    }
    return talkStatusView(status);
  },
});

/**
 * Ends a busy time at its `busy_until`, unless the person changed their status since. It keeps
 * `set_at`, so a change older than the busy time still changes nothing.
 */
export const expire_talk_status = internalMutation({
  args: { user_id: v.string(), set_at: v.string() },
  handler: async (ctx, args) => {
    const profile = await findProfile(ctx, args.user_id);
    const status = profile?.talk_status;
    if (profile && status?.busy && status.set_at === args.set_at) {
      await updateProfile(ctx, profile, { talk_status: { ...status, busy: false, busy_until: undefined } });
    }
    return null;
  },
});

/**
 * The caller's own "Share my battery", and the partner's battery and weather as `partnerStatusFor`
 * allows, with the partner's time zone for their local time while they share their location
 * (`shownPartnerTimeZone`), and both people's free or busy (`talk_status`). `partner` is null
 * without an active partner. It reads no clock. The app judges how old a reading is from its
 * `reported_at`.
 */
export const get_partner_status = query({
  args: {},
  handler: async (ctx) => {
    const userId = await requireUserId(ctx);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    const own = await findProfile(ctx, userId);
    const shares = sharesBattery(own);
    const talkStatus = talkStatusView(own?.talk_status);
    const partnerId = (await listActiveMembers(ctx, coupleId)).find((member) => member.user_id !== userId)?.user_id;
    if (partnerId === undefined) {
      return { shares_battery: shares, talk_status: talkStatus, partner: null };
    }
    const status = await partnerStatusFor(ctx, coupleId, userId, partnerId);
    return {
      shares_battery: shares,
      talk_status: talkStatus,
      partner: {
        ...status,
        time_zone_id: await shownPartnerTimeZone(ctx, coupleId, partnerId),
        talk_status: talkStatusView((await findProfile(ctx, partnerId))?.talk_status),
      },
    };
  },
});
