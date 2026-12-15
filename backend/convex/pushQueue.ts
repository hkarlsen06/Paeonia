import { v, type Infer } from "convex/values";
import type { Doc } from "./_generated/dataModel";
import { internalMutation, internalQuery } from "./_generated/server";
import {
  isQuietNight,
  notificationStaleAt,
  readApnsConfig,
  type PreparedLiveActivityPush,
  type PreparedNotification,
  type PreparedWidgetPush,
} from "./lib/apns";
import type { WriterCtx } from "./lib/db";
import { canAccessCoupleContent, findCurrentCouple } from "./lib/access";
import { badgeCountForUser } from "./lib/badges";
import { encryptionRequired } from "./lib/encryption";
import { privateCollapseID, privatePushPayload, privateWidgetPayload, safeDeliveryError } from "./lib/notificationPrivacy";
import { getByUuid, withTouch } from "./lib/db";
import { dailyPartnerPushFollowsUp, isDailyPartnerPushKind, resolveDailyPartnerPush } from "./lib/dailyPartnerPush";
import { activitySaysYourTurn, GAME_PUSH_HOLD_MS } from "./lib/liveActivities";
import { liveActivityAlert, notificationAlertBody, notificationAlertTitle, notificationLocaleLanguage, subscriptionTrialReminderBody } from "./lib/notificationCopy";
import { notificationStillWanted } from "./lib/notificationState";
import { uuidArg } from "./lib/ids";
import { apnsEnvironment, GAME_KINDS } from "./lib/validators";
import {
  notificationPayloadIsSafe,
  preferenceAllows,
  reactionPreferenceAllows,
  rescheduleNotification,
  UNSAFE_PAYLOAD_ERROR,
} from "./lib/notifications";
import { nameAndSourceForViewer } from "./lib/partnerNames";
import { refreshStreakAfterDeviceTimeZoneChange } from "./lib/streaks";
import { addMs, isValidTimeZone, nowIso } from "./lib/time";
import { pushStatus } from "./lib/pushStatus";
import { PUSH_KINDS, PUSH_OUTBOX, reviveDrain, scheduleNextDrain, type PushKind } from "./lib/pushDrain";
import { isBusyNow } from "./lib/talkStatus";

// The database side of the APNs sends. `push:drain_pushes` takes the due rows of the three outbox
// tables in batches: `due_pushes` finds them, `claim_pushes` checks each one at send time and hands
// back what to send, and `record_pushes` stores what APNs said. `lib/pushDrain.ts` decides when a
// drain runs.

const TARGET_INELIGIBLE = "notification target is no longer eligible";
const OUT_OF_DATE = "notification is out of date";

const pushKind = v.union(v.literal("app"), v.literal("widget"), v.literal("liveactivity"));
type OutboxTable = (typeof PUSH_OUTBOX)[PushKind];

/** Due rows the drain takes per table and batch. One claim mutation checks all of them. */
const DRAIN_BATCH = 50;
/** Sends per row before it fails. Each failed send waits twice as long as the last before the next: 10, 20, 40 and 80 seconds. */
const MAX_SEND_ATTEMPTS = 5;
const FIRST_RETRY_MS = 10_000;
/**
 * How long a claimed row waits for its outcome before a drain takes it again. Longer than an
 * action may run, so a drain takes only rows whose drain died. Such a row goes out twice only
 * when its drain died between the send and the record.
 */
const CLAIM_LEASE_MS = 15 * 60_000;

/** `substring(btrim(text) for max)` that turns an empty result into undefined. */
function cleanText(value: string | null | undefined, max: number): string | undefined {
  const text = (value ?? "").trim();
  return text === "" ? undefined : Array.from(text).slice(0, max).join("");
}

/** The row when it is neither sent nor failed. */
async function pendingRow<T extends OutboxTable>(
  ctx: WriterCtx,
  table: T,
  outboxId: string,
): Promise<Doc<T> | null> {
  const row = await getByUuid(ctx, table, uuidArg(outboxId));
  return row && pushStatus({ sent_at: row.sent_at, failed_at: row.failed_at }) === "pending" ? row : null;
}

async function drop(
  ctx: WriterCtx,
  row: Doc<OutboxTable>,
  error: string,
): Promise<null> {
  await ctx.db.patch(row._id, { failed_at: nowIso(), last_error: error, next_attempt_at: undefined });
  return null;
}

/**
 * Port of the preference `case` in `claim_notification_batch`. A missing
 * preference row blocks the kinds that have a preference and allows the rest.
 */
function kindAllowed(row: Doc<"notification_outbox">, preference: Doc<"notification_preferences"> | null): boolean {
  switch (row.kind) {
    case "streak_reminder":
      return preference?.streak_reminders_enabled ?? false;
    case "question_time_reminder":
      return preference?.question_time_enabled ?? false;
    case "date_reminder":
      return preference?.date_reminders_enabled ?? false;
    case "daily_challenge_completed":
      return preference?.daily_challenge_enabled ?? false;
    case "partner_answered":
    case "topics_waiting":
      return preference?.partner_answered_enabled ?? false;
    case "widget_updated":
    case "widget_photo_updated":
      return row.apns_push_type !== "alert" || (preference?.widget_updates_enabled ?? false);
    case "location_updated":
      return preference?.location_updates_enabled ?? false;
    case "memory_created":
    case "story_posted":
      return preference?.memories_enabled ?? false;
    case "thread_message_sent":
    case "thread_message_deleted":
    case "missed_call":
    case "talk_asked":
    case "talk_answered":
      return preference?.messages_enabled ?? false;
    case "game_turn_ready":
    case "game_result":
    case "game_invite":
    case "game_turn_reminder":
      return preference?.games_enabled ?? false;
    case "reaction_added":
      return preference !== null && reactionPreferenceAllows(row.payload?.target_kind, preference);
    case "letter_arrived":
    case "letter_opened":
      return preference !== null && preferenceAllows(row.kind, row.apns_push_type, preference, row.payload);
    default:
      return true;
  }
}

/**
 * The app icon number an alert carries, read at send time. A badge-only push always carries it,
 * zero too. Any other alert carries it only when something waits, so it never clears the icon on
 * its own. Background pushes leave the icon alone.
 */
async function sendBadge(
  ctx: WriterCtx,
  row: Doc<"notification_outbox">,
  userId: string,
  badgeCache?: Map<string, Promise<number | null>>,
): Promise<number | null> {
  if (row.apns_push_type !== "alert") return null;
  let countPromise = badgeCache?.get(userId);
  if (!countPromise) {
    countPromise = badgeCountForUser(ctx, userId).catch(() => null);
    badgeCache?.set(userId, countPromise);
  }
  const count = await countPromise;
  if (count === null) {
    // A badge that cannot be counted leaves the icon as it is. The alert still goes.
    return null;
  }
  return row.kind === "badge_update" || count > 0 ? count : null;
}

/** Alerts that break through a Focus, which land quietly while the person shows as busy. */
const PASSIVE_WHILE_BUSY_KINDS: readonly string[] = ["talk_asked", "call_plan_reminder"];

/** The user picked the time of these alerts, so they keep their sound at night. */
const LOUD_AT_NIGHT_KINDS: readonly string[] = ["question_time_reminder", "call_plan_reminder"];

/**
 * Whether an alert should land quietly: when the phone had too many loud ones (`quiet`, set by
 * `insertNotificationOutbox`), when the person shows as busy and the alert would break through a
 * Focus, when it is night where the phone is, or when it is a daily
 * lane update that replaces a push this phone showed a moment ago (lib/dailyPartnerPush.ts). Night
 * uses the device's zone, else the profile zone. With neither, the alert keeps its sound rather than guess.
 */
async function deliverQuietly(
  ctx: WriterCtx,
  row: Doc<"notification_outbox">,
  device: Doc<"user_devices">,
): Promise<boolean> {
  if (row.apns_push_type !== "alert") return false;
  if (row.quiet) return true;
  if (PASSIVE_WHILE_BUSY_KINDS.includes(row.kind) && (await isBusyNow(ctx, device.user_id, nowIso()))) return true;
  if (LOUD_AT_NIGHT_KINDS.includes(row.kind)) return false;
  if (isDailyPartnerPushKind(row.kind) && (await dailyPartnerPushFollowsUp(ctx, row))) return true;
  return await isNightFor(ctx, device.user_id, device.time_zone_id);
}

/** Whether it is night in `timeZone`, or in the user's profile zone when that is no zone. */
async function isNightFor(ctx: WriterCtx, userId: string, timeZone?: string): Promise<boolean> {
  if (!isValidTimeZone(timeZone)) {
    const profile = await ctx.db
      .query("profiles")
      .withIndex("by_user_id", (q) => q.eq("user_id", userId))
      .unique();
    timeZone = profile?.time_zone_id;
  }
  return isValidTimeZone(timeZone) && isQuietNight(Date.now(), timeZone);
}

/** Whether the row is a turn or a result of a game whose Live Activity already says "Your turn" on the recipient's phone. */
async function heldByGameActivity(ctx: WriterCtx, row: Doc<"notification_outbox">, userId: string): Promise<boolean> {
  if (row.kind !== "game_turn_ready" && row.kind !== "game_result") return false;
  const kind = GAME_KINDS.find((item) => item === row.payload?.game_kind);
  return kind !== undefined && (await activitySaysYourTurn(ctx, userId, kind));
}

/**
 * The title an alert goes out with. The stored title was written when the row was queued, and it
 * may hold a name. A retry can run long after that, and the recipient may have changed or removed
 * their nickname for the partner since. So every alert with a title gets it written again for
 * the recipient now, whatever its kind. `sender_name` (lib/apns.ts) copies this title, so it stays
 * current too. A row without a title (a badge-only push) stays without one.
 */
async function freshTitle(
  ctx: WriterCtx,
  row: Doc<"notification_outbox">,
  device: Doc<"user_devices">,
): Promise<string | null> {
  if (row.apns_push_type !== "alert" || row.kind === "badge_update") return null;
  if (row.redaction_level === "generic") {
    return await notificationAlertTitle(ctx, device.user_id, row.kind, row.payload, device.locale, true);
  }
  if (row.title === undefined) return null;
  // An operator wrote this title, and it holds no name that could have changed.
  if (row.kind === "breach_notice") return row.title;
  return await notificationAlertTitle(ctx, device.user_id, row.kind, row.payload, device.locale);
}

/**
 * The body an alert goes out with. Most rows keep the body written when they were queued. The
 * trial reminder tells a payer who still waits for their partner that the partner hasn't joined,
 * so it is written again now. Waiting means in no couple and with an unexpired pending invite. A
 * partner who joined after the row was queued, or one who joined and later left, gets the ordinary body.
 */
async function freshBody(
  ctx: WriterCtx,
  row: Doc<"notification_outbox">,
  device: Doc<"user_devices">,
): Promise<string | null> {
  if (row.kind !== "subscription_trial_reminder") {
    if (row.redaction_level !== "generic") return row.body ?? null;
    return row.apns_push_type === "alert" ? notificationAlertBody(row.kind, row.payload, device.locale) : null;
  }
  const now = nowIso();
  const waitingForPartner =
    (await findCurrentCouple(ctx, device.user_id)) === null &&
    (await ctx.db
      .query("pairing_invites")
      .withIndex("by_created_by_user_id_status_expires_at", (q) =>
        q.eq("created_by_user_id", device.user_id).eq("status", "pending").gt("expires_at", now),
      )
      .first()) !== null;
  return subscriptionTrialReminderBody(row.payload, device.locale, waitingForPartner);
}

/**
 * Runs right before each send, so a row queued for later is checked when it is due. Fails the row
 * when its device is gone or disabled, the user turned its kind off, its couple or game turn no
 * longer needs it, or its reminder passed. A partner's daily answer push decides here what it says.
 * Returns what the send needs, or null. An alert sent at night, and a daily lane update, go out at
 * once but quietly (`deliverQuietly`).
 */
export async function prepareNotification(
  ctx: WriterCtx,
  outboxId: string,
  badgeCache?: Map<string, Promise<number | null>>,
): Promise<PreparedNotification | null> {
  let row = await pendingRow(ctx, "notification_outbox", outboxId);
  if (!row) return null;
  const device = await getByUuid(ctx, "user_devices", row.target_device_id);
  // A deleted device cascaded its outbox rows in Postgres, so a missing one is ineligible too.
  if (!device || device.disabled_at !== undefined || row.recipient_user_id !== device.user_id) {
    return await drop(ctx, row, TARGET_INELIGIBLE);
  }
  // A retry may have been queued before enrollment. Never reuse its copy or reaction.
  const generic = row.kind !== "breach_notice" &&
    (row.redaction_level === "generic" || await encryptionRequired(ctx, device.user_id));
  if (generic) {
    if (!notificationPayloadIsSafe(row.kind, row.payload)) return await drop(ctx, row, UNSAFE_PAYLOAD_ERROR);
    const payload = privatePushPayload(row.kind, row.payload);
    if (!payload) return await drop(ctx, row, UNSAFE_PAYLOAD_ERROR);
    const patch = {
      redaction_level: "generic" as const, payload, title: undefined, body: undefined,
      apns_collapse_id: privateCollapseID(row.apns_collapse_id),
      ...(row.kind === "date_reminder" ? {
        apns_collapse_id: "date-reminder", dedupe_key: `date_reminder:retry:${row.id}`,
      } : {}),
    };
    if (row.redaction_level !== "generic" || row.title || row.body || row.payload.emoji !== undefined
        || row.apns_collapse_id !== patch.apns_collapse_id) {
      await ctx.db.patch(row._id, patch);
    }
    row = { ...row, ...patch };
  }
  const preference = await ctx.db
    .query("notification_preferences")
    .withIndex("by_user_id", (q) => q.eq("user_id", device.user_id))
    .unique();
  let sendable = row;
  // A partner's daily answer push waits in a lane and picks its kind and copy now
  // (lib/dailyPartnerPush.ts). The row keeps what went out.
  if (isDailyPartnerPushKind(row.kind)) {
    const resolved = await resolveDailyPartnerPush(ctx, row, device.user_id, device.locale, (kind) =>
      kindAllowed({ ...row, kind }, preference),
    );
    if (!resolved.push) return await drop(ctx, row, resolved.reason === "ineligible" ? TARGET_INELIGIBLE : OUT_OF_DATE);
    await ctx.db.patch(row._id, resolved.push);
    sendable = { ...row, ...resolved.push };
  }
  // The payload goes to APNs whole, and the daily lane rewrites it after the insert checked it.
  if (!notificationPayloadIsSafe(sendable.kind, sendable.payload)) return await drop(ctx, row, UNSAFE_PAYLOAD_ERROR);
  if (!kindAllowed(sendable, preference)) return await drop(ctx, row, TARGET_INELIGIBLE);
  const now = nowIso();
  const still = await notificationStillWanted(ctx, sendable, device.user_id, now);
  if (!still.wanted) return await drop(ctx, row, still.reason === "ineligible" ? TARGET_INELIGIBLE : OUT_OF_DATE);
  // The activity rang for this move. The push asks again until the activity is gone, and goes out if the turn still waits then.
  if (await heldByGameActivity(ctx, sendable, device.user_id)) {
    await rescheduleNotification(ctx, row, addMs(now, GAME_PUSH_HOLD_MS));
    return null;
  }
  const staleAt = notificationStaleAt(sendable.payload);
  if (staleAt !== null && Date.parse(staleAt) <= Date.now()) return await drop(ctx, row, OUT_OF_DATE);
  const [title, body, deliver_quietly, badge] = await Promise.all([
    freshTitle(ctx, sendable, device),
    freshBody(ctx, sendable, device),
    deliverQuietly(ctx, sendable, device),
    sendBadge(ctx, sendable, device.user_id, badgeCache),
  ]);
  return {
    ...(generic ? { generic: true } : {}),
    outbox_id: row.id,
    target_device_id: row.target_device_id,
    push_token: device.push_token,
    apns_environment: row.apns_environment,
    apns_push_type: row.apns_push_type,
    apns_collapse_id: row.apns_collapse_id ?? null,
    title,
    body,
    payload: sendable.payload,
    deliver_quietly,
    badge,
    lock_screen_detail_level: preference?.lock_screen_detail_level ?? "private",
  };
}

/** Like `prepareNotification` for a WidgetKit push. Only the widget device is checked. */
export async function prepareWidgetPush(ctx: WriterCtx, outboxId: string): Promise<PreparedWidgetPush | null> {
  const row = await pendingRow(ctx, "widget_push_outbox", outboxId);
  if (!row) return null;
  const device = await getByUuid(ctx, "widget_push_devices", row.target_widget_device_id);
  if (!device || device.disabled_at !== undefined || row.recipient_user_id !== device.user_id) {
    return await drop(ctx, row, TARGET_INELIGIBLE);
  }
  const generic = await encryptionRequired(ctx, device.user_id);
  const payload = generic ? privateWidgetPayload(row.payload) : row.payload;
  const collapse = generic ? privateCollapseID(row.apns_collapse_id) : row.apns_collapse_id;
  if (generic && (Object.keys(row.payload).length !== 1 || payload.type !== row.payload.type || collapse !== row.apns_collapse_id)) {
    await ctx.db.patch(row._id, { payload, apns_collapse_id: collapse });
  }
  return {
    outbox_id: row.id,
    target_widget_device_id: device.id,
    widget_push_token: device.widget_push_token,
    apns_environment: row.apns_environment,
    apns_collapse_id: collapse ?? null,
    payload,
  };
}

/**
 * Like `prepareNotification` for an ActivityKit push. A start or an update goes out only while its
 * activity still runs, and carries the game the partner is in now and whose turn it is. A start also
 * needs the viewer to still have the couple and game pushes. A start and an alert carry the name the
 * viewer calls the partner. An end needs only its token, and names the game of its outbox row with no turn.
 */
export async function prepareLiveActivityPush(ctx: WriterCtx, outboxId: string): Promise<PreparedLiveActivityPush | null> {
  const row = await pendingRow(ctx, "live_activity_push_outbox", outboxId);
  if (!row) return null;
  const token = await getByUuid(ctx, "live_activity_tokens", row.target_token_id);
  if (!token || token.user_id !== row.recipient_user_id) return await drop(ctx, row, TARGET_INELIGIBLE);
  let shown: Pick<PreparedLiveActivityPush, "game_kind" | "turn"> = { game_kind: row.game_kind, turn: "none" };
  let start: PreparedLiveActivityPush["start"] = null;
  let alert: PreparedLiveActivityPush["alert"] = null;
  if (row.event !== "end") {
    const activity = await getByUuid(ctx, "game_live_activities", row.activity_id);
    if (!activity) return await drop(ctx, row, OUT_OF_DATE);
    if (activity.viewer_user_id !== token.user_id || !(await canAccessCoupleContent(ctx, token.user_id, activity.couple_id))) {
      return await drop(ctx, row, TARGET_INELIGIBLE);
    }
    shown = { game_kind: activity.game_kind, turn: activity.turn };
    if (row.event === "start") {
      const preference = await ctx.db
        .query("notification_preferences")
        .withIndex("by_user_id", (q) => q.eq("user_id", token.user_id))
        .unique();
      if (!(preference?.games_enabled ?? false)) {
        return await drop(ctx, row, TARGET_INELIGIBLE);
      }
    }
    const alerts = row.delivery === "alert" || row.delivery === "ring";
    if (row.event === "start" || alerts) {
      const partnerName = await shortPartnerName(ctx, token.user_id, activity.partner_user_id);
      if (row.event === "start") start = { partner_name: partnerName ?? "" };
      if (alerts) {
        const words = liveActivityAlert(activity.game_kind, activity.turn, partnerName, notificationLocaleLanguage(token.locale));
        // A ring takes the place of the turn push, so it keeps that push's night rule.
        alert = { ...words, sound: row.delivery === "ring" && !(await isNightFor(ctx, token.user_id)) };
      }
    }
  }
  return {
    outbox_id: row.id,
    target_token_id: token.id,
    token: token.token,
    apns_environment: token.apns_environment,
    activity_id: row.activity_id,
    event: row.event,
    quiet: row.delivery === "quiet",
    alert,
    ...shown,
    queued_at: row.created_at,
    start,
  };
}

/** What the viewer calls the partner, as short as the Dynamic Island needs: a nickname whole, an account name's first word. */
async function shortPartnerName(ctx: WriterCtx, viewerUserId: string, partnerUserId: string): Promise<string | null> {
  const { name, usesNickname } = await nameAndSourceForViewer(ctx, viewerUserId, partnerUserId);
  if (name === null || usesNickname) return name;
  return name.trim().split(/\s+/)[0] || null;
}

/** What the drain sends: one due row, checked at send time. */
export type ClaimedPush =
  | { kind: "app"; push: PreparedNotification }
  | { kind: "widget"; push: PreparedWidgetPush }
  | { kind: "liveactivity"; push: PreparedLiveActivityPush };

const queuedPush = v.object({ kind: pushKind, outbox_id: v.string() });
export type QueuedPush = Infer<typeof queuedPush>;

/** Due rows, oldest first, up to `DRAIN_BATCH` of each table. A row is due from its `next_attempt_at`. */
export const due_pushes = internalQuery({
  args: {},
  handler: async (ctx): Promise<QueuedPush[]> => {
    const now = nowIso();
    const groups = await Promise.all(
      PUSH_KINDS.map(async (kind) => {
        const rows = await ctx.db
          .query(PUSH_OUTBOX[kind])
          .withIndex("by_next_attempt_at", (q) => q.gte("next_attempt_at", "").lte("next_attempt_at", now))
          .take(DRAIN_BATCH);
        return rows.map((row) => ({ kind, outbox_id: row.id }) satisfies QueuedPush);
      }),
    );
    return groups.flat();
  },
});

/** Runs the send-time check of a claimed row. */
async function prepare(
  ctx: WriterCtx,
  push: QueuedPush,
  badgeCache?: Map<string, Promise<number | null>>,
): Promise<ClaimedPush | null> {
  switch (push.kind) {
    case "app": {
      const prepared = await prepareNotification(ctx, push.outbox_id, badgeCache);
      return prepared && { kind: "app", push: prepared };
    }
    case "widget": {
      const prepared = await prepareWidgetPush(ctx, push.outbox_id);
      return prepared && { kind: "widget", push: prepared };
    }
    case "liveactivity": {
      const prepared = await prepareLiveActivityPush(ctx, push.outbox_id);
      return prepared && { kind: "liveactivity", push: prepared };
    }
  }
}

/**
 * Takes each row that is still due, counts a send attempt, and runs its send-time check. A row
 * that passes is returned and leased for `CLAIM_LEASE_MS`, so no other drain sends it. A row
 * whose drain died without an outcome comes back after the lease, and fails once it had all its
 * attempts. A check that throws counts as a failed send.
 */
export const claim_pushes = internalMutation({
  args: { pushes: v.array(queuedPush) },
  handler: async (ctx, { pushes }): Promise<ClaimedPush[]> => {
    const now = nowIso();
    const claimed: ClaimedPush[] = [];
    const badgeCache = new Map<string, Promise<number | null>>();
    for (const push of pushes) {
      const row = await getByUuid(ctx, PUSH_OUTBOX[push.kind], uuidArg(push.outbox_id));
      if (row?.next_attempt_at === undefined || row.next_attempt_at > now) continue;
      if (pushStatus(row) !== "pending") {
        await ctx.db.patch(row._id, { next_attempt_at: undefined });
        continue;
      }
      const attempts = row.send_attempts ?? 0;
      if (attempts >= MAX_SEND_ATTEMPTS) {
        await failRow(ctx, push, row.last_error ?? "delivery was interrupted");
        continue;
      }
      await ctx.db.patch(row._id, { send_attempts: attempts + 1, next_attempt_at: addMs(now, CLAIM_LEASE_MS) });
      try {
        const prepared = await prepare(ctx, push, badgeCache);
        if (prepared) claimed.push(prepared);
      } catch (error) {
        await retryOrFail(ctx, push, errorText(error));
      }
    }
    return claimed;
  },
});

const sendOutcome = v.union(
  v.object({
    kind: pushKind,
    outbox_id: v.string(),
    status: v.literal("sent"),
    device_id: v.string(),
    provider_message_id: v.optional(v.string()),
    /** The host APNs accepted, when it differs from the one the row was queued for. */
    confirmed_environment: v.optional(apnsEnvironment),
  }),
  v.object({
    kind: pushKind,
    outbox_id: v.string(),
    status: v.literal("refused"),
    device_id: v.string(),
    error: v.string(),
    /** `dead`: the token is gone. `rejected`: APNs refused the token for itself alone (`sendWithEnvironmentFallback`). */
    token: v.union(v.literal("dead"), v.literal("rejected")),
  }),
  /** The send failed some other way, and is tried again. */
  v.object({ kind: pushKind, outbox_id: v.string(), status: v.literal("failed"), error: v.string() }),
  /** `claim_pushes` itself failed for this row, so the attempt is counted here. */
  v.object({ kind: pushKind, outbox_id: v.string(), status: v.literal("unclaimed"), error: v.string() }),
);
export type SendOutcome = Infer<typeof sendOutcome>;

/**
 * Records what APNs said for a batch of claimed rows, in one mutation. A refused token is not
 * tried again: the row fails and the device retires, at once for a dead token and after a few
 * refusals in a row otherwise. Any other failure is tried again later until the attempts run out.
 */
export const record_pushes = internalMutation({
  args: { outcomes: v.array(sendOutcome) },
  handler: async (ctx, { outcomes }) => {
    for (const outcome of outcomes) await recordOutcome(ctx, outcome);
    return null;
  },
});

async function recordOutcome(ctx: WriterCtx, outcome: SendOutcome): Promise<void> {
  switch (outcome.status) {
    case "unclaimed": {
      const row = await pendingRow(ctx, PUSH_OUTBOX[outcome.kind], outcome.outbox_id);
      if (row) await ctx.db.patch(row._id, { send_attempts: (row.send_attempts ?? 0) + 1 });
      await retryOrFail(ctx, outcome, outcome.error);
      return;
    }
    case "failed":
      await retryOrFail(ctx, outcome, outcome.error);
      return;
    case "sent":
    case "refused":
      break;
  }
  // What APNs said about the device holds even when the row is gone.
  if (outcome.kind === "liveactivity") {
    await finishLiveActivityPush(ctx, outcome);
  } else {
    if (outcome.status === "sent" && outcome.confirmed_environment) {
      await persistDeviceEnvironment(ctx, outcome.kind, outcome.device_id, outcome.confirmed_environment);
    }
    if (outcome.status === "refused" && outcome.token === "dead") await disableDevice(ctx, outcome.kind, outcome.device_id);
    else await countDeviceRejection(ctx, outcome.kind, outcome.device_id, outcome.status === "refused");
  }
  const row = await pendingRow(ctx, PUSH_OUTBOX[outcome.kind], outcome.outbox_id);
  if (!row) return;
  const now = nowIso();
  await ctx.db.patch(
    row._id,
    outcome.status === "sent"
      ? {
          sent_at: now,
          provider_message_id: cleanText(outcome.provider_message_id, Infinity),
          last_error: undefined,
          next_attempt_at: undefined,
        }
      : { failed_at: now, last_error: cleanError(outcome.error), next_attempt_at: undefined },
  );
}

/** Tries the row again after its backoff, or fails it when it had all its attempts. */
async function retryOrFail(ctx: WriterCtx, push: QueuedPush, error: string): Promise<void> {
  const row = await pendingRow(ctx, PUSH_OUTBOX[push.kind], push.outbox_id);
  if (!row) return;
  const attempts = row.send_attempts ?? 0;
  if (attempts >= MAX_SEND_ATTEMPTS) {
    await failRow(ctx, push, error);
    return;
  }
  const backoff = FIRST_RETRY_MS * 2 ** Math.max(0, attempts - 1);
  await ctx.db.patch(row._id, { next_attempt_at: addMs(nowIso(), backoff), last_error: cleanError(error) });
}

async function failRow(ctx: WriterCtx, push: QueuedPush, error: string): Promise<void> {
  if (push.kind === "liveactivity") await releaseEndedActivityToken(ctx, push.outbox_id);
  const row = await pendingRow(ctx, PUSH_OUTBOX[push.kind], push.outbox_id);
  if (row) await ctx.db.patch(row._id, { failed_at: nowIso(), last_error: cleanError(error), next_attempt_at: undefined });
}

function cleanError(error: string): string {
  return safeDeliveryError(error);
}

function errorText(error: unknown): string {
  return error instanceof Error ? error.message : String(error);
}

/** The drain ends: the next run goes at the earliest pending push. */
export const drain_finished = internalMutation({
  args: {},
  handler: async (ctx) => {
    await scheduleNextDrain(ctx);
    return null;
  },
});

/**
 * Watchdog cron. Starts a drain for pushes that wait while no run is due or running, which
 * happens only after a drain died. A backend without APNs keys sends nothing, so it starts none.
 */
export const revive_push_drain = internalMutation({
  args: {},
  handler: async (ctx) => {
    if (readApnsConfig(process.env).missing.length > 0) return null;
    await reviveDrain(ctx);
    return null;
  },
});

/**
 * Records an ActivityKit send. A dead token is deleted, since iOS hands out a new one. The token
 * of an activity that got its end is deleted too, because nothing goes to that activity again.
 */
async function finishLiveActivityPush(
  ctx: WriterCtx,
  outcome: Extract<SendOutcome, { status: "sent" | "refused" }>,
): Promise<void> {
  const token = await getByUuid(ctx, "live_activity_tokens", outcome.device_id);
  if (token && outcome.status === "refused" && outcome.token === "dead") {
    await ctx.db.delete(token._id);
  } else if (token && outcome.status === "sent" && outcome.confirmed_environment) {
    await ctx.db.patch(token._id, { apns_environment: outcome.confirmed_environment, updated_at: nowIso() });
  }
  await releaseEndedActivityToken(ctx, outcome.outbox_id);
}

/** Deletes the activity token an end push went to, whether the end arrived or not. */
async function releaseEndedActivityToken(ctx: WriterCtx, outboxId: string): Promise<void> {
  const row = await pendingRow(ctx, "live_activity_push_outbox", outboxId);
  if (row?.event !== "end") return;
  const token = await getByUuid(ctx, "live_activity_tokens", row.target_token_id);
  if (token?.kind === "update") await ctx.db.delete(token._id);
}

async function persistDeviceEnvironment(
  ctx: WriterCtx,
  kind: "app" | "widget",
  deviceId: string,
  environment: "sandbox" | "production",
): Promise<void> {
  const id = uuidArg(deviceId);
  if (kind === "app") {
    const device = await getByUuid(ctx, "user_devices", id);
    if (device) await ctx.db.patch(device._id, withTouch(device, { apns_environment: environment }));
  } else {
    const device = await getByUuid(ctx, "widget_push_devices", id);
    if (device) await ctx.db.patch(device._id, withTouch(device, { apns_environment: environment }));
  }
}

/** Refusals in a row that retire a device. More than one, so a mistake in the server's settings, which refuses every phone, costs a few failed pushes before it is found. */
const DEVICE_REJECTIONS_TO_RETIRE = 3;

/**
 * Counts a push that APNs refused for the token alone, and retires the device at the third in a
 * row. A push that went out starts the count again. A device the app registers again keeps its
 * count, so a token that is still refused retires at its next refusal.
 */
async function countDeviceRejection(ctx: WriterCtx, kind: "app" | "widget", deviceId: string, rejected: boolean) {
  const id = uuidArg(deviceId);
  const device = kind === "app" ? await getByUuid(ctx, "user_devices", id) : await getByUuid(ctx, "widget_push_devices", id);
  if (!device) return;
  if (!rejected) {
    if (device.push_failures !== undefined) await ctx.db.patch(device._id, { push_failures: undefined });
    return;
  }
  const failures = (device.push_failures ?? 0) + 1;
  await ctx.db.patch(device._id, { push_failures: failures });
  if (failures >= DEVICE_REJECTIONS_TO_RETIRE) await disableDevice(ctx, kind, deviceId);
}

async function disableDevice(ctx: WriterCtx, kind: "app" | "widget", deviceId: string): Promise<void> {
  const id = uuidArg(deviceId);
  const now = nowIso();
  if (kind === "app") {
    const device = await getByUuid(ctx, "user_devices", id);
    if (!device || device.disabled_at !== undefined) return;
    await ctx.db.patch(device._id, withTouch(device, { disabled_at: now }));
    await refreshStreakAfterDeviceTimeZoneChange(
      ctx,
      device.user_id,
      { time_zone_id: device.time_zone_id, last_seen_at: device.last_seen_at, disabled_at: now },
      { time_zone_id: device.time_zone_id, last_seen_at: device.last_seen_at, disabled_at: null },
    );
  } else {
    const device = await getByUuid(ctx, "widget_push_devices", id);
    if (device && device.disabled_at === undefined) {
      await ctx.db.patch(device._id, withTouch(device, { disabled_at: now }));
    }
  }
}

/**
 * Clears the PushKit tokens APNs called dead when a call rang (`push:send_call_ring`). The device
 * keeps its alert token, so its other pushes go on. A token the phone replaced since is kept.
 */
export const clear_dead_voip_tokens = internalMutation({
  args: { devices: v.array(v.object({ device_id: v.string(), voip_push_token: v.string() })) },
  handler: async (ctx, args) => {
    for (const dead of args.devices) {
      const device = await getByUuid(ctx, "user_devices", uuidArg(dead.device_id));
      if (device?.voip_push_token !== dead.voip_push_token) continue;
      await ctx.db.patch(device._id, withTouch(device, { voip_push_token: undefined }));
    }
    return null;
  },
});
