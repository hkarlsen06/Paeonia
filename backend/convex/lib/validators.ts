import { v, type GenericId, type VId, type VLiteral, type VUnion, type Validator } from "convex/values";
import { REVIEW_DEMO_MEDIA_KEYS, type ReviewDemoMediaKey } from "./reviewDemoMedia";

/** `v.union(v.literal(...))` with the literal types preserved. */
export function literals<const T extends readonly [string, string, ...string[]]>(
  ...values: T
): VUnion<T[number], VLiteral<T[number], "required">[], "required"> {
  return v.union(...values.map((value) => v.literal(value))) as never;
}

export const moderationStatus = literals(
  "pending_review",
  "visible",
  "hidden",
  "removed",
  "rejected",
);

/**
 * What a chat thread is about: a daily question, a memory (comments), a story (replies), a game
 * kind, or nothing in particular (`couple`, the one chat a couple always has).
 */
export const threadKind = literals("daily_question", "memory", "story", "game", "couple");

export const authProvider = literals("apple", "google", "unknown");
export const avatarDecoration = literals("none", "peony", "ribbon", "moon", "candy",
  "mischief", "flame", "rose", "woodland", "cosy", "silver", "halloween", "christmas", "winter",
  "paint", "jelly", "racing", "hearts", "easter", "norway", "wildflowers", "newyear", "pride");
export const apnsEnvironment = literals("sandbox", "production");
export const storekitEnvironment = literals("xcode", "sandbox", "production");
export const grantKind = literals("lifetime", "review", "test", "beta");
export const mediaBucket = literals(
  "profile-photos",
  "couple-media",
  "widget-drawings",
  "game-drawings",
  "report-snapshots",
  "problem-reports",
);
export const mediaType = literals("image", "video", "voice", "drawing_payload", "report_snapshot");
export const memberStatus = literals(
  "active",
  "left",
  "ended_notice_pending",
  "ended_notice_seen",
);
export const relationshipStatus = literals("active", "ended", "deleted");
/** How often a countdown comes back. A countdown without one happens once. */
export const countdownRepeat = literals("weekly", "monthly", "yearly");
export type CountdownRepeat = typeof countdownRepeat.type;
/** Why `endRelationshipForPair` ended a couple. */
export const relationshipEndReason = literals(
  "user_left",
  "blocked",
  "reported",
  "moderation_block",
  "account_banned",
  "account_deletion",
);
export const locationSource = literals("foreground_open", "manual_refresh", "settings_toggle", "background");
/** The iOS location access the phone last reported for Paeonia. */
export const locationPermission = literals("always", "when_in_use", "denied", "restricted", "not_determined");
export const activityKind = literals(
  "daily_answer_submitted",
  "widget_drawing_saved",
  "memory_created",
  "memory_updated",
  "thread_message_sent",
  "game_turn_completed",
  "topic_answer_submitted",
  "call_completed",
);
/**
 * What a reaction can be put on. Each kind has one access check in `lib/reactions.ts`. A new kind
 * adds its name here and its entry in `REACTION_TARGETS`.
 */
export const REACTION_TARGET_KINDS = [
  "daily_answer",
  "thread_message",
  "story",
  "memory",
  "widget_drawing",
  "draw_and_guess_round",
  "exquisite_corpse_figure",
  "story_chain_story",
] as const;
export const reactionTargetKind = literals(...REACTION_TARGET_KINDS);
export const notificationKind = literals(
  "streak_reminder",
  "daily_challenge_completed",
  "partner_answered",
  "widget_updated",
  "widget_photo_updated",
  "location_updated",
  "location_pause_ended",
  "location_sharing_started",
  "battery_wake",
  "subscription_trial_reminder",
  "subscription_payment_failed",
  "subscription_ending",
  "subscription_running",
  "admin_case_opened",
  "problem_report_replied",
  "breach_notice",
  "memory_created",
  "story_posted",
  "thread_message_sent",
  "thread_message_deleted",
  "game_turn_ready",
  "game_result",
  "game_invite",
  "game_turn_reminder",
  "question_time_reminder",
  "date_reminder",
  "partner_joined",
  "relationship_restore",
  "pairing_invite_reminder",
  "topics_waiting",
  "reaction_added",
  "badge_update",
  "data_export_ready",
  "letter_arrived",
  "letter_opened",
  "missed_call",
  "talk_asked",
  "talk_answered",
  "call_plan_reminder",
);
/** Every game, in catalog order. A new game adds its kind here and an entry in `GAME_BACKENDS` (lib/gameRegistry.ts). */
export const GAME_KINDS = [
  "draw_and_guess",
  "mind_meld",
  "exquisite_corpse",
  "story_chain",
  "connect_four",
  "dots_and_boxes",
  "ultimate_tic_tac_toe",
  "piccante",
  "ludo",
  "consensio",
  "guess_my_spot",
] as const;
export const gameKind = literals(...GAME_KINDS);
/** How a game Live Activity push reaches the phone (`LiveActivityDelivery` in lib/liveActivities.ts). */
export const liveActivityDelivery = literals("ring", "alert", "now", "quiet");
export const gamePlayStyle = literals("together", "against");
export const gameLanguage = literals("en", "nb");
export const wordDifficulty = literals("easy", "medium", "hard");
export const reviewScenario = literals(
  "pre_paired_entitled",
  "purchase_flow_unentitled",
  "pre_paired_paywalled",
);

/** One stored file for every file of the App Review demo couple (`lib/reviewDemoMedia.ts`), by its key. */
export const reviewDemoStagedMedia = v.object(
  Object.fromEntries(REVIEW_DEMO_MEDIA_KEYS.map((key) => [key, v.id("_storage")])) as Record<
    ReviewDemoMediaKey,
    VId<GenericId<"_storage">>
  >,
);

/**
 * What a person can favorite. Each kind has a loader in `lib/favorites.ts`, so adding a kind means
 * adding a name here and one loader there.
 */
export const FAVORITE_KINDS = [
  "daily_question",
  "daily_answer",
  "widget_drawing",
  "game_round",
  "corpse_figure",
  "story_chain_story",
] as const;
export const favoriteKind = literals(...FAVORITE_KINDS);

const limitShares = v.object({ cpu: v.number(), bandwidth: v.number(), other: v.number(), none: v.number() });
const sentVideo = v.object({
  seconds: v.number(),
  fps: v.optional(v.number()),
  source_fps: v.optional(v.number()),
  width: v.optional(v.number()),
  height: v.optional(v.number()),
  limits: v.optional(limitShares),
  encode_ms: v.optional(v.number()),
  qp: v.optional(v.number()),
  key_frames_per_minute: v.optional(v.number()),
  encoder: v.optional(v.string()),
  power_efficient_encoder: v.optional(v.boolean()),
});
const receivedVideo = v.object({
  seconds: v.number(),
  fps: v.optional(v.number()),
  frames_dropped: v.number(),
  freezes: v.number(),
  decode_ms: v.optional(v.number()),
});
/** One entry for each role of a call's video: the two camera lanes and the screen. */
function byVideoRole<T extends Validator<any, "required", any>>(value: T) {
  return v.object({
    first_camera: v.optional(value),
    second_camera: v.optional(value),
    screen: v.optional(value),
  });
}
const thermalSeconds = v.object({ nominal: v.number(), fair: v.number(), serious: v.number(), critical: v.number() });
const microphoneMode = literals("standard", "wide_spectrum", "voice_isolation", "other");
const cameraEffects = v.object({
  portrait: v.boolean(),
  center_stage: v.boolean(),
  studio_light: v.boolean(),
  reactions: v.boolean(),
});

/**
 * What one person's phone measured about a call's connection, sent once when the call ends on it
 * (`calls:report_call_quality`). Facts about the connection and the phone only: no content, no location, and no
 * device id. `path` is the last path the media took, and the loss is what this phone lost of what
 * the partner sent. Fields this phone could not measure, such as for a call that never connected,
 * are left out. The `answer_to_*_ms` fields time the first sound from the answer, step by step: the
 * system turning the call's audio on, the microphone recording, the first audio packet sent and
 * received, and the partner's voice first played. A step before the answer counts 0, and the
 * caller's phone counts from when it learned of the answer. `answered_on_locked_phone` comes only
 * from the phone that answered. `audio_*` are the gaps in the partner's voice that WebRTC filled
 * (`interruptionCount`, `totalInterruptionDuration`, `concealedSamples` over
 * `totalSamplesReceived`), `path_switches` the moves to another path after each connection's first
 * pick, and `network_types` WebRTC's `networkType` under this phone's end of the path.
 * `thermal_seconds` and the battery fields cover the call from its start on this phone; iOS gives
 * the battery in steps of 5%. The microphone modes are the person's pick and the one in use, and
 * `camera_effects_*` the newest camera's format support and running state of Portrait, Center
 * Stage, Studio Light and reactions. `video_sent` and `video_received` hold one record for each video
 * stream, under the stream's role: `first_camera` and `second_camera`, the two lanes a phone sends
 * its cameras on (a lane carries whichever lens the phone puts on it), and `screen`. A stream that
 * did not run has no entry. A sent stream has the seconds it sent and, from 2-second samples, its
 * frame rate and picture size, encode time, quantizer, key frames, encoder and `limits`, the percent
 * of the sending time in which each `qualityLimitationReason` held. A received stream has the seconds
 * it arrived, its frame rate, dropped frames, freezes and decode time. `screen_captured_fps` and
 * `screen_pixel_format` come from ScreenCaptureKit, on a phone that shared its screen. `*_fps` are
 * medians, `*_ms` the average time per frame, and `qp` the average quantizer. `video_received_seconds`
 * counts the seconds in which any of the partner's video arrived. `encoder_*` count the lines the
 * video encoders logged about resets, failed frames and dropped frames during the call.
 */
export const callQualityReport = v.object({
  end_reason: literals(
    "hung_up",
    "no_answer",
    "missed",
    "answered_elsewhere",
    "declined_elsewhere",
    "moved_elsewhere",
    "offline",
    "could_not_connect",
    "microphone_denied",
    "not_partner",
    "too_many_calls",
    "relay_unavailable",
    "other",
  ),
  answered: v.boolean(),
  answered_on_locked_phone: v.optional(v.boolean()),
  answer_to_audio_activated_ms: v.optional(v.number()),
  answer_to_recording_ms: v.optional(v.number()),
  answer_to_audio_sent_ms: v.optional(v.number()),
  answer_to_audio_received_ms: v.optional(v.number()),
  answer_to_audio_played_ms: v.optional(v.number()),
  media_connected: v.boolean(),
  answer_to_connected_ms: v.optional(v.number()),
  path: v.optional(literals("direct", "turn")),
  reconnects: v.number(),
  reconnecting_seconds: v.number(),
  longest_reconnect_seconds: v.number(),
  network_changes: v.number(),
  path_switches: v.optional(v.number()),
  network_types: v.optional(v.array(literals("wifi", "cellular", "ethernet", "vpn", "unknown"))),
  audio_interruptions: v.optional(v.number()),
  audio_interruption_ms: v.optional(v.number()),
  audio_concealed_percent: v.optional(v.number()),
  median_rtt_ms: v.optional(v.number()),
  audio_loss_percent: v.optional(v.number()),
  video_loss_percent: v.optional(v.number()),
  video_received_seconds: v.number(),
  hottest_thermal_state: literals("nominal", "fair", "serious", "critical"),
  thermal_seconds: thermalSeconds,
  seconds_until_serious: v.optional(v.number()),
  battery_start_percent: v.optional(v.number()),
  battery_end_percent: v.optional(v.number()),
  unplugged_seconds: v.optional(v.number()),
  low_power_mode: v.boolean(),
  microphone_mode_preferred: v.optional(microphoneMode),
  microphone_mode_active: v.optional(microphoneMode),
  camera_effects_supported: v.optional(cameraEffects),
  camera_effects_active: v.optional(cameraEffects),
  app_build: v.string(),
  video_sent: v.optional(byVideoRole(sentVideo)),
  video_received: v.optional(byVideoRole(receivedVideo)),
  screen_captured_fps: v.optional(v.number()),
  screen_pixel_format: v.optional(v.string()),
  encoder_resets: v.optional(v.number()),
  encoder_failed_frames: v.optional(v.number()),
  encoder_dropped_frames: v.optional(v.number()),
});

/** Where a problem report stands. `submitted` and `investigating` wait for the developer. */
export const problemReportStatus = literals("submitted", "investigating", "solved", "skipped");

/**
 * What the app adds to a problem report about the phone and the app, so the developer can
 * reproduce it. Nothing here is about the relationship or anything the person wrote.
 */
export const problemReportDiagnostics = v.object({
  app_version: v.string(),
  app_build: v.string(),
  os_version: v.string(),
  /** The hardware identifier, such as `iPhone17,1`. */
  device_model: v.string(),
  /** The language the app shows, such as `nb`. */
  app_language: v.string(),
  /** The phone's region and language setting, such as `nb_NO`. */
  locale: v.string(),
  time_zone: v.string(),
  /** The Dynamic Type size, such as `large` or `accessibility2`. */
  text_size: v.string(),
  appearance: literals("light", "dark"),
  voice_over: v.boolean(),
  reduce_motion: v.boolean(),
  low_power_mode: v.boolean(),
  /** Whether the app may show notifications: `allowed`, `denied`, `not_asked`, `provisional` or `ephemeral`. */
  notifications: v.string(),
  /** Granular iOS `UNNotificationSettings` values (optional for Paeonia 1.0 compatibility). */
  notifications_alert: v.optional(v.string()),
  notifications_alert_style: v.optional(v.string()),
  notifications_lock_screen: v.optional(v.string()),
  notifications_center: v.optional(v.string()),
  notifications_sound: v.optional(v.string()),
  notifications_badge: v.optional(v.string()),
  notifications_scheduled_delivery: v.optional(v.string()),
  notifications_time_sensitive: v.optional(v.string()),
  notifications_show_previews: v.optional(v.string()),
});
