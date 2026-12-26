import { v } from "convex/values";
import type { Doc } from "./_generated/dataModel";
import { internal } from "./_generated/api";
import { action, internalMutation, query, type MutationCtx } from "./_generated/server";
import { mutation } from "./lib/functions";
import { requestAccountDeletion, runDeleteAccount } from "./accountDeletion";
import { endLiveCallOfUser } from "./lib/calls";
import { assertNoPendingAccountDeletion } from "./lib/accountDeletion";
import { alertAdminsOfNewCase } from "./lib/adminAlerts";
import { isApnsToken, MAX_ACTIVE_DEVICES_PER_USER } from "./lib/apns";
import { readAccessSnapshot } from "./lib/accessSnapshot";
import { fetchLinkedSignInProviders } from "./lib/accountDeletionProviders";
import { activeUserIdForSubject, authProviderFromIdentity, ensureCurrentUserWithStatus, requireUserId, requireUserIdIncludingDeleted } from "./lib/auth";
import { consumeGlobalRateLimit, consumeRateLimit } from "./lib/rateLimits";
import { getByUuid, type ReaderCtx, withTouch } from "./lib/db";
import { checkViolation, fail, uniqueViolation } from "./lib/errors";
import { newUuid, optionalUuidArg, uuidArg } from "./lib/ids";
import { stopGameActivities } from "./lib/liveActivities";
import { sha256Hex } from "./lib/crypto";
import { isValidQuestionTimeMinutes } from "./lib/questionTime";
import { scheduleDailyReminders } from "./lib/reminderTimes";
import { lettersEnabled } from "./lib/letters";
import { literals } from "./lib/validators";
import { findProfile, ownProfileRow, ownProfileSummaryRow, updateProfile } from "./lib/profiles";
import { findCurrentCouple } from "./lib/access";
import { isEnvelope, requireLostName, sealedNamePatch, shareProfileName, sharedNameFor } from "./lib/profileNames";
import { refreshStreakAfterDeviceTimeZoneChange } from "./lib/streaks";
import { btrim, charLength } from "./lib/text";
import { nowIso } from "./lib/time";

const optionalText = v.optional(v.union(v.null(), v.string()));

async function requireActiveProfile(ctx: MutationCtx, userId: string) {
  const profile = await findProfile(ctx, userId);
  if (!profile || profile.deleted_at !== undefined) {
    return fail("P0002", "active profile was not found");
  }
  return profile;
}

// ---- profile ----

export const ensure_current_user = mutation({
  // `p_private_client` is still sent by build 20261217.1735 and means nothing now.
  args: { p_private_client: v.optional(v.literal(true)) },
  handler: async (ctx) => {
    // ensureCurrentUser refuses accounts with a pending or finished deletion.
    const { userId } = await ensureCurrentUserWithStatus(ctx);
    const profile = await findProfile(ctx, userId);
    return profile ? ownProfileRow(profile) : null;
  },
});

/**
 * What a cold launch needs in one call: provisions the signed-in user like
 * `ensure_current_user`, then returns their profile and the row
 * `access:get_access_snapshot` returns, so the app routes without a second round trip.
 * Refuses accounts with a pending or finished deletion, like `ensure_current_user`.
 * A banned account gets its profile and a banned access row.
 */
export const launch = mutation({
  args: { p_private_client: v.optional(v.literal(true)) },
  handler: async (ctx) => {
    const { userId, isBanned } = await ensureCurrentUserWithStatus(ctx);
    const profile = await findProfile(ctx, userId);
    return {
      profile: profile ? ownProfileRow(profile) : null,
      access: await readAccessSnapshot(ctx, { userId, isBanned, ownProfile: profile }),
    };
  },
});

export const complete_profile_onboarding = mutation({
  args: { p_time_zone_id: v.string(), p_profile_photo_asset_id: v.optional(v.union(v.null(), v.string())) },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const photoId = optionalUuidArg(args.p_profile_photo_asset_id);
    const zoneLength = charLength(btrim(args.p_time_zone_id));
    if (zoneLength < 1 || zoneLength > 128) {
      checkViolation("profiles", "profiles_time_zone_id_check");
    }
    const profile = await requireActiveProfile(ctx, userId);
    // The photo is optional here. The app asks for one before it calls this, and an
    // imported Google photo counts.
    const now = nowIso();
    const updated = await updateProfile(ctx, profile, {
      time_zone_id: args.p_time_zone_id,
      time_zone_updated_at: now,
      onboarding_completed_at: now,
      ...(photoId ? { profile_photo_asset_id: photoId } : {}),
    });
    return ownProfileRow(updated);
  },
});

const sealedNameArgs = {
  p_name_revision: v.optional(v.string()),
  // The partner's copy, present only when the device has verified the current pair.
  p_shared_display_name: v.optional(v.union(v.null(), v.string())),
};

/** The device sends envelopes it already checked. Plain text is refused. */
async function nameFromArgs(
  ctx: MutationCtx,
  userId: string,
  args: { p_display_name: string; p_name_revision?: string; p_shared_display_name?: string | null },
) {
  return await sealedNamePatch(ctx, userId, {
    name: args.p_display_name, revision: args.p_name_revision, shared: args.p_shared_display_name,
  });
}

export const update_own_profile = mutation({
  args: {
    p_display_name: v.string(),
    p_profile_photo_asset_id: v.optional(v.union(v.null(), v.string())),
    ...sealedNameArgs,
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const name = await nameFromArgs(ctx, userId, args);
    const photoId = optionalUuidArg(args.p_profile_photo_asset_id);
    const profile = await requireActiveProfile(ctx, userId);
    const updated = await updateProfile(ctx, profile, {
      ...name,
      profile_photo_asset_id: photoId,
    });
    return [ownProfileSummaryRow(updated)];
  },
});

/**
 * Seals a name on an encrypted account from what the provider told the device. With `p_if_absent` an
 * existing sealed name wins, so a second device never overwrites a chosen one. `p_replaces_revision`
 * replaces only that revision, after the device found it sealed to a personal key it no longer has.
 */
export const set_profile_name = mutation({
  args: {
    p_display_name: v.string(), p_if_absent: v.optional(v.boolean()), p_replaces_revision: v.optional(v.string()),
    ...sealedNameArgs,
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const profile = await requireActiveProfile(ctx, userId);
    const name = await nameFromArgs(ctx, userId, args);
    if (profile.sealed_display_name === name.sealed_display_name) return [ownProfileSummaryRow(profile)];
    if (args.p_replaces_revision !== undefined) {
      if (args.p_if_absent) fail("23514", "a name is either seeded or replaced");
      await requireLostName(ctx, profile, args.p_replaces_revision);
    } else if (args.p_if_absent && isEnvelope(profile.sealed_display_name) && profile.name_revision) {
      return [ownProfileSummaryRow(profile)];
    }
    return [ownProfileSummaryRow(await updateProfile(ctx, profile, name))];
  },
});

/** What the device needs to decide whether the partner has a copy of the current name. */
export const get_profile_name_share = query({
  args: {},
  handler: async (ctx) => {
    const userId = await requireUserId(ctx);
    const profile = await findProfile(ctx, userId);
    if (!profile || profile.deleted_at !== undefined) return null;
    const couple = await findCurrentCouple(ctx, userId);
    const shared = couple ? await sharedNameFor(ctx, profile, couple.id) : { name: null };
    return { ...ownProfileSummaryRow(profile), couple_id: couple?.id ?? null, shared: shared.name !== null };
  },
});

/** Adds the partner's copy of the caller's current sealed name after the device verified the pair. */
export const share_profile_name = mutation({
  args: { p_name_revision: v.string(), p_shared_display_name: v.string() },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const profile = await requireActiveProfile(ctx, userId);
    await shareProfileName(ctx, profile, { revision: args.p_name_revision, shared: args.p_shared_display_name });
    return null;
  },
});

export const set_own_provider_profile_photo = mutation({
  args: { p_profile_photo_asset_id: v.union(v.null(), v.string()), p_source: v.union(v.null(), v.string()) },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    if (args.p_profile_photo_asset_id === null || args.p_source !== "google") {
      fail("23514", "provider profile photo input is invalid");
    }
    const photoId = uuidArg(args.p_profile_photo_asset_id);
    const profile = await requireActiveProfile(ctx, userId);
    const updated = await updateProfile(ctx, profile, {
      provider_profile_photo_asset_id: photoId,
      provider_profile_photo_source: "google",
    });
    return [ownProfileSummaryRow(updated)];
  },
});

// ---- devices ----

const DEVICE_CHECKS = {
  locale: { min: 2, max: 64, constraint: "user_devices_locale_check" },
  time_zone_id: { min: 1, max: 128, constraint: "user_devices_time_zone_id_check" },
  app_version: { min: 1, max: 64, constraint: "user_devices_app_version_check" },
} as const;

function deviceText(column: keyof typeof DEVICE_CHECKS, value: string | null | undefined): string | undefined {
  const trimmed = btrim(value ?? "");
  if (trimmed === "") return undefined;
  const { min, max, constraint } = DEVICE_CHECKS[column];
  if (charLength(trimmed) < min || charLength(trimmed) > max) {
    checkViolation("user_devices", constraint);
  }
  return trimmed;
}

export const register_user_device = mutation({
  args: {
    p_platform: v.union(v.null(), v.string()),
    p_push_token: v.union(v.null(), v.string()),
    p_apns_environment: v.union(v.null(), v.string()),
    p_locale: optionalText,
    p_time_zone_id: optionalText,
    p_app_version: optionalText,
    // The PushKit token that rings this phone for calls, or null when it has none.
    p_voip_push_token: v.union(v.null(), v.string()),
    // Sent by the apps that show `open_when` letters.
    p_open_when: v.optional(v.boolean()),
    // Sent by the apps that show an ask for location in the chat.
    p_location_asks: v.optional(v.boolean()),
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const platform = args.p_platform;
    if (platform !== "ios" && platform !== "ipados") {
      return fail("23514", "unsupported device platform");
    }
    const token = args.p_push_token;
    if (token === null || !isApnsToken(token)) {
      return fail("23514", "invalid push token");
    }
    const environment = args.p_apns_environment;
    if (environment !== "sandbox" && environment !== "production") {
      return fail("23514", "unsupported APNs environment");
    }
    const voipToken = args.p_voip_push_token ?? undefined;
    if (voipToken !== undefined && !isApnsToken(voipToken)) {
      return fail("23514", "invalid voip push token");
    }

    const locale = deviceText("locale", args.p_locale);
    const timeZoneId = deviceText("time_zone_id", args.p_time_zone_id);
    const appVersion = deviceText("app_version", args.p_app_version);
    const tokenHash = await sha256Hex(token);
    const now = nowIso();

    await assertNoPendingAccountDeletion(ctx, userId);
    const active = await ctx.db
      .query("user_devices")
      .withIndex("by_push_token_hash_disabled_at", (q) => q.eq("push_token_hash", tokenHash).eq("disabled_at", undefined))
      .collect();

    const own = active
      .filter((device) => device.user_id === userId)
      .sort((a, b) => (a.updated_at === b.updated_at ? (a.id < b.id ? -1 : 1) : a.updated_at < b.updated_at ? 1 : -1))[0];

    // Keep one active registration for this token, including within the same account.
    for (const other of active) {
      if (other.id === own?.id) continue;
      await assertNoPendingAccountDeletion(ctx, other.user_id);
      await ctx.db.patch(other._id, withTouch(other, { disabled_at: now }));
      await refreshStreakAfterDeviceTimeZoneChange(ctx, other.user_id, { ...other, disabled_at: now }, other);
    }

    // A reinstall gets a new push token but keeps the PushKit token, and two rows with one PushKit
    // token ring the phone twice, which iOS can answer by closing the app before it rings. The old
    // row keeps its push token, so its other pushes go on until APNs calls it dead.
    if (voipToken !== undefined) {
      const sharing = await ctx.db
        .query("user_devices")
        .withIndex("by_voip_push_token_disabled_at", (q) => q.eq("voip_push_token", voipToken).eq("disabled_at", undefined))
        .collect();
      for (const other of sharing) {
        if (other.id === own?.id) continue;
        await assertNoPendingAccountDeletion(ctx, other.user_id);
        await ctx.db.patch(other._id, withTouch(other, { voip_push_token: undefined }));
      }
    }

    if (!own) {
      await consumeRateLimit(ctx, "pushDeviceRegister", userId);
      const id = newUuid();
      await ctx.db.insert("user_devices", {
        id,
        user_id: userId,
        platform,
        push_token: token,
        push_token_hash: tokenHash,
        apns_environment: environment,
        locale,
        time_zone_id: timeZoneId,
        app_version: appVersion,
        takes_open_when: args.p_open_when,
        takes_location_asks: args.p_location_asks,
        voip_push_token: voipToken,
        last_seen_at: now,
        revision: 1,
        created_at: now,
        updated_at: now,
      });
      await refreshStreakAfterDeviceTimeZoneChange(ctx, userId, {
        time_zone_id: timeZoneId,
        last_seen_at: now,
        disabled_at: null,
      });
      await disableDevicesOverLimit(ctx, userId, now);
      return id;
    }

    // The stored host stays: `record_pushes` moves it to the host APNs accepted the token on, which
    // can differ from the one the build reports.
    await ctx.db.patch(
      own._id,
      withTouch(own, {
        platform,
        push_token: token,
        push_token_hash: tokenHash,
        locale,
        time_zone_id: timeZoneId,
        app_version: appVersion,
        takes_open_when: args.p_open_when,
        takes_location_asks: args.p_location_asks,
        voip_push_token: voipToken,
        last_seen_at: now,
        disabled_at: undefined,
      }),
    );
    await refreshStreakAfterDeviceTimeZoneChange(
      ctx,
      userId,
      { time_zone_id: timeZoneId, last_seen_at: now, disabled_at: null },
      own,
    );
    return own.id;
  },
});

/**
 * Keeps the person's most recently seen `MAX_ACTIVE_DEVICES_PER_USER` devices on and turns the rest
 * off. An old phone's row stays on until APNs calls its token dead, so new tokens would otherwise
 * pile up, and every push and time zone lookup reads them all.
 */
async function disableDevicesOverLimit(ctx: MutationCtx, userId: string, now: string): Promise<void> {
  const active = await ctx.db
    .query("user_devices")
    .withIndex("by_user_id_disabled_at", (q) => q.eq("user_id", userId).eq("disabled_at", undefined))
    .collect();
  const oldestFirst = active.sort((a, b) =>
    a.last_seen_at === b.last_seen_at ? a._creationTime - b._creationTime : a.last_seen_at < b.last_seen_at ? -1 : 1,
  );
  for (const device of oldestFirst.slice(0, Math.max(0, active.length - MAX_ACTIVE_DEVICES_PER_USER))) {
    await ctx.db.patch(device._id, withTouch(device, { disabled_at: now }));
    await refreshStreakAfterDeviceTimeZoneChange(ctx, userId, { ...device, disabled_at: now }, device);
  }
}

/**
 * Whether pushes still go to this phone. APNs can refuse a token that iOS keeps handing out, and the
 * app would then wait for its daily registration before anything arrives again.
 */
export const is_user_device_on = query({
  args: { p_device_id: v.string() },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const device = await getByUuid(ctx, "user_devices", uuidArg(args.p_device_id));
    return device !== null && device.user_id === userId && device.disabled_at === undefined;
  },
});

export const disable_user_device = mutation({
  args: { p_device_id: v.union(v.null(), v.string()) },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const deviceId = optionalUuidArg(args.p_device_id);
    const device = deviceId
      ? await ctx.db
          .query("user_devices")
          .withIndex("by_uuid", (q) => q.eq("id", deviceId))
          .unique()
      : null;
    if (!device || device.user_id !== userId) {
      return false;
    }
    await assertNoPendingAccountDeletion(ctx, userId);
    // Signing out ends the person's live call first, so the partner's phone does not wait on it.
    await endLiveCallOfUser(ctx, userId);
    const disabledAt = device.disabled_at ?? nowIso();
    await ctx.db.patch(device._id, withTouch(device, { disabled_at: disabledAt }));
    await refreshStreakAfterDeviceTimeZoneChange(ctx, userId, { ...device, disabled_at: disabledAt }, device);
    return true;
  },
});

// ---- notification preferences ----

const NOTIFICATION_COLUMNS = [
  "streak_reminders_enabled",
  "daily_challenge_enabled",
  "partner_answered_enabled",
  "messages_enabled",
  "widget_updates_enabled",
  "memories_enabled",
  "games_enabled",
  "date_reminders_enabled",
  "letters_enabled",
  "partner_name_enabled",
] as const;

async function findNotificationPreferences(ctx: ReaderCtx, userId: string) {
  return await ctx.db
    .query("notification_preferences")
    .withIndex("by_user_id", (q) => q.eq("user_id", userId))
    .unique();
}

function notificationPreferencesRow(row: NonNullable<Awaited<ReturnType<typeof findNotificationPreferences>>>) {
  return {
    user_id: row.user_id,
    streak_reminders_enabled: row.streak_reminders_enabled,
    daily_challenge_enabled: row.daily_challenge_enabled,
    partner_answered_enabled: row.partner_answered_enabled,
    widget_updates_enabled: row.widget_updates_enabled,
    location_updates_enabled: row.location_updates_enabled,
    lock_screen_detail_level: row.lock_screen_detail_level,
    revision: row.revision,
    created_at: row.created_at,
    updated_at: row.updated_at,
    memories_enabled: row.memories_enabled,
    messages_enabled: row.messages_enabled,
    games_enabled: row.games_enabled,
    date_reminders_enabled: row.date_reminders_enabled,
    question_time_enabled: row.question_time_enabled,
    question_time_minutes: row.question_time_minutes,
    letters_enabled: lettersEnabled(row),
    partner_name_enabled: row.partner_name_enabled === true,
  };
}

export const get_notification_preferences = query({
  args: {},
  handler: async (ctx) => {
    const row = await findNotificationPreferences(ctx, await requireUserId(ctx));
    if (!row) return fail("P0002", "notification preferences were not found");
    return notificationPreferencesRow(row);
  },
});

export const set_notification_preference = mutation({
  args: { p_column: v.string(), p_enabled: v.boolean() },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const column = NOTIFICATION_COLUMNS.find((name) => name === args.p_column);
    if (!column) {
      return fail("23514", "unsupported notification preference");
    }
    await assertNoPendingAccountDeletion(ctx, userId);
    const row = await findNotificationPreferences(ctx, userId);
    if (!row) return fail("P0002", "notification preferences were not found");
    await ctx.db.patch(row._id, withTouch(row, { [column]: args.p_enabled }));
    if (column === "date_reminders_enabled") await scheduleDailyReminders(ctx, userId, nowIso());
    if (column === "games_enabled" && !args.p_enabled) await stopGameActivities(ctx, userId);
    return notificationPreferencesRow((await findNotificationPreferences(ctx, userId))!);
  },
});

/**
 * Chooses what the lock screen shows when iOS hides previews. "private" shows only a line such as
 * "New message". "descriptive" also shows who it is from and what they did, never what they wrote.
 * The choice applies to the user's next alert (`prepareNotification` reads it at send time).
 */
export const set_lock_screen_detail_level = mutation({
  args: { p_level: literals("private", "descriptive") },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    await assertNoPendingAccountDeletion(ctx, userId);
    const row = await findNotificationPreferences(ctx, userId);
    if (!row) return fail("P0002", "notification preferences were not found");
    await ctx.db.patch(row._id, withTouch(row, { lock_screen_detail_level: args.p_level }));
    return notificationPreferencesRow((await findNotificationPreferences(ctx, userId))!);
  },
});

/**
 * Turns the "question time" reminder on or off and sets its time, in minutes after local midnight.
 * Onboarding asks for the time before pairing, so it saves without a couple. No reminder goes out
 * until the user has an entitled couple (`questionTime.ts`).
 */
export const set_question_time_reminder = mutation({
  args: { p_enabled: v.boolean(), p_minutes: v.number() },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    if (!isValidQuestionTimeMinutes(args.p_minutes)) {
      return fail("23514", "question time must be a whole minute of the day");
    }
    await assertNoPendingAccountDeletion(ctx, userId);
    const row = await findNotificationPreferences(ctx, userId);
    if (!row) return fail("P0002", "notification preferences were not found");
    await ctx.db.patch(
      row._id,
      withTouch(row, { question_time_enabled: args.p_enabled, question_time_minutes: args.p_minutes }),
    );
    await scheduleDailyReminders(ctx, userId, nowIso());
    return notificationPreferencesRow((await findNotificationPreferences(ctx, userId))!);
  },
});

// ---- privacy requests ----

function privacyRequestRow(row: Doc<"privacy_requests">) {
  return {
    id: row.id,
    user_id: row.user_id,
    request_kind: row.request_kind,
    status: row.status,
    requested_at: row.requested_at,
    verified_at: row.verified_at ?? null,
    completed_at: row.completed_at ?? null,
    cancelled_at: row.cancelled_at ?? null,
    contact_email: row.contact_email ?? null,
    requester_note: row.requester_note ?? null,
    visible_status_message: row.visible_status_message ?? null,
    revision: row.revision,
    created_at: row.created_at,
    updated_at: row.updated_at,
  };
}

export const get_privacy_requests = query({
  args: {},
  handler: async (ctx) => {
    const userId = await requireUserId(ctx);
    const rows = await ctx.db
      .query("privacy_requests")
      .withIndex("by_user_id_requested_at", (q) => q.eq("user_id", userId))
      .order("desc")
      .take(100);
    return rows.map(privacyRequestRow);
  },
});

// Access and export are not requests: "Download my data" (dataExport.ts) answers both at once.
const REQUEST_KINDS = ["deletion", "correction"] as const;

export const create_privacy_request = mutation({
  args: { p_id: v.string(), p_kind: v.string(), p_requester_note: v.optional(v.union(v.null(), v.string())) },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const id = uuidArg(args.p_id);
    const kind = REQUEST_KINDS.find((name) => name === args.p_kind);
    if (!kind) {
      return checkViolation("privacy_requests", "privacy_requests_request_kind_check");
    }
    const note = args.p_requester_note ?? undefined;
    if (note !== undefined && charLength(note) > 4000) {
      checkViolation("privacy_requests", "privacy_requests_requester_note_check");
    }
    await assertNoPendingAccountDeletion(ctx, userId);

    const duplicate = await ctx.db
      .query("privacy_requests")
      .withIndex("by_uuid", (q) => q.eq("id", id))
      .unique();
    if (duplicate) uniqueViolation("privacy_requests_pkey");
    // Two devices can file the same request at once. The app already shows an open request of
    // the same kind instead of filing another, so return it. Deletion keeps the SQL unique index error.
    for (const status of ["submitted", "verifying", "processing"] as const) {
      const open = await ctx.db
        .query("privacy_requests")
        .withIndex("by_user_id_request_kind_status", (q) =>
          q.eq("user_id", userId).eq("request_kind", kind).eq("status", status),
        )
        .first();
      if (!open) continue;
      if (kind === "deletion") uniqueViolation("privacy_requests_active_deletion_user_idx");
      return privacyRequestRow(open);
    }

    if (kind === "correction") await consumeRateLimit(ctx, "correctionRequest", userId);
    const now = nowIso();
    await ctx.db.insert("privacy_requests", {
      id,
      user_id: userId,
      request_kind: kind,
      status: "submitted",
      requested_at: now,
      requester_note: note,
      revision: 1,
      created_at: now,
      updated_at: now,
    });
    // A deletion request needs nobody: the account deletion job carries it out.
    if (kind === "correction") await alertAdminsOfNewCase(ctx, "correction_request");
    const row = await ctx.db
      .query("privacy_requests")
      .withIndex("by_uuid", (q) => q.eq("id", id))
      .unique();
    return privacyRequestRow(row!);
  },
});

// ---- account deletion ----

export const request_account_deletion = mutation({
  args: {},
  handler: async (ctx) => {
    const userId = await requireUserIdIncludingDeleted(ctx);
    const identity = (await ctx.auth.getUserIdentity())!;
    return await requestAccountDeletion(ctx, userId, authProviderFromIdentity(identity));
  },
});

/**
 * Deletes the caller's account: tombstones the data, revokes Sign in with Apple when the account
 * uses it, and deletes the Clerk user. `appleAuthorizationCode` is a fresh code from Sign in with
 * Apple, needed to revoke the token.
 *
 * Returns `{ requestId, authDeleteStatus, appleRevocation, requiresManualAppleRevocation,
 * revocationErrorCode? }`. `authDeleteStatus` is `completed` or `queued` (a background job
 * finishes the Clerk deletion). Fails with `not_signed_in` or `account_deletion_failed`.
 */
export const delete_account = action({
  args: { appleAuthorizationCode: v.optional(v.union(v.null(), v.string())) },
  handler: async (ctx, args) => await runDeleteAccount(ctx, args.appleAuthorizationCode),
});

// ---- linked sign-in methods ----

/**
 * Records which provider the account deletion has to care about. A person can
 * link both Apple and Google to one account. Apple wins when it is linked,
 * because only Apple has a revocation duty. Without Apple, Google is recorded.
 */
export const record_sign_in_methods = internalMutation({
  args: { clerk_user_id: v.string(), providers: v.array(v.union(v.literal("apple"), v.literal("google"))) },
  handler: async (ctx, args): Promise<{ auth_provider: string }> => {
    const user = await ctx.db
      .query("users")
      .withIndex("by_clerk_user_id", (q) => q.eq("clerk_user_id", args.clerk_user_id))
      .unique();
    if (!user) {
      return fail("42501", "authenticated user required");
    }
    const authProvider = args.providers.includes("apple")
      ? "apple"
      : args.providers.includes("google")
        ? "google"
        : user.auth_provider;
    if (user.auth_provider !== authProvider) {
      await ctx.db.patch(user._id, { auth_provider: authProvider });
    }
    return { auth_provider: authProvider };
  },
});

/**
 * Takes one of the caller's tries at `sync_sign_in_methods`, before the action asks Clerk. A Clerk
 * user without an active Paeonia account has nothing to record and spends nothing.
 */
export const take_sign_in_methods_sync = internalMutation({
  args: { clerk_user_id: v.string() },
  handler: async (ctx, args): Promise<null> => {
    if (!(await activeUserIdForSubject(ctx, args.clerk_user_id))) {
      return fail("42501", "authenticated user required");
    }
    await consumeRateLimit(ctx, "signInMethodsSync", args.clerk_user_id);
    await consumeGlobalRateLimit(ctx, "clerkApi");
    return null;
  },
});

/**
 * Called by the app after the person links or unlinks Apple or Google. It asks
 * Clerk, which is the source of truth, and stores the result in
 * `users.auth_provider`, so account deletion still revokes Apple when the
 * Clerk lookup fails at that moment. Fails with `sign_in_methods_unavailable`
 * when Clerk cannot be reached.
 */
export const sync_sign_in_methods = action({
  args: {},
  handler: async (ctx): Promise<{ auth_provider: string }> => {
    const identity = await ctx.auth.getUserIdentity();
    if (!identity) {
      return fail("not_signed_in", "Invalid session");
    }
    await ctx.runMutation(internal.identity.take_sign_in_methods_sync, { clerk_user_id: identity.subject });
    const providers = await fetchLinkedSignInProviders(identity.subject);
    if (providers === null) {
      return fail("sign_in_methods_unavailable", "Could not read the linked sign-in methods");
    }
    return await ctx.runMutation(internal.identity.record_sign_in_methods, {
      clerk_user_id: identity.subject,
      providers: [...providers],
    });
  },
});
