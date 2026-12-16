import { defineSchema, defineTable } from "convex/server";
import { encryptionTables } from "./lib/encryptionTables";
import { legacyMediaTables } from "./lib/legacyMediaSchema";
import { v } from "convex/values";
import {
  activityKind,
  apnsEnvironment,
  authProvider,
  avatarDecoration,
  callQualityReport,
  countdownRepeat,
  favoriteKind,
  gameKind,
  liveActivityDelivery,
  gameLanguage,
  gamePlayStyle,
  grantKind,
  literals,
  mediaBucket,
  mediaType,
  memberStatus,
  moderationStatus,
  notificationKind,
  problemReportDiagnostics,
  problemReportStatus,
  reactionTargetKind,
  relationshipEndReason,
  relationshipStatus,
  reviewDemoStagedMedia,
  reviewScenario,
  storekitEnvironment,
  threadKind,
  locationPermission,
  locationSource,
  wordDifficulty,
} from "./lib/validators";
import { gameChatSource } from "./lib/gameChatSubjects";
import { LUDO_COLORS } from "./lib/ludo";
import { piccanteTables } from "./lib/piccante";
import { consensioTables } from "./lib/consensio";
import { guessMySpotTables } from "./lib/guessMySpot";
import { mindMeldTables } from "./lib/mindMeld";
import { placeField } from "./lib/places";
import { LETTER_DELIVERY_KINDS, LETTER_STATES, LETTER_TEMPLATE_KEYS } from "./lib/letters";

// Conventions:
// - Field names match the SQL columns. uuid columns are lowercase strings.
// - Timestamps are ISO-8601 UTC strings, dates are YYYY-MM-DD, bytea is lowercase hex.
// - Nullable SQL columns are v.optional(...) and are omitted when null.
// - Partial SQL indexes are full indexes here. Callers filter the rest in code.
// - "FK" comments list the SQL delete behavior. Convex does not enforce it.
const uuid = v.string();
const ts = v.string();
const date = v.string();
const optUuid = v.optional(uuid);
const optTs = v.optional(ts);
const optString = v.optional(v.string());

/**
 * What a call left in the couple chat: missed, or completed with its length in whole seconds. `end`
 * is why a missed call's ring stopped (`RingEnd` in lib/calls.ts). Only the person called reads it.
 * `is_video` is set on a call that started as a video call. `games` and `daily_question_instance_id`
 * record what the couple played and the daily question answered during a completed call. `asleep`
 * is set on a completed call that ended by itself in sleep mode (`end_call`'s `p_asleep`).
 */
const callRecord = v.object({
  outcome: literals("missed", "completed"),
  duration_seconds: v.optional(v.number()),
  end: v.optional(literals("declined", "could_not_answer", "canceled", "timed_out", "unreachable", "left")),
  is_video: v.optional(v.literal(true)),
  asleep: v.optional(v.literal(true)),
  games: v.optional(v.array(gameKind)),
  daily_question_instance_id: optUuid,
});

// An ask to talk that a partner left in the couple chat (`talk.ts`). The row's sender asked. It stays
// `asked` until the partner answers with a time, a call between them connects, or `TALK_ASK_MS` passes.
const talkRecord = v.object({
  state: literals("asked", "answered", "expired"),
  expires_at: ts,
  // "call" when a call connected, else the time the partner picked: in 10 minutes or tonight.
  answer: v.optional(literals("call", "in_10_min", "tonight")),
  answered_at: optTs,
  // The time the partner picked, for "in_10_min" and "tonight".
  planned_for: optTs,
  // When the ask's alert waits for the partner's morning, that time. Until then the ask doesn't make
  // the chat wait for the partner, and the app shows it without the answers.
  deliver_at: optTs,
});

// Nothing clears `moderated_by` or `moderation_report_id` when the user or report it names goes, so
// a report id can name a report that `pruneClosedReports` in `retention.ts` has deleted.
const moderation = {
  moderation_status: moderationStatus,
  moderated_at: optTs,
  moderated_by: optUuid,
  moderation_report_id: optUuid,
};

export default defineSchema({
  ...encryptionTables,
  ...legacyMediaTables,
  // Maps the Clerk subject to the Paeonia user id. Replaces auth.users.
  users: defineTable({
    id: uuid,
    clerk_user_id: v.string(),
    auth_provider: authProvider,
    created_at: ts,
    // The date of the terms the sign-in step linked to when the account was created
    // (`TERMS_VERSION`). `created_at` is when the person agreed to them.
    accepted_terms_version: optString,
    // Last display name seen in the Clerk claims, used to detect provider name changes.
    claim_display_name: optString,
    // Set while the account is banned. Every session lookup treats a banned user as
    // signed out, and the access snapshot reports `account_status: "banned"`.
    banned_at: optTs,
    // Why, for the admin. The banned person never sees it.
    ban_reason: optString,
    // The admin who banned, or missing for an operator command.
    banned_by_user_id: optUuid,
  })
    .index("by_uuid", ["id"])
    .index("by_clerk_user_id", ["clerk_user_id"])
    .index("by_banned_at", ["banned_at"]),

  // ---- internal schema ----

  // What admins and operator commands did, newest first in the admin screen. Kept three years
  // (`retention.ts`).
  // FK: admin_user_id, target_user_id -> users (kept after a user is deleted).
  admin_audit_log: defineTable({
    id: uuid,
    action: literals(
      "user_banned",
      "user_unbanned",
      "report_closed",
      "correction_request_closed",
      "problem_report_updated",
    ),
    // Missing for an operator command run with `npx convex run`.
    admin_user_id: optUuid,
    operator_identifier: optString,
    // The banned or unbanned person. For a closed case, the person who sent the report or the
    // request, never the person it is about, because the target can export this row.
    target_user_id: uuid,
    // The report, privacy request or problem report a case entry is about.
    case_id: optUuid,
    reason: optString,
    created_at: ts,
  })
    .index("by_uuid", ["id"])
    .index("by_created_at", ["created_at"])
    .index("by_target_user_id_created_at", ["target_user_id", "created_at"]),

  // A request to PostHog to delete one person's usage statistics, queued by account deletion or a
  // withdrawn yes (`lib/analyticsDeletions.ts`). `distinct_id` is the Paeonia user id the app
  // identified the person with, and nothing else about them is kept. The row goes once PostHog
  // accepts the request. `attention_required` means every try failed: `admin:operator_inbox`
  // lists it and `analytics:retry_analytics_deletions` tries again.
  analytics_deletions: defineTable({
    distinct_id: v.string(),
    status: literals("queued", "attention_required"),
    last_error_code: optString,
    created_at: ts,
    updated_at: ts,
  })
    .index("by_distinct_id", ["distinct_id"])
    .index("by_status_updated_at", ["status", "updated_at"]),

  // FK: request_id -> privacy_requests restrict
  account_deletion_jobs: defineTable({
    id: uuid,
    request_id: uuid,
    user_id: uuid,
    auth_provider: authProvider,
    status: literals("ready_for_auth_delete", "attention_required", "completed"),
    provider_revocation_status: literals("not_required", "succeeded", "manual_required"),
    provider_revocation_attempted_at: optTs,
    provider_revocation_error_code: optString,
    last_auth_delete_error_code: optString,
    completed_at: optTs,
    created_at: ts,
    updated_at: ts,
  })
    .index("by_uuid", ["id"])
    .index("by_request_id", ["request_id"])
    .index("by_user_id", ["user_id"])
    .index("by_user_id_status", ["user_id", "status"])
    .index("by_status_updated_at", ["status", "updated_at"]),

  // FK: user_id -> users cascade
  app_account_tokens: defineTable({
    user_id: uuid,
    token: uuid,
    created_at: ts,
    updated_at: ts,
  })
    .index("by_user_id", ["user_id"])
    .index("by_token", ["token"]),

  // FK: user_id -> users cascade
  client_operations: defineTable({
    id: uuid,
    user_id: uuid,
    client_operation_id: uuid,
    client_id: uuid,
    client_sequence: v.number(),
    local_created_at: ts,
    operation_kind: v.string(),
    idempotency_scope: v.string(),
    request_hash: v.string(),
    response_hash: optString,
    // Any JSON value, including null. Present once status is succeeded.
    stored_response: v.optional(v.any()),
    status: literals("started", "succeeded", "failed_retryable", "failed_terminal"),
    locked_until: optTs,
    attempt_count: v.number(),
    last_attempt_at: ts,
    completed_at: optTs,
    failed_at: optTs,
    failure_code: optString,
    created_at: ts,
    updated_at: ts,
  })
    .index("by_uuid", ["id"])
    .index("by_user_id_client_operation_id", ["user_id", "client_operation_id"])
    .index("by_status_created_at", ["status", "created_at"])
    .index("by_user_id_created_at", ["user_id", "created_at"])
    .index("by_user_id_idempotency_scope_client_id_client_sequence", [
      "user_id",
      "idempotency_scope",
      "client_id",
      "client_sequence",
    ]),

  // FK: product_id -> subscription_products restrict; source_review_session_id -> review_access_sessions set null
  // Written only by entitlementGrants.ts, the cron that expires grants, and account deletion.
  // Deleted a year after it expired or was revoked (`retention.ts`).
  entitlement_grants: defineTable({
    id: uuid,
    user_id: uuid,
    product_id: optUuid,
    grant_kind: grantKind,
    status: literals("active", "expired", "revoked"),
    scope: literals("user", "review"),
    environment: v.optional(storekitEnvironment),
    source_review_session_id: optUuid,
    reason: v.string(),
    granted_by: v.string(),
    granted_at: ts,
    expires_at: optTs,
    revoked_at: optTs,
    revoked_reason: optString,
    created_at: ts,
    updated_at: ts,
  })
    .index("by_uuid", ["id"])
    .index("by_user_id_grant_kind_product_id", ["user_id", "grant_kind", "product_id"])
    .index("by_source_review_session_id", ["source_review_session_id"])
    .index("by_status_expires_at", ["status", "expires_at"])
    .index("by_status_revoked_at", ["status", "revoked_at"])
    .index("by_user_id_status_expires_at", ["user_id", "status", "expires_at"]),

  // FK: report_id -> content_reports cascade
  moderation_actions: defineTable({
    id: uuid,
    report_id: optUuid,
    action_kind: literals(
      "hide",
      "remove",
      "restore",
      "reject_upload",
      "delete_storage",
      "create_pair_warning",
      "clear_pair_warning",
      "block_pair",
      "unblock_pair",
      "dismiss",
    ),
    status: literals("started", "applied", "partially_applied", "failed"),
    target_kind: optString,
    target_id: optUuid,
    previous_moderation_status: v.optional(moderationStatus),
    new_moderation_status: v.optional(moderationStatus),
    storage_action: v.optional(literals("none", "queued_delete", "deleted", "failed")),
    operator_kind: v.literal("operator"),
    operator_identifier: v.string(),
    reason: optString,
    notes: optString,
    created_at: ts,
    updated_at: ts,
  })
    .index("by_uuid", ["id"])
    .index("by_report_id_created_at", ["report_id", "created_at"]),

  // FK: recipient_user_id -> users cascade; target_device_id -> user_devices cascade
  notification_outbox: defineTable({
    id: uuid,
    recipient_user_id: uuid,
    target_device_id: uuid,
    push_token_hash: v.string(),
    apns_environment: apnsEnvironment,
    kind: notificationKind,
    payload_version: v.number(),
    redaction_level: literals("private", "generic", "content_allowed"),
    payload: v.any(),
    dedupe_key: optString,
    apns_push_type: literals("alert", "background"),
    apns_collapse_id: optString,
    provider_message_id: optString,
    last_error: optString,
    scheduled_for: ts,
    // When the push drain may take the row next (pushQueue.ts). Set while the row is pending.
    next_attempt_at: optTs,
    // Sends the drain started for this row since it was last scheduled.
    send_attempts: v.optional(v.number()),
    sent_at: optTs,
    failed_at: optTs,
    created_at: ts,
    title: optString,
    body: optString,
    // Set when the phone's `loudAlert` bucket was empty, so the alert arrives without sound.
    quiet: v.optional(v.literal(true)),
  })
    .index("by_uuid", ["id"])
    .index("by_dedupe_key", ["dedupe_key"])
    .index("by_recipient_user_id_created_at", ["recipient_user_id", "created_at"])
    .index("by_created_at", ["created_at"])
    .index("by_next_attempt_at", ["next_attempt_at"]),

  // FK: pair_id -> relationship_pairs restrict; source_report_id -> content_reports cascade
  pair_safety_warning_flags: defineTable({
    id: uuid,
    pair_id: uuid,
    source_report_id: optUuid,
    created_at: ts,
  })
    .index("by_uuid", ["id"])
    .index("by_pair_id_created_at", ["pair_id", "created_at"])
    .index("by_pair_id_source_report_id", ["pair_id", "source_report_id"])
    .index("by_source_report_id", ["source_report_id"]),

  // One public lookup per issuing device. Keep the hash reserved with its
  // parent invite after the device slot expires, so it cannot be reassigned.
  typed_invite_locators: defineTable({
    invite_id: uuid,
    code_hash: v.string(),
    slot: v.optional(v.object({ id: uuid, device_id: uuid })),
  })
    .index("by_invite_id", ["invite_id"])
    .index("by_code_hash", ["code_hash"]),

  // FK: invite_id -> pairing_invites cascade. code_hash is unique.
  pairing_invite_secrets: defineTable({
    invite_id: uuid,
    code_hash: v.string(),
    private_pair: v.optional(v.object({
      couple_id: uuid,
      inviter_archive_id: uuid,
      joiner_archive_id: uuid,
      typed: v.optional(v.object({
        id: uuid,
        inviter_device_id: uuid,
        joiner_device_id: optUuid,
        offer: v.optional(v.string()),
        reply: v.optional(v.string()),
        confirmation: v.optional(v.string()),
        failed: v.optional(v.boolean()),
      })),
    })),
    created_at: ts,
  })
    .index("by_invite_id", ["invite_id"])
    .index("by_private_couple_id", ["private_pair.couple_id"])
    .index("by_code_hash", ["code_hash"]),

  // FK: request_id -> privacy_requests restrict
  privacy_request_events: defineTable({
    id: uuid,
    request_id: uuid,
    actor_user_id: optUuid,
    event_kind: v.string(),
    metadata: v.any(),
    created_at: ts,
  })
    .index("by_uuid", ["id"])
    .index("by_request_id_created_at", ["request_id", "created_at"]),

  // FK: report_id -> content_reports cascade; source_media_asset_id -> media_assets set null
  report_snapshot_assets: defineTable({
    provenance: v.optional(v.literal("reporter_disclosed")),
    id: uuid,
    report_id: uuid,
    source_media_asset_id: optUuid,
    source_bucket: literals("profile-photos", "couple-media", "widget-drawings", "game-drawings"),
    source_storage_path: v.string(),
    bucket: v.literal("report-snapshots"),
    storage_path: v.string(),
    media_type: mediaType,
    byte_size: v.optional(v.number()),
    sha256: optString,
    copy_status: literals("pending_copy", "copied", "copy_failed"),
    copy_completed_at: optTs,
    last_copy_error: optString,
    delete_after: optTs,
    storage_delete_status: literals("none", "pending", "retrying", "deleted", "failed"),
    storage_deleted_at: optTs,
    storage_delete_attempts: v.number(),
    last_storage_delete_error: optString,
    storage_id: v.optional(v.id("_storage")),
    created_at: ts,
    updated_at: ts,
  })
    .index("by_uuid", ["id"])
    .index("by_copy_status", ["copy_status"])
    .index("by_report_id_source_media_asset_id", ["report_id", "source_media_asset_id"])
    .index("by_source_media_asset_id", ["source_media_asset_id"])
    .index("by_storage_id", ["storage_id"])
    .index("by_storage_delete_status_delete_after", ["storage_delete_status", "delete_after"]),

  // FK: report_id -> content_reports cascade
  report_snapshots: defineTable({
    report_id: uuid,
    snapshot: v.any(),
    delete_after: optTs,
    created_at: ts,
  })
    .index("by_report_id", ["report_id"])
    .index("by_delete_after", ["delete_after"]),

  // code_hash is unique. Deleted with its sessions 30 days after it expired or was revoked
  // (`retention.ts`).
  review_access_codes: defineTable({
    id: uuid,
    code_hash: v.string(),
    seeded_partner_user_id: optUuid,
    scenario: reviewScenario,
    status: literals("active", "revoked", "expired"),
    expires_at: optTs,
    max_redemptions: v.number(),
    redemption_count: v.number(),
    created_at: ts,
    revoked_at: optTs,
  })
    .index("by_uuid", ["id"])
    .index("by_code_hash", ["code_hash"])
    .index("by_status_expires_at", ["status", "expires_at"]),

  // FK: code_id -> review_access_codes restrict; couple_id -> couples cascade; entitlement_grant_id -> entitlement_grants restrict
  review_access_sessions: defineTable({
    id: uuid,
    code_id: uuid,
    user_id: uuid,
    seeded_partner_user_id: optUuid,
    couple_id: optUuid,
    entitlement_grant_id: optUuid,
    scenario: reviewScenario,
    auth_verified_at: ts,
    redeemed_at: ts,
    user_agent: optString,
    app_version: optString,
    device_info: v.optional(v.any()),
  })
    .index("by_uuid", ["id"])
    .index("by_code_id_redeemed_at", ["code_id", "redeemed_at"])
    .index("by_couple_id", ["couple_id"])
    .index("by_user_id_redeemed_at", ["user_id", "redeemed_at"]),

  // FK: user_id -> users cascade
  review_demo_partners: defineTable({
    slot: v.number(),
    user_id: uuid,
    display_name: v.string(),
    // The files the next demo couple of this partner shows, uploaded by the mint script before it
    // issues a code. Redeeming a code hands them to the couple's media assets and clears this.
    staged_media: v.optional(reviewDemoStagedMedia),
    created_at: ts,
    updated_at: ts,
  })
    .index("by_slot", ["slot"])
    .index("by_user_id", ["user_id"]),

  // FK: raw_payload_id -> storekit_payloads restrict
  storekit_notification_events: defineTable({
    id: uuid,
    notification_uuid: uuid,
    notification_type: v.string(),
    subtype: optString,
    environment: storekitEnvironment,
    original_transaction_id: optString,
    raw_payload_id: optUuid,
    signed_payload: optString,
    received_at: ts,
    processed_at: optTs,
    processing_error: optString,
    created_at: ts,
  })
    .index("by_uuid", ["id"])
    .index("by_notification_uuid", ["notification_uuid"])
    .index("by_created_at", ["created_at"])
    .index("by_raw_payload_id", ["raw_payload_id"]),

  storekit_payloads: defineTable({
    id: uuid,
    payload_kind: literals("transaction", "renewal_info", "server_notification", "server_api_response"),
    environment: storekitEnvironment,
    original_transaction_id: optString,
    transaction_id: optString,
    notification_uuid: optUuid,
    signed_payload: optString,
    payload_json: v.optional(v.any()),
    sha256: optString,
    received_at: ts,
    created_at: ts,
  })
    .index("by_uuid", ["id"])
    .index("by_created_at", ["created_at"])
    .index("by_environment_sha256", ["environment", "sha256"])
    .index("by_payload_kind_environment_transaction_id", ["payload_kind", "environment", "transaction_id"]),

  // FK: product_id -> subscription_products restrict; raw_payload_id -> storekit_payloads restrict
  storekit_transactions: defineTable({
    id: uuid,
    user_id: uuid,
    product_id: uuid,
    environment: storekitEnvironment,
    app_account_token: optUuid,
    original_transaction_id: v.string(),
    transaction_id: v.string(),
    web_order_line_item_id: optString,
    status: literals("active", "grace", "billing_retry", "expired", "revoked", "refunded"),
    purchased_at: optTs,
    // When the subscription was first bought (Apple's `originalPurchaseDate`), the same on every
    // renewal. The six-month notice counts its half-years from here (`lib/subscriptionNotices.ts`).
    original_purchased_at: optTs,
    expires_at: optTs,
    revoked_at: optTs,
    revocation_reason: optString,
    // True when the purchase started with a free trial offer, read from the payload when recorded.
    // Stored only when true, so the trial reminder cron reads trials and no other row.
    is_free_trial: v.optional(v.boolean()),
    // True when the payer turned off auto-renew, read from Apple's renewal info each time the row is
    // recorded. Stored only when true, so the ending reminder cron reads these rows and no other.
    auto_renew_off: v.optional(v.boolean()),
    // When Apple signed what this row was last written from: a notification's `signedDate`, or the
    // transaction's when the app asked. Apple can deliver notifications out of order, so an older
    // one never overwrites a newer state.
    signed_at: optTs,
    raw_payload_id: optUuid,
    created_at: ts,
    updated_at: ts,
  })
    .index("by_uuid", ["id"])
    .index("by_environment_transaction_id", ["environment", "transaction_id"])
    .index("by_environment_original_transaction_id", ["environment", "original_transaction_id"])
    .index("by_raw_payload_id", ["raw_payload_id"])
    .index("by_purchased_at_created_at", ["purchased_at", "created_at"])
    .index("by_status_expires_at", ["status", "expires_at"])
    .index("by_is_free_trial_status_expires_at", ["is_free_trial", "status", "expires_at"])
    .index("by_auto_renew_off_status_expires_at", ["auto_renew_off", "status", "expires_at"])
    .index("by_user_id_status_expires_at", ["user_id", "status", "expires_at"]),

  // FK: couple_id -> couples cascade; product_id -> subscription_products restrict
  streak_restorations: defineTable({
    id: uuid,
    couple_id: uuid,
    purchaser_user_id: uuid,
    product_id: uuid,
    environment: storekitEnvironment,
    transaction_id: v.string(),
    original_transaction_id: optString,
    restored_count: v.number(),
    restorable_through_date: v.optional(date),
    purchased_at: optTs,
    restored_at: ts,
    raw_payload_id: optUuid,
    status: literals("applied", "refunded"),
    refunded_at: optTs,
    created_at: ts,
  })
    .index("by_uuid", ["id"])
    .index("by_environment_transaction_id", ["environment", "transaction_id"])
    .index("by_couple_id_restored_at", ["couple_id", "restored_at"])
    .index("by_purchased_at_created_at", ["purchased_at", "created_at"])
    .index("by_purchaser_user_id_restored_at", ["purchaser_user_id", "restored_at"])
    .index("by_raw_payload_id", ["raw_payload_id"]),

  // FK: recipient_user_id -> users cascade; target_widget_device_id -> widget_push_devices cascade
  widget_push_outbox: defineTable({
    id: uuid,
    recipient_user_id: uuid,
    target_widget_device_id: uuid,
    widget_push_token_hash: v.string(),
    apns_environment: apnsEnvironment,
    kind: v.literal("widget_updated"),
    payload: v.any(),
    dedupe_key: optString,
    apns_collapse_id: optString,
    provider_message_id: optString,
    last_error: optString,
    scheduled_for: ts,
    // When the push drain may take the row next (pushQueue.ts). Set while the row is pending.
    next_attempt_at: optTs,
    // Sends the drain started for this row since it was last scheduled.
    send_attempts: v.optional(v.number()),
    sent_at: optTs,
    failed_at: optTs,
    created_at: ts,
  })
    .index("by_uuid", ["id"])
    .index("by_target_widget_device_id_dedupe_key", ["target_widget_device_id", "dedupe_key"])
    .index("by_recipient_user_id", ["recipient_user_id"])
    .index("by_created_at", ["created_at"])
    .index("by_next_attempt_at", ["next_attempt_at"]),

  // The scheduled run of `push:drain_pushes`, while one is due or running. At most one row.
  push_drain: defineTable({
    run_at: v.number(),
    job_id: v.id("_scheduled_functions"),
  }),

  // ---- public schema ----

  // FK: report_id -> content_reports cascade; every target id -> its row set null (see lib/reports.ts)
  content_report_targets: defineTable({
    report_id: uuid,
    target_kind: literals(
      "daily_answer",
      "memory",
      "memory_note",
      "memory_media",
      "thread_message",
      "thread_message_media",
      "widget_drawing_revision",
      "media_asset",
      "profile",
      "conduct",
      "letter",
    ),
    daily_answer_id: optUuid,
    memory_id: optUuid,
    memory_note_id: optUuid,
    memory_media_id: optUuid,
    message_id: optUuid,
    message_media_message_id: optUuid,
    message_media_asset_id: optUuid,
    widget_drawing_revision_id: optUuid,
    media_asset_id: optUuid,
    profile_user_id: optUuid,
    conduct_user_id: optUuid,
    letter_id: optUuid,
    created_at: ts,
    live_target_deleted_at: optTs,
  })
    .index("by_report_id", ["report_id"])
    .index("by_conduct_user_id", ["conduct_user_id"])
    .index("by_daily_answer_id", ["daily_answer_id"])
    .index("by_media_asset_id", ["media_asset_id"])
    .index("by_memory_id", ["memory_id"])
    .index("by_memory_media_id", ["memory_media_id"])
    .index("by_memory_note_id", ["memory_note_id"])
    .index("by_message_id", ["message_id"])
    .index("by_message_media_message_id_message_media_asset_id", [
      "message_media_message_id",
      "message_media_asset_id",
    ])
    .index("by_profile_user_id", ["profile_user_id"])
    .index("by_widget_drawing_revision_id", ["widget_drawing_revision_id"])
    .index("by_letter_id", ["letter_id"]),

  // FK: couple_id -> couples cascade; pair_id -> relationship_pairs restrict
  content_reports: defineTable({
    id: uuid,
    reporter_user_id: uuid,
    reported_user_id: uuid,
    couple_id: uuid,
    pair_id: uuid,
    reason: literals(
      "harassment",
      "abuse",
      "threat",
      "sexual_content",
      "hate",
      "privacy",
      "impersonation",
      "self_harm",
      "spam",
      "other",
    ),
    note: optString,
    status: literals("submitted", "under_review", "action_taken", "rejected", "closed"),
    block_requested: v.boolean(),
    leave_requested: v.boolean(),
    created_at: ts,
    updated_at: ts,
    resolved_at: optTs,
  })
    .index("by_uuid", ["id"])
    .index("by_pair_id", ["pair_id"])
    .index("by_reported_user_id_created_at", ["reported_user_id", "created_at"])
    .index("by_reporter_user_id_created_at", ["reporter_user_id", "created_at"])
    .index("by_resolved_at", ["resolved_at"])
    .index("by_status_created_at", ["status", "created_at"]),

  // FK: couple_id -> couples cascade.
  conversation_threads: defineTable({
    id: uuid,
    couple_id: uuid,
    kind: threadKind,
    created_by_user_id: uuid,
    created_at: ts,
    // Moves with every change the chat list shows (`refreshThreadSummary` in lib/threadSummary.ts).
    updated_at: ts,
    deleted_at: optTs,
    // The newest message that is not a completed call, and the member it waits for until they
    // read it. Written only by `refreshThreadSummary`.
    counted_message_id: optUuid,
    unread_for_user_id: optUuid,
    ...moderation,
  })
    .index("by_uuid", ["id"])
    .index("by_couple_id_created_at", ["couple_id", "created_at"])
    .index("by_couple_id", ["couple_id"])
    // `get_conversation_threads` pages the couple's changed chats in this order.
    .index("by_couple_id_updated_at_id", ["couple_id", "updated_at", "id"])
    // The chats that wait for one person, for the app icon.
    .index("by_couple_id_unread_for_user_id", ["couple_id", "unread_for_user_id"])
    // Finds the couple chat, the one `couple` thread a couple has. It needs no link table.
    .index("by_couple_id_kind", ["couple_id", "kind"])
    // Supports `calls:finished_calls_since` without scanning every thread in the database.
    .index("by_kind_updated_at", ["kind", "updated_at"]),

  // FK: couple_id -> couples cascade; couple_day_id -> couple_days cascade. dedupe_key is unique.
  couple_activity_events: defineTable({
    id: uuid,
    couple_id: uuid,
    user_id: uuid,
    couple_day_id: uuid,
    activity_kind: activityKind,
    occurred_at: ts,
    dedupe_key: v.string(),
    metadata: v.any(),
    created_at: ts,
  })
    .index("by_uuid", ["id"])
    .index("by_dedupe_key", ["dedupe_key"])
    .index("by_couple_id_couple_day_id_activity_kind", ["couple_id", "couple_day_id", "activity_kind"])
    // Games played and daily questions answered during a call (`endCall` in lib/calls.ts).
    .index("by_couple_id_activity_kind_occurred_at", ["couple_id", "activity_kind", "occurred_at"])
    // A person's first event of a couple day, so no read grows with how many events the day has.
    .index("by_couple_day_id_user_id_occurred_at", ["couple_day_id", "user_id", "occurred_at"])
    .index("by_user_id_created_at", ["user_id", "created_at"]),

  // FK: couple_id -> couples cascade. A couple's days never overlap. Two can share a local_date after
  // the couple's zone moves west (`coupleDayAt` in `lib/coupleDays.ts`).
  couple_days: defineTable({
    id: uuid,
    couple_id: uuid,
    local_date: date,
    anchor_time_zone_id: v.string(),
    starts_at: ts,
    ends_at: ts,
    created_at: ts,
  })
    .index("by_uuid", ["id"])
    .index("by_couple_id_local_date", ["couple_id", "local_date"])
    .index("by_couple_id_starts_at", ["couple_id", "starts_at"]),

  // FK: couple_id -> couples cascade. (couple_id, user_id) is unique; one active couple per user.
  couple_members: defineTable({
    nickname_revision: optUuid,
    couple_id: uuid,
    user_id: uuid,
    role: literals("creator", "partner"),
    status: memberStatus,
    // Either partner can set either member's birthday. It belongs to this relationship only.
    birthday: v.optional(date),
    // What this member calls their partner. Only this member reads it, and it belongs to this
    // relationship only: `endRelationshipForPair` clears it. Read it through `lib/partnerNames.ts`.
    partner_nickname: v.optional(v.string()),
    joined_at: ts,
    left_at: optTs,
    ended_notice_seen_at: optTs,
    // Set when this member finished the celebration and the first day sequence after pairing.
    // The app shows that sequence only while it is unset, so signing out or a new phone never replays it.
    first_day_finished_at: optTs,
    // Set when a restore (`lib/relationshipRestore.ts`) brought this member back into the couple.
    // While it is set, the app plays the pairing celebration as a reunion, without the first day
    // sequence, and then clears it through `mark_reunion_celebration_seen`.
    reunion_celebration_due_at: optTs,
    updated_at: ts,
  })
    .index("by_couple_id_user_id", ["couple_id", "user_id"])
    .index("by_couple_id_status", ["couple_id", "status"])
    .index("by_user_id_status_couple_id", ["user_id", "status", "couple_id"])
    .index("by_status_user_id", ["status", "user_id"]),

  // FK: pair_id -> relationship_pairs restrict
  couples: defineTable({
    id: uuid,
    pair_id: uuid,
    status: relationshipStatus,
    started_on: v.optional(date),
    created_by_user_id: uuid,
    created_at: ts,
    updated_at: ts,
    ended_at: optTs,
    // Why the couple ended. Only a couple that one partner left can come back (`lib/relationshipRestore.ts`).
    end_reason: v.optional(relationshipEndReason),
    delete_after: optTs,
    // Set by the first cleanup chunk. From then on the couple can never come back.
    cleanup_started_at: optTs,
    // Set when the hard purge has removed the couple's content. The couple row stays.
    purged_at: optTs,
    // Where the cleanup or the purge of this couple stopped: the step in `lib/relationshipCleanup.ts`
    // and the `_creationTime` of the last row that step finished.
    cleanup_step: v.optional(v.number()),
    cleanup_after: v.optional(v.number()),
    // Cleanup or purge chunks of this couple that failed since its last one that worked. A couple
    // with failures waits behind every other due couple.
    cleanup_failures: v.optional(v.number()),
  })
    .index("by_uuid", ["id"])
    .index("by_pair_id_status", ["pair_id", "status"])
    .index("by_status_purged_at_cleanup_failures_delete_after", ["status", "purged_at", "cleanup_failures", "delete_after"]),

  // One shard of a token bucket in `lib/rateLimits.ts`: the tokens left and when they were counted.
  // `key` is absent on a bucket the whole server shares.
  rate_limits: defineTable({
    name: v.string(),
    key: v.optional(v.string()),
    shard: v.number(),
    value: v.number(),
    ts: v.number(),
  }).index("by_name_key_shard", ["name", "key", "shard"]),

  // One global bound for the next scan of unclaimed storage, in milliseconds since 1970.
  media_sweep_progress: defineTable({ scan_from: v.number() }),

  // The last page each paged cron job scheduled, so a start skips while a run is still going
  // (`lib/cronRuns.ts`). One row per job name.
  job_chains: defineTable({
    name: v.string(),
    job_id: v.id("_scheduled_functions"),
  }).index("by_name", ["name"]),

  // FK: answer_id -> daily_question_answers cascade; media_asset_id -> media_assets cascade.
  // (answer_id, media_asset_id) and (answer_id, sort_order) are unique.
  daily_answer_media: defineTable({
    answer_id: uuid,
    media_asset_id: uuid,
    sort_order: v.number(),
  })
    .index("by_answer_id_media_asset_id", ["answer_id", "media_asset_id"])
    .index("by_answer_id_sort_order", ["answer_id", "sort_order"])
    .index("by_media_asset_id", ["media_asset_id"]),

  // FK: answer_id -> daily_question_answers cascade
  daily_answer_partner_choice: defineTable({
    answer_id: uuid,
    selected_user_id: uuid,
  })
    .index("by_answer_id", ["answer_id"]),

  // The option an `either_or` answer picked. FK: answer_id -> daily_question_answers cascade. answer_id is unique.
  daily_answer_option_choice: defineTable({
    answer_id: uuid,
    option: literals("a", "b"),
  }).index("by_answer_id", ["answer_id"]),

  // FK: answer_id -> daily_question_answers cascade
  // couple_id repeats the answer's couple so `search_body` can search one couple's answers.
  daily_answer_text: defineTable({
    answer_id: uuid,
    couple_id: uuid,
    body: v.string(),
  })
    .index("by_answer_id", ["answer_id"])
    .searchIndex("search_body", { searchField: "body", filterFields: ["couple_id"] }),

  // FK: instance_id -> daily_question_instances cascade. (instance_id, user_id) is unique.
  daily_question_answers: defineTable({
    sealed_text: optString,
    sealed_partner_choice: optString,
    sealed_option_choice: optString,
    answer_revision: optUuid,
    answer_topic_id: optUuid,
    id: uuid,
    media_accessibility_text: v.optional(v.string()),
    instance_id: uuid,
    user_id: uuid,
    created_at: ts,
    updated_at: ts,
    deleted_at: optTs,
    ...moderation,
  })
    .index("by_uuid", ["id"])
    .index("by_instance_id_user_id", ["instance_id", "user_id"])
    .index("by_user_id_created_at", ["user_id", "created_at"]),

  // FK: couple_day_id -> couple_days cascade; question_version_id -> question_versions cascade; replaced_by_instance_id -> self set null.
  // A couple day has at most one active instance: the question both partners answer that day.
  daily_question_instances: defineTable({
    id: uuid,
    // Set on daily instances only. A topic instance has none, so day-based reads never see it.
    couple_day_id: optUuid,
    // Topic instances: the topic's collection, and the couple day the question was started on.
    // `started_couple_day_id` only dates topic rows. Daily code never reads it.
    topic_collection_id: optUuid,
    started_couple_day_id: optUuid,
    // The day's couple and the version's question, stored so a question's rounds are one index read.
    couple_id: uuid,
    question_id: uuid,
    question_version_id: uuid,
    status: literals("active", "shuffled"),
    replaced_by_instance_id: optUuid,
    replaced_at: optTs,
    created_at: ts,
  })
    .index("by_uuid", ["id"])
    .index("by_couple_day_id_status", ["couple_day_id", "status"])
    .index("by_couple_day_id_question_version_id", ["couple_day_id", "question_version_id"])
    .index("by_couple_id_question_id", ["couple_id", "question_id"])
    .index("by_couple_id", ["couple_id"])
    .index("by_couple_id_status", ["couple_id", "status"])
    .index("by_couple_id_topic_collection_id", ["couple_id", "topic_collection_id"])
    .index("by_question_version_id", ["question_version_id"]),

  // FK: couple_id, couple_day_id, question_id, skipped_instance_id, replacement_instance_id, user_id all cascade
  daily_question_shuffles: defineTable({
    id: uuid,
    couple_id: uuid,
    couple_day_id: uuid,
    user_id: uuid,
    question_id: uuid,
    skipped_instance_id: uuid,
    replacement_instance_id: uuid,
    skipped_at: ts,
    exclude_until: ts,
  })
    .index("by_uuid", ["id"])
    .index("by_couple_day_id_user_id", ["couple_day_id", "user_id"])
    // A skipped question stays out of the couple's picks until exclude_until.
    .index("by_couple_id_question_id_exclude_until", ["couple_id", "question_id", "exclude_until"])
    .index("by_couple_id_exclude_until", ["couple_id", "exclude_until"])
    .index("by_replacement_instance_id", ["replacement_instance_id"])
    .index("by_user_id_question_id_exclude_until", ["user_id", "question_id", "exclude_until"]),

  // One chat per question and couple, whatever version or instance the question comes back as.
  // FK: couple_id -> couples cascade; question_id -> questions cascade; thread_id -> conversation_threads cascade.
  // (couple_id, question_id) and thread_id are unique.
  daily_question_threads: defineTable({
    couple_id: uuid,
    question_id: uuid,
    thread_id: uuid,
    created_at: ts,
  })
    .index("by_couple_id_question_id", ["couple_id", "question_id"])
    .index("by_thread_id", ["thread_id"]),

  // FK: couple_id -> couples cascade; user_id -> users cascade. (couple_id, user_id) is unique.
  latest_partner_locations: defineTable({
    sealed_fix: optString,
    couple_id: uuid,
    user_id: uuid,
    latitude: v.optional(v.number()),
    longitude: v.optional(v.number()),
    accuracy_m: v.optional(v.number()),
    captured_at: ts,
    received_at: ts,
    updated_at: ts,
    source: locationSource,
    client_operation_id: uuid,
    client_id: uuid,
    client_sequence: v.number(),
  })
    .index("by_couple_id_user_id", ["couple_id", "user_id"])
    .index("by_user_id_updated_at", ["user_id", "updated_at"]),

  // The battery and weather one person shares with their partner right now (`memberStatus.ts`), and when
  // they last left the app. One row per person in a couple. The person's phones write the battery, the
  // server the weather (`memberStatusWeather.ts`), and `set_app_presence` the time they left. Each
  // overwrites the last.
  // Weather is kept only while the person shares their location and has not paused it. FK: couple_id ->
  // couples cascade; user_id -> users cascade. (couple_id, user_id) is unique.
  member_status: defineTable({
    sealed_battery: v.optional(v.object({ value: v.string(), reported_at: ts, device: literals("phone", "pad") })),
    sealed_talk: v.optional(v.object({ value: v.string(), set_at: ts, quiet_through: ts })),
    couple_id: uuid,
    user_id: uuid,
    battery: v.optional(
      v.object({
        // Whole percent, 0 to 100.
        level: v.number(),
        // Charging, or full while plugged in.
        charging: v.boolean(),
        // When the phone read it.
        reported_at: ts,
        // Which kind of device read it. A phone's reading wins over an iPad's (`report_battery`).
        device: v.union(v.literal("phone"), v.literal("pad")),
      }),
    ),
    weather: v.optional(
      v.object({
        // One decimal.
        temperature_c: v.number(),
        // A WeatherKit `WeatherCondition` raw value, such as "mostlyCloudy".
        condition: v.string(),
        // An SF Symbol name for the condition by day or night (`parseCurrentWeather`).
        symbol: v.string(),
        is_daylight: v.boolean(),
        // The weather's own `asOf` time.
        reported_at: ts,
      }),
    ),
    // When the person last left the app, while they show their presence (`set_app_presence`). An app
    // that stops without saying so leaves its time in the presence component instead (`lastInApp`).
    left_app_at: optTs,
    updated_at: ts,
  })
    .index("by_couple_id_user_id", ["couple_id", "user_id"])
    .index("by_user_id", ["user_id"]),

  // One row per (couple_id, user_id). sent_total is what the user sent the partner, and seen_total is how
  // many of the partner's hearts the user was shown. They are on separate rows so a send and a mark
  // from the two partners never write the same row. The unseen count is the partner's sent_total minus
  // the user's seen_total. A row exists once the user has sent or seen a heart. FK: couple_id -> couples cascade;
  // sender_user_id -> users cascade. (couple_id, sender_user_id) is unique.
  couple_hearts: defineTable({
    couple_id: uuid,
    sender_user_id: uuid,
    sent_total: v.number(),
    seen_total: v.number(),
    last_sent_at: optTs,
    created_at: ts,
    updated_at: ts,
  })
    .index("by_couple_id_sender_user_id", ["couple_id", "sender_user_id"]),

  // A couple's own countdowns ("Trip to Bergen"), next to the milestones derived from
  // couples.started_on. Either partner can add, edit, or delete one. target_date is a
  // calendar day, so each phone counts days in its own time zone. Delete sets deleted_at,
  // so a late save from the other phone cannot bring a deleted countdown back.
  // FK: couple_id -> couples cascade.
  countdowns: defineTable({
    id: uuid,
    couple_id: uuid,
    title: v.string(),
    // The operation an encrypted account sealed `title` for (`countdown_title`).
    title_revision: optUuid,
    target_date: date,
    // How often the day comes back (every year for the day they met). target_date stays the day
    // it was made for, and every later occurrence is counted from it. Omitted for a one-off.
    repeats: v.optional(countdownRepeat),
    created_by_user_id: uuid,
    last_edited_by_user_id: uuid,
    created_at: ts,
    updated_at: ts,
    deleted_at: optTs,
  })
    .index("by_uuid", ["id"])
    .index("by_couple_id_deleted_at", ["couple_id", "deleted_at"]),

  // A call the partners planned (`callPlans.ts`): a local time on a weekday every week, or on one
  // date. The time is on the clock of `saved_by_user_id`, whose zone `time_zone_id` holds, so the
  // partner reads only `next_at` while that zone is hidden (`shownPartnerTimeZone`). Every save,
  // skip and answered ask raises `revision`, and the reminder job carries it, so a changed plan's old
  // job does nothing. `next_at` is the next time not skipped, and `last_occurrence_at` the one the
  // last reminder was for. `talked_*` is the call made near a time. A one-off plan made from an
  // ask (`source_message_id`) reminds at its time and goes `ONE_OFF_KEEP_MS` after it.
  // FK: couple_id -> couples cascade.
  call_plans: defineTable({
    id: uuid,
    couple_id: uuid,
    title: optString,
    // The revision an encrypted account sealed `title` for (`call_plan_title`).
    title_revision: optUuid,
    repeat: literals("weekly", "once"),
    local_time: v.string(),
    time_zone_id: v.string(),
    // 0 for Sunday to 6 for Saturday, on a weekly plan.
    weekday: v.optional(v.number()),
    // The date of a one-off plan.
    date: v.optional(date),
    // The exact time of a one-off plan an answer to an ask made. `date` and `local_time` say the
    // same on the answerer's clock, but a local time in the hour that happens twice names two
    // times, so this one decides (`nextOccurrenceMs`).
    at: optTs,
    // The plan's local dates that were skipped.
    skipped_dates: v.array(date),
    next_at: optTs,
    last_occurrence_at: optTs,
    talked_occurrence_at: optTs,
    talked_seconds: v.optional(v.number()),
    source_message_id: optUuid,
    created_by_user_id: uuid,
    saved_by_user_id: uuid,
    revision: v.number(),
    created_at: ts,
    updated_at: ts,
  })
    .index("by_uuid", ["id"])
    .index("by_couple_id", ["couple_id"])
    .index("by_created_by_user_id", ["created_by_user_id"]),

  // A time the partners meet in person, from start_date to end_date, both calendar days. Either
  // partner can plan, edit, or delete one, and a visit in the past is fine. `lib/visits.ts` decides
  // whether a visit is upcoming, ongoing or over. Delete sets deleted_at, like countdowns.
  // together_from is the date the dates were last saved, on the streak's clock. The visit makes
  // together days only from then on (`lib/together.ts`), and `keepVisitDays` runs before every
  // change to the dates. first_day_set_at is when start_date was last set, which decides whether
  // the visit brings on letters for the next meeting (`visitLetterTime` in `lib/letters.ts`).
  // memory_prompt_dismissed_user_ids holds who hid the card that asks for the visit's photos.
  // The memory itself points at the visit (`memories.visit_id`).
  // FK: couple_id -> couples cascade.
  visits: defineTable({
    id: uuid,
    couple_id: uuid,
    start_date: date,
    end_date: date,
    together_from: date,
    first_day_set_at: ts,
    place: v.optional(placeField),
    // An encrypted account's place (`visit_place`), sealed for the operation in place_revision. Never with `place`.
    sealed_place: optString,
    place_revision: optUuid,
    memory_prompt_dismissed_user_ids: v.optional(v.array(uuid)),
    created_by_user_id: uuid,
    last_edited_by_user_id: uuid,
    created_at: ts,
    updated_at: ts,
    deleted_at: optTs,
  })
    .index("by_uuid", ["id"])
    .index("by_couple_id_deleted_at_end_date", ["couple_id", "deleted_at", "end_date"])
    .index("by_deleted_at_start_date", ["deleted_at", "start_date"]),

  // Days the partners were together, start_date to end_date on the streak's clock
  // (`lib/together.ts`): location showed them less than 1000 m apart on each, or a visit covered
  // them and then changed after they ended. Dates only, never a place. A location match on the day
  // after end_date moves end_date on. Dates older than TOGETHER_DAYS_KEPT days are deleted.
  // FK: couple_id -> couples cascade.
  together_days: defineTable({
    couple_id: uuid,
    start_date: date,
    end_date: date,
    source: v.union(v.literal("visit"), v.literal("location")),
    created_at: ts,
    updated_at: ts,
  })
    .index("by_couple_id_end_date", ["couple_id", "end_date"])
    .index("by_start_date", ["start_date"]),

  // The couple's one list of things to do together. It belongs to the couple, not to a visit, so
  // it survives a moved or deleted visit. Either partner adds, ticks, or deletes an item. Delete
  // sets deleted_at, so a late save from the other phone cannot bring an item back.
  // FK: couple_id -> couples cascade.
  together_list_items: defineTable({
    id: uuid,
    couple_id: uuid,
    title: v.string(),
    added_by_user_id: uuid,
    last_edited_by_user_id: uuid,
    done_at: optTs,
    done_by_user_id: v.optional(uuid),
    created_at: ts,
    updated_at: ts,
    deleted_at: optTs,
  })
    .index("by_uuid", ["id"])
    .index("by_couple_id_deleted_at", ["couple_id", "deleted_at"]),

  // The recap of one anniversary (lib/recap.ts): counts of what both partners can see in the app
  // from period_start up to the anniversary, and up to three moment ids. Never content. Made once
  // per couple and anniversary, counted across several calls while `counting` is set, and deleted
  // when the start date changes. `hearts_sent` keeps each sender's all-time total, so an export
  // holds only the person's own. `endRelationshipForPair` deletes the couple's rows.
  // FK: couple_id -> couples cascade.
  anniversary_recaps: defineTable({
    couple_id: uuid,
    anniversary_date: date,
    years: v.number(),
    period_start: date,
    period_end: date,
    since_joined: v.boolean(),
    counts: v.object({
      answered_together: v.number(),
      drawings: v.number(),
      memories: v.number(),
      memory_photos: v.number(),
      stories: v.number(),
      letters: v.number(),
      visits: v.number(),
      visit_days: v.number(),
      game_days: v.number(),
      calls: v.number(),
      call_seconds: v.number(),
      longest_streak_all_time: v.number(),
    }),
    hearts_sent: v.array(v.object({ user_id: uuid, count: v.number() })),
    // The couple-local day the all-time numbers were read.
    counted_on: date,
    highlights: v.array(v.object({ kind: literals("question", "drawing", "memory"), id: uuid })),
    // While counting: where it stopped, and what later sources need. `answered` holds the questions
    // the first partner answered in the period, `answered_by_both` those the second answered too.
    counting: v.optional(
      v.object({
        member_ids: v.array(uuid),
        time_zone: v.string(),
        source: v.number(),
        part: v.number(),
        cursor: v.union(v.string(), v.null()),
        answered: v.array(uuid),
        answered_by_both: v.array(uuid),
        memories: v.array(v.object({ id: uuid, photos: v.number() })),
        // Planned visits by id, cut to the period. Their days are merged when the count ends.
        visits: v.array(v.object({ id: uuid, first: date, last: date })),
        questions: v.array(uuid),
        drawings: v.array(uuid),
      }),
    ),
    created_at: ts,
  }).index("by_couple_id_anniversary_date", ["couple_id", "anniversary_date"]),

  // A photo with an optional short caption that one partner posts as an "I thought about you"
  // check-in. The phone shows it in a ring on Home for 24 hours after created_at, then keeps it in
  // the Stories archive. The server stores no expiry. seen_at is when the partner first opened it.
  // Delete sets deleted_at and only the author may delete.
  // FK: couple_id -> couples cascade; author_user_id -> users cascade; media_asset_id -> media_assets restrict.
  stories: defineTable({
    caption_revision: optUuid,
    id: uuid,
    couple_id: uuid,
    author_user_id: uuid,
    media_asset_id: uuid,
    caption: optString,
    created_at: ts,
    // Moves with every change `get_stories` shows: seen, deleted, a new description of its photo,
    // its photo hidden or shown by moderation.
    updated_at: ts,
    seen_at: optTs,
    deleted_at: optTs,
  })
    .index("by_uuid", ["id"])
    .index("by_couple_id_created_at", ["couple_id", "created_at"])
    .index("by_couple_id_updated_at_id", ["couple_id", "updated_at", "id"])
    .index("by_couple_id_deleted_at", ["couple_id", "deleted_at"])
    .index("by_media_asset_id", ["media_asset_id"]),

  // A partner's short note, shown in a bubble over their avatar on Home for 24 hours after
  // created_at. A new note replaces the old one, removing it deletes the row, and the
  // delete-expired-notes cron deletes it once its 24 hours are over.
  // FK: couple_id -> couples cascade; user_id -> users cascade. (couple_id, user_id) is unique.
  couple_notes: defineTable({
    text_revision: optUuid,
    couple_id: uuid,
    user_id: uuid,
    text: v.string(),
    created_at: ts,
  })
    .index("by_couple_id_user_id", ["couple_id", "user_id"])
    .index("by_created_at", ["created_at"]),

  // A letter one partner writes to the other (lib/letters.ts). It stays sealed until deliver_at,
  // when `deliver_letter` or the `deliver-due-letters` sweep delivers it, and the recipient opens it.
  // A `together` letter has no deliver_at and arrives at the partners' next meeting (letters.ts).
  // The recipient never reads a sealed letter, nor the body, card, image or written time of one
  // they have not opened (`get_letters`, the image read check). Only the author deletes, which sets
  // deleted_at and clears the template, body and image (`delete_letter`). Each read range has deleted_at in its key, so deleted letters cost no reads, and
  // the recipient's ranges need delivered_at, so a sealed letter never re-runs their reads.
  // FK: couple_id -> couples cascade; author_user_id, recipient_user_id -> users cascade;
  // media_asset_id -> media_assets restrict.
  letters: defineTable({
    sealed_template: optString,
    content_revision: optUuid,
    id: uuid,
    couple_id: uuid,
    author_user_id: uuid,
    recipient_user_id: uuid,
    template_key: v.optional(literals(...LETTER_TEMPLATE_KEYS)),
    body: v.optional(v.string()),
    media_asset_id: optUuid,
    delivery_kind: literals(...LETTER_DELIVERY_KINDS),
    deliver_at: optTs,
    // When the letter started to wait for its delivery: its send, or the change that moved it to
    // the next meeting. A visit brings on only the letters for the next meeting that waited since
    // before its evening. Every row has it, so the visit sweep never meets one without it.
    waits_since: ts,
    state: literals(...LETTER_STATES),
    delivered_at: optTs,
    opened_at: optTs,
    // The scheduled `deliver_letter` for `deliver_at`. An edit that moves the time cancels it.
    delivery_job_id: v.optional(v.id("_scheduled_functions")),
    ...moderation,
    created_at: ts,
    deleted_at: optTs,
  })
    .index("by_uuid", ["id"])
    .index("by_couple_id_created_at", ["couple_id", "created_at"])
    .index("by_couple_id_author_user_id_deleted_at_created_at_id", [
      "couple_id",
      "author_user_id",
      "deleted_at",
      "created_at",
      "id",
    ])
    .index("by_couple_id_recipient_user_id_deleted_at_delivered_at_id", [
      "couple_id",
      "recipient_user_id",
      "deleted_at",
      "delivered_at",
      "id",
    ])
    .index("by_couple_id_recipient_user_id_deleted_at_state_delivered_at", [
      "couple_id",
      "recipient_user_id",
      "deleted_at",
      "state",
      "delivered_at",
    ])
    .index("by_state_deleted_at_deliver_at", ["state", "deleted_at", "deliver_at"])
    .index("by_couple_id_recipient_user_id_delivery_kind_state_deleted_at", [
      "couple_id",
      "recipient_user_id",
      "delivery_kind",
      "state",
      "deleted_at",
    ])
    .index("by_media_asset_id", ["media_asset_id"]),

  // FK: couple_id -> couples cascade; user_id -> users cascade. (couple_id, user_id) is unique.
  location_sharing_preferences: defineTable({
    rejected_through: optTs,
    choice_at: optTs,
    couple_id: uuid,
    user_id: uuid,
    is_enabled: v.boolean(),
    enabled_at: optTs,
    disabled_at: optTs,
    consent_version: optString,
    source: locationSource,
    // Sending moves while Paeonia is closed. Only true while sharing is on.
    // The phone restores it after a new sign-in.
    updates_while_closed: v.boolean(),
    // Sharing is paused until this time. `is_enabled` stays true, and nothing is shared meanwhile.
    // The `resume_paused_location_sharing` cron clears it when the time passes. Never shown to the
    // partner, who keeps seeing the last stored position.
    paused_until: optTs,
    // What the phone last reported, and the phone's time of that report. Never shown to the partner.
    location_permission: v.optional(locationPermission),
    device_state_reported_at: optTs,
    created_at: ts,
    updated_at: ts,
  })
    .index("by_couple_id_user_id", ["couple_id", "user_id"])
    .index("by_user_id", ["user_id"])
    .index("by_paused_until", ["paused_until"]),

  // FK: couple_id -> couples cascade.
  // (bucket, storage_path) is unique.
  media_assets: defineTable({
    reservation_previous_epoch_id: optUuid,
    reservation_epoch_id: optUuid,
    reservation_device_id: optUuid,
    encrypted_descriptor: optString,
    shared_encrypted_descriptor: optString,
    id: uuid,
    accessibility_text: v.optional(v.string()),
    owner_user_id: uuid,
    couple_id: optUuid,
    reserved_parent_kind: literals(
      "profile_photo",
      "memory_media",
      "daily_answer_media",
      "thread_message_media",
      "widget_drawing_revision",
      "game_move",
      "exquisite_corpse_part", // Exquisite corpse
      "story",
      "guess_my_spot_round", // Guess my spot
      "letter",
      "widget_photo",
      "report_snapshot",
      "problem_report",
    ),
    reserved_parent_id: uuid,
    reserved_by_client_operation_id: uuid,
    bucket: mediaBucket,
    storage_path: v.string(),
    media_type: mediaType,
    upload_purpose: literals(
      "profile_photo",
      "memory_photo",
      "voice_note",
      "daily_answer_media",
      "thread_media",
      "widget_drawing_payload",
      "game_drawing_payload",
      "exquisite_corpse_drawing", // Exquisite corpse
      "exquisite_corpse_strip", // Exquisite corpse
      "story_photo",
      "guess_my_spot_photo", // Guess my spot
      "letter_image",
      "widget_photo",
      "report_snapshot",
      "problem_report_screenshot",
    ),
    expected_media_type: mediaType,
    expected_bucket: mediaBucket,
    mime_type: optString,
    byte_size: v.optional(v.number()),
    sha256: optString,
    width: v.optional(v.number()),
    height: v.optional(v.number()),
    duration_ms: v.optional(v.number()),
    upload_status: literals("pending", "finalized", "failed", "expired"),
    upload_expires_at: ts,
    upload_finalized_at: optTs,
    ...moderation,
    storage_delete_status: literals("none", "pending", "retrying", "deleted", "failed"),
    storage_deleted_at: optTs,
    storage_delete_attempts: v.number(),
    last_storage_delete_error: optString,
    // When the orphan sweep next asks whether anything shows the file: when a finalized upload's
    // grace ends, and some hours after a deletion failed. Every other way a file stops being shown
    // queues it at once (`lib/mediaOrphans.ts`).
    orphan_check_at: optTs,
    // Convex file storage id. Set when the upload finishes.
    storage_id: v.optional(v.id("_storage")),
    created_at: ts,
    updated_at: ts,
    deleted_at: optTs,
  })
    .index("by_uuid", ["id"])
    .index("by_bucket_storage_path", ["bucket", "storage_path"])
    .index("by_couple_id_created_at", ["couple_id", "created_at"])
    .index("by_owner_user_id_created_at", ["owner_user_id", "created_at"])
    .index("by_owner_user_id_upload_status_upload_purpose", ["owner_user_id", "upload_status", "upload_purpose"])
    .index("by_storage_delete_status_updated_at", ["storage_delete_status", "updated_at"])
    .index("by_upload_status_upload_expires_at", ["upload_status", "upload_expires_at"])
    .index("by_orphan_check_at", ["orphan_check_at"])
    .index("by_storage_id", ["storage_id"])
    // The relationship cleanup and purge read only the files of a couple they still have to change.
    .index("by_couple_id_bucket_storage_delete_status_deleted_at", [
      "couple_id",
      "bucket",
      "storage_delete_status",
      "deleted_at",
    ]),

  // The bytes of the files a person's `media_assets` rows hold (`lib/mediaStorage.ts`). Written
  // when a file is finalized and when its storage is deleted, and deleted when it reaches zero.
  // FK: user_id -> users, kept until the person's last file is deleted.
  media_storage_usage: defineTable({
    user_id: uuid,
    byte_size: v.number(),
  }).index("by_user_id", ["user_id"]),

  // FK: couple_id -> couples cascade
  memories: defineTable({
    id: uuid,
    couple_id: uuid,
    title: v.string(),
    // The operation an encrypted account sealed `title` for (`memory_title`), and the memory id it was
    // sealed for when a call's photos had to get a new memory (`create_memory`).
    title_revision: optUuid,
    title_object: optUuid,
    memory_date: date,
    // Where the memory happened, picked by a partner. City and country are stored with it so the
    // memories map can count places without looking addresses up.
    place: v.optional(
      v.object({
        name: v.string(),
        latitude: v.number(),
        longitude: v.number(),
        city: optString,
        country_code: optString,
      }),
    ),
    // An encrypted account's place (`memory_place`), sealed for the operation in place_revision. Never with `place`.
    sealed_place: optString,
    place_revision: optUuid,
    // The visit the partners made this memory for, from `create_memory`'s `p_visit_id`. Not a
    // foreign key: the visit may be deleted later, or its save may still be on its way.
    visit_id: optUuid,
    // The call whose photos this memory holds, from `create_memory`'s `p_call_id`. Not a foreign
    // key: a call's row is gone once it ends.
    call_id: optUuid,
    created_by_user_id: uuid,
    last_edited_by_user_id: uuid,
    revision: v.number(),
    ...moderation,
    created_at: ts,
    updated_at: ts,
    deleted_at: optTs,
  })
    .index("by_uuid", ["id"])
    .index("by_couple_id_memory_date_id", ["couple_id", "memory_date", "id"])
    .index("by_couple_id_updated_at_id", ["couple_id", "updated_at", "id"])
    .index("by_couple_id_visit_id", ["couple_id", "visit_id"])
    .index("by_couple_id_call_id", ["couple_id", "call_id"])
    .index("by_couple_id", ["couple_id"]),

  // FK: memory_id -> memories cascade; media_asset_id and motion_media_asset_id -> media_assets cascade.
  // (memory_id, media_asset_id) is unique. (memory_id, owner_user_id, sort_order) is unique while deleted_at is null.
  // A row with motion_media_asset_id is a Live Photo: the still in media_asset_id and its clip.
  memory_media: defineTable({
    id: uuid,
    memory_id: uuid,
    media_asset_id: uuid,
    motion_media_asset_id: optUuid,
    // The call during which this photo was taken, so a call card finds its own photos even when a
    // call back's photos join an earlier call's memory.
    call_id: optUuid,
    owner_user_id: uuid,
    sort_order: v.number(),
    ...moderation,
    created_at: ts,
    updated_at: ts,
    deleted_at: optTs,
  })
    .index("by_uuid", ["id"])
    .index("by_memory_id_owner_user_id_sort_order", ["memory_id", "owner_user_id", "sort_order"])
    .index("by_memory_id_media_asset_id", ["memory_id", "media_asset_id"])
    .index("by_media_asset_id", ["media_asset_id"])
    .index("by_motion_media_asset_id", ["motion_media_asset_id"])
    .index("by_call_id_created_at", ["call_id", "created_at"])
    .index("by_memory_id_sort_order", ["memory_id", "sort_order"])
    .index("by_owner_user_id_memory_id", ["owner_user_id", "memory_id"])
    .index("by_memory_id_moderation_status_deleted_at", ["memory_id", "moderation_status", "deleted_at"]),

  // FK: memory_id -> memories cascade. (memory_id, user_id) is unique.
  memory_notes: defineTable({
    id: uuid,
    memory_id: uuid,
    user_id: uuid,
    body: v.string(),
    // The operation an encrypted account sealed `body` for (`memory_note`).
    body_revision: optUuid,
    revision: v.number(),
    ...moderation,
    created_at: ts,
    updated_at: ts,
    deleted_at: optTs,
  })
    .index("by_uuid", ["id"])
    .index("by_memory_id_user_id", ["memory_id", "user_id"])
    .index("by_memory_id_updated_at", ["memory_id", "updated_at"])
    .index("by_memory_id_moderation_status_deleted_at", ["memory_id", "moderation_status", "deleted_at"])
    .index("by_user_id_updated_at", ["user_id", "updated_at"]),

  // FK: memory_id -> memories cascade; thread_id -> conversation_threads cascade. Both unique.
  memory_threads: defineTable({
    memory_id: uuid,
    thread_id: uuid,
    created_at: ts,
  })
    .index("by_memory_id", ["memory_id"])
    .index("by_thread_id", ["thread_id"]),

  // The replies to one story. The partner's first reply starts the thread, and the thread outlives
  // the story's 24 hours on Home. Deleting the story deletes the thread (`delete_story`).
  // FK: story_id -> stories cascade; thread_id -> conversation_threads cascade. Both unique.
  story_threads: defineTable({
    story_id: uuid,
    thread_id: uuid,
    created_at: ts,
  })
    .index("by_story_id", ["story_id"])
    .index("by_thread_id", ["thread_id"]),

  // One persistent chat per game kind and couple. Results stay in each game's history.
  game_threads: defineTable({
    subject_id: uuid,
    couple_id: uuid,
    game_kind: gameKind,
    thread_id: uuid,
    created_at: ts,
  })
    .index("by_subject_id", ["subject_id"])
    .index("by_thread_id", ["thread_id"])
    .index("by_couple_id", ["couple_id"]),

  // FK: user_id -> users cascade
  notification_preferences: defineTable({
    user_id: uuid,
    streak_reminders_enabled: v.boolean(),
    daily_challenge_enabled: v.boolean(),
    partner_answered_enabled: v.boolean(),
    widget_updates_enabled: v.boolean(),
    location_updates_enabled: v.boolean(),
    lock_screen_detail_level: literals("private", "descriptive"),
    revision: v.number(),
    created_at: ts,
    updated_at: ts,
    memories_enabled: v.boolean(),
    messages_enabled: v.boolean(),
    games_enabled: v.boolean(),
    // Reminders for birthdays, the anniversary, milestones and countdowns. See dateReminders.ts.
    date_reminders_enabled: v.boolean(),
    // Opt-in "question time" reminder. `question_time_minutes` counts minutes after local midnight (0 to 1439).
    question_time_enabled: v.boolean(),
    question_time_minutes: v.number(),
    // Letter pushes. Missing reads as on, so rows from before letters existed need no rewrite.
    letters_enabled: v.optional(v.boolean()),
    // When the question time and date reminder windows next start, so their crons read only the
    // people who are due. Unset while the reminder is off or the person has no couple. See lib/reminderTimes.ts.
    question_time_due_at: optTs,
    date_reminders_due_at: optTs,
  })
    .index("by_user_id", ["user_id"])
    .index("by_question_time_due_at", ["question_time_due_at"])
    .index("by_date_reminders_due_at", ["date_reminders_due_at"]),

  // FK: couple_id -> couples cascade
  pairing_invites: defineTable({
    id: uuid,
    created_by_user_id: uuid,
    status: literals("pending", "accepted", "revoked", "expired"),
    expires_at: ts,
    accepted_by_user_id: optUuid,
    accepted_at: optTs,
    revoked_at: optTs,
    couple_id: optUuid,
    // When the reminder cron dealt with this invite, whether or not it sent the push. See pairingReminders.ts.
    reminded_at: optTs,
    // Someone used this invite and asked to bring back their ended relationship with its creator.
    // The invite stays pending until the creator answers (`pairing:answer_relationship_restore`).
    restore_requested_by_user_id: optUuid,
    restore_requested_at: optTs,
    created_at: ts,
    updated_at: ts,
  })
    .index("by_uuid", ["id"])
    .index("by_couple_id", ["couple_id"])
    .index("by_created_by_user_id_status_expires_at", ["created_by_user_id", "status", "expires_at"])
    .index("by_status_expires_at", ["status", "expires_at"])
    .index("by_status_reminded_at_created_at", ["status", "reminded_at", "created_at"]),

  privacy_requests: defineTable({
    id: uuid,
    user_id: uuid,
    request_kind: literals("deletion", "correction"),
    status: literals("submitted", "verifying", "processing", "completed", "rejected", "cancelled"),
    requested_at: ts,
    verified_at: optTs,
    completed_at: optTs,
    cancelled_at: optTs,
    // When the request was completed, rejected or cancelled. The three years it is kept count from here.
    closed_at: optTs,
    contact_email: optString,
    requester_note: optString,
    visible_status_message: optString,
    revision: v.number(),
    created_at: ts,
    updated_at: ts,
  })
    .index("by_uuid", ["id"])
    .index("by_user_id_request_kind_status", ["user_id", "request_kind", "status"])
    .index("by_request_kind_status_requested_at", ["request_kind", "status", "requested_at"])
    .index("by_closed_at", ["closed_at"])
    .index("by_user_id_requested_at", ["user_id", "requested_at"]),

  // A problem someone told the developer about from the You tab, with what the app adds about the phone
  // (lib/problemReports.ts). The developer answers with a status and a reply the person reads in the
  // app. Deleted with the account, and a year after it closed (`retention.ts`).
  // FK: user_id -> users cascade.
  problem_reports: defineTable({
    id: uuid,
    user_id: uuid,
    message: v.string(),
    diagnostics: problemReportDiagnostics,
    status: problemReportStatus,
    reply: optString,
    replied_at: optTs,
    // Set with each reply: false until the person opens their reports, which the You tab counts.
    reply_seen: v.optional(v.boolean()),
    // When the status became solved or skipped. The year the report is kept counts from here.
    closed_at: optTs,
    created_at: ts,
    updated_at: ts,
  })
    .index("by_uuid", ["id"])
    .index("by_user_id_created_at", ["user_id", "created_at"])
    .index("by_user_id_reply_seen", ["user_id", "reply_seen"])
    .index("by_status_created_at", ["status", "created_at"])
    .index("by_closed_at", ["closed_at"]),

  // The screenshots attached to a problem report, in the order they were picked.
  // FK: report_id -> problem_reports cascade; media_asset_id -> media_assets, queued for deletion
  // when its link goes.
  problem_report_screenshots: defineTable({
    report_id: uuid,
    media_asset_id: uuid,
    sort_order: v.number(),
    created_at: ts,
  })
    .index("by_report_id_sort_order", ["report_id", "sort_order"])
    .index("by_media_asset_id", ["media_asset_id"]),

  // FK: user_id -> users cascade; profile_photo_asset_id -> media_assets set null;
  // provider_profile_photo_asset_id -> media_assets restrict
  profiles: defineTable({
    sealed_display_name: optString,
    battery_choice_at: optTs,
    name_revision: optUuid,
    shared_display_name: optString,
    avatar_decoration: v.optional(avatarDecoration),
    user_id: uuid,
    display_name: optString,
    profile_photo_asset_id: optUuid,
    time_zone_id: optString,
    time_zone_updated_at: optTs,
    onboarding_completed_at: optTs,
    revision: v.number(),
    ...moderation,
    created_at: ts,
    updated_at: ts,
    deleted_at: optTs,
    provider_profile_photo_asset_id: optUuid,
    provider_profile_photo_source: v.optional(v.literal("google")),
    // The person's answer to "Help us improve Paeonia?", when they gave it, and
    // which version of the question they saw. Missing until they answer.
    shares_usage: v.optional(v.boolean()),
    shares_usage_decided_at: optTs,
    shares_usage_notice: optString,
    // False while the person hides when they are in the app (`appPresence.ts`). Missing means shown.
    shows_presence: v.optional(v.boolean()),
    // False while the person keeps their battery from their partner (`memberStatus.ts`). Missing means shared.
    shares_battery: v.optional(v.boolean()),
    // When the person said yes to answering private topics such as Flirt, and which version of the
    // question they saw (`topics:set_private_topics_consent`). Missing before a yes and after they
    // take it back, which also deletes their answers there.
    private_topics_consent_at: optTs,
    private_topics_consent_notice: optString,
    // Whether the person shows as busy to their partner (`memberStatus:set_talk_status`), by hand
    // or from a Focus. A busy time without `busy_until` lasts until they turn it off. `set_at` is the
    // phone's time of the last change, kept while free and after a busy time ends, so a change sent
    // late never replaces a newer one. Missing until the first change.
    talk_status: v.optional(v.object({
      busy: v.boolean(),
      busy_until: optTs,
      source: literals("manual", "focus"),
      set_at: ts,
    })),
  })
    .index("by_user_id", ["user_id"])
    .index("by_profile_photo_asset_id", ["profile_photo_asset_id"])
    .index("by_provider_profile_photo_asset_id", ["provider_profile_photo_asset_id"])
    // The admin user search.
    .searchIndex("search_display_name", { searchField: "display_name" }),

  // FK: question_version_id -> question_versions cascade. (question_version_id, answer_kind) is unique.
  question_answer_kinds: defineTable({
    question_version_id: uuid,
    answer_kind: literals("text", "photo", "voice", "partner_choice", "either_or"),
    created_at: ts,
  }).index("by_question_version_id_answer_kind", ["question_version_id", "answer_kind"]),

  // FK: couple_id -> couples cascade. At most one active system collection.
  question_collections: defineTable({
    id: uuid,
    kind: literals("system", "custom", "mini_game", "topic"),
    // Topics only: the stable topic key, the shelf order, and whether the topic is private (Flirt).
    // A private topic stays off the lock screen, and a person answers it only after saying yes
    // (`profiles.private_topics_consent_at`).
    key: optString,
    sort_order: v.optional(v.number()),
    private: v.optional(v.boolean()),
    couple_id: optUuid,
    created_by_user_id: optUuid,
    status: literals("draft", "active", "retired", "archived"),
    created_at: ts,
    updated_at: ts,
  })
    .index("by_uuid", ["id"])
    .index("by_kind_status", ["kind", "status"])
    .index("by_kind_key", ["kind", "key"]),

  // A topic's localized name. FK: collection_id -> question_collections cascade. (collection_id, locale) is unique.
  question_collection_localizations: defineTable({
    collection_id: uuid,
    locale: literals("en", "nb"),
    title: v.string(),
    subtitle: v.string(),
    created_at: ts,
    updated_at: ts,
  }).index("by_collection_id_locale", ["collection_id", "locale"]),

  // One row per active topic: its names and its ready questions with their current wording, in order.
  // Derived from question_collections, question_collection_localizations, questions, question_versions,
  // question_version_localizations and question_answer_kinds, so the topic reads load one row instead of
  // about eight per question. Only `rebuildTopicCatalogs` (lib/topicCatalog.ts) writes it, at the end of
  // `catalog:sync_catalog`. FK: collection_id -> question_collections. collection_id and key are unique.
  topic_catalog: defineTable({
    collection_id: uuid,
    key: v.string(),
    sort_order: v.number(),
    private: v.boolean(),
    title_en: v.string(),
    subtitle_en: v.string(),
    title_nb: v.string(),
    subtitle_nb: v.string(),
    questions: v.array(
      v.object({
        question_id: uuid,
        question_key: v.string(),
        question_version_id: uuid,
        sort_order: v.number(),
        prompt_en: v.string(),
        short_prompt_en: v.string(),
        prompt_nb: v.string(),
        short_prompt_nb: v.string(),
        answer_kinds: v.array(v.string()),
        option_a_en: optString,
        option_b_en: optString,
        option_a_nb: optString,
        option_b_nb: optString,
      }),
    ),
  })
    .index("by_collection_id", ["collection_id"])
    .index("by_key", ["key"]),

  // FK: question_version_id -> question_versions cascade. (question_version_id, locale) is unique.
  question_version_localizations: defineTable({
    question_version_id: uuid,
    locale: literals("en", "nb"),
    prompt: v.string(),
    short_prompt: v.string(),
    // The two labels of an `either_or` ("pick one of two") version. Set only when its kinds include either_or.
    option_a: optString,
    option_b: optString,
    created_at: ts,
    updated_at: ts,
  })
    .index("by_question_version_id_locale", ["question_version_id", "locale"])
    // Content search over question wording (search.ts). The catalog is small, so one index serves every couple.
    .searchIndex("search_prompt", { searchField: "prompt", filterFields: ["locale"] }),

  // FK: question_id -> questions cascade. (question_id, version_number) is unique; one active version per question.
  question_versions: defineTable({
    id: uuid,
    question_id: uuid,
    version_number: v.number(),
    status: literals("draft", "active", "retired"),
    active_from: ts,
    retired_at: optTs,
    created_at: ts,
  })
    .index("by_uuid", ["id"])
    .index("by_question_id_version_number", ["question_id", "version_number"])
    .index("by_question_id_status", ["question_id", "status"]),

  // FK: collection_id -> question_collections cascade. (collection_id, key) is unique.
  questions: defineTable({
    id: uuid,
    collection_id: uuid,
    key: v.string(),
    status: literals("draft", "active", "retired", "archived"),
    resurfaceable: v.boolean(),
    resurface_after_months: v.optional(v.number()),
    // Topic questions: the order inside the topic.
    sort_order: v.optional(v.number()),
    created_by_user_id: optUuid,
    created_at: ts,
    updated_at: ts,
  })
    .index("by_uuid", ["id"])
    .index("by_collection_id_key", ["collection_id", "key"])
    .index("by_collection_id_status", ["collection_id", "status"]),

  // FK: pair_id -> relationship_pairs restrict; source_report_id -> content_reports set null.
  // One block per (pair_id, blocked_by_user_id, blocked_user_id). An unblock deletes the row.
  relationship_blocks: defineTable({
    id: uuid,
    pair_id: uuid,
    blocked_by_user_id: uuid,
    blocked_user_id: uuid,
    source_report_id: optUuid,
    created_at: ts,
  })
    .index("by_uuid", ["id"])
    .index("by_pair_id", ["pair_id"])
    .index("by_pair_id_blocked_by_user_id_blocked_user_id", [
      "pair_id",
      "blocked_by_user_id",
      "blocked_user_id",
    ])
    .index("by_blocked_by_user_id", ["blocked_by_user_id"])
    .index("by_blocked_user_id", ["blocked_user_id"])
    .index("by_source_report_id", ["source_report_id"]),

  // (user_low_id, user_high_id) is unique and user_low_id < user_high_id.
  relationship_pairs: defineTable({
    id: uuid,
    user_low_id: uuid,
    user_high_id: uuid,
    created_at: ts,
  })
    .index("by_uuid", ["id"])
    .index("by_user_low_id_user_high_id", ["user_low_id", "user_high_id"]),

  // FK: couple_id -> couples cascade
  relationship_sync_events: defineTable({
    id: uuid,
    user_id: uuid,
    couple_id: uuid,
    initiated_by_user_id: optUuid,
    event_kind: literals(
      "relationship_started",
      "relationship_updated",
      "relationship_ended",
      "relationship_deleted",
      "entitlement_lost",
      "content_hidden",
      "content_cleanup_scheduled",
      "content_purged",
      "account_deletion_started",
      "account_deleted",
    ),
    reason: optString,
    occurred_at: ts,
    relationship_status: relationshipStatus,
    member_status: memberStatus,
    ended_at: optTs,
    delete_after: optTs,
    local_purge_scope: v.any(),
    created_at: ts,
    updated_at: ts,
  })
    .index("by_uuid", ["id"])
    .index("by_couple_id_created_at_id", ["couple_id", "created_at", "id"])
    .index("by_user_id_created_at_id", ["user_id", "created_at", "id"]),

  // The first scan fixes the date. A pending refresh without a cursor starts at the first
  // page. Only a complete clean pass clears the number of the last failed pass.
  streak_rest_retirement: defineTable({
    retired_on: date,
    pending_refresh: v.optional(v.object({ cursor: v.optional(v.string()), had_failures: v.optional(v.boolean()) })),
    failed_refresh_pass: v.optional(v.number()),
  }),

  // FK: couple_id -> couples cascade; last_qualified_couple_day_id -> couple_days set null
  streak_states: defineTable({
    couple_id: uuid,
    current_count: v.number(),
    longest_count: v.number(),
    last_qualified_date: v.optional(date),
    last_qualified_couple_day_id: optUuid,
    next_activity_deadline_at: optTs,
    updated_at: ts,
    // A broken streak of MIN_PROTECTED_STREAK or more keeps its count here while it can come back:
    // free until save_deadline (the first couple day after the missed one), then by purchase until
    // restore_deadline (the second and third). restorable_through_date is its last qualified date.
    restorable_count: v.number(),
    restorable_through_date: v.optional(date),
    save_deadline: optTs,
    restore_deadline: optTs,
    // The couple day on which both partners last won a broken streak back for free.
    saved_on: v.optional(date),
    restored_at: optTs,
    last_restore_transaction_id: optString,
    // The deadline the couple's last free freeze covered. A new freeze is ready FREEZE_COOLDOWN_DAYS later.
    freeze_used_at: optTs,
    // When the next partner's evening reminder for this deadline is due (`nextEveningReminderAt`),
    // so the evening cron reads only those streaks. Every write of the row keeps it in step.
    evening_reminder_at: optTs,
  })
    .index("by_couple_id", ["couple_id"])
    .index("by_next_activity_deadline_at", ["next_activity_deadline_at"])
    .index("by_evening_reminder_at", ["evening_reminder_at"]),

  // apple_product_id is unique.
  subscription_products: defineTable({
    id: uuid,
    apple_product_id: v.string(),
    kind: literals("couple_subscription", "streak_restore"),
    billing_period: literals("monthly", "yearly", "one_time"),
    is_active: v.boolean(),
    created_at: ts,
    updated_at: ts,
  })
    .index("by_uuid", ["id"])
    .index("by_apple_product_id", ["apple_product_id"])
    .index("by_is_active_kind", ["is_active", "kind"]),

  // A topic question the couple put aside. It leaves the topic's total until either partner brings it back.
  // Stores no user id, so nobody can learn who skipped. FK: couple_id -> couples cascade; question_id -> questions cascade.
  // (couple_id, question_id) is unique.
  topic_question_skips: defineTable({
    couple_id: uuid,
    question_id: uuid,
    skipped_at: ts,
  }).index("by_couple_id_question_id", ["couple_id", "question_id"]),

  // New in Convex: how far each person has read a thread, for read receipts. One row per
  // (thread_id, user_id). FK: thread_id -> conversation_threads cascade; user_id -> users cascade.
  thread_read_states: defineTable({
    thread_id: uuid,
    user_id: uuid,
    last_read_message_id: uuid,
    // created_at of the last read message, so a later mark can only move forward.
    last_read_message_created_at: ts,
    read_at: ts,
  })
    .index("by_thread_id_user_id", ["thread_id", "user_id"])
    .index("by_user_id", ["user_id"]),

  // New in Convex: when each person first saw the partner's answer to a daily question,
  // for the "new" mark in the app and the read receipt on the answer. One row per
  // (instance_id, user_id), never moved forward.
  // FK: instance_id -> daily_question_instances cascade; couple_id -> couples cascade; user_id -> users cascade.
  daily_answer_seen_states: defineTable({
    instance_id: uuid,
    couple_id: uuid,
    user_id: uuid,
    seen_at: ts,
  })
    .index("by_instance_id_user_id", ["instance_id", "user_id"])
    .index("by_couple_id", ["couple_id"])
    .index("by_user_id", ["user_id"]),

  // One person's emoji reaction to one thing the couple shares (lib/reactions.ts). `target_kind` names
  // the table of `target_id`. One row per (target_kind, target_id, user_id). Choosing another emoji
  // replaces it. Clearing a reaction in a chat deletes it, and clearing one elsewhere removes its emoji,
  // so `get_reactions` can tell the partner's phone. No foreign key: the content's own delete path, the
  // day reset, the relationship purge and account deletion remove the rows (`deleteReactionsOf` and friends).
  // couple_id -> couples cascade; user_id -> users cascade.
  reactions: defineTable({
    emoji_revision: optUuid,
    target_kind: reactionTargetKind,
    target_id: uuid,
    couple_id: uuid,
    user_id: uuid,
    emoji: optString,
    created_at: ts,
    updated_at: ts,
  })
    .index("by_target_kind_target_id_user_id", ["target_kind", "target_id", "user_id"])
    .index("by_couple_id_target_kind", ["couple_id", "target_kind"])
    // `get_reactions` pages the couple's changes in this order.
    .index("by_couple_id_updated_at_target_id_user_id_target_kind", ["couple_id", "updated_at", "target_id", "user_id", "target_kind"])
    .index("by_user_id", ["user_id"]),

  // One person's private favorite: a saved question, answer, widget drawing, or finished game item.
  // Nobody else is told. (user_id, kind, target_id) is unique. `target_id` is the id of the target's own row,
  // except for `daily_question`, where it is the question id (a question's page spans every round it came back on).
  // `ordinal` is the item's number inside its kind for the games (round, creature or story number), so one
  // person's favorites of a kind page by number without reading the items. It is 0 for the other kinds.
  // Targets are not foreign keys. Reads drop a favorite whose target is gone, and the couple purge, the
  // account deletion and each game's own cleanup delete the rows.
  favorites: defineTable({
    couple_id: uuid,
    user_id: uuid,
    kind: favoriteKind,
    target_id: uuid,
    ordinal: v.number(),
    created_at: ts,
  })
    .index("by_user_id_kind_target_id", ["user_id", "kind", "target_id"])
    .index("by_user_id_kind_ordinal", ["user_id", "kind", "ordinal"])
    .index("by_user_id_created_at", ["user_id", "created_at"])
    .index("by_kind_target_id", ["kind", "target_id"])
    .index("by_couple_id", ["couple_id"]),

  // FK: message_id -> thread_messages cascade; media_asset_id -> media_assets cascade.
  // (message_id, media_asset_id) and (message_id, sort_order) are unique.
  thread_message_media: defineTable({
    message_id: uuid,
    media_asset_id: uuid,
    sort_order: v.number(),
  })
    .index("by_message_id_media_asset_id", ["message_id", "media_asset_id"])
    .index("by_message_id_sort_order", ["message_id", "sort_order"])
    .index("by_media_asset_id", ["media_asset_id"]),

  // FK: couple_id -> couples, caller_user_id and callee_user_id -> users. Holds a couple's live call
  // only, while it rings or runs: at most one row per couple, deleted when the call ends (`lib/calls.ts`).
  calls: defineTable({
    id: uuid,
    couple_id: uuid,
    caller_user_id: uuid,
    callee_user_id: uuid,
    state: literals("ringing", "active"),
    // True for a call the caller started as a video call (`start_call`'s `p_video`). It stays for
    // the whole call, whatever the cameras do later.
    is_video: v.boolean(),
    // The phone each member is in the call on. The caller's is the phone that started the call,
    // and the callee's the phone that answered, so their other phones stop ringing. Either moves
    // when the member starts the call again from another phone or after the app closed
    // (`start_call`), and the phone the call left ends its part.
    caller_device_id: uuid,
    callee_device_id: optUuid,
    // Goes up by one each time either device changes, so a phone can tell a newer row from an older one.
    devices_version: v.number(),
    ring_expires_at: ts,
    // When the first of the callee's phones showed the ring (`calls:ring_reached`), by push or from
    // the live query. A ring nothing reached by push ends as unreachable unless this is set in time.
    callee_rang_at: optTs,
    answered_at: optTs,
    // Each member's last heartbeat while the call runs. The heartbeat sweep ends a call that lost one.
    caller_seen_at: optTs,
    callee_seen_at: optTs,
    // The Cloudflare TURN usernames handed out for this call, revoked when it ends.
    turn_usernames: v.array(v.string()),
    // One entry per set of TURN credentials minted, the member who asked. Caps the sets per member.
    turn_mint_user_ids: v.array(uuid),
    turn_refund_user_ids: v.optional(v.array(uuid)),
    created_at: ts,
  })
    .index("by_uuid", ["id"])
    .index("by_couple_id", ["couple_id"])
    .index("by_state", ["state"]),

  // FK: couple_id -> couples, user_id -> users. What one person's phone measured about one call's
  // connection, sent when the call ends there (`calls:report_call_quality`). At most one row per call
  // and person. Deleted when the relationship ends, and after 30 days (`retention.ts`).
  call_reports: defineTable({
    call_id: uuid,
    couple_id: uuid,
    user_id: uuid,
    role: literals("caller", "callee"),
    ...callQualityReport.fields,
    created_at: ts,
  })
    .index("by_call_id_user_id", ["call_id", "user_id"])
    .index("by_couple_id", ["couple_id"])
    .index("by_user_id_created_at", ["user_id", "created_at"])
    .index("by_created_at", ["created_at"]),

  // FK: thread_id -> conversation_threads cascade. reply_to_message_id -> thread_messages
  // in the same thread, kept when that message is removed (the reader hides its text).
  // reply_to_answer_id -> daily_question_answers of the thread's question, kept the same way.
  // A message replies to at most one message, answer or finished game result.
  thread_messages: defineTable({
    sealed_body: optString,
    message_auth: v.optional(v.object({
      proof: v.string(), route: v.string(), links: v.string(), original: v.string(),
    })),
    body_revision: optUuid,
    id: uuid,
    thread_id: uuid,
    // The thread's couple, repeated so `search_body` can search one couple's messages.
    couple_id: uuid,
    sender_user_id: uuid,
    body: optString,
    reply_to_message_id: optUuid,
    reply_to_answer_id: optUuid,
    reply_to_game_result_source: v.optional(gameChatSource),
    // Set on the row a call leaves in the couple chat when it ends (`lib/calls.ts`). Its id is the
    // call's id, its sender the caller, and it has no body. It cannot be edited or reported. A
    // message can reply to it, as a decline's reply and a voice message after no answer do.
    call: v.optional(callRecord),
    // Set on an ask to talk (`talk.ts`). Like a call's row it has no body and cannot be edited,
    // replied to, reacted to or reported.
    talk: v.optional(talkRecord),
    // A view-once photo or video (`lib/viewOnce.ts`). `view_once` is absent on a normal message and
    // on one that was kept. `view_once_expires_at` is set only while it is unopened.
    view_once: v.optional(literals("unopened", "opened", "expired")),
    view_once_expires_at: optTs,
    view_once_opened_at: optTs,
    // Who kept a view-once message in the chat. Set for good, and the message is a normal one from then on.
    saved_by_user_id: optUuid,
    // The first time the partner took a screenshot or recorded the screen while it was open.
    screenshot_at: optTs,
    created_at: ts,
    updated_at: ts,
    edited_at: optTs,
    deleted_at: optTs,
    ...moderation,
  })
    .index("by_uuid", ["id"])
    .index("by_sender_user_id_created_at", ["sender_user_id", "created_at"])
    .index("by_view_once_expires_at", ["view_once_expires_at"])
    .index("by_thread_id_created_at_id", ["thread_id", "created_at", "id"])
    .index("by_thread_id_moderation_status_deleted_at_created_at", [
      "thread_id",
      "moderation_status",
      "deleted_at",
      "created_at",
    ])
    .index("by_couple_id_talk_state", ["couple_id", "talk.state"])
    .searchIndex("search_body", { searchField: "body", filterFields: ["couple_id"] }),

  // FK: user_id -> users cascade. push_token_hash is unique while disabled_at is null.
  user_devices: defineTable({
    id: uuid,
    user_id: uuid,
    platform: literals("ios", "ipados"),
    push_token: v.string(),
    push_token_hash: v.string(),
    apns_environment: apnsEnvironment,
    locale: optString,
    time_zone_id: optString,
    app_version: optString,
    // The PushKit token that rings this phone for a call (`push:send_call_ring`).
    voip_push_token: optString,
    last_seen_at: ts,
    revision: v.number(),
    created_at: ts,
    updated_at: ts,
    disabled_at: optTs,
    // Pushes in a row that APNs refused for this token alone (`record_pushes`). The third retires it.
    push_failures: v.optional(v.number()),
  })
    .index("by_uuid", ["id"])
    // A token works on one APNs host only, so the token alone finds its device.
    .index("by_push_token_hash_disabled_at", ["push_token_hash", "disabled_at"])
    .index("by_voip_push_token_disabled_at", ["voip_push_token", "disabled_at"])
    .index("by_user_id_disabled_at", ["user_id", "disabled_at"])
    .index("by_disabled_at", ["disabled_at"]),

  // FK: couple_id -> couples cascade; active_revision_id -> widget_drawing_revisions set null. couple_id is unique.
  widget_canvases: defineTable({
    id: uuid,
    couple_id: uuid,
    active_revision_id: optUuid,
    created_at: ts,
    updated_at: ts,
    deleted_at: optTs,
  })
    .index("by_uuid", ["id"])
    .index("by_couple_id", ["couple_id"]),

  // FK: canvas_id -> widget_canvases cascade; parent_revision_id -> self set null;
  // payload_media_asset_id -> media_assets cascade (unique)
  widget_drawing_revisions: defineTable({
    id: uuid,
    canvas_id: uuid,
    author_user_id: uuid,
    parent_revision_id: optUuid,
    format: v.literal("pkdrawing"),
    format_version: v.number(),
    payload_media_asset_id: uuid,
    payload_bytes: v.number(),
    uncompressed_bytes: v.number(),
    compression: literals("none", "gzip"),
    stroke_count: v.optional(v.number()),
    point_count: v.optional(v.number()),
    bounds: v.optional(v.any()),
    renderer_version: v.number(),
    client_decode_validated_at: ts,
    client_renderer_version: v.string(),
    client_validation_version: v.string(),
    ...moderation,
    created_at: ts,
    updated_at: ts,
    deleted_at: optTs,
  })
    .index("by_uuid", ["id"])
    .index("by_author_user_id_created_at", ["author_user_id", "created_at"])
    .index("by_canvas_id_created_at_id", ["canvas_id", "created_at", "id"])
    .index("by_payload_media_asset_id", ["payload_media_asset_id"])
    .index("by_canvas_id_moderation_status_deleted_at", ["canvas_id", "moderation_status", "deleted_at"]),

  // The photo each person put on their partner's Home Screen widget, one per sender. A new send
  // replaces it (lib/widgetPhotos.ts). FK: couple_id -> couples cascade; sender_user_id -> users
  // cascade; media_asset_id -> media_assets restrict.
  widget_photos: defineTable({
    id: uuid,
    couple_id: uuid,
    sender_user_id: uuid,
    media_asset_id: uuid,
    width: v.optional(v.number()),
    height: v.optional(v.number()),
    sent_at: ts,
    updated_at: ts,
  })
    .index("by_couple_id_sender_user_id", ["couple_id", "sender_user_id"])
    .index("by_sender_user_id", ["sender_user_id"])
    .index("by_media_asset_id", ["media_asset_id"]),

  // FK: user_id -> users cascade; drawing.media_asset_id -> media_assets restrict. One row per user.
  // What the inviter makes before their partner joins (firstDay.ts). accept_pairing_invite turns it
  // into couple content and deletes the row.
  first_day_drafts: defineTable({
    gift_couple_id: optUuid,
    gift_partner_id: optUuid,
    gift_instance_id: optUuid,
    gift_answer_id: optUuid,
    answer_revision: optUuid,
    user_id: uuid,
    started_on: v.optional(date),
    // Picked once by start_first_day_draft. It becomes the couple's question on the day the partner joins.
    question_version_id: optUuid,
    answer: v.optional(v.object({ body: v.string(), answered_at: ts })),
    drawing: v.optional(
      v.object({
        media_asset_id: uuid,
        // The revision id the drawing gets on the couple's canvas: the asset's reserved_parent_id.
        revision_id: uuid,
        payload_bytes: v.number(),
        uncompressed_bytes: v.number(),
        compression: literals("none", "gzip"),
        stroke_count: v.optional(v.number()),
        point_count: v.optional(v.number()),
        bounds: v.optional(v.any()),
        sha256: v.string(),
        client_decode_validated_at: ts,
        client_renderer_version: v.string(),
        client_validation_version: v.string(),
        saved_at: ts,
      }),
    ),
    created_at: ts,
    updated_at: ts,
  })
    .index("by_user_id", ["user_id"])
    .index("by_drawing_media_asset_id", ["drawing.media_asset_id"]),

  // ---- games (new in Convex, see games.ts and docs/games/draw-and-guess.md) ----
  // Every games table has a couple_id index. Relationship cleanup deletes the rows (lib/gameRegistry.ts).
  // game_settings, game_invites, game_plays, game_play_days, game_hidden_waits, and game_seen_waits are shared by every game kind. The presence component keeps who
  // has a game open (lib/presence.ts). games, game_moves, game_guesses, and
  // game_used_words belong to Draw & Guess (lib/drawAndGuess.ts).

  // FK: couple_id -> couples cascade. couple_id is unique. Shared by all games.
  game_settings: defineTable({
    couple_id: uuid,
    play_style: gamePlayStyle,
    language: gameLanguage,
    updated_by_user_id: uuid,
    // Who has seen the settings: whoever set them, and a partner who tapped through what the other
    // picked. The app shows that moment once, to a partner who is not in this list.
    seen_by_user_ids: v.array(uuid),
    created_at: ts,
    updated_at: ts,
  }).index("by_couple_id", ["couple_id"]),

  // FK: couple_id -> couples cascade. (couple_id, kind) is unique.
  games: defineTable({
    word_histories: v.optional(v.record(v.string(), v.object({ revision: uuid, sealed: v.string() }))),
    id: uuid,
    couple_id: uuid,
    kind: v.literal("draw_and_guess"),
    // choosing_word: the drawer picks a word. drawing: a round is open and the drawer draws.
    // guessing: the drawing is sent and the guesser guesses. turn_user_id is the person who acts next.
    state: literals("choosing_word", "drawing", "guessing"),
    turn_user_id: uuid,
    turn_number: v.number(),
    current_round_id: optUuid,
    // Three fixed choices, only while state is choosing_word. Only the drawer may read them.
    word_choices: v.optional(
      v.array(v.object({ difficulty: wordDifficulty, word_id: v.string(), word: v.string() })),
    ),
    // Always kept: the shared total (word points) and each partner's own total (word points plus the speed bonus).
    shared_points: v.number(),
    points_by_user: v.record(v.string(), v.number()),
    turn_started_at: ts,
    turn_reminder_sent_at: optTs,
    version: v.number(),
    created_by_user_id: uuid,
    created_at: ts,
    updated_at: ts,
  })
    .index("by_uuid", ["id"])
    .index("by_couple_id_kind", ["couple_id", "kind"])
    .index("by_turn_reminder_sent_at_turn_started_at", ["turn_reminder_sent_at", "turn_started_at"]),

  // FK: game_id -> games cascade. One row per round. (game_id, round_number) is unique.
  game_moves: defineTable({
    sealed_word: optString,
    word_tag: optString,
    id: uuid,
    game_id: uuid,
    couple_id: uuid,
    round_number: v.number(),
    drawer_user_id: uuid,
    guesser_user_id: uuid,
    state: literals("drawing", "guessing", "solved", "missed"),
    // Maintained by patchMove so skipped drawings never require a history scan.
    chat_result_available: v.boolean(),
    difficulty: literals("easy", "medium", "hard", "custom"),
    // Absent for a custom word.
    word_id: optString,
    // Lowercase, single spaces.
    word: optString,
    points: v.number(),
    // FK: media_assets restrict. A pkdrawing in the game-drawings bucket.
    drawing_media_asset_id: optUuid,
    drawing_submitted_at: optTs,
    guesser_first_seen_at: optTs,
    started_at: ts,
    ended_at: optTs,
    solve_ms: v.optional(v.number()),
    // Guesser bonuses of a solve: 0, 1, or 2 for speed, 0 or 1 for the first try.
    speed_bonus: v.number(),
    first_try_bonus: v.optional(v.number()),
    // How many game_guesses rows the round has, so reads never count them.
    attempt_count: v.number(),
    // Letters the guesser's hints showed before the correct guess. Set on a solve. Any hint zeroes both bonuses.
    hints_used: v.optional(v.number()),
    // True when this hint-free solve beat every earlier hint-free solve by the same guesser. Fixed at solve time.
    personal_best: v.optional(v.boolean()),
    // When each partner first dismissed the finished round's result. The first time wins.
    drawer_result_seen_at: optTs,
    guesser_result_seen_at: optTs,
    created_at: ts,
    updated_at: ts,
  })
    .index("by_uuid", ["id"])
    .index("by_game_id_round_number", ["game_id", "round_number"])
    .index("by_couple_id", ["couple_id"])
    .index("by_drawing_media_asset_id", ["drawing_media_asset_id"])
    .index("by_couple_id_chat_result_available_ended_at_id", ["couple_id", "chat_result_available", "ended_at", "id"]),

  // FK: move_id -> game_moves cascade
  game_guesses: defineTable({
    sealed_text: optString,
    id: uuid,
    move_id: uuid,
    couple_id: uuid,
    user_id: uuid,
    // Trimmed, lowercase, single spaces.
    text: optString,
    correct: v.boolean(),
    created_at: ts,
  })
    .index("by_move_id_created_at", ["move_id", "created_at"])
    .index("by_couple_id", ["couple_id"]),

  // FK: game_id -> games cascade. Words already shown to the couple.
  game_used_words: defineTable({
    game_id: uuid,
    couple_id: uuid,
    language: gameLanguage,
    difficulty: wordDifficulty,
    word_id: v.string(),
    created_at: ts,
  })
    .index("by_game_id_language_difficulty", ["game_id", "language", "difficulty"])
    .index("by_couple_id", ["couple_id"]),

  // The last invite each partner sent. (couple_id, kind, sender_user_id) is unique.
  game_invites: defineTable({
    couple_id: uuid,
    kind: gameKind,
    sender_user_id: uuid,
    sent_at: ts,
    // When the partner first opened the game after this invite. A new invite clears it.
    answered_at: optTs,
  }).index("by_couple_id_kind_sender_user_id", ["couple_id", "kind", "sender_user_id"]),

  // When either partner last had each game open, so the Games tab lists the games played most
  // recently first. A kind without a row was never opened. (couple_id, kind) is unique.
  game_plays: defineTable({
    couple_id: uuid,
    kind: gameKind,
    last_played_at: ts,
  }).index("by_couple_id_kind", ["couple_id", "kind"]),

  // Who had any game open on each couple day (`resolveCoupleDayAnchorAt`, a YYYY-MM-DD date), so the
  // Games tab can count the days both partners played. Each user id appears once. (couple_id, day) is unique.
  game_play_days: defineTable({
    couple_id: uuid,
    day: v.string(),
    user_ids: v.array(uuid),
  }).index("by_couple_id_day", ["couple_id", "day"]),

  // The Live Activity a viewer's phones show while the partner is in a game. A row exists only while
  // the activity runs, one per viewer and couple, and only `nextGameActivity` (lib/liveActivities.ts)
  // moves it. Ending the activity deletes the row. `id` is the activity's id, which the phone holds in
  // its attributes. `turn` is whose turn it is in `game_kind`, from the viewer's side. `ends_at` is
  // when the activity ends unless the partner's game screen shows up again. `pushed_at` is the last
  // push that moved the stale date.
  game_live_activities: defineTable({
    id: uuid,
    couple_id: uuid,
    viewer_user_id: uuid,
    partner_user_id: uuid,
    game_kind: gameKind,
    turn: literals("yours", "theirs", "none"),
    ends_at: optTs,
    pushed_at: ts,
    alerted_at: ts,
  })
    .index("by_uuid", ["id"])
    .index("by_couple_id_partner_user_id", ["couple_id", "partner_user_id"])
    .index("by_viewer_user_id", ["viewer_user_id"]),

  // ActivityKit push tokens. `start` is one install's push-to-start token. `update` is the token
  // of one running activity on that install. `install_id` is the app's id for this sign-in on the
  // phone, so a new token replaces the old one. An account keeps at most five start tokens
  // (`MAX_START_TOKENS` in liveActivities.ts). FK: user_id -> users cascade.
  live_activity_tokens: defineTable({
    id: uuid,
    user_id: uuid,
    install_id: uuid,
    kind: literals("start", "update"),
    activity_id: optUuid,
    token: v.string(),
    token_hash: v.string(),
    apns_environment: apnsEnvironment,
    locale: optString,
    created_at: ts,
    updated_at: ts,
  })
    .index("by_uuid", ["id"])
    .index("by_user_id_kind", ["user_id", "kind"])
    .index("by_install_id_kind_activity_id", ["install_id", "kind", "activity_id"])
    .index("by_activity_id", ["activity_id"])
    .index("by_token_hash", ["token_hash"]),

  // One ActivityKit push to one token. The send reads the token row when it is due. A start or an
  // update reads the activity's game and turn then, and a start or an alert the partner's name, so
  // the row holds no name. `game_kind` is what an end names. `delivery` is `LiveActivityDelivery` in
  // lib/liveActivities.ts. FK: target_token_id -> live_activity_tokens cascade.
  live_activity_push_outbox: defineTable({
    id: uuid,
    recipient_user_id: uuid,
    target_token_id: uuid,
    activity_id: uuid,
    event: literals("start", "update", "end"),
    game_kind: gameKind,
    delivery: liveActivityDelivery,
    provider_message_id: optString,
    last_error: optString,
    scheduled_for: ts,
    // When the push drain may take the row next (pushQueue.ts). Set while the row is pending.
    next_attempt_at: optTs,
    // Sends the drain started for this row since it was last scheduled.
    send_attempts: v.optional(v.number()),
    sent_at: optTs,
    failed_at: optTs,
    created_at: ts,
  })
    .index("by_uuid", ["id"])
    .index("by_recipient_user_id", ["recipient_user_id"])
    .index("by_created_at", ["created_at"])
    .index("by_next_attempt_at", ["next_attempt_at"]),

  // What a person put aside with "Not now" on the Games tab: the keys of the waits of one game kind
  // when they tapped it (`GameWait` in lib/games.ts). A wait whose key is here neither counts toward
  // the badges nor puts the game under "Right now", and a new turn, result or invite has a new key.
  // Each hide overwrites the row. (couple_id, user_id, kind) is unique.
  game_hidden_waits: defineTable({
    couple_id: uuid,
    user_id: uuid,
    kind: gameKind,
    wait_keys: v.array(v.string()),
    hidden_at: ts,
  }).index("by_couple_id_user_id_kind", ["couple_id", "user_id", "kind"]),

  // What a person has seen on the Games tab: the keys of every wait (`GameWait` in lib/games.ts) as
  // `<kind>:<key>` when the tab last showed. A seen wait no longer counts toward the badges, but its
  // game stays under "Right now". A new turn, result or invite has a new key, so it counts again.
  // Each visit overwrites the row. (couple_id, user_id) is unique.
  game_seen_waits: defineTable({
    couple_id: uuid,
    user_id: uuid,
    wait_keys: v.array(v.string()),
    seen_at: ts,
  }).index("by_couple_id_user_id", ["couple_id", "user_id"]),

  // Story Chain (storyChain.ts, lib/storyChain.ts). Rows are deleted with the couple's other game
  // rows through the game registry.

  // FK: couple_id -> couples cascade. couple_id is unique: one game per couple.
  story_chain_games: defineTable({
    id: uuid,
    couple_id: uuid,
    state: literals("choosing_opening", "writing", "titling"),
    turn_user_id: uuid,
    turn_number: v.number(),
    current_story_id: optUuid,
    story_count: v.number(),
    finished_count: v.number(),
    turn_started_at: ts,
    turn_reminder_sent_at: optTs,
    version: v.number(),
    created_by_user_id: uuid,
    created_at: ts,
    updated_at: ts,
  })
    .index("by_uuid", ["id"])
    .index("by_couple_id", ["couple_id"])
    .index("by_turn_reminder_sent_at_turn_started_at", ["turn_reminder_sent_at", "turn_started_at"]),

  // FK: game_id -> story_chain_games cascade, couple_id -> couples cascade. (game_id, story_number) is unique.
  // `lines` holds at most 20 lines of at most 240 characters, so a story stays small.
  story_chain_stories: defineTable({
    id: uuid,
    game_id: uuid,
    couple_id: uuid,
    story_number: v.number(),
    starter_user_id: uuid,
    opening_id: optString,
    opening_text: optString,
    opening_revision: optUuid,
    state: literals("writing", "titling", "finished"),
    lines: v.array(
      v.object({
        id: uuid,
        number: v.number(),
        author_user_id: uuid,
        text: v.string(),
        revision: optUuid,
        // The word this line gave to the next line.
        dare_word: optString,
        dare_word_id: optString,
        created_at: ts,
      }),
    ),
    last_line_user_id: optUuid,
    title: optString,
    title_revision: optUuid,
    titled_by_user_id: optUuid,
    finished_at: optTs,
    // The partners who have seen the finished story.
    seen_by: v.array(uuid),
    created_at: ts,
    updated_at: ts,
  })
    .index("by_uuid", ["id"])
    .index("by_game_id_story_number", ["game_id", "story_number"])
    .index("by_couple_id_story_number", ["couple_id", "story_number"])
    .index("by_couple_id_state_finished_at_id", ["couple_id", "state", "finished_at", "id"]),

  // The openings and dare words a couple has used, per language. A kind starts over when used up.
  story_chain_used: defineTable({
    game_id: uuid,
    couple_id: uuid,
    language: gameLanguage,
    kind: literals("opening", "word"),
    content_id: v.string(),
    created_at: ts,
  })
    .index("by_game_id_language_kind", ["game_id", "language", "kind"])
    .index("by_couple_id", ["couple_id"]),
  // Mind Meld: mind_meld_games, mind_meld_rounds, mind_meld_words (lib/mindMeld.ts, docs/games/mind-meld.md).
  ...mindMeldTables,
  // Consensio: consensio_games, consensio_rounds, consensio_used_topics (lib/consensio.ts, docs/games/consensio.md).
  ...consensioTables,
  ...piccanteTables,
  // Guess my spot: guess_my_spot_games, guess_my_spot_rounds (lib/guessMySpot.ts, docs/games/guess-my-spot.md).
  ...guessMySpotTables,
  // Exquisite corpse (docs/games/exquisite-corpse.md). Four tables, deleted with the couple's other game rows (lib/exquisiteCorpse.ts).
  // FK: couple_id -> couples cascade. couple_id is unique. part_index (0 head, 1 body, 2 legs, 3 feet) is the next part.
  exquisite_corpse_games: defineTable({
    id: uuid,
    couple_id: uuid,
    created_by_user_id: uuid,
    turn_user_id: uuid,
    turn_started_at: ts,
    turn_reminder_sent_at: optTs,
    figure_id: optUuid,
    figure_number: v.number(),
    part_index: v.number(),
    figures_finished: v.number(),
    version: v.number(),
    created_at: ts,
    updated_at: ts,
  })
    .index("by_uuid", ["id"])
    .index("by_couple_id", ["couple_id"])
    .index("by_turn_reminder_sent_at_turn_started_at", ["turn_reminder_sent_at", "turn_started_at"]),

  // FK: game_id -> exquisite_corpse_games cascade. The client makes the id. The reveal seen times keep the first write.
  // The feet drawer names the finished figure with their reveal seen mark, and the first name stays.
  exquisite_corpse_figures: defineTable({
    id: uuid,
    couple_id: uuid,
    game_id: uuid,
    number: v.number(),
    starter_user_id: uuid,
    created_at: ts,
    finished_at: optTs,
    name: optString,
    named_by_user_id: optUuid,
    starter_reveal_seen_at: optTs,
    partner_reveal_seen_at: optTs,
    updated_at: ts,
  })
    .index("by_uuid", ["id"])
    .index("by_game_id_number", ["game_id", "number"])
    .index("by_couple_id_number", ["couple_id", "number"])
    .index("by_couple_id_finished_at_id", ["couple_id", "finished_at", "id"]),

  // FK: figure_id -> exquisite_corpse_figures cascade; media_assets restrict. The client makes the id. The strip is for the head, body and legs only.
  exquisite_corpse_parts: defineTable({
    id: uuid,
    couple_id: uuid,
    game_id: uuid,
    figure_id: uuid,
    figure_number: v.number(),
    part_index: v.number(),
    drawer_user_id: uuid,
    drawing_media_asset_id: uuid,
    strip_media_asset_id: optUuid,
    idea_id: optString,
    idea_text: optString,
    idea_revision: optUuid,
    created_at: ts,
  })
    .index("by_uuid", ["id"])
    .index("by_figure_id_part_index", ["figure_id", "part_index"])
    .index("by_drawing_media_asset_id", ["drawing_media_asset_id"])
    .index("by_strip_media_asset_id", ["strip_media_asset_id"])
    .index("by_couple_id", ["couple_id"]),

  // FK: couple_id -> couples cascade. (couple_id, kind) is unique. One row per couple and board game: the current
  // game, the couple's tallies, and the last finished game (see boardGames.ts and docs/games/board-games.md).
  board_games: defineTable({
    id: uuid,
    couple_id: uuid,
    kind: literals("connect_four", "dots_and_boxes", "ultimate_tic_tac_toe", "ludo"),
    // Starts at 1 and goes up with every rematch.
    game_number: v.number(),
    status: literals("playing", "finished"),
    // Player one of the current game. Player one moves first.
    first_user_id: uuid,
    // The move indexes in order. The board comes from replaying them with the kind's rules.
    moves: v.array(v.number()),
    // Absent once the game is finished.
    turn_user_id: optUuid,
    // Absent for a draw and while playing.
    winner_user_id: optUuid,
    win_line: v.array(v.number()),
    // Written with the first move by the starter. 1 to 60 characters on one line.
    stake: optString,
    stake_revision: optUuid,
    stake_by_user_id: optUuid,
    // Ludo only. Each partner's piece color by user id, always two different colors. It stays across rematches, and a partner changes theirs with the first move of a game.
    colors_by_user: v.optional(v.record(v.string(), literals(...LUDO_COLORS))),
    // FK: media_assets. The hidden photo of a dots_and_boxes game. Nothing is cascaded: every read checks that the photo is still visible.
    photo_media_asset_id: optUuid,
    // The last finished game, kept after a rematch starts so a partner who missed the ending can see it.
    previous: v.optional(
      v.object({
        game_number: v.number(),
        first_user_id: uuid,
        moves: v.array(v.number()),
        winner_user_id: optUuid,
        win_line: v.array(v.number()),
        stake: optString,
        stake_revision: optUuid,
        photo_media_asset_id: optUuid,
        finished_at: ts,
      }),
    ),
    // Tallies never reset. Keyed by user id.
    wins_by_user: v.record(v.string(), v.number()),
    draws: v.number(),
    games_finished: v.number(),
    started_at: ts,
    finished_at: optTs,
    turn_started_at: ts,
    // Set once the 72-hour reminder went out for the turn, and when the game ends so no reminder follows.
    turn_reminder_sent_at: optTs,
    version: v.number(),
    created_by_user_id: uuid,
    created_at: ts,
    updated_at: ts,
  })
    .index("by_uuid", ["id"])
    .index("by_couple_id_kind", ["couple_id", "kind"])
    .index("by_turn_reminder_sent_at_turn_started_at", ["turn_reminder_sent_at", "turn_started_at"]),

  // FK: couple_id -> couples cascade. (couple_id, kind, game_number) is unique.
  // Every finished board game, written by the move that ends it, so the couple can look back and watch it again.
  board_game_history: defineTable({
    game_id: optUuid,
    couple_id: uuid,
    kind: literals("connect_four", "dots_and_boxes", "ultimate_tic_tac_toe", "ludo"),
    game_number: v.number(),
    first_user_id: uuid,
    moves: v.array(v.number()),
    // Absent for a draw.
    winner_user_id: optUuid,
    win_line: v.array(v.number()),
    stake: optString,
    stake_revision: optUuid,
    started_at: ts,
    finished_at: ts,
  })
    .index("by_couple_id_kind_game_number", ["couple_id", "kind", "game_number"])
    .index("by_couple_id_kind_finished_at_game_number", ["couple_id", "kind", "finished_at", "game_number"]),

  // FK: couple_id -> couples cascade; user_id -> users cascade. (couple_id, user_id) is unique.
  // A partner's own mark for all board games, as base64 PKDrawing data.
  board_game_marks: defineTable({
    couple_id: uuid,
    user_id: uuid,
    drawing: v.string(),
    drawing_revision: optUuid,
    created_at: ts,
    updated_at: ts,
  }).index("by_couple_id_user_id", ["couple_id", "user_id"]),

  // One "Download my data" job per request (dataExport.ts). The person asks, an action collects their rows
  // and files into zip parts, and the parts expire three days after they are ready. `progress` runs from 0 to 1.
  // FK: user_id -> users cascade.
  data_exports: defineTable({
    scope_hash: optString,
    device_assembly: v.optional(v.boolean()),
    id: uuid,
    user_id: uuid,
    status: literals("preparing", "ready", "failed", "expired"),
    // The language of the README and file descriptions, from the person's app language.
    locale: gameLanguage,
    include_files: v.boolean(),
    progress: v.number(),
    // Counts for the person's summary once the export is ready.
    row_count: v.number(),
    file_count: v.number(),
    skipped_file_count: v.number(),
    part_count: v.number(),
    byte_size: v.number(),
    // The `dataExportWorkpool` job of the build's current step, so a step that waits in the queue
    // is not taken for a stuck build.
    build_work_id: optString,
    error_code: optString,
    ready_at: optTs,
    expires_at: optTs,
    created_at: ts,
    updated_at: ts,
  })
    .index("by_uuid", ["id"])
    .index("by_user_id_created_at", ["user_id", "created_at"])
    .index("by_status_expires_at", ["status", "expires_at"]),

  // One zip file of an export. Part 1 holds the README, the JSON files and as many media files as fit.
  // `asset_ids` lists the media files the part holds. FK: export_id -> data_exports cascade.
  // (export_id, part_number) is unique. storage_id is missing until the part is built.
  data_export_parts: defineTable({
    id: uuid,
    export_id: uuid,
    part_number: v.number(),
    file_name: v.string(),
    asset_ids: v.array(uuid),
    storage_id: v.optional(v.id("_storage")),
    byte_size: v.optional(v.number()),
    created_at: ts,
  })
    .index("by_uuid", ["id"])
    .index("by_export_id_part_number", ["export_id", "part_number"])
    .index("by_storage_id", ["storage_id"]),

  // One JSON data file of an export, written while the build collects a table and deleted once the
  // zip part that holds it is stored. The file is deflated already: `size` and `crc` are those of the
  // JSON text, `byte_size` is what storage holds. `path` and `part_number` are set when the build plans
  // the parts. FK: export_id -> data_exports cascade.
  data_export_chunks: defineTable({
    id: uuid,
    export_id: uuid,
    source_table: v.string(),
    group: v.string(),
    chunk_index: v.number(),
    row_count: v.number(),
    size: v.number(),
    crc: v.number(),
    byte_size: v.number(),
    storage_id: v.id("_storage"),
    path: optString,
    part_number: v.optional(v.number()),
    created_at: ts,
  })
    .index("by_uuid", ["id"])
    .index("by_export_id_part_number", ["export_id", "part_number"])
    .index("by_storage_id", ["storage_id"]),

  // FK: user_id -> users cascade. (widget_push_token_hash, widget_kind) is unique while disabled_at is null.
  widget_push_devices: defineTable({
    id: uuid,
    user_id: uuid,
    widget_kind: v.string(),
    widget_push_token: v.string(),
    widget_push_token_hash: v.string(),
    apns_environment: apnsEnvironment,
    locale: optString,
    time_zone_id: optString,
    app_version: optString,
    last_seen_at: ts,
    revision: v.number(),
    created_at: ts,
    updated_at: ts,
    disabled_at: optTs,
    // Pushes in a row that APNs refused for this token alone (`record_pushes`). The third retires it.
    push_failures: v.optional(v.number()),
  })
    .index("by_uuid", ["id"])
    .index("by_token_hash_widget_kind", ["widget_push_token_hash", "widget_kind"])
    .index("by_user_id_disabled_at", ["user_id", "disabled_at"])
    .index("by_disabled_at", ["disabled_at"]),
});
