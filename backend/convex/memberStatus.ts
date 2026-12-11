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
import { shownPartnerTimeZone } from "./lib/locationPause";
import { appRoom, lastInApp, onlineUserIds, showsPresence } from "./lib/presence";
import { MAX_BUSY_MS, talkStatusView } from "./lib/talkStatus";
import {
  batteryChangeIsVisible,
  clearMemberStatusPart,
  findMemberStatus,
  isOlderThan,
  partnerStatusFor,
  requestWeatherLookup,
  sharesBattery,
  STATUS_REFRESH_MS,
  TOGETHER_STATUS_REFRESH_MS,
  writeMemberStatus,
} from "./lib/memberStatus";
import {
  enqueueLockScreenRefreshForPartner,
  enqueueNotificationForUser,
  LOCK_SCREEN_REFRESH_DELAY_SECONDS,
  LOCK_SCREEN_STATUS_DELAY_SECONDS,
} from "./lib/notifications";
import { findProfile, updateProfile } from "./lib/profiles";
import { consumeRateLimit, rateLimiter } from "./lib/rateLimits";
import { addMs, nowIso } from "./lib/time";

// Each phone shares its battery and the weather where it is with the partner. The battery is on
// until the person turns it off, and a report older than the stored one changes nothing. The server
// looks the weather up at the person's last shared position (`memberStatusWeather.ts`), only while
// both share their location and neither paused it, and it carries no place.

/** A battery wake still worth delivering this long after it was asked for. */
const BATTERY_WAKE_TTL_MS = 10 * 60_000;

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
 * caller keeps their battery to themselves. Returns whether it was stored, and `shares_battery`, so a
 * phone that keeps it to itself stops waking to send it.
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
      return { stored: false, shares_battery: false };
    }
    const existing = await findMemberStatus(ctx, coupleId, userId);
    if (existing?.battery !== undefined && existing.battery.reported_at >= reportedAt) {
      return { stored: false, shares_battery: true };
    }
    if (args.p_device === "pad" && phoneReadingStillCurrent(existing?.battery, reportedAt)) {
      return { stored: false, shares_battery: true };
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
    return { stored: true, shares_battery: true };
  },
});

/**
 * The app calls it when the person looks at the partner's status. A battery missing or half an hour
 * old wakes the partner's phones with a silent push, and the phone reports it (`battery_wake`), at
 * most once per half hour. Weather that old is looked up again (`requestWeatherLookup`). Both are best
 * effort, because iOS may hold the push back. What arrives reaches the app through `get_partner_status`.
 * While the partner has the app open and the two see each other there, their open app keeps the
 * battery a minute old at most by itself, so no push goes out, and weather five minutes old is looked up.
 */
export const refresh_partner_status = mutation({
  args: {},
  handler: async (ctx) => {
    const userId = await requireUserId(ctx);
    const { coupleId, partnerId } = await coupleAndPartner(ctx, userId);
    const now = nowIso();
    // Only someone who shows their presence is in the app room.
    const together =
      showsPresence(await findProfile(ctx, userId)) &&
      (await onlineUserIds(ctx, appRoom(coupleId))).includes(partnerId);
    const battery = (await findMemberStatus(ctx, coupleId, partnerId))?.battery;
    if (
      !together &&
      sharesBattery(await findProfile(ctx, partnerId)) &&
      isOlderThan(battery?.reported_at, now, STATUS_REFRESH_MS) &&
      (await rateLimiter.limit(ctx, "batteryWake", { key: partnerId })).ok
    ) {
      await enqueueNotificationForUser(ctx, {
        recipient_user_id: partnerId,
        kind: "battery_wake",
        // Nobody is looking any more once it is this late, so a delayed send drops it (and APNs uses expiration 0).
        payload: { type: "battery_wake", couple_id: coupleId, expires_at: addMs(now, BATTERY_WAKE_TTL_MS) },
        dedupe_key: `battery_wake:${coupleId}:${partnerId}:${now}`,
        apns_push_type: "background",
        apns_collapse_id: `battery-wake:${coupleId}`,
      });
    }
    await requestWeatherLookup(ctx, coupleId, partnerId, together ? TOGETHER_STATUS_REFRESH_MS : STATUS_REFRESH_MS);
    return null;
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
 * later, and a change older than the stored one changes nothing. While a busy the person set by hand
 * lasts, a Focus changes nothing, so a Focus that ends never clears it. A busy time ends by itself at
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
    const stored = profile.talk_status;
    if (stored !== undefined && stored.set_at > setAt) return talkStatusView(stored);
    const manualBusy = stored?.busy === true && stored.source === "manual" &&
      (stored.busy_until === undefined || stored.busy_until > nowIso());
    if (args.p_source === "focus" && manualBusy) return talkStatusView(stored);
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
 * (`shownPartnerTimeZone`), and both people's free or busy (`talk_status`). The partner's `in_app`
 * and `last_in_app_at` (`lastInApp`) follow "Show when I'm here": while either person has it off,
 * they are false and null. `partner` is null without an active partner. It reads no clock. The app
 * judges how old a reading is from its `reported_at`.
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
    const partnerProfile = await findProfile(ctx, partnerId);
    const presence =
      showsPresence(own) && showsPresence(partnerProfile)
        ? await lastInApp(ctx, coupleId, partnerId, (await findMemberStatus(ctx, coupleId, partnerId))?.left_app_at)
        : { in_app: false, last_in_app_at: null };
    return {
      shares_battery: shares,
      talk_status: talkStatus,
      partner: {
        ...status,
        time_zone_id: await shownPartnerTimeZone(ctx, coupleId, partnerId),
        talk_status: talkStatusView(partnerProfile?.talk_status),
        ...presence,
      },
    };
  },
});
