import { v } from "convex/values";
import { query } from "./_generated/server";
import { getCurrentEntitledCoupleId, listActiveMembers } from "./lib/access";
import { assertNoPendingAccountDeletion } from "./lib/accountDeletion";
import { requireUserId } from "./lib/auth";
import type { ReaderCtx } from "./lib/db";
import { refuseEncryption, requireSealed } from "./lib/encryption";
import { fail } from "./lib/errors";
import { mutation } from "./lib/functions";
import { optionalTimestampArg, timestampArg, uuidArg } from "./lib/ids";
import { choiceVersion, nextChoice, requireApproval } from "./lib/locationConsent";
import { isPaused, locationPreference, shownPartnerTimeZone } from "./lib/locationPause";
import { requireSignedFix } from "./lib/locationProtection";
import { appRoom, lastInApp, onlineUserIds, showsPresence } from "./lib/presence";
import { MAX_BUSY_MS } from "./lib/talkStatus";
import {
  clearMemberStatusPart,
  findMemberStatus,
  isOlderThan,
  sharesBattery,
  STATUS_REFRESH_MS,
  weatherFix,
  writeMemberStatus,
} from "./lib/memberStatus";
import {
  enqueueNotificationForUser,
} from "./lib/notifications";
import { findProfile, updateProfile } from "./lib/profiles";
import { consumeRateLimit, rateLimiter } from "./lib/rateLimits";
import { addMs, nowIso } from "./lib/time";

// Phones seal their own battery and talk status. The viewer's phone uses WeatherKit
// only while both people share their location without a pause.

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
    p_level: v.optional(v.number()),
    p_charging: v.optional(v.boolean()),
    p_sealed_battery: v.optional(v.string()),
    p_reported_at: v.string(),
    p_device: v.union(v.literal("phone"), v.literal("pad")),
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const { coupleId } = await coupleAndPartner(ctx, userId);
    const reportedAt = reportedAtArg(args.p_reported_at);
    const metadata = { reported_at: reportedAt, device: args.p_device };
    if (!args.p_sealed_battery || args.p_level !== undefined || args.p_charging !== undefined) return refuseEncryption();
    const proof = await requireSealed(ctx, args.p_sealed_battery, {
      userId, coupleId, object: userId, kind: "member_battery",
      revision: `${Date.parse(reportedAt)}:${args.p_device}`, audience: "s", maxBytes: 64,
    });
    if (proof.size !== 64) return refuseEncryption();
    const reading = { sealed_battery: { ...metadata, value: args.p_sealed_battery } };
    await assertNoPendingAccountDeletion(ctx, userId);
    const profile = await findProfile(ctx, userId);
    if (!sharesBattery(profile)) {
      return { stored: false, shares_battery: false };
    }
    if (profile?.battery_choice_at && reportedAt < profile.battery_choice_at) {
      return { stored: false, shares_battery: true };
    }
    const existing = await findMemberStatus(ctx, coupleId, userId);
    const previous = existing?.sealed_battery;
    if (previous !== undefined && previous.reported_at >= reportedAt) {
      return { stored: false, shares_battery: true };
    }
    if (args.p_device === "pad" && phoneReadingStillCurrent(previous, reportedAt)) {
      return { stored: false, shares_battery: true };
    }
    await consumeRateLimit(ctx, "statusReport", userId);
    await writeMemberStatus(ctx, coupleId, userId, existing, reading);
    return { stored: true, shares_battery: true };
  },
});

/**
 * The app calls it when the person looks at the partner's status. A battery missing or half an hour
 * old wakes the partner's phones with a silent push, and the phone reports it (`battery_wake`), at
 * most once per half hour. It is best effort, because iOS may hold the push back. What arrives reaches
 * the app through `get_partner_status`. While the partner has the app open and the two see each other
 * there, their open app keeps the battery a minute old at most by itself, so no push goes out.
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
    const battery = (await findMemberStatus(ctx, coupleId, partnerId))?.sealed_battery;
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
    return null;
  },
});

/** An uncached consent and freshness check immediately before the viewer asks WeatherKit. */
export const weather_position = mutation({
  args: { p_fix_id: v.string() },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const { coupleId, partnerId } = await coupleAndPartner(ctx, userId);
    const fix = await weatherFix(ctx, coupleId, partnerId, nowIso());
    if (!fix || fix.client_operation_id !== uuidArg(args.p_fix_id)) return null;
    // A device may have been revoked or the couple may have rotated keys after the last upload.
    await requireSignedFix(ctx, fix);
    // Apple gets no lookup for someone who paused. Null would take the weather off the partner's
    // screen at once and show the pause. A refusal leaves what their phone has until it is 3 hours old.
    if (isPaused(await locationPreference(ctx, coupleId, partnerId))) fail("53300", "too many requests: weather");
    return fix;
  },
});

/** Only the caller can read the version needed to approve a new opt-in. */
export const get_battery_choice = query({
  args: {},
  handler: async ctx => {
    const userId = await requireUserId(ctx);
    await getCurrentEntitledCoupleId(ctx, userId);
    const profile = await findProfile(ctx, userId);
    return { choice_at: profile?.battery_choice_at ?? null };
  },
});

/** Turns "Share my battery" on or off. Off deletes the stored battery at once. */
export const set_shares_battery = mutation({
  args: {
    p_shares: v.boolean(),
    p_choice_at: v.optional(v.string()),
    p_expected_choice_at: v.optional(v.union(v.null(), v.string())),
    p_approval: v.optional(v.string()),
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    await assertNoPendingAccountDeletion(ctx, userId);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    const profile = await findProfile(ctx, userId);
    if (!profile || profile.deleted_at !== undefined) {
      return fail("P0002", "active profile was not found");
    }
    if (args.p_shares) {
      if (!args.p_choice_at) return refuseEncryption();
      const choice = reportedAtArg(args.p_choice_at);
      const expected = optionalTimestampArg(args.p_expected_choice_at);
      await requireApproval(ctx, userId, coupleId, args.p_approval, "member_battery_consent", [
        Date.parse(choice), choiceVersion(expected),
      ]);
      if (expected !== profile.battery_choice_at || (expected && choice < expected)) {
        return fail("40001", "battery sharing choice changed");
      }
    } else if (args.p_approval !== undefined) {
      return refuseEncryption();
    }
    await updateProfile(ctx, profile, {
      shares_battery: args.p_shares,
      battery_choice_at: nextChoice(profile.battery_choice_at, nowIso()),
    });
    if (!args.p_shares) await clearMemberStatusPart(ctx, coupleId, userId, "battery");
    return { shares_battery: args.p_shares };
  },
});

/**
 * Shows the caller as busy to their partner, or free again, as a sealed status that carries the time
 * until which alerts stay quiet. By hand it lasts an hour, until 07:00 or until turned off, and a Focus
 * filter sets it while its Focus runs. `p_set_at` is the phone's time of the change: a Focus that ended
 * while the phone was offline sends its change later, and a change older than the stored one changes
 * nothing. Returns the caller's status as stored.
 */
export const set_talk_status = mutation({
  args: {
    // A sealed status carries its end in `p_quiet_through`, so a plain end time is only ever null.
    p_until: v.optional(v.null()),
    p_sealed_talk: v.string(),
    p_quiet_through: v.string(),
    p_expected_set_at: v.optional(v.union(v.null(), v.string())),
    p_set_at: v.string(),
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    await assertNoPendingAccountDeletion(ctx, userId);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    const profile = await findProfile(ctx, userId);
    if (!profile || profile.deleted_at !== undefined) {
      return fail("P0002", "active profile was not found");
    }
    const setAt = reportedAtArg(args.p_set_at);
    if (!args.p_sealed_talk || !args.p_quiet_through) return refuseEncryption();
    const quietThrough = timestampArg(args.p_quiet_through);
    const proof = await requireSealed(ctx, args.p_sealed_talk, {
      userId, coupleId, kind: "member_talk", object: userId, audience: "s", maxBytes: 128,
      revision: `${Date.parse(setAt)}:${Date.parse(quietThrough)}`,
    });
    if (proof.size !== 128) return refuseEncryption();
    if (quietThrough !== "1970-01-01T00:00:00.000Z" && quietThrough !== "9999-12-31T23:59:59.999Z" &&
      (quietThrough <= setAt || quietThrough > addMs(setAt, MAX_BUSY_MS))) {
      return fail("23514", "alert scheduling time is out of range");
    }
    const existing = await findMemberStatus(ctx, coupleId, userId);
    const previous = existing?.sealed_talk;
    if (previous && previous.set_at >= setAt) {
      return { user_id: userId, couple_id: coupleId, sealed_talk: previous };
    }
    // The sender verified whether a manual override was active on this exact version.
    if (optionalTimestampArg(args.p_expected_set_at) !== previous?.set_at) {
      return fail("40001", "status changed while sending");
    }
    const sealed = { value: args.p_sealed_talk, set_at: setAt, quiet_through: quietThrough };
    await writeMemberStatus(ctx, coupleId, userId, existing, { sealed_talk: sealed });
    return { user_id: userId, couple_id: coupleId, sealed_talk: sealed };
  },
});

/** The sending phone checks the last signed manual/Focus change before resolving an offline update. */
export const get_own_talk_status = query({
  args: {},
  handler: async (ctx) => {
    const userId = await requireUserId(ctx);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    const stored = await findMemberStatus(ctx, coupleId, userId);
    return { user_id: userId, couple_id: coupleId, sealed_talk: stored?.sealed_talk ?? null };
  },
});

/**
 * The caller's own "Share my battery", the partner's sealed battery and talk status and the weather
 * position id, with the partner's time zone for their local time while they share their location
 * (`shownPartnerTimeZone`). `talk_status` is always `{ busy: null }`; the status itself is sealed. The partner's `in_app`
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
    const talkStatus = { busy: null };
    const me = {
      user_id: userId, couple_id: coupleId, sealed_talk: (await findMemberStatus(ctx, coupleId, userId))?.sealed_talk ?? null,
    };
    const partnerId = (await listActiveMembers(ctx, coupleId)).find((member) => member.user_id !== userId)?.user_id;
    if (partnerId === undefined) {
      return { ...me, shares_battery: shares, talk_status: talkStatus, partner: null };
    }
    const partnerProfile = await findProfile(ctx, partnerId);
    const stored = await findMemberStatus(ctx, coupleId, partnerId);
    const status = {
      user_id: partnerId,
      battery: null, weather: null,
      sealed_battery: sharesBattery(partnerProfile) ? stored?.sealed_battery ?? null : null,
      sealed_talk: stored?.sealed_talk ?? null,
      weather_fix_id: (await weatherFix(ctx, coupleId, partnerId))?.client_operation_id ?? null,
    };
    const presence =
      showsPresence(own) && showsPresence(partnerProfile)
        ? await lastInApp(ctx, coupleId, partnerId, stored?.left_app_at)
        : { in_app: false, last_in_app_at: null };
    return {
      ...me,
      shares_battery: shares,
      talk_status: talkStatus,
      partner: {
        ...status,
        time_zone_id: await shownPartnerTimeZone(ctx, coupleId, partnerId),
        talk_status: talkStatus,
        ...presence,
      },
    };
  },
});
