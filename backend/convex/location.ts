import { v } from "convex/values";
import { internalMutation, query } from "./_generated/server";
import { mutation } from "./lib/functions";
import type { Doc } from "./_generated/dataModel";
import { deliverMeetingLetters } from "./letters";
import { canAccessCoupleContent, findCurrentCouple, getCurrentEntitledCoupleId, isActiveCoupleMember } from "./lib/access";
import { consumeRateLimit } from "./lib/rateLimits";
import { assertNoPendingAccountDeletion } from "./lib/accountDeletion";
import { requireUserId } from "./lib/auth";
import { runClientOperation } from "./lib/clientOperations";
import { getByUuid, withUpdatedAt } from "./lib/db";
import { fail } from "./lib/errors";
import { encryptionRequired, refuseEncryption } from "./lib/encryption";
import {
  latestPosition, meetingPositions, partnerForPendingMeeting, protectedPosition, requireSignedFix, verifyMeeting,
} from "./lib/locationProtection";
import { optionalTimestampArg, timestampArg, uuidArg } from "./lib/ids";
import {
  choiceMetadata, choiceVersion, isPriorGrant, nextChoice, preferenceRow, requireApproval,
} from "./lib/locationConsent";
import { isSharingUnpaused, locationPreference, MAX_LOCATION_PAUSE_MS, sharesLocationAsPartnerSees } from "./lib/locationPause";
import { clearMemberStatusPart, requestWeatherLookup } from "./lib/memberStatus";
import {
  enqueueLockScreenRefreshForPartner,
  enqueueLockScreenRefreshForUser,
  enqueueNotificationForUser,
  enqueuePartnerNotification,
  LOCK_SCREEN_LOCATION_DELAY_SECONDS,
  LOCK_SCREEN_REFRESH_DELAY_SECONDS,
} from "./lib/notifications";
import { addMs, nowIso } from "./lib/time";
import { noteLocationFix } from "./lib/together";
import { locationPermission } from "./lib/validators";
import type { WriterCtx } from "./lib/db";

const nullable = <T extends ReturnType<typeof v.string> | ReturnType<typeof v.number> | ReturnType<typeof v.boolean>>(
  validator: T,
) => v.optional(v.union(v.null(), validator));

const LOCATION_SOURCES = ["foreground_open", "manual_refresh", "settings_toggle", "background"] as const;
type LocationSource = (typeof LOCATION_SOURCES)[number];

/** `lower(btrim(coalesce(p_source, default)))`, validated against the check constraint list. */
function resolveSource(source: string | null | undefined, fallback: LocationSource): LocationSource {
  const resolved = (source ?? fallback).trim().toLowerCase();
  if (!(LOCATION_SOURCES as readonly string[]).includes(resolved)) {
    fail("23514", "location source is not supported");
  }
  return resolved as LocationSource;
}

/** Rounds to a numeric(p, scale) column the way Postgres does (half away from zero). */
function roundTo(value: number, scale: number): number {
  const factor = 10 ** scale;
  return (Math.sign(value) * Math.round(Math.abs(value) * factor)) / factor;
}

function locationRow(
  row: Doc<"latest_partner_locations">,
  partner?: ReturnType<typeof protectedPosition>,
) {
  return {
    couple_id: row.couple_id,
    user_id: row.user_id,
    latitude: row.sealed_fix ? null : row.latitude,
    longitude: row.sealed_fix ? null : row.longitude,
    accuracy_m: row.sealed_fix ? null : row.accuracy_m ?? null,
    ...(row.sealed_fix ? {
      sealed_fix: row.sealed_fix, client_operation_id: row.client_operation_id, meeting_partner: partner ?? null,
    } : {}),
    captured_at: row.captured_at,
    received_at: row.received_at,
    updated_at: row.updated_at,
  };
}

/** Port of the `delete_latest_locations_on_preference_disable` trigger body. */
async function deleteLatestLocationForUser(ctx: WriterCtx, coupleId: string, userId: string): Promise<void> {
  const rows = await ctx.db
    .query("latest_partner_locations")
    .withIndex("by_couple_id_user_id", (q) => q.eq("couple_id", coupleId).eq("user_id", userId))
    .collect();
  for (const row of rows) {
    await ctx.db.delete(row._id);
  }
}

/**
 * Ends a pause: clears `paused_until` and refreshes the person's own Lock Screen, because the
 * distance comes back there. The partner's Lock Screen kept the last distance all along. The cron
 * and the first location update after the pause's time both call it.
 */
async function endLocationPause(ctx: WriterCtx, preference: Doc<"location_sharing_preferences">): Promise<void> {
  await ctx.db.patch(preference._id, withUpdatedAt({ paused_until: undefined }));
  await enqueueLockScreenRefreshForUser(ctx, {
    couple_id: preference.couple_id,
    user_id: preference.user_id,
    delay_seconds: LOCK_SCREEN_REFRESH_DELAY_SECONDS,
  });
}

/**
 * Stores the caller's latest location over the one before it, so the server holds one position per
 * person and no history. Returns the stored row, which is the caller's own.
 */
export const update_latest_partner_location = mutation({
  args: {
    p_couple_id: v.string(),
    p_sealed_fix: v.optional(v.string()),
    p_latitude: nullable(v.number()),
    p_longitude: nullable(v.number()),
    p_accuracy_m: nullable(v.number()),
    p_captured_at: nullable(v.string()),
    p_source: nullable(v.string()),
    p_client_operation_id: v.string(),
    p_client_id: v.string(),
    p_client_sequence: v.number(),
    p_local_created_at: v.string(),
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const coupleId = uuidArg(args.p_couple_id);
    if (!(await canAccessCoupleContent(ctx, userId, coupleId))) {
      fail("42501", "active entitled couple access is required");
    }
    const source = resolveSource(args.p_source, "foreground_open");

    const capturedAt = optionalTimestampArg(args.p_captured_at);
    if (capturedAt === undefined || capturedAt > addMs(nowIso(), 5 * 60_000)) {
      return fail("23514", "location payload is out of range");
    }
    const operationId = uuidArg(args.p_client_operation_id);
    const protectedAccount = await encryptionRequired(ctx, userId);
    let position;
    if (protectedAccount || args.p_sealed_fix !== undefined) {
      if (!args.p_sealed_fix || args.p_latitude != null || args.p_longitude != null || args.p_accuracy_m != null) {
        return refuseEncryption();
      }
      await requireSignedFix(ctx, {
        couple_id: coupleId, user_id: userId, client_operation_id: operationId,
        sealed_fix: args.p_sealed_fix, captured_at: capturedAt,
      });
      position = { sealed_fix: args.p_sealed_fix, latitude: undefined, longitude: undefined, accuracy_m: undefined };
    } else {
      const { p_latitude: latitude, p_longitude: longitude, p_accuracy_m: accuracy } = args;
      if (latitude == null || !(latitude >= -90 && latitude <= 90) ||
        longitude == null || !(longitude >= -180 && longitude <= 180) ||
        (accuracy != null && !(accuracy >= 0 && accuracy <= 100000))) {
        return fail("23514", "location payload is out of range");
      }
      position = {
        latitude: roundTo(latitude, 6), longitude: roundTo(longitude, 6),
        accuracy_m: accuracy == null ? undefined : roundTo(accuracy, 2),
      };
    }

    const preference = await ctx.db
      .query("location_sharing_preferences")
      .withIndex("by_couple_id_user_id", (q) => q.eq("couple_id", coupleId).eq("user_id", userId))
      .unique();
    if (!preference?.is_enabled) {
      fail("42501", "location sharing must be enabled before updating location");
    }
    if (preference.paused_until !== undefined) {
      // A phone sends nothing during a pause. This refuses a late or stray update. Once the time has
      // passed, the first update ends the pause itself, so it never waits for the cron.
      if (preference.paused_until > nowIso()) {
        fail("42501", "location sharing is paused");
      }
      await endLocationPause(ctx, preference);
    }

    if (position.sealed_fix && preference.rejected_through && capturedAt <= preference.rejected_through) {
      return fail("23514", "location predates the current sharing period");
    }

    // Nothing about a location update goes in `client_operations`, which keeps what it holds for 30
    // days. The stored row names the operation that wrote it, and that is all a retry needs.
    const clientId = uuidArg(args.p_client_id);
    timestampArg(args.p_local_created_at);

    await assertNoPendingAccountDeletion(ctx, userId);
    const existing = await ctx.db
      .query("latest_partner_locations")
      .withIndex("by_couple_id_user_id", (q) => q.eq("couple_id", coupleId).eq("user_id", userId))
      .unique();

    // A newer stored location wins, and a retry of the stored one changes nothing. Either way the
    // answer is the stored row.
    if (existing && (existing.captured_at > capturedAt || existing.client_operation_id === operationId ||
      (existing.sealed_fix && existing.captured_at === capturedAt))) {
      if (protectedAccount && !existing.sealed_fix) return [];
      if (existing.sealed_fix && existing.client_operation_id === operationId) {
        if (existing.sealed_fix !== args.p_sealed_fix) return refuseEncryption();
        return [locationRow(existing, await partnerForPendingMeeting(ctx, existing))];
      }
      return [locationRow(existing)];
    }
    await consumeRateLimit(ctx, "locationUpdate", userId);

    const now = nowIso();
    const values = {
      ...position,
      captured_at: capturedAt,
      received_at: now,
      source,
      client_operation_id: operationId,
      client_id: clientId,
      client_sequence: args.p_client_sequence,
    };
    let row: Doc<"latest_partner_locations">;
    if (existing) {
      await ctx.db.patch(existing._id, withUpdatedAt(values));
      row = (await ctx.db.get(existing._id))!;
    } else {
      const id = await ctx.db.insert("latest_partner_locations", {
        couple_id: coupleId,
        user_id: userId,
        ...values,
        updated_at: now,
      });
      row = (await ctx.db.get(id))!;
    }

    // The encrypted map follows its live query. Locked widgets have no relationship key,
    // and WeatherKit is only consulted by the authorized viewer's device.
    if (row.sealed_fix) return [locationRow(row, await partnerForPendingMeeting(ctx, row))];

    // Tell the partner only when they share their own location too.
    const members = await ctx.db
      .query("couple_members")
      .withIndex("by_couple_id_status", (q) => q.eq("couple_id", coupleId).eq("status", "active"))
      .collect();
    let partnerShares = false;
    let partnerSharesSeen = false;
    for (const member of members) {
      if (member.user_id === userId) continue;
      const partnerPreference = await ctx.db
        .query("location_sharing_preferences")
        .withIndex("by_couple_id_user_id", (q) => q.eq("couple_id", coupleId).eq("user_id", member.user_id))
        .unique();
      if (isSharingUnpaused(partnerPreference)) partnerShares = true;
      if (sharesLocationAsPartnerSees(partnerPreference)) partnerSharesSeen = true;
    }
    const partner = members.find((member) => member.user_id !== userId);
    // A paused partner's last fix still counts, as the map still shows it, so a pause changes
    // no together day and no letter this phone's owner can see.
    const partnerFix =
      partnerSharesSeen && partner
        ? await ctx.db
            .query("latest_partner_locations")
            .withIndex("by_couple_id_user_id", (q) => q.eq("couple_id", coupleId).eq("user_id", partner.user_id))
            .unique()
        : null;
    // Only the phone of a letter's author can bring its meeting about, since the server cannot
    // tell a made-up fix from a real one and the recipient must not open a letter early.
    if (partner && (await noteLocationFix(ctx, coupleId, row, partnerFix, now))) {
      await deliverMeetingLetters(ctx, coupleId, partner.user_id);
    }
    if (partnerShares) {
      // The distance on the partner's Lock Screen changes with every fix. An open app sends a fix for
      // each 25 m move, so this lane sends at most one push per half hour. The partner's open app sees
      // each fix through its live query, so no other push goes out.
      await enqueueLockScreenRefreshForPartner(ctx, {
        couple_id: coupleId,
        actor_user_id: userId,
        delay_seconds: LOCK_SCREEN_LOCATION_DELAY_SECONDS,
        lane: "location",
      });
      // The partner sees this person's weather, from where they are now.
      await requestWeatherLookup(ctx, coupleId, userId);
    }
    return [locationRow(row)];
  },
});

/** The composer applies the distance check to the same pair of fixes the map is allowed to show. */
export const get_meeting_positions = query({
  args: {},
  handler: async (ctx) => {
    const userId = await requireUserId(ctx);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    const positions = await meetingPositions(ctx, coupleId, userId, false);
    return positions && { author: positions.author, partner: positions.partner };
  },
});

/** A fresh, signed reply from the device that uploaded the author's own position. */
export const confirm_meeting = mutation({
  args: { p_couple_id: v.string(), p_assertion: v.string(), p_confirmed_at: v.string() },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const coupleId = uuidArg(args.p_couple_id);
    if (!(await canAccessCoupleContent(ctx, userId, coupleId))) return refuseEncryption();
    await assertNoPendingAccountDeletion(ctx, userId);
    const meeting = await verifyMeeting(ctx, coupleId, userId, args.p_assertion, timestampArg(args.p_confirmed_at), nowIso());
    if (meeting) await deliverMeetingLetters(ctx, coupleId, meeting.recipientId, meeting.writtenBefore);
    return null;
  },
});

/**
 * Port of both `update_location_sharing_preference` overloads. The overload
 * without `p_consent_version` is the same function with the argument omitted.
 */
export const update_location_sharing_preference = mutation({
  args: {
    p_couple_id: v.string(),
    p_expected_owner_id: v.optional(v.string()),
    p_is_enabled: nullable(v.boolean()),
    p_approval: v.optional(v.string()),
    p_expected_choice_at: nullable(v.string()),
    p_consent_version: nullable(v.string()),
    p_source: nullable(v.string()),
    // Pauses sharing until this time. Only valid with `p_is_enabled: true`. Omitted or null ends a pause.
    p_paused_until: nullable(v.string()),
    p_client_operation_id: v.string(),
    p_client_id: v.string(),
    p_client_sequence: v.number(),
    p_local_created_at: v.string(),
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    if (args.p_expected_owner_id !== undefined &&
        (args.p_is_enabled !== false || uuidArg(args.p_expected_owner_id) !== userId)) {
      fail("42501", "only the person who queued this change can stop sharing");
    }
    if (args.p_is_enabled === null || args.p_is_enabled === undefined) {
      fail("23514", "location sharing state is required");
    }
    const isEnabled = args.p_is_enabled;
    const source = resolveSource(args.p_source, "settings_toggle");
    const consentVersion = (args.p_consent_version ?? "").trim() || undefined;
    if (isEnabled && (consentVersion === undefined || Array.from(consentVersion).length > 80)) {
      fail("23514", "location sharing consent version is required");
    }
    const pausedUntilInput = optionalTimestampArg(args.p_paused_until);
    if (pausedUntilInput !== undefined && !isEnabled) {
      fail("23514", "location sharing can only be paused while it is on");
    }
    if (pausedUntilInput !== undefined && pausedUntilInput > addMs(nowIso(), MAX_LOCATION_PAUSE_MS)) {
      fail("23514", "location sharing pause is too long");
    }
    const coupleId = uuidArg(args.p_couple_id);
    // Turning sharing off takes back a consent, so it works without a subscription, from the
    // paywall. Turning it on is part of the paid app.
    if (isEnabled) {
      if (!(await canAccessCoupleContent(ctx, userId, coupleId))) {
        fail("42501", "active entitled couple access is required");
      }
    } else if (!(await isActiveCoupleMember(ctx, userId, coupleId))) {
      fail("42501", "active couple membership is required");
    }

    const operationId = uuidArg(args.p_client_operation_id);
    const clientId = uuidArg(args.p_client_id);
    const createdAt = timestampArg(args.p_local_created_at);
    const existing = await locationPreference(ctx, coupleId, userId);
    const protectedAccount = await encryptionRequired(ctx, userId);
    if (isEnabled && (protectedAccount || args.p_approval !== undefined)) {
      if (consentVersion !== "location-sharing-v4") return refuseEncryption();
      const expected = optionalTimestampArg(args.p_expected_choice_at);
      await requireApproval(ctx, userId, coupleId, args.p_approval, "location_consent", [
        operationId, clientId, args.p_client_sequence, Date.parse(createdAt),
        choiceVersion(expected), choiceVersion(pausedUntilInput), source, consentVersion!,
      ]);
      if (isPriorGrant(existing, expected, createdAt, nowIso())) {
        if (!existing) return fail("40001", "location sharing choice changed");
        return [preferenceRow(existing)];
      }
    } else if (args.p_approval !== undefined) {
      return refuseEncryption();
    }
    const stored = await runClientOperation(
      ctx,
      userId,
      {
        client_operation_id: operationId,
        client_id: clientId,
        client_sequence: args.p_client_sequence,
        local_created_at: createdAt,
        operation_kind: "update_location_sharing_preference",
        idempotency_scope: "location",
        request: {
          kind: "update_location_sharing_preference",
          couple_id: coupleId,
          user_id: userId,
          is_enabled: isEnabled,
          consent_version: consentVersion ?? "",
          paused_until: pausedUntilInput ?? null,
          source,
        },
      },
      async () => {
        await assertNoPendingAccountDeletion(ctx, userId);
        const now = nowIso();
        // A pause that is already over when it arrives, such as one queued offline, changes nothing.
        const pausedUntil = pausedUntilInput !== undefined && pausedUntilInput > now ? pausedUntilInput : undefined;
        const metadata = protectedAccount ? choiceMetadata(
          existing, isEnabled, pausedUntil, now,
          isEnabled ? undefined : (await latestPosition(ctx, coupleId, userId))?.captured_at,
        ) : {};
        let row: Doc<"location_sharing_preferences">;
        if (existing) {
          await ctx.db.patch(
            existing._id,
            withUpdatedAt({
              ...metadata,
              is_enabled: isEnabled,
              // A pause or an end of a pause does not restart "enabled".
              enabled_at: isEnabled ? (existing.is_enabled ? (existing.enabled_at ?? now) : now) : existing.enabled_at,
              disabled_at: isEnabled ? undefined : now,
              paused_until: pausedUntil,
              consent_version: isEnabled ? consentVersion : existing.consent_version,
              source,
              // Turning sharing back on later does not bring it back by itself.
              updates_while_closed: isEnabled ? existing.updates_while_closed : false,
            }),
          );
          row = (await ctx.db.get(existing._id))!;
        } else {
          const id = await ctx.db.insert("location_sharing_preferences", {
            ...metadata,
            couple_id: coupleId,
            user_id: userId,
            is_enabled: isEnabled,
            enabled_at: isEnabled ? now : undefined,
            disabled_at: isEnabled ? undefined : now,
            consent_version: isEnabled ? consentVersion : undefined,
            source,
            updates_while_closed: false,
            paused_until: pausedUntil,
            created_at: now,
            updated_at: now,
          });
          row = (await ctx.db.get(id))!;
        }
        // Turning sharing off removes the position. A pause keeps it, so the partner goes on seeing
        // where the person last was and when, and nothing tells them about the pause.
        if (!isEnabled) {
          await deleteLatestLocationForUser(ctx, coupleId, userId);
        }
        // The weather tells where the person is, so it goes with a pause too. A refresh already
        // waiting on the status lane takes it off the partner's widgets with the rest.
        if (!isSharingUnpaused(row) && (await clearMemberStatusPart(ctx, coupleId, userId, "weather"))) {
          await enqueueLockScreenRefreshForPartner(ctx, {
            couple_id: coupleId,
            actor_user_id: userId,
            delay_seconds: LOCK_SCREEN_REFRESH_DELAY_SECONDS,
            lane: "status",
          });
        }
        // Turning sharing on or off shows or hides the distance on the partner's Lock Screen. A pause
        // only hides it on the person's own Lock Screen.
        if ((existing?.is_enabled ?? false) !== row.is_enabled) {
          await enqueueLockScreenRefreshForPartner(ctx, {
            couple_id: coupleId,
            actor_user_id: userId,
            delay_seconds: LOCK_SCREEN_REFRESH_DELAY_SECONDS,
          });
        }
        // Turning sharing on tells the partner. A pause ending is not a start.
        if (!(existing?.is_enabled ?? false) && row.is_enabled) {
          await enqueuePartnerNotification(ctx, {
            couple_id: coupleId,
            actor_user_id: userId,
            kind: "location_sharing_started",
            payload: {
              type: "location_sharing_started",
              couple_id: coupleId,
              actor_user_id: userId,
              route: "us",
              deeplink: "paeonia://us",
            },
            dedupe_key: `location_sharing_started:${coupleId}:${userId}`,
            apns_collapse_id: `location-sharing:${userId}`,
          });
        }
        if (isSharingUnpaused(existing) !== isSharingUnpaused(row)) {
          await enqueueLockScreenRefreshForUser(ctx, {
            couple_id: coupleId,
            user_id: userId,
            delay_seconds: LOCK_SCREEN_REFRESH_DELAY_SECONDS,
          });
        }
        return preferenceRow(row);
      },
    );
    // A retry can hit a receipt from before a later opt-out. The caller must see the current choice.
    if (protectedAccount) {
      const current = await locationPreference(ctx, coupleId, userId);
      return current ? [preferenceRow(current)] : [];
    }
    return [stored];
  },
});

/**
 * Whether the caller shares their location in their current couple, or null without one. The
 * paywall's privacy sheet reads it, so it needs membership and no subscription. It names nothing
 * about the partner.
 */
export const get_own_location_sharing = query({
  args: {},
  handler: async (ctx) => {
    const userId = await requireUserId(ctx);
    const couple = await findCurrentCouple(ctx, userId);
    if (!couple) return null;
    const preference = await ctx.db
      .query("location_sharing_preferences")
      .withIndex("by_couple_id_user_id", (q) => q.eq("couple_id", couple.id).eq("user_id", userId))
      .unique();
    return {
      couple_id: couple.id, is_enabled: preference?.is_enabled ?? false,
      ...(await encryptionRequired(ctx, userId) ? {
        choice_at: preference?.choice_at ?? null, device_state_at: preference?.device_state_reported_at ?? null,
      } : {}),
    };
  },
});

/**
 * Cron: ends every pause whose time has passed and, for a phone that sends moves while Paeonia is
 * closed, wakes it with a silent push so it sends where it is now. Without the push, the partner
 * would see no position until the person next moved a long way. A pause is also ended by the first
 * location update after its time, so a phone that is awake never waits for this run.
 */
export const resume_paused_location_sharing = internalMutation({
  args: {},
  handler: async (ctx) => {
    const now = nowIso();
    const due = await ctx.db
      .query("location_sharing_preferences")
      .withIndex("by_paused_until", (q) => q.gt("paused_until", "").lte("paused_until", now))
      .take(200);
    for (const preference of due) {
      const pausedUntil = preference.paused_until!;
      await endLocationPause(ctx, preference);
      if (preference.updates_while_closed && preference.is_enabled) {
        await enqueueNotificationForUser(ctx, {
          recipient_user_id: preference.user_id,
          kind: "location_pause_ended",
          payload: { type: "location_pause_ended", couple_id: preference.couple_id },
          dedupe_key: `location_pause_ended:${preference.couple_id}:${preference.user_id}:${pausedUntil}`,
          apns_push_type: "background",
          apns_collapse_id: `location-resume:${preference.couple_id}`,
        });
      }
    }
    return due.length;
  },
});

/**
 * The phone reports whether it sends moves while Paeonia is closed and which
 * iOS location access it has. It reports when either changes and when the app
 * opens. `p_updates_while_closed: null` asks for the stored choice without
 * changing it, which a phone does after a new sign-in to restore the choice.
 * The choice is only kept while sharing is on. A report older than the stored
 * one changes nothing. Returns the stored choice.
 */
export const report_location_device_state = mutation({
  args: {
    p_couple_id: v.string(),
    p_updates_while_closed: v.union(v.null(), v.boolean()),
    p_approval: v.optional(v.string()),
    p_expected_choice_at: nullable(v.string()),
    p_expected_device_state_at: nullable(v.string()),
    p_permission: locationPermission,
    p_reported_at: v.string(),
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const coupleId = uuidArg(args.p_couple_id);
    const reportedAt = timestampArg(args.p_reported_at);
    if (reportedAt > addMs(nowIso(), 5 * 60_000)) {
      fail("23514", "location device report time is out of range");
    }
    if (!(await canAccessCoupleContent(ctx, userId, coupleId))) {
      fail("42501", "active entitled couple access is required");
    }
    await assertNoPendingAccountDeletion(ctx, userId);

    const existing = await ctx.db
      .query("location_sharing_preferences")
      .withIndex("by_couple_id_user_id", (q) => q.eq("couple_id", coupleId).eq("user_id", userId))
      .unique();
    const protectedAccount = await encryptionRequired(ctx, userId);
    if (args.p_updates_while_closed && (protectedAccount || args.p_approval !== undefined)) {
      const expected = optionalTimestampArg(args.p_expected_choice_at);
      const deviceState = optionalTimestampArg(args.p_expected_device_state_at);
      await requireApproval(ctx, userId, coupleId, args.p_approval, "location_background", [
        Date.parse(reportedAt), choiceVersion(expected), choiceVersion(deviceState), args.p_permission,
      ]);
      if (deviceState !== existing?.device_state_reported_at || isPriorGrant(existing, expected, reportedAt, nowIso())) {
        return { updates_while_closed: existing?.updates_while_closed ?? false };
      }
    } else if (args.p_approval !== undefined) {
      return refuseEncryption();
    }
    // Without a row, sharing was never turned on, so there is nothing to keep.
    if (!existing) {
      return { updates_while_closed: false };
    }
    const revoke = protectedAccount && args.p_updates_while_closed === false;
    if (!revoke && existing.device_state_reported_at !== undefined && existing.device_state_reported_at >= reportedAt) {
      return { updates_while_closed: existing.updates_while_closed };
    }
    const updatesWhileClosed =
      args.p_updates_while_closed === null
        ? existing.updates_while_closed
        : args.p_updates_while_closed && existing.is_enabled;
    // `updated_at` stays, because it times sharing changes the partner can see.
    await ctx.db.patch(existing._id, {
      updates_while_closed: updatesWhileClosed,
      location_permission: args.p_permission,
      // A background opt-out invalidates pending background grants independently of a map pause.
      device_state_reported_at: revoke ? nextChoice(existing.device_state_reported_at, reportedAt) : reportedAt,
    });
    return { updates_while_closed: updatesWhileClosed };
  },
});

const VIEWER_STATUSES = ["active", "left", "ended_notice_pending", "ended_notice_seen"];

/** Port of `get_partner_location_visibility`. */
export const get_partner_location_visibility = query({
  args: { p_couple_id: v.optional(v.union(v.null(), v.string())) },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const coupleId =
      args.p_couple_id === null || args.p_couple_id === undefined
        ? await getCurrentEntitledCoupleId(ctx, userId)
        : uuidArg(args.p_couple_id);

    const couple = await getByUuid(ctx, "couples", coupleId);
    const viewer = couple
      ? await ctx.db
          .query("couple_members")
          .withIndex("by_couple_id_user_id", (q) => q.eq("couple_id", coupleId).eq("user_id", userId))
          .unique()
      : null;
    if (!couple || !viewer || !VIEWER_STATUSES.includes(viewer.status)) {
      fail("42501", "relationship was not found");
    }

    const activeMembers = await ctx.db
      .query("couple_members")
      .withIndex("by_couple_id_status", (q) => q.eq("couple_id", coupleId).eq("status", "active"))
      .collect();
    const partner = activeMembers
      .filter((member) => member.user_id !== userId)
      .sort((a, b) =>
        a.joined_at !== b.joined_at ? (a.joined_at < b.joined_at ? 1 : -1) : a.user_id < b.user_id ? -1 : 1,
      )[0];

    const now = nowIso();
    const result = (
      state: string,
      viewerEnabled: boolean,
      partnerEnabled: boolean,
      updatedAt: string,
      location?: Doc<"latest_partner_locations">,
      viewerPausedUntil?: string,
    ) => [
      {
        couple_id: coupleId,
        viewer_user_id: userId,
        partner_user_id: partner?.user_id ?? null,
        visibility_state: state,
        viewer_sharing_enabled: viewerEnabled,
        partner_sharing_enabled: partnerEnabled,
        // Only the viewer's own pause. Nothing in this result tells the viewer the partner paused.
        viewer_paused_until: viewerPausedUntil ?? null,
        ...(location?.sealed_fix ? { partner_location_fix: protectedPosition(location) } : {}),
        partner_location_latitude: location?.sealed_fix ? null : location?.latitude ?? null,
        partner_location_longitude: location?.sealed_fix ? null : location?.longitude ?? null,
        partner_location_accuracy_m: location?.sealed_fix ? null : location?.accuracy_m ?? null,
        partner_location_captured_at: location?.captured_at ?? null,
        // Query results are cached, so clients should recompute staleness from partner_location_captured_at.
        partner_location_is_stale: location ? location.captured_at < addMs(now, -24 * 3_600_000) : false,
        updated_at: location?.updated_at ?? updatedAt,
      },
    ];

    if (couple.status !== "active" || viewer.status !== "active" || !partner) {
      return result("relationship_ended", false, false, couple.updated_at);
    }
    if (!(await canAccessCoupleContent(ctx, userId, coupleId))) {
      fail("42501", "active entitled couple access is required");
    }

    const preferenceFor = (memberId: string) =>
      ctx.db
        .query("location_sharing_preferences")
        .withIndex("by_couple_id_user_id", (q) => q.eq("couple_id", coupleId).eq("user_id", memberId))
        .unique();
    const viewerPreference = await preferenceFor(userId);
    const partnerPreference = await preferenceFor(partner.user_id);
    const viewerEnabled = viewerPreference?.is_enabled ?? false;
    const partnerEnabled = partnerPreference?.is_enabled ?? false;
    // Without a location, updated_at is the newest sharing preference change, so the value is stable between writes.
    const preferencesUpdatedAt = [couple.updated_at, viewerPreference?.updated_at, partnerPreference?.updated_at].reduce<string>(
      (best, value) => (value !== undefined && value > best ? value : best),
      "",
    );
    if (!viewerEnabled) return result("disabled", false, partnerEnabled, preferencesUpdatedAt);
    // Sharing is mutual, so a person on pause does not see the partner's position either.
    if (viewerPreference?.paused_until !== undefined) {
      const pausedUntil = viewerPreference.paused_until;
      return result("viewer_paused", true, partnerEnabled, preferencesUpdatedAt, undefined, pausedUntil);
    }
    if (!partnerEnabled) return result("not_sharing", true, false, preferencesUpdatedAt);
    // A partner on pause looks like one whose phone has not sent a new position: the viewer sees the
    // last one and how old it is.
    const location = await ctx.db
      .query("latest_partner_locations")
      .withIndex("by_couple_id_user_id", (q) => q.eq("couple_id", coupleId).eq("user_id", partner.user_id))
      .unique();
    if (!location || (!location.sealed_fix && await encryptionRequired(ctx, userId))) {
      return result("not_sharing", true, true, preferencesUpdatedAt);
    }
    return result("visible", true, true, preferencesUpdatedAt, location);
  },
});
