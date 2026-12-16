// Pure APNs helpers: request builders, provider JWT, and the sandbox/production
// fallback. The HTTP/2 transport lives in push.ts ("use node").

import { addMs, localWallClockMs } from "./time";
import type { GameKind } from "./games";
import type { GameTurn } from "./liveActivities";
import type { NotificationKind } from "./notifications";
import { privateDevicePayload, safeDeliveryError } from "./notificationPrivacy";

export type ApnsEnvironment = "sandbox" | "production";

export type PreparedNotification = {
  /** A protected account uses generic copy and never asks the extension to attach personal details. */
  generic?: boolean;
  outbox_id: string;
  target_device_id: string;
  push_token: string;
  apns_environment: ApnsEnvironment;
  apns_push_type: "alert" | "background";
  apns_collapse_id: string | null;
  title: string | null;
  body: string | null;
  payload: Record<string, unknown>;
  /** Night where the phone is, or an update to a daily push the phone shows, so the alert lands without sound or a lit screen. */
  deliver_quietly: boolean;
  /** The app icon number at send time (lib/badges.ts), or null to leave the icon as it is. */
  badge: number | null;
  /** The recipient's choice at send time. "descriptive" lets the lock screen keep the title when iOS hides previews. */
  lock_screen_detail_level: LockScreenDetailLevel;
};

/**
 * What the lock screen shows when iOS hides previews. "private" shows only the category line, such as
 * "New message". "descriptive" also keeps the title, which names the partner and what they did and
 * never holds anything they wrote.
 */
export type LockScreenDetailLevel = "private" | "descriptive";

/** A badge-only push (`queueBadgeUpdate` in lib/badges.ts): it changes the app icon number and shows nothing. */
export function isBadgeUpdate(notification: PreparedNotification): boolean {
  return notification.payload.type === "badge_update";
}

export type PreparedWidgetPush = {
  outbox_id: string;
  target_widget_device_id: string;
  widget_push_token: string;
  apns_environment: ApnsEnvironment;
  apns_collapse_id: string | null;
  payload: Record<string, unknown>;
};

export type ApnsSendRequest = {
  token: string;
  preferredEnvironment: ApnsEnvironment;
  topic: string;
  pushType: string;
  priority?: "5" | "10";
  expiration?: string;
  collapseId?: string | null;
  body: string;
};

export type ApnsSendResult = {
  ok: boolean;
  providerMessageId?: string;
  environment?: ApnsEnvironment;
  invalidToken?: boolean;
  /** APNs refused this token alone, and sending it again cannot help (`DEVICE_REJECTIONS`). */
  deviceRejected?: boolean;
  error?: string;
};

export type ApnsHttpResponse = { status: number; apnsId?: string; reason?: string };

/** One APNs HTTP request and the provider token it needs. Tests replace it. */
export type ApnsTransport = {
  providerToken(environment: ApnsEnvironment): Promise<string>;
  post(
    environment: ApnsEnvironment,
    jwt: string,
    request: ApnsSendRequest,
  ): Promise<ApnsHttpResponse>;
};

export const DEFAULT_BUNDLE_ID = "no.paeonia.app";
/** Refresh well under the 60 minute APNs cap. */
export const PROVIDER_TOKEN_MAX_AGE_SECONDS = 2400;

/** Local hour, inclusive, when night starts for alerts. */
export const QUIET_NIGHT_START_HOUR = 22;
/** Local hour, exclusive, when night ends for alerts. */
export const QUIET_NIGHT_END_HOUR = 7;

/** True when `instant` falls between 22:00 and 07:00 on the local clock in `timeZone`. */
export function isQuietNight(instant: string | number, timeZone: string): boolean {
  const ms = typeof instant === "number" ? instant : Date.parse(instant);
  const hour = new Date(localWallClockMs(ms, timeZone)).getUTCHours();
  return hour >= QUIET_NIGHT_START_HOUR || hour < QUIET_NIGHT_END_HOUR;
}

/**
 * Alert kinds that `NotificationService` upgrades into communication notifications
 * (`ios/PaeoniaNotificationService/NotificationService.swift`). Keep the two lists the same so
 * iOS only launches the extension for alerts it actually rewrites.
 */
const COMMUNICATION_ALERT_KINDS: ReadonlySet<unknown> = new Set(["widget_updated", "thread_message_sent"]);

/**
 * Background rows wake the app to sync. Alert rows show a localized lock-screen
 * banner. The title is written for the recipient when the send is prepared (`freshTitle` in pushQueue.ts),
 * the body when the row was queued.
 * The payload privacy rules were applied at queue time, so this adds only `aps`.
 */
export function buildAppApsPayload(notification: PreparedNotification): Record<string, unknown> {
  const payload = notification.generic ? privateDevicePayload(notification.payload) : notification.payload;
  if (notification.apns_push_type === "background") {
    return { aps: { "content-available": 1 }, ...payload };
  }
  if (isBadgeUpdate(notification)) {
    return { aps: { badge: notification.badge ?? 0, "content-available": 1 }, type: "badge_update" };
  }
  // A row without a body shows its title alone, never an empty line.
  const alert: Record<string, string> = {};
  if (notification.title) alert.title = notification.title;
  if (notification.body) alert.body = notification.body;
  const interruption = alertInterruption(notification);
  // `mutable-content` lets the Notification Service Extension upgrade communication
  // alerts. `content-available` also wakes the app so the alert path refreshes widget
  // data even if the separate silent push is throttled.
  return {
    aps: {
      alert,
      ...interruption,
      ...(!notification.generic && COMMUNICATION_ALERT_KINDS.has(payload.type) ? { "mutable-content": 1 } : {}),
      "content-available": 1,
      ...notificationGrouping(notification.payload, notification.lock_screen_detail_level),
      ...(notification.badge === null ? {} : { badge: notification.badge }),
    },
    ...payload,
    sender_name: notification.generic ? undefined : notification.title ?? undefined,
    notification_id: notification.outbox_id,
    notification_expires_at: notificationStaleAt(notification.payload) ?? undefined,
  };
}

/**
 * Kinds that may break through a Focus, each with its sound. They need the app's
 * `com.apple.developer.usernotifications.time-sensitive` entitlement. An ask to talk rings like any
 * alert, and a planned call's reminder with the sound a call rings with (`CallSound.ring` in the app).
 */
const TIME_SENSITIVE_SOUNDS: Partial<Record<string, string>> = {
  talk_asked: "default",
  call_plan_reminder: "CallSoundRing.caf",
};

/**
 * How an alert interrupts. A quiet one is passive with no sound, so it waits in Notification Center
 * instead of waking the phone. A time-sensitive kind breaks through a Focus. Any other alert plays
 * the default sound.
 */
function alertInterruption(notification: PreparedNotification): Record<string, string> {
  if (notification.deliver_quietly) return { "interruption-level": "passive" };
  const sound = typeof notification.payload.type === "string" ? TIME_SENSITIVE_SOUNDS[notification.payload.type] : undefined;
  return sound === undefined ? { sound: "default" } : { sound, "interruption-level": "time-sensitive" };
}

/**
 * The category of each alert kind. The app registers one `UNNotificationCategory` per value
 * (`PaeoniaNotificationCategory`), which gives the lock screen a short line such as "New message"
 * when Show Previews is off, plus a `.detail` twin for recipients who chose "descriptive". Keep the two
 * lists the same.
 */
const NOTIFICATION_CATEGORY: Record<
  Exclude<
    NotificationKind,
    "location_updated" | "location_pause_ended" | "battery_wake" | "badge_update" | "thread_message_deleted"
  >,
  string
> = {
  thread_message_sent: "message",
  // Its own category, because a call row takes a typed reply but no heart.
  missed_call: "call",
  // Now, In 10 min and Tonight.
  talk_asked: "talk",
  // No buttons: the planned call's reminder brings the Call button at the time.
  talk_answered: "partner",
  // One button, Call.
  call_plan_reminder: "callPlan",
  widget_updated: "drawing",
  widget_photo_updated: "partner",
  partner_answered: "answer",
  daily_challenge_completed: "answer",
  topics_waiting: "answer",
  game_turn_ready: "game",
  game_turn_reminder: "game",
  game_invite: "game",
  game_result: "game",
  memory_created: "partner",
  story_posted: "partner",
  letter_arrived: "partner",
  letter_opened: "partner",
  location_sharing_started: "partner",
  reaction_added: "partner",
  partner_joined: "partner",
  relationship_restore: "partner",
  pairing_invite_reminder: "reminder",
  data_export_ready: "account",
  subscription_payment_failed: "account",
  subscription_ending: "account",
  subscription_running: "account",
  admin_case_opened: "account",
  problem_report_replied: "account",
  breach_notice: "account",
  question_time_reminder: "reminder",
  date_reminder: "reminder",
  streak_reminder: "reminder",
  subscription_trial_reminder: "reminder",
};

/**
 * The stack an alert joins in Notification Center. A chat stacks by its thread and a game by its
 * kind. The notification service extension keeps this id, and the app reads the `widget` id to
 * spot a drawing alert. Null for a kind without a stack.
 */
export function notificationThreadId(payload: Record<string, unknown>): string | null {
  switch (payload.type) {
    case "thread_message_sent":
    case "missed_call":
    case "talk_asked":
    case "talk_answered":
      return typeof payload.thread_id === "string" ? `chat:${payload.thread_id}` : "chat";
    case "game_turn_ready":
    case "game_turn_reminder":
    case "game_invite":
    case "game_result":
      return typeof payload.game_kind === "string" ? `game:${payload.game_kind}` : "game";
    case "widget_updated":
      return "widget";
    case "widget_photo_updated":
      return "widget-photo";
    case "partner_answered":
    case "daily_challenge_completed":
    case "question_time_reminder":
      return "daily";
    case "date_reminder":
      return "dates";
    case "call_plan_reminder":
      return "call-plans";
    case "topics_waiting":
      return "topics";
    case "memory_created":
      return "memories";
    case "story_posted":
      return "stories";
    case "letter_arrived":
    case "letter_opened":
      return "letters";
    case "reaction_added":
      return "reactions";
    case "partner_joined":
    case "relationship_restore":
    case "pairing_invite_reminder":
      return "pairing";
    case "streak_reminder":
      return "streak";
    case "subscription_trial_reminder":
    case "subscription_payment_failed":
    case "subscription_ending":
    case "subscription_running":
      return "subscription";
    default:
      return null;
  }
}

/**
 * The category of an alert for a recipient who chose "descriptive". The app registers each one next to
 * its plain category (`PaeoniaNotificationCategory.detailSuffix`) with the options that keep the title
 * on a locked screen with previews hidden.
 */
export const DESCRIPTIVE_CATEGORY_SUFFIX = ".detail";

/** The `thread-id` and `category` keys of an alert's `aps`, leaving out any it has no value for. */
function notificationGrouping(
  payload: Record<string, unknown>,
  level: LockScreenDetailLevel,
): Record<string, string> {
  const grouping: Record<string, string> = {};
  const threadId = notificationThreadId(payload);
  if (threadId) grouping["thread-id"] = threadId;
  const kind = payload.type;
  if (typeof kind === "string" && Object.hasOwn(NOTIFICATION_CATEGORY, kind)) {
    const category = NOTIFICATION_CATEGORY[kind as keyof typeof NOTIFICATION_CATEGORY];
    grouping.category = level === "descriptive" ? `${category}${DESCRIPTIVE_CATEGORY_SUFFIX}` : category;
  }
  return grouping;
}

/**
 * When a reminder stops being true: a streak reminder at its deadline, a trial
 * reminder when the trial ends, an ending reminder when access ends, a question time or date
 * reminder at the end of the user's local day.
 * The send drops expired rows. APNs uses the deadline for queued alert delivery (background and
 * badge-only pushes always use `apns-expiration: 0` so they never overwrite a queued alert); the
 * app also uses it to remove already delivered alerts. Stories expire after 24 hours, game invites
 * after 15 minutes, an ask to talk when it expires, its answer at the time they talk, and a
 * battery wake after 10 minutes. Null for kinds without a deadline.
 */
export function notificationStaleAt(payload: Record<string, unknown>): string | null {
  if (payload.type === "game_invite" && typeof payload.invite_sent_at === "string" &&
      !Number.isNaN(Date.parse(payload.invite_sent_at))) return addMs(payload.invite_sent_at, 15 * 60_000);
  const value =
    payload.type === "streak_reminder"
      ? payload.next_activity_deadline_at
      : payload.type === "subscription_trial_reminder"
        ? payload.trial_ends_at
        : payload.type === "subscription_ending"
          ? payload.ends_at
          : payload.type === "question_time_reminder" || payload.type === "date_reminder" || payload.type === "story_posted" ||
              payload.type === "talk_asked" || payload.type === "call_plan_reminder" || payload.type === "battery_wake"
            ? payload.expires_at
            : payload.type === "talk_answered"
              ? payload.planned_for
              : null;
  return typeof value === "string" && !Number.isNaN(Date.parse(value)) ? value : null;
}

export function buildAppRequest(notification: PreparedNotification, bundleId: string): ApnsSendRequest {
  const nonVisible = notification.apns_push_type === "background" || isBadgeUpdate(notification);
  const staleAt = nonVisible ? null : notificationStaleAt(notification.payload);
  return {
    token: notification.push_token,
    preferredEnvironment: notification.apns_environment,
    topic: bundleId,
    pushType: notification.apns_push_type,
    // A background or badge-only push shows nothing, so it never needs to wake the phone at once
    // and must expire immediately so APNs never stores it over a queued visible alert.
    priority: nonVisible ? "5" : "10",
    expiration: nonVisible
      ? "0"
      : staleAt === null
        ? undefined
        : String(Math.floor(Date.parse(staleAt) / 1000)),
    collapseId: notification.apns_collapse_id,
    body: JSON.stringify(buildAppApsPayload(notification)),
  };
}

export function buildWidgetApsPayload(notification: PreparedWidgetPush): Record<string, unknown> {
  return { aps: { "content-changed": true }, ...notification.payload };
}

export function buildWidgetRequest(notification: PreparedWidgetPush, bundleId: string): ApnsSendRequest {
  return {
    token: notification.widget_push_token,
    preferredEnvironment: notification.apns_environment,
    topic: `${bundleId}.push-type.widgets`,
    pushType: "widgets",
    priority: "10",
    expiration: "0",
    collapseId: notification.apns_collapse_id,
    body: JSON.stringify(buildWidgetApsPayload(notification)),
  };
}

/** One ActivityKit push, read when it is due (`prepareLiveActivityPush` in pushQueue.ts). */
export type PreparedLiveActivityPush = {
  outbox_id: string;
  target_token_id: string;
  token: string;
  apns_environment: ApnsEnvironment;
  activity_id: string;
  event: "start" | "update" | "end";
  /** Goes at priority 5: a refresh of the stale date, or an update the viewer cannot see. */
  quiet: boolean;
  /** Lights the screen and opens the Dynamic Island, with the default sound when `sound`. An Apple Watch shows the words. Null for a push that changes the activity with no sign. */
  alert: { title: string; body: string; sound: boolean } | null;
  game_kind: GameKind;
  turn: GameTurn;
  /** When the push was queued. iOS keeps the newest, and the stale and dismissal dates count from it. */
  queued_at: string;
  /** The attributes a start needs. Null for an update or an end. */
  start: { partner_name: string } | null;
};

/** The Swift type of the activity's attributes, `GameLiveActivityAttributes` in PaeoniaWidget/LiveActivity. */
export const LIVE_ACTIVITY_ATTRIBUTES_TYPE = "GameLiveActivityAttributes";
/**
 * A running activity shows its ended state this long after the last update it got. A start goes
 * stale after `LIVE_ACTIVITY_START_STALE_SECONDS`, so a phone that never registered the activity's
 * token, and so gets no update, shows the ended state soon. The update that follows the token's
 * registration moves it to this.
 */
export const LIVE_ACTIVITY_STALE_SECONDS = 15 * 60;
export const LIVE_ACTIVITY_START_STALE_SECONDS = 2 * 60;
/** An end waits at APNs for an offline phone as long as an activity can run. */
const LIVE_ACTIVITY_END_EXPIRATION_SECONDS = 8 * 3600;

/**
 * The `aps` of an ActivityKit push. `content-state` and `attributes` use the property names of the
 * Swift types, since iOS decodes them with the default JSON coding. Names the partner, the game
 * and whose turn it is, never a move.
 */
export function buildLiveActivityApsPayload(push: PreparedLiveActivityPush): Record<string, unknown> {
  const timestamp = Math.floor(Date.parse(push.queued_at) / 1000);
  const aps: Record<string, unknown> = {
    timestamp,
    event: push.event,
    "content-state": { gameKind: push.game_kind, phase: push.event === "end" ? "ended" : "playing", turn: push.turn },
  };
  if (push.event === "end") {
    // A date in the past takes the ended activity off the Lock Screen at once.
    aps["dismissal-date"] = timestamp;
  } else {
    aps["stale-date"] = timestamp + staleSeconds(push);
  }
  if (push.alert) {
    const { sound, ...words } = push.alert;
    // An ActivityKit alert names its sound inside the alert.
    aps.alert = sound ? { ...words, sound: "default" } : words;
  }
  if (push.start) {
    aps["attributes-type"] = LIVE_ACTIVITY_ATTRIBUTES_TYPE;
    aps.attributes = { activityID: push.activity_id, partnerName: push.start.partner_name };
    // Asks iOS for the activity's own token, which its updates and its end go to.
    aps["input-push-token"] = 1;
  }
  return { aps };
}

const staleSeconds = (push: PreparedLiveActivityPush) =>
  push.event === "start" ? LIVE_ACTIVITY_START_STALE_SECONDS : LIVE_ACTIVITY_STALE_SECONDS;

export function buildLiveActivityRequest(push: PreparedLiveActivityPush, bundleId: string): ApnsSendRequest {
  const timestamp = Math.floor(Date.parse(push.queued_at) / 1000);
  // A start or an update that cannot reach the phone before it would be stale is not worth sending.
  const lifetime = push.event === "end" ? LIVE_ACTIVITY_END_EXPIRATION_SECONDS : staleSeconds(push);
  return {
    token: push.token,
    preferredEnvironment: push.apns_environment,
    topic: `${bundleId}.push-type.liveactivity`,
    pushType: "liveactivity",
    priority: push.quiet ? "5" : "10",
    expiration: String(timestamp + lifetime),
    collapseId: null,
    body: JSON.stringify(buildLiveActivityApsPayload(push)),
  };
}

/** One ring of a call on one of the callee's phones, read when `start_call` schedules it (`prepare_call_ring` in calls.ts). */
export type PreparedCallRing = {
  device_id: string;
  voip_push_token: string;
  apns_environment: ApnsEnvironment;
  call_id: string;
  caller_user_id: string;
  /** What the callee calls the caller (`nameForViewer`), or null when no name is known. */
  caller_name: string | null;
  ring_expires_at: string;
  is_video: boolean;
};

/**
 * A PushKit push that rings the callee's phone. It holds ids, the ring deadline, whether the call
 * is a video call, and the callee's name for the caller, which the phone shows and keeps for its
 * next ring. APNs drops it at the ring deadline, because a late ring is worse than none.
 */
export function buildVoipRequest(ring: PreparedCallRing, bundleId: string): ApnsSendRequest {
  return {
    token: ring.voip_push_token,
    preferredEnvironment: ring.apns_environment,
    topic: `${bundleId}.voip`,
    pushType: "voip",
    priority: "10",
    expiration: String(Math.floor(Date.parse(ring.ring_expires_at) / 1000)),
    collapseId: null,
    body: JSON.stringify({
      type: "call",
      call_id: ring.call_id,
      caller_user_id: ring.caller_user_id,
      caller_name: ring.caller_name,
      ring_expires_at: ring.ring_expires_at,
      video: ring.is_video,
    }),
  };
}

/**
 * True for a device, VoIP, widget or Live Activity token the app may register: 20 to 200
 * lowercase hex characters, as the app sends them. Apple's tokens are at most 100 bytes, and
 * every device row and Live Activity token stores one. `apnsHeaders` puts the token into the
 * request path as it is.
 */
export function isApnsToken(token: string): boolean {
  return /^[0-9a-f]{20,200}$/.test(token);
}

/**
 * Active app devices, and active widget devices, one account keeps: a person's iPhone and iPad and
 * a phone or two they have not signed out of. Registering another turns off the one seen longest
 * ago (`register_user_device`, `register_widget_push_device`), so every push and time zone lookup
 * reads a few rows.
 */
export const MAX_ACTIVE_DEVICES_PER_USER = 5;

/** The HTTP/2 request headers, including the pseudo headers. */
export function apnsHeaders(jwt: string, request: ApnsSendRequest): Record<string, string> {
  const headers: Record<string, string> = {
    ":method": "POST",
    ":path": `/3/device/${request.token}`,
    authorization: `bearer ${jwt}`,
    "apns-topic": request.topic,
    "apns-push-type": request.pushType,
    "content-type": "application/json",
  };
  if (request.priority) headers["apns-priority"] = request.priority;
  if (request.expiration) headers["apns-expiration"] = request.expiration;
  if (request.collapseId) headers["apns-collapse-id"] = request.collapseId;
  return headers;
}

export function apnsHost(environment: ApnsEnvironment): string {
  return environment === "production" ? "api.push.apple.com" : "api.sandbox.push.apple.com";
}

/**
 * APNs reasons that are about the token alone: a token of another app. A wrong bundle id in the
 * server's settings gives the same answer for every phone, so a device retires only after several
 * of these in a row (`record_pushes`), and an outage or a key problem, which give other reasons,
 * never counts.
 */
const DEVICE_REJECTIONS = new Set(["DeviceTokenNotForTopic"]);

/** Preferred environment first, then the other host for mixed App Store and TestFlight installs. */
export function environmentOrder(preferred: ApnsEnvironment): ApnsEnvironment[] {
  return preferred === "sandbox" ? ["sandbox", "production"] : ["production", "sandbox"];
}

/**
 * Sends through the preferred host and falls back to the other one when APNs
 * says BadDeviceToken. A token is valid on exactly one host. 410 Unregistered,
 * or BadDeviceToken from both hosts, marks the token dead. BadDeviceToken from one
 * host while the other could not be asked (its provider token failed) is a server
 * problem, so the token stays and the send retries. A token APNs refuses for
 * itself alone (`DEVICE_REJECTIONS`) is not retried either. Any other failure
 * is not an environment mismatch, so the push drain retries it later.
 */
export async function sendWithEnvironmentFallback(
  request: ApnsSendRequest,
  transport: ApnsTransport,
): Promise<ApnsSendResult> {
  const order = environmentOrder(request.preferredEnvironment);
  let lastError = "no delivery attempt";
  let unreachedHostError: string | null = null;

  for (let index = 0; index < order.length; index += 1) {
    const environment = order[index];
    const isLastAttempt = index === order.length - 1;

    let jwt: string;
    try {
      jwt = await transport.providerToken(environment);
    } catch {
      lastError = "provider token unavailable";
      unreachedHostError = lastError;
      continue;
    }

    const response = await transport.post(environment, jwt, request);
    if (response.status === 200) {
      return { ok: true, providerMessageId: response.apnsId, environment };
    }

    const reason = safeDeliveryError(response.reason || `status ${response.status}`);
    lastError = reason;

    if (response.status === 400 && reason === "BadDeviceToken") {
      if (!isLastAttempt) continue;
      if (unreachedHostError) return { ok: false, error: unreachedHostError, environment };
      return { ok: false, error: reason, invalidToken: true, environment };
    }
    if (response.status === 410) {
      return { ok: false, error: reason, invalidToken: true, environment };
    }
    if (response.status === 400 && DEVICE_REJECTIONS.has(reason)) {
      return { ok: false, error: reason, deviceRejected: true, environment };
    }
    return { ok: false, error: reason, environment };
  }
  return { ok: false, error: lastError };
}

function base64url(bytes: Uint8Array): string {
  let binary = "";
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

function pemToDer(pem: string): ArrayBuffer {
  const base64 = pem
    .replace(/\\n/g, "\n")
    .replace(/-----BEGIN [^-]+-----/, "")
    .replace(/-----END [^-]+-----/, "")
    .replace(/\s+/g, "");
  const binary = atob(base64);
  const buffer = new ArrayBuffer(binary.length);
  const der = new Uint8Array(buffer);
  for (let index = 0; index < binary.length; index += 1) der[index] = binary.charCodeAt(index);
  return buffer;
}

export type ApnsCredentials = { keyId: string; teamId: string; privateKey: string };

/** ES256 provider JWT. */
export async function buildProviderJwt(credentials: ApnsCredentials, nowSeconds: number): Promise<string> {
  return await signEs256Jwt(
    { alg: "ES256", kid: credentials.keyId },
    { iss: credentials.teamId, iat: nowSeconds },
    credentials.privateKey,
  );
}

/**
 * A JWT signed with an Apple `.p8` key, for APNs and WeatherKit. WebCrypto signs ECDSA as raw r||s,
 * which is the JWS format.
 */
export async function signEs256Jwt(
  header: Record<string, string>,
  claims: Record<string, string | number>,
  privateKey: string,
): Promise<string> {
  const key = await crypto.subtle.importKey(
    "pkcs8",
    pemToDer(privateKey),
    { name: "ECDSA", namedCurve: "P-256" },
    false,
    ["sign"],
  );
  const encoder = new TextEncoder();
  const signingInput = `${base64url(encoder.encode(JSON.stringify(header)))}.${base64url(encoder.encode(JSON.stringify(claims)))}`;
  const signature = await crypto.subtle.sign({ name: "ECDSA", hash: "SHA-256" }, key, encoder.encode(signingInput));
  return `${signingInput}.${base64url(new Uint8Array(signature))}`;
}

export type ApnsEnv = Record<string, string | undefined>;

/** Reads the APNs settings. Sandbox falls back to the production key. Returns the missing names too. */
export function readApnsConfig(env: ApnsEnv): {
  production: ApnsCredentials;
  sandbox: ApnsCredentials;
  bundleId: string;
  missing: string[];
} {
  const keyId = env.APNS_KEY_ID ?? "";
  const teamId = env.APNS_TEAM_ID ?? "";
  const privateKey = env.APNS_PRIVATE_KEY ?? "";
  const missing = [
    !keyId ? "APNS_KEY_ID" : null,
    !teamId ? "APNS_TEAM_ID" : null,
    !privateKey ? "APNS_PRIVATE_KEY" : null,
  ].filter((name): name is string => name !== null);
  return {
    production: { keyId, teamId, privateKey },
    sandbox: {
      keyId: env.APNS_SANDBOX_KEY_ID || keyId,
      teamId,
      privateKey: env.APNS_SANDBOX_PRIVATE_KEY || privateKey,
    },
    bundleId: env.APNS_BUNDLE_ID || DEFAULT_BUNDLE_ID,
    missing,
  };
}

/** A provider token cache that lives as long as the returned object. */
export function cachedProviderTokens(
  credentialsFor: (environment: ApnsEnvironment) => ApnsCredentials,
  now: () => number = () => Math.floor(Date.now() / 1000),
): (environment: ApnsEnvironment) => Promise<string> {
  const cache = new Map<ApnsEnvironment, { jwt: string; issuedAt: number }>();
  return async (environment) => {
    const seconds = now();
    const cached = cache.get(environment);
    if (cached && seconds - cached.issuedAt < PROVIDER_TOKEN_MAX_AGE_SECONDS) return cached.jwt;
    const jwt = await buildProviderJwt(credentialsFor(environment), seconds);
    cache.set(environment, { jwt, issuedAt: seconds });
    return jwt;
  };
}
