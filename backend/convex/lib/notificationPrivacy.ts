import { DATE_REMINDER_KINDS, GAME_KINDS, REACTION_TARGET_KINDS } from "./validators";

const uuid = "[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}";
const identifier = new RegExp(`^${uuid}$`, "i");
const gameLinks = new Set(GAME_KINDS.flatMap(kind => [
  `paeonia://games/${kind.replaceAll("_", "-")}`,
  `paeonia://daily/game-chat?kind=${kind}`,
]));
const routes = new Set([
  "daily", "chat", "dates", "games", "widget", "widget_photo", "memories", "streak", "stories",
  "us", "topics", "subscription", "data_export", "problem_reports", "location", "recap",
]);
const links = [
  /^paeonia:\/\/(chat|dates|daily\/today|streak|topics|us|widget\/(drawing|photo)|settings\/(subscription|data-export|problem-reports))$/,
  new RegExp(`^paeonia://daily/(today[?]coupleDayId=${uuid}|reveal[?]instanceId=${uuid}&coupleDayId=${uuid}|chat[?]questionId=${uuid})$`),
  new RegExp(`^paeonia://memories/memory[?]memoryId=${uuid}(&comments=1)?$`),
  new RegExp(`^paeonia://stories/story[?]storyId=${uuid}(&replies=1)?$`),
  new RegExp(`^paeonia://mail/${uuid}$`),
  /^paeonia:\/\/recap\/\d{4}-\d\d-\d\d$/,
];

/** A permitted field name alone cannot keep private text out of an ID, a step or a URL. */
function validValue(key: string, value: unknown): boolean {
  if (value == null) return true;
  if (typeof value === "boolean") {
    return ["at_time", "video", "partner_checked_in", "contribution_needed", "own_subscription", "partner_answered", "for_later"]
      .includes(key);
  }
  if (typeof value === "number") {
    return ["current_count", "question_count", "memory_count", "days_left", "years", "days", "count"].includes(key) &&
      Number.isSafeInteger(value);
  }
  if (key === "instance_ids") return Array.isArray(value) && value.every(id => typeof id === "string" && identifier.test(id));
  if (typeof value !== "string" || /[\r\n\u2028\u2029]/.test(value)) return false;
  if (key === "round_id" && /^\d+:\d+(:\d+:(choosing|hiding|biting|finished))?$/.test(value)) return true;
  if (key.endsWith("_id")) return identifier.test(value);
  if (key.endsWith("_at") || key === "planned_for") return /^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z$/.test(value);
  if (key === "renews_on" || key === "last_qualified_date") return /^\d{4}-\d\d-\d\d$/.test(value);
  switch (key) {
    case "game_kind": return GAME_KINDS.some(kind => kind === value);
    case "target_kind": return REACTION_TARGET_KINDS.some(kind => kind === value);
    case "route": return routes.has(value);
    case "deeplink": return gameLinks.has(value) || links.some(link => link.test(value));
    case "step": return /^(requested|restored|fresh|last_line|guessed|body|legs|feet|turn_\d+_\d+)$/.test(value);
    case "talk_answer": return value === "tonight" || value === "in_10_min";
    case "reminder": return DATE_REMINDER_KINDS.some(kind => kind === value);
    case "milestone": return ["first_month", "half_year", "years", "days"].includes(value);
    case "case_kind": return ["content_report", "problem_report", "correction_request"].includes(value);
    default: return false;
  }
}

/** Keep what the scheduler needs to recheck access and expiry. It renders the copy just before delivery. */
export function privatePushPayload(kind: string, source: Record<string, unknown>): Record<string, unknown> | null {
  if (source.type !== kind) return null;
  const payload: Record<string, unknown> = { ...source };
  delete payload.emoji;
  delete payload.sender_user_id;
  return Object.entries(payload).every(([key, value]) => key === "type" || validValue(key, value)) ? payload : null;
}

const clientFields = new Set([
  "type", "route", "deeplink", "couple_id", "actor_user_id", "thread_id", "message_id", "question_id",
  "memory_id", "story_id", "revision_id", "game_kind", "instance_ids", "video", "target_kind", "target_id",
]);

/** APNs needs no scheduler state. Keep the fields the app uses for navigation and quick actions. */
export function privateDevicePayload(payload: Record<string, unknown>) {
  return Object.fromEntries(Object.entries(payload).filter(([key]) => clientFields.has(key)));
}

/** WidgetKit only needs a wake-up. The widget fetches its state after checking the current session. */
export function privateWidgetPayload(payload: Record<string, unknown>) {
  const type = payload.type;
  return { type: type === "lock_screen_updated" || type === "widget_photo_updated" ? type : "widget_updated" };
}


// APNs, HTTP/2 and signing errors can contain arbitrary response text, URLs or key material.
const deliveryCodes = new Set([
  "BadCollapseId", "BadDeviceToken", "BadExpirationDate", "BadMessageId", "BadPriority", "BadTopic",
  "DeviceTokenNotForTopic", "DuplicateHeaders", "IdleTimeout", "InvalidPushType", "MissingDeviceToken",
  "MissingTopic", "PayloadEmpty", "TopicDisallowed", "BadCertificate", "BadCertificateEnvironment",
  "ExpiredProviderToken", "Forbidden", "InvalidProviderToken", "MissingProviderToken", "BadPath",
  "MethodNotAllowed", "ExpiredToken", "Unregistered", "PayloadTooLarge", "TooManyProviderTokenUpdates",
  "TooManyRequests", "InternalServerError", "ServiceUnavailable", "Shutdown", "delivery was interrupted",
  "provider token unavailable", "transport failed", "claim failed",
]);

export function safeDeliveryError(error: unknown): string {
  if (typeof error === "string" && (deliveryCodes.has(error) || /^status [1-5]\d\d$/.test(error))) return error;
  return "delivery failed";
}

const fixedCollapseIDs = new Set([
  "badge", "date-reminder", "subscription-trial", "subscription-ending", "subscription-payment", "subscription-running",
]);
const collapsePrefixes = new Set([
  "battery-wake", "call", "call_plan", "daily", "data-export", "letter", "location-resume", "location-sharing", "memory", "pairing-invite",
  "partner_joined", "question-time", "reaction_added", "relationship-restore", "story", "streak", "talk", "thread",
  "topics", "widget", "widget-alert", "widget-photo-alert",
]);
const gameCollapseID = new RegExp(`^game:(${GAME_KINDS.join("|")}):${uuid}$`, "i");

/** A collapse header is sent to APNs even when the alert's content was removed. */
export function privateCollapseID(value: string | null | undefined): string | undefined {
  if (!value) return undefined;
  if (fixedCollapseIDs.has(value) || gameCollapseID.test(value)) return value;
  const [prefix, id, extra] = value.split(":");
  return !extra && value === `${prefix}:${id}` && collapsePrefixes.has(prefix) && identifier.test(id) ? value : undefined;
}
