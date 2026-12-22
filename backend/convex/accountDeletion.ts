import { vOnCompleteArgs } from "@convex-dev/workpool";
import { paginationOptsValidator } from "convex/server";
import { v } from "convex/values";
import { internal } from "./_generated/api";
import type { Doc, Id, TableNames } from "./_generated/dataModel";
import { internalAction, internalMutation, internalQuery, type ActionCtx, type MutationCtx } from "./_generated/server";
import { findCurrentCouple } from "./lib/access";
import { authProviderFromIdentity } from "./lib/auth";
import { backgroundWorkpool } from "./lib/backgroundWorkpool";
import { getByUuid, withTouch, withUpdatedAt, type ReaderCtx } from "./lib/db";
import { fail } from "./lib/errors";
import { newUuid, uuidArg } from "./lib/ids";
import { consumeRateLimit, rateLimiter } from "./lib/rateLimits";
import { deleteUserDataExports } from "./lib/dataExportFiles";
import { revokeEntitlementGrant } from "./lib/entitlements";
import { deleteFirstDayDraft } from "./lib/firstDay";
import { deleteMemberStatusForUser } from "./lib/memberStatus";
import { queueOldMediaAssetIfOrphaned, queueOrphanedMediaAssetForDelete } from "./lib/mediaOrphans";
import { enqueueAnalyticsDeletion, queueAnalyticsDeletion } from "./lib/analyticsDeletions";
import {
  deleteClerkUser,
  fetchAppleSubjects,
  clerkUserExists,
  fetchClerkUserIds,
  revokeAppleAuthorization,
  stableAuthDeleteErrorCode,
} from "./lib/accountDeletionProviders";
import { removePresenceRooms } from "./lib/presence";
import { pushStatus } from "./lib/pushStatus";
import { clearedForAccountDeletion, findProfile, updateProfile } from "./lib/profiles";
import { endRelationshipForPair } from "./lib/relationshipEnd";
import { deleteUserInvitations, deleteUserRelationshipRecords, retireTypedSlots } from "./lib/relationshipRecords";
import { dropInvitePreview } from "./lib/privateInvites";
import { tombstoneReportTargets } from "./lib/reports";
import { nowIso } from "./lib/time";
import { deleteUserWidgetPhotos } from "./lib/widgetPhotos";
import { deleteUserProblemReports } from "./lib/problemReports";
import { authProvider as authProviderValidator, literals } from "./lib/validators";

type AuthProvider = "apple" | "google" | "unknown";

// `delete_account` deletes the Clerk user itself right after the Apple step,
// which can take 30 seconds. The queued job starts later, so it rarely runs
// alongside. A run alongside is harmless, because both steps are idempotent.
const QUEUED_AUTH_DELETE_DELAY_MS = 60_000;
// 10 tries over about 8.5 hours, then the job needs an operator.
const AUTH_DELETE_RETRY = { maxAttempts: 10, initialBackoffMs: 60_000, base: 2 };
const ACTIVE_DELETION_STATUSES = ["submitted", "verifying", "processing"] as const;

type DeletionStartRow = {
  id: string;
  status: string;
  requested_at: string;
  deletion_job_id: string;
  auth_provider: string;
  provider_revocation_status: string;
  auth_delete_status: string;
};

async function addPrivacyRequestEvent(
  ctx: MutationCtx,
  requestId: string,
  actorUserId: string | null,
  eventKind: string,
  metadata: Record<string, unknown>,
): Promise<void> {
  await ctx.db.insert("privacy_request_events", {
    id: newUuid(),
    request_id: requestId,
    actor_user_id: actorUserId ?? undefined,
    event_kind: eventKind,
    metadata,
    created_at: nowIso(),
  });
}

function startRow(request: Doc<"privacy_requests">, job: Doc<"account_deletion_jobs">): DeletionStartRow {
  return {
    id: request.id,
    status: request.status,
    requested_at: request.requested_at,
    deletion_job_id: job.id,
    auth_provider: job.auth_provider,
    provider_revocation_status: job.provider_revocation_status,
    auth_delete_status: job.status,
  };
}

/** Queues the Clerk delete on `backgroundWorkpool`. `auth_delete_finished` records a job that ran out of tries. */
function enqueueAuthDelete(ctx: MutationCtx, jobId: string, runAfter: number) {
  return backgroundWorkpool.enqueueAction(
    ctx,
    internal.accountDeletion.delete_auth_user,
    { p_job_id: jobId },
    {
      runAfter,
      retry: AUTH_DELETE_RETRY,
      onComplete: internal.accountDeletion.auth_delete_finished,
      context: { job_id: jobId },
    },
  );
}

async function findActiveDeletionRequest(ctx: ReaderCtx, userId: string): Promise<Doc<"privacy_requests"> | null> {
  const found: Doc<"privacy_requests">[] = [];
  for (const status of ACTIVE_DELETION_STATUSES) {
    found.push(
      ...(await ctx.db
        .query("privacy_requests")
        .withIndex("by_user_id_request_kind_status", (q) =>
          q.eq("user_id", userId).eq("request_kind", "deletion").eq("status", status),
        )
        .collect()),
    );
  }
  found.sort((a, b) => (a.requested_at === b.requested_at ? (a.id < b.id ? -1 : 1) : a.requested_at < b.requested_at ? 1 : -1));
  return found[0] ?? null;
}

/**
 * Port of `internal.request_account_deletion`: the first stage of account
 * deletion. Removes the user's data paths in one transaction and records a job
 * for the final identity deletion. Its push history follows in pages
 * (`purge_push_history`). A retry returns the stored tombstone.
 * `providerHint` is the provider named by the caller's session claims.
 */
export async function requestAccountDeletion(
  ctx: MutationCtx,
  userId: string,
  providerHint: AuthProvider,
): Promise<DeletionStartRow[]> {
  const existingJob = await ctx.db
    .query("account_deletion_jobs")
    .withIndex("by_user_id", (q) => q.eq("user_id", userId))
    .first();
  if (existingJob) {
    const request = await getByUuid(ctx, "privacy_requests", existingJob.request_id);
    if (!request) {
      return fail("P0001", "account deletion request tombstone is missing");
    }
    // An earlier attempt may have stored the job before Apple was known to be
    // linked, for example when Clerk could not be reached. Apple's revocation
    // duty still applies, so the retry upgrades a job that is still open.
    if (providerHint === "apple" && existingJob.auth_provider !== "apple" && existingJob.status !== "completed") {
      await ctx.db.patch(existingJob._id, {
        auth_provider: "apple",
        provider_revocation_status: "manual_required",
        updated_at: nowIso(),
      });
      return [startRow(request, (await getByUuid(ctx, "account_deletion_jobs", existingJob.id))!)];
    }
    return [startRow(request, existingJob)];
  }

  const user = await getByUuid(ctx, "users", userId);
  // Apple wins when both are linked: its grant has a separate revocation duty.
  const providers = [user?.auth_provider, providerHint];
  const resolvedProvider: AuthProvider = providers.includes("apple")
    ? "apple"
    : providers.includes("google")
      ? "google"
      : "unknown";

  const now = nowIso();
  let request = await findActiveDeletionRequest(ctx, userId);
  let createdRequest = false;
  if (!request) {
    const id = newUuid();
    await ctx.db.insert("privacy_requests", {
      id,
      user_id: userId,
      request_kind: "deletion",
      status: "processing",
      requested_at: now,
      verified_at: now,
      visible_status_message: "Your account deletion is in progress.",
      revision: 1,
      created_at: now,
      updated_at: now,
    });
    request = (await getByUuid(ctx, "privacy_requests", id))!;
    createdRequest = true;
  } else {
    await ctx.db.patch(
      request._id,
      withTouch(request, {
        status: "processing" as const,
        verified_at: request.verified_at ?? now,
        visible_status_message: "Your account deletion is in progress.",
      }),
    );
    request = (await getByUuid(ctx, "privacy_requests", request.id))!;
  }

  if (createdRequest) {
    await addPrivacyRequestEvent(ctx, request.id, userId, "deletion_requested", { source: "ios_app" });
  }

  // Reuse the leave transition so the partner gets the same ended notice and cleanup window.
  const activeCouple = await findCurrentCouple(ctx, userId);
  const relationshipEnded = activeCouple
    ? await endRelationshipForPair(ctx, activeCouple.pair_id, userId, "account_deletion")
    : false;

  // An unaccepted invite must not let a deleted identity create a relationship later.
  const invites = await ctx.db
    .query("pairing_invites")
    .withIndex("by_created_by_user_id_status_expires_at", (q) =>
      q.eq("created_by_user_id", userId).eq("status", "pending"),
    )
    .collect();
  for (const invite of invites) {
    await retireTypedSlots(ctx, invite.id);
    await dropInvitePreview(ctx, invite.id);
    await ctx.db.patch(invite._id, withUpdatedAt({ status: "revoked" as const, revoked_at: invite.revoked_at ?? now }));
  }
  await deleteFirstDayDraft(ctx, userId);

  // Remove every delivery and location path before the identity job runs.
  const widgetDevices = await ctx.db
    .query("widget_push_devices")
    .withIndex("by_user_id_disabled_at", (q) => q.eq("user_id", userId))
    .collect();
  const userDevices = await ctx.db
    .query("user_devices")
    .withIndex("by_user_id_disabled_at", (q) => q.eq("user_id", userId))
    .collect();
  // The ends the relationship end queued above still go to the user's other phones, so their
  // activity tokens stay. `record_pushes` deletes each token once its end went or failed.
  for (const token of await ctx.db
    .query("live_activity_tokens")
    .withIndex("by_user_id_kind", (q) => q.eq("user_id", userId))
    .collect()) {
    const pendingEnd = token.kind === "update" && await ctx.db.query("live_activity_push_outbox")
      .withIndex("by_token_recipient_event_sent_failed", q => q.eq("target_token_id", token.id)
        .eq("recipient_user_id", userId).eq("event", "end").eq("sent_at", undefined).eq("failed_at", undefined))
      .first();
    if (!pendingEnd) await ctx.db.delete(token._id);
  }
  await ctx.scheduler.runAfter(0, internal.accountDeletion.purge_push_history, {
    user_id: userId,
    table: PUSH_HISTORY_TABLES[0],
    cursor: null,
  });
  // Downloads of the person's data are copies of everything, so they go with the account.
  await deleteUserDataExports(ctx, userId);
  for (const device of widgetDevices) await ctx.db.delete(device._id);
  for (const device of userDevices) await ctx.db.delete(device._id);
  for (const row of await ctx.db
    .query("notification_preferences")
    .withIndex("by_user_id", (q) => q.eq("user_id", userId))
    .collect()) {
    await ctx.db.delete(row._id);
  }
  for (const row of await ctx.db
    .query("latest_partner_locations")
    .withIndex("by_user_id_updated_at", (q) => q.eq("user_id", userId))
    .collect()) {
    await ctx.db.delete(row._id);
  }
  for (const row of await ctx.db
    .query("location_sharing_preferences")
    .withIndex("by_user_id", (q) => q.eq("user_id", userId))
    .collect()) {
    await ctx.db.delete(row._id);
  }
  await deleteUserWidgetPhotos(ctx, userId);
  await deleteUserProblemReports(ctx, userId);
  await queueUnsentScreenshots(ctx, userId, null);
  await deleteMemberStatusForUser(ctx, userId);

  // Review and test access must not outlive the account. Purchase ledgers stay as audit records.
  for (const grant of await ctx.db
    .query("entitlement_grants")
    .withIndex("by_user_id_status_expires_at", (q) => q.eq("user_id", userId).eq("status", "active"))
    .collect()) {
    await revokeEntitlementGrant(ctx, grant, "account_deleted");
  }

  const profile = await findProfile(ctx, userId);
  if (profile) {
    await updateProfile(ctx, profile, {
      ...clearedForAccountDeletion(),
      moderation_status: "hidden",
      deleted_at: profile.deleted_at ?? now,
    });
  }

  await ctx.scheduler.runAfter(0, internal.accountDeletion.purge_account_media, {
    user_id: userId, status: MEDIA_STAGES[0], cursor: null,
  });

  const jobId = newUuid();
  await ctx.db.insert("account_deletion_jobs", {
    id: jobId,
    request_id: request.id,
    user_id: userId,
    auth_provider: resolvedProvider,
    status: "ready_for_auth_delete",
    provider_revocation_status: resolvedProvider === "apple" ? "manual_required" : "not_required",
    created_at: now,
    updated_at: now,
  });
  const job = (await getByUuid(ctx, "account_deletion_jobs", jobId))!;

  const hasRemovedEvent = (
    await ctx.db
      .query("privacy_request_events")
      .withIndex("by_request_id_created_at", (q) => q.eq("request_id", request.id))
      .collect()
  ).some((event) => event.event_kind === "account_data_removed");
  if (!hasRemovedEvent) {
    await addPrivacyRequestEvent(ctx, request.id, userId, "account_data_removed", {
      relationship_ended: relationshipEnded,
      auth_provider: resolvedProvider,
      provider_revocation_status: job.provider_revocation_status,
    });
  }

  await enqueueAuthDelete(ctx, jobId, QUEUED_AUTH_DELETE_DELAY_MS);
  return [startRow(request, job)];
}

// Every push leaves a row, so an account that has been used for a while has thousands, more
// than one mutation may delete. The deletion removes the user's devices, which makes the push drain
// drop any row still due, and this job deletes the rows in pages after the deletion commits.
const PUSH_HISTORY_TABLES = ["notification_outbox", "widget_push_outbox", "live_activity_push_outbox"] as const;
type PushHistoryTable = (typeof PUSH_HISTORY_TABLES)[number];
// The server allows 4 MiB of writes a second for everything, so a page of deletes waits a second
// for the next. Without the wait the pages and the push queue fail with "Too many writes per second".
const DELETION_PAGE_SIZE = 500;
const DELETION_PAGE_DELAY_MS = 1000;

// A reservation or finalization must read the deletion tombstone before writing,
// so it either commits before deletion or fails. Expiry can move pending rows
// to expired, never back. Scan expired last. Queueing doesn't change the index.
const MEDIA_STAGES = ["finalized", "pending", "failed", "expired"] as const;

/** The page and its continuation commit together, even if the worker restarts. */
export const purge_account_media = internalMutation({
  args: { user_id: v.string(), status: literals(...MEDIA_STAGES), cursor: v.union(v.null(), v.string()) },
  handler: async (ctx, { user_id, status, cursor }) => {
    const job = await ctx.db.query("account_deletion_jobs").withIndex("by_user_id", q => q.eq("user_id", user_id)).first();
    if (!job) return;
    const result = await ctx.db.query("media_assets")
      .withIndex("by_owner_user_id_upload_status_upload_purpose", q => {
        const owned = q.eq("owner_user_id", user_id).eq("upload_status", status);
        return status === "finalized" ? owned.eq("upload_purpose", "profile_photo") : owned;
      })
      .paginate({ cursor, numItems: 80 });
    for (const asset of result.page) {
      if (asset.upload_purpose === "report_snapshot" ||
          (asset.storage_delete_status !== "none" && asset.storage_delete_status !== "failed")) continue;
      await ctx.db.patch(asset._id, withUpdatedAt({
        deleted_at: asset.deleted_at ?? job.created_at,
        storage_delete_status: "pending" as const,
        storage_deleted_at: undefined,
        last_storage_delete_error: undefined,
      }));
    }
    const next = result.isDone ? MEDIA_STAGES[MEDIA_STAGES.indexOf(status) + 1] : status;
    if (next) {
      await ctx.scheduler.runAfter(DELETION_PAGE_DELAY_MS, internal.accountDeletion.purge_account_media, {
        user_id, status: next, cursor: result.isDone ? null : result.continueCursor,
      });
    }
  },
});

// The upload can finish before the person submits the report. Such a screenshot
// has no report link to remove, and the normal grace period would keep it for days.
async function queueUnsentScreenshots(ctx: MutationCtx, userId: string, cursor: string | null) {
  const result = await ctx.db
    .query("media_assets")
    .withIndex("by_owner_user_id_upload_status_upload_purpose", (q) =>
      q.eq("owner_user_id", userId).eq("upload_status", "finalized").eq("upload_purpose", "problem_report_screenshot"))
    .paginate({ cursor, numItems: 40 });
  for (const asset of result.page) {
    if (asset.storage_delete_status === "none" || asset.storage_delete_status === "failed") {
      await queueOrphanedMediaAssetForDelete(ctx, asset.id);
    }
  }
  if (!result.isDone) {
    await ctx.scheduler.runAfter(DELETION_PAGE_DELAY_MS, internal.accountDeletion.purge_unsent_screenshots, {
      user_id: userId, cursor: result.continueCursor,
    });
  }
}

export const purge_unsent_screenshots = internalMutation({
  args: { user_id: v.string(), cursor: v.string() },
  handler: async (ctx, { user_id, cursor }) => {
    const deletion = await ctx.db.query("account_deletion_jobs").withIndex("by_user_id", q => q.eq("user_id", user_id)).first();
    if (deletion) await queueUnsentScreenshots(ctx, user_id, cursor);
  },
});

function isPendingActivityEnd(row: Doc<"live_activity_push_outbox">): boolean {
  return row.event === "end" && pushStatus(row) === "pending";
}

async function pushHistoryPage(ctx: MutationCtx, table: PushHistoryTable, userId: string, cursor: string | null) {
  const paging = { numItems: DELETION_PAGE_SIZE, cursor };
  switch (table) {
    case "notification_outbox":
      return await ctx.db
        .query(table)
        .withIndex("by_recipient_user_id_created_at", (q) => q.eq("recipient_user_id", userId))
        .paginate(paging);
    case "widget_push_outbox":
      return await ctx.db
        .query(table)
        .withIndex("by_recipient_user_id", (q) => q.eq("recipient_user_id", userId))
        .paginate(paging);
    case "live_activity_push_outbox": {
      const result = await ctx.db
        .query(table)
        .withIndex("by_recipient_user_id", (q) => q.eq("recipient_user_id", userId))
        .paginate(paging);
      return { ...result, page: result.page.filter((row) => !isPendingActivityEnd(row)) };
    }
  }
}

/** Deletes one page of a deleted account's push rows and schedules the next page or table. */
export const purge_push_history = internalMutation({
  args: { user_id: v.string(), table: literals(...PUSH_HISTORY_TABLES), cursor: v.union(v.null(), v.string()) },
  handler: async (ctx, args) => {
    const result = await pushHistoryPage(ctx, args.table, args.user_id, args.cursor);
    for (const row of result.page) await ctx.db.delete(row._id);
    const table = result.isDone ? PUSH_HISTORY_TABLES[PUSH_HISTORY_TABLES.indexOf(args.table) + 1] : args.table;
    if (table) {
      await ctx.scheduler.runAfter(DELETION_PAGE_DELAY_MS, internal.accountDeletion.purge_push_history, {
        user_id: args.user_id,
        table,
        cursor: result.isDone ? null : result.continueCursor,
      });
    }
  },
});

/** Starts deletion for the Clerk session of the `delete_account` action. */
export const begin_account_deletion = internalMutation({
  args: { clerk_user_id: v.string(), provider_hint: v.optional(authProviderValidator) },
  handler: async (ctx, args): Promise<DeletionStartRow[]> => {
    const user = await ctx.db
      .query("users")
      .withIndex("by_clerk_user_id", (q) => q.eq("clerk_user_id", args.clerk_user_id))
      .unique();
    if (!user) {
      return fail("42501", "authenticated user required");
    }
    return await requestAccountDeletion(ctx, user.id, args.provider_hint ?? "unknown");
  },
});

/**
 * Runs first in `delete_account`, before any call to Clerk, Apple or PostHog. A deletion that has
 * completed returns its stored start row, so a repeat calls nobody. Otherwise it takes one of the
 * caller's tries, and `clerk_lookup` says whether the server-wide `clerkAccountDeletion` bucket has
 * room for this call's two Clerk requests, the lookup and the delete. Without room the queued job
 * deletes the Clerk user later. A Clerk user without a Paeonia account cannot start a deletion, so
 * it spends nothing there.
 */
export const take_delete_account_attempt = internalMutation({
  args: { clerk_user_id: v.string() },
  handler: async (ctx, args): Promise<{ completed: DeletionStartRow | null; clerk_lookup: boolean }> => {
    const user = await ctx.db
      .query("users")
      .withIndex("by_clerk_user_id", (q) => q.eq("clerk_user_id", args.clerk_user_id))
      .unique();
    const job = user
      ? await ctx.db
          .query("account_deletion_jobs")
          .withIndex("by_user_id", (q) => q.eq("user_id", user.id))
          .first()
      : null;
    if (job?.status === "completed") {
      const request = await getByUuid(ctx, "privacy_requests", job.request_id);
      if (request) return { completed: startRow(request, job), clerk_lookup: false };
    }
    await consumeRateLimit(ctx, "deleteAccountAttempt", args.clerk_user_id);
    if (!user) return { completed: null, clerk_lookup: false };
    const { ok } = await rateLimiter.limit(ctx, "clerkAccountDeletion", { count: 2 });
    return { completed: null, clerk_lookup: ok };
  },
});

/** The Clerk user and Paeonia user a job still has to delete. Null once the job completed. */
export const get_auth_delete_target = internalQuery({
  args: { p_job_id: v.string() },
  handler: async (ctx, args): Promise<{ clerk_user_id: string | null; user_id: string } | null> => {
    const job = await getByUuid(ctx, "account_deletion_jobs", uuidArg(args.p_job_id));
    if (!job || job.status === "completed") return null;
    const user = await getByUuid(ctx, "users", job.user_id);
    return { clerk_user_id: user?.clerk_user_id ?? null, user_id: job.user_id };
  },
});

/** Records one failed Clerk delete. The job keeps its status while tries remain. */
export const mark_account_deletion_auth_failed = internalMutation({
  args: { p_job_id: v.string(), p_error_code: v.string() },
  handler: async (ctx, args): Promise<boolean> => {
    if (Array.from(args.p_error_code).length < 1 || Array.from(args.p_error_code).length > 120) {
      fail("23514", "invalid Auth deletion error code");
    }
    const job = await getByUuid(ctx, "account_deletion_jobs", uuidArg(args.p_job_id));
    if (!job || job.status === "completed") return false;
    await ctx.db.patch(job._id, withUpdatedAt({ last_auth_delete_error_code: args.p_error_code }));
    await addPrivacyRequestEvent(ctx, job.request_id, null, "auth_delete_failed", {
      error_code: args.p_error_code,
      requires_attention: false,
    });
    return true;
  },
});

/**
 * The pool calls this when a Clerk delete job ends. A job that failed every try, or whose pool
 * job was canceled, becomes `attention_required`, so an operator sees it and can retry it.
 */
export const auth_delete_finished = internalMutation({
  args: vOnCompleteArgs(v.object({ job_id: v.string() })),
  handler: async (ctx, { context, result }) => {
    if (result.kind === "success") return;
    const job = await getByUuid(ctx, "account_deletion_jobs", context.job_id);
    if (!job || job.status !== "ready_for_auth_delete") return;
    const errorCode =
      result.kind === "canceled" ? "auth_delete_canceled" : (job.last_auth_delete_error_code ?? "auth_delete_unexpected");
    await ctx.db.patch(
      job._id,
      withUpdatedAt({ status: "attention_required" as const, last_auth_delete_error_code: errorCode }),
    );
    await addPrivacyRequestEvent(ctx, job.request_id, null, "auth_delete_failed", {
      error_code: errorCode,
      requires_attention: true,
    });
  },
});

type UserRows = (ctx: MutationCtx, userId: string, limit: number) => Promise<{ _id: Id<TableNames> }[]>;

// The rows of a deleted account that grow with how long it was used. They go in pages after the
// deletion completes, because a heavy account has more than one mutation may delete, and the Clerk
// user is gone by then, so a deletion that throws could never finish.
const DELETED_USER_ROWS: UserRows[] = [
  (ctx, userId, limit) => ctx.db.query("app_account_tokens").withIndex("by_user_id", (q) => q.eq("user_id", userId)).take(limit),
  (ctx, userId, limit) =>
    ctx.db
      .query("daily_question_shuffles")
      .withIndex("by_user_id_question_id_exclude_until", (q) => q.eq("user_id", userId))
      .take(limit),
  (ctx, userId, limit) => ctx.db.query("thread_read_states").withIndex("by_user_id", (q) => q.eq("user_id", userId)).take(limit),
  (ctx, userId, limit) =>
    ctx.db.query("daily_answer_seen_states").withIndex("by_user_id", (q) => q.eq("user_id", userId)).take(limit),
  (ctx, userId, limit) => ctx.db.query("reactions").withIndex("by_user_id", (q) => q.eq("user_id", userId)).take(limit),
  (ctx, userId, limit) => ctx.db.query("favorites").withIndex("by_user_id_created_at", (q) => q.eq("user_id", userId)).take(limit),
  // A block lasts until either of its two people deletes their account, as the privacy policy
  // says. One against a deleted account protects no one, because that account cannot pair again.
  (ctx, userId, limit) =>
    ctx.db
      .query("relationship_blocks")
      .withIndex("by_blocked_by_user_id", (q) => q.eq("blocked_by_user_id", userId))
      .take(limit),
  (ctx, userId, limit) =>
    ctx.db.query("relationship_blocks").withIndex("by_blocked_user_id", (q) => q.eq("blocked_user_id", userId)).take(limit),
  (ctx, id, limit) => ctx.db.query("encryption_history_pages").withIndex("by_user_id", (q) => q.eq("user_id", id)).take(limit),
  (ctx, id, limit) => ctx.db.query("encryption_requests").withIndex("by_user_id", (q) => q.eq("user_id", id)).take(limit),
  (ctx, id, limit) => ctx.db.query("encryption_requests").withIndex("by_approver_time", (q) => q.eq("approver_id", id)).take(limit),
  (ctx, id, limit) => ctx.db.query("encryption_devices").withIndex("by_user_id", (q) => q.eq("user_id", id)).take(limit),
  (ctx, id, limit) => ctx.db.query("encryption_accounts").withIndex("by_user_current", (q) => q.eq("user_id", id)).take(limit),
];

export const purge_deleted_user_invites = internalMutation({
  args: { user_id: v.string() },
  handler: (ctx, args) => deleteUserInvitations(ctx, args.user_id),
});

/**
 * Deletes up to a page of a deleted account's rows, from `step` of `DELETED_USER_ROWS` on, and runs
 * again a second later from the step it stopped in. Each step reads only rows still there.
 * It does nothing for an account whose deletion has not completed, because without its device keys a
 * person could never read their history again.
 */
export const purge_deleted_user_rows = internalMutation({
  args: { user_id: v.string(), step: v.number() },
  handler: async (ctx, args) => {
    const job = await ctx.db.query("account_deletion_jobs").withIndex("by_user_id", (q) => q.eq("user_id", args.user_id)).first();
    if (job?.status !== "completed") return;
    let left = DELETION_PAGE_SIZE;
    for (let step = args.step; step < DELETED_USER_ROWS.length; step += 1) {
      const rows = await DELETED_USER_ROWS[step](ctx, args.user_id, left);
      for (const row of rows) await ctx.db.delete(row._id);
      left -= rows.length;
      if (left === 0) {
        await ctx.scheduler.runAfter(DELETION_PAGE_DELAY_MS, internal.accountDeletion.purge_deleted_user_rows, {
          user_id: args.user_id,
          step,
        });
        return;
      }
    }
  },
});

/**
 * What `ON DELETE CASCADE` from `auth.users` removed once the identity was
 * hard-deleted. The `users` row stays as a tombstone, so an unexpired token
 * cannot provision a fresh account for the same Clerk user. Its last Clerk name is cleared.
 * `retention.ts` deletes the tombstone with the deletion request three years later.
 */
async function removeDeletedUserRows(ctx: MutationCtx, userId: string): Promise<void> {
  const profile = await findProfile(ctx, userId);
  if (profile) {
    await tombstoneReportTargets(ctx, "profile", userId);
    await ctx.db.delete(profile._id);
    await queueOldMediaAssetIfOrphaned(ctx, profile.profile_photo_asset_id, profile.provider_profile_photo_asset_id);
  }
  await ctx.scheduler.runAfter(0, internal.accountDeletion.purge_deleted_user_rows, { user_id: userId, step: 0 });
  // The record of each privacy request stays. What the person typed into it goes.
  const requests = await ctx.db
    .query("privacy_requests")
    .withIndex("by_user_id_requested_at", (q) => q.eq("user_id", userId))
    .collect();
  for (const request of requests) {
    if (request.requester_note !== undefined) {
      await ctx.db.patch(request._id, withUpdatedAt({ requester_note: undefined }));
    }
  }
  await deleteUserRelationshipRecords(ctx, userId);
  await ctx.scheduler.runAfter(0, internal.retention.delete_user_client_operations, { p_user_id: userId });
  // Ending the relationship already removed the couple's presence rooms. This clears any left.
  await removePresenceRooms(ctx, [userId], "");
}

export const mark_account_deletion_completed = internalMutation({
  args: { p_job_id: v.string() },
  handler: async (ctx, args): Promise<boolean> => {
    const job = await getByUuid(ctx, "account_deletion_jobs", uuidArg(args.p_job_id));
    if (!job) return false;
    if (job.status === "completed") return true;

    const now = nowIso();
    await ctx.db.patch(
      job._id,
      withUpdatedAt({
        status: "completed" as const,
        last_auth_delete_error_code: undefined,
        completed_at: now,
      }),
    );
    const request = await getByUuid(ctx, "privacy_requests", job.request_id);
    if (request) {
      await ctx.db.patch(
        request._id,
        withTouch(request, {
          status: "completed" as const,
          completed_at: now,
          closed_at: now,
          cancelled_at: undefined,
          visible_status_message: "Your Paeonia account has been deleted.",
        }),
      );
    }
    await addPrivacyRequestEvent(ctx, job.request_id, null, "auth_user_deleted", {
      provider_revocation_status: job.provider_revocation_status,
    });
    await removeDeletedUserRows(ctx, job.user_id);
    // The app identifies people to PostHog by their Paeonia user id. The deletion never waits on PostHog.
    await queueAnalyticsDeletion(ctx, job.user_id);
    return true;
  },
});

export const mark_account_deletion_provider_result = internalMutation({
  args: { p_job_id: v.string(), p_status: v.string(), p_error_code: v.optional(v.union(v.null(), v.string())) },
  handler: async (ctx, args): Promise<boolean> => {
    const status = args.p_status;
    if (status !== "succeeded" && status !== "manual_required" && status !== "not_required") {
      return fail("23514", "invalid provider revocation status");
    }
    const errorCode = args.p_error_code ?? undefined;
    if (errorCode !== undefined && (Array.from(errorCode).length < 1 || Array.from(errorCode).length > 120)) {
      fail("23514", "invalid provider revocation error code");
    }
    const job = await getByUuid(ctx, "account_deletion_jobs", uuidArg(args.p_job_id));
    if (!job) return false;

    const now = nowIso();
    await ctx.db.patch(
      job._id,
      withUpdatedAt({
        provider_revocation_status: status,
        provider_revocation_attempted_at: now,
        provider_revocation_error_code: errorCode,
      }),
    );
    const eventKind =
      status === "succeeded"
        ? "provider_revocation_succeeded"
        : status === "not_required"
          ? "provider_revocation_not_required"
          : "provider_revocation_manual_required";
    await addPrivacyRequestEvent(ctx, job.request_id, null, eventKind, {
      provider: job.auth_provider,
      ...(errorCode ? { error_code: errorCode } : {}),
    });
    return true;
  },
});

/** Operator retry for a job that ran out of tries. Queues a fresh set of tries. */
export const retry_account_deletion_job = internalMutation({
  args: { p_job_id: v.string() },
  handler: async (ctx, args): Promise<boolean> => {
    const job = await getByUuid(ctx, "account_deletion_jobs", uuidArg(args.p_job_id));
    if (!job || job.status !== "attention_required") return false;
    // Failure events keep the history.
    await ctx.db.patch(
      job._id,
      withUpdatedAt({ status: "ready_for_auth_delete" as const, last_auth_delete_error_code: undefined }),
    );
    await enqueueAuthDelete(ctx, job.id, 0);
    return true;
  },
});

/**
 * Deletes the Clerk user of a job that has not completed, then marks the job
 * completed, which queues the PostHog delete. Records a failure and throws it,
 * so the pool can try again. Safe to repeat: Clerk treats a missing user as
 * deleted.
 */
async function deleteAuthUser(ctx: ActionCtx, jobId: string): Promise<void> {
  const target = await ctx.runQuery(internal.accountDeletion.get_auth_delete_target, { p_job_id: jobId });
  if (!target) return;
  try {
    // A user without a Clerk identity has nothing to delete there.
    if (target.clerk_user_id) {
      await deleteClerkUser(target.clerk_user_id);
    }
  } catch (error) {
    const errorCode = stableAuthDeleteErrorCode(error);
    await ctx.runMutation(internal.accountDeletion.mark_account_deletion_auth_failed, {
      p_job_id: jobId,
      p_error_code: errorCode,
    });
    throw new Error(errorCode);
  }
  await ctx.runMutation(internal.accountDeletion.mark_account_deletion_completed, { p_job_id: jobId });
}

/** The `backgroundWorkpool` job queued by `requestAccountDeletion`, `retry_account_deletion_job` and `requeue_after_restore`. */
export const delete_auth_user = internalAction({
  args: { p_job_id: v.string() },
  handler: async (ctx, args): Promise<null> => {
    await deleteAuthUser(ctx, args.p_job_id);
    return null;
  },
});

// ---- After a database restore ----

/**
 * Queues again the Clerk deletes and media purges of unfinished account deletions and the queued
 * PostHog deletes, because a restore drops every queued job and nothing else would run them.
 * Then it queues the record cleanups the restore dropped (`restore:resume_record_cleanups`) and
 * checks every file for the other deletions (`media:recheck_files_after_restore`). It also starts
 * the sweep of files without a row again from the oldest one: an imported file keeps its creation
 * time, so one the sweep had passed would stay.
 * Running it when the jobs still exist sends a repeat request at worst: all are safe to repeat.
 */
export const requeue_after_restore = internalMutation({
  args: {},
  handler: async (ctx): Promise<{ account_deletion_jobs: number; analytics_deletions: number }> => {
    const jobs = await ctx.db
      .query("account_deletion_jobs")
      .withIndex("by_status_updated_at", (q) => q.eq("status", "ready_for_auth_delete"))
      .collect();
    for (const job of jobs) {
      await enqueueAuthDelete(ctx, job.id, 0);
      // The restore dropped any media page still to come too. Pages already done change nothing.
      await ctx.scheduler.runAfter(0, internal.accountDeletion.purge_account_media, {
        user_id: job.user_id, status: MEDIA_STAGES[0], cursor: null,
      });
    }
    const analyticsDeletions = await ctx.db
      .query("analytics_deletions")
      .withIndex("by_status_updated_at", (q) => q.eq("status", "queued"))
      .collect();
    for (const row of analyticsDeletions) await enqueueAnalyticsDeletion(ctx, row.distinct_id);
    await ctx.scheduler.runAfter(0, internal.restore.resume_record_cleanups, { step: 0, cursor: null });
    await ctx.scheduler.runAfter(0, internal.media.recheck_files_after_restore, { cursor: null, queued: 0 });
    const sweep = await ctx.db.query("media_sweep_progress").unique();
    if (sweep) await ctx.db.patch(sweep._id, { scan_from: 0 });
    // The new pool can refuse an id of the old one, and that would stop `expire_data_exports` for
    // everyone. Without the id the build counts as stuck two hours after its last step.
    for (const row of await ctx.db
      .query("data_exports")
      .withIndex("by_status_expires_at", (q) => q.eq("status", "preparing"))
      .collect()) {
      await ctx.db.patch(row._id, { build_work_id: undefined });
    }
    return { account_deletion_jobs: jobs.length, analytics_deletions: analyticsDeletions.length };
  },
});

/** One page of the accounts `reconcile_deleted_clerk_users` checks: every account no deletion has started for. */
export const list_reconcile_candidates = internalQuery({
  args: { paginationOpts: paginationOptsValidator },
  handler: async (ctx, { paginationOpts }) => {
    const result = await ctx.db.query("users").paginate(paginationOpts);
    const page: { user_id: string; clerk_user_id: string }[] = [];
    for (const user of result.page) {
      const job = await ctx.db
        .query("account_deletion_jobs")
        .withIndex("by_user_id", (q) => q.eq("user_id", user.id))
        .first();
      if (!job) page.push({ user_id: user.id, clerk_user_id: user.clerk_user_id });
    }
    return { ...result, page };
  },
});

/**
 * Run by the operator after a restore (`npx convex run accountDeletion:reconcile_deleted_clerk_users`).
 * A backup brings back the accounts deleted after it was taken, while their Clerk users stay gone.
 * This lists every account whose Clerk user no longer exists. With `apply: true` each goes through
 * the normal account deletion, whose Clerk delete reads the missing user as done. Refuses when more
 * than half of the accounts are missing, which means the deployment trusts another Clerk instance.
 */
export const reconcile_deleted_clerk_users = internalAction({
  args: { apply: v.optional(v.boolean()) },
  handler: async (ctx, args) => {
    const clerkUserIds = await fetchClerkUserIds();
    const accounts: { user_id: string; clerk_user_id: string }[] = [];
    let cursor: string | null = null;
    do {
      const result: { page: typeof accounts; isDone: boolean; continueCursor: string } = await ctx.runQuery(
        internal.accountDeletion.list_reconcile_candidates,
        { paginationOpts: { numItems: 500, cursor } },
      );
      accounts.push(...result.page);
      cursor = result.isDone ? null : result.continueCursor;
    } while (cursor !== null);
    const unlisted = accounts.filter((account) => !clerkUserIds.has(account.clerk_user_id));
    if (unlisted.length * 2 > accounts.length) {
      throw new Error(
        `${unlisted.length} of ${accounts.length} accounts have no Clerk user. Check that CLERK_SECRET_KEY belongs to this deployment's Clerk instance. Nothing was deleted.`,
      );
    }
    // The list can miss a user who signed up after it was read, or whom paging skipped while
    // users were deleted. So only a user Clerk answers 404 for counts as missing.
    const missing: typeof accounts = [];
    for (const account of unlisted) {
      if (!(await clerkUserExists(account.clerk_user_id))) missing.push(account);
    }
    if (args.apply === true) {
      for (const account of missing) {
        await ctx.runMutation(internal.accountDeletion.begin_account_deletion, { clerk_user_id: account.clerk_user_id });
      }
    }
    return { applied: args.apply === true, accounts: accounts.length, missing };
  },
});

/** The `delete_account` action result. */
export type DeleteAccountResponse = {
  requestId: string;
  authDeleteStatus: "completed" | "queued";
  appleRevocation: string;
  requiresManualAppleRevocation: boolean;
  revocationErrorCode?: string;
};

/** What a repeat of a completed deletion returns: the stored result, with no outside call. */
function completedDeletionResponse(start: DeletionStartRow): DeleteAccountResponse {
  return {
    requestId: start.id,
    authDeleteStatus: "completed",
    appleRevocation: start.auth_provider === "apple" ? start.provider_revocation_status : "not_required",
    requiresManualAppleRevocation: start.auth_provider === "apple" && start.provider_revocation_status === "manual_required",
  };
}

export async function runDeleteAccount(
  ctx: ActionCtx,
  appleAuthorizationCode: string | null | undefined,
): Promise<DeleteAccountResponse> {
  const identity = await ctx.auth.getUserIdentity();
  if (!identity) {
    return fail("not_signed_in", "Invalid session");
  }

  const attempt = await ctx.runMutation(internal.accountDeletion.take_delete_account_attempt, {
    clerk_user_id: identity.subject,
  });
  if (attempt.completed) return completedDeletionResponse(attempt.completed);

  // Clerk session tokens carry no provider claim by default, so ask Clerk which
  // accounts are linked. An Apple link means Apple's revocation duty applies. When Clerk
  // cannot be asked, the answer is unknown. The app only sends an Apple authorization code
  // when Apple is linked, so a code is enough to treat the account as an Apple account.
  const appleSubjects = attempt.clerk_lookup ? await fetchAppleSubjects(identity.subject) : null;
  const code =
    typeof appleAuthorizationCode === "string" && appleAuthorizationCode.trim().length > 0 &&
    appleAuthorizationCode.trim().length <= 4096
      ? appleAuthorizationCode.trim()
      : null;
  const appleLinked = appleSubjects === null ? code !== null : appleSubjects.size > 0;
  let start: DeletionStartRow | undefined;
  try {
    [start] = await ctx.runMutation(internal.accountDeletion.begin_account_deletion, {
      clerk_user_id: identity.subject,
      provider_hint: appleLinked ? "apple" : authProviderFromIdentity(identity),
    });
  } catch {
    return fail("account_deletion_failed", "Could not start account deletion");
  }
  if (!start?.deletion_job_id) {
    return fail("account_deletion_failed", "Could not start account deletion");
  }

  if (start.auth_delete_status === "completed") return completedDeletionResponse(start);

  let revocationStatus = start.provider_revocation_status;
  let revocationErrorCode: string | null = null;
  if (start.auth_provider === "apple") {
    const result = await revokeAppleAuthorization(code, appleSubjects);
    revocationStatus = result.status;
    revocationErrorCode = result.status === "manual_required" ? result.errorCode : null;
    try {
      await ctx.runMutation(internal.accountDeletion.mark_account_deletion_provider_result, {
        p_job_id: start.deletion_job_id,
        p_status: revocationStatus,
        p_error_code: revocationErrorCode,
      });
    } catch {
      revocationStatus = "manual_required";
      revocationErrorCode = "provider_result_not_recorded";
    }
  }

  // Manual Apple revocation never keeps the account alive. Without room in the Clerk bucket, or
  // when the delete fails, the job that requestAccountDeletion queued does it.
  let authDeleteStatus: "completed" | "queued" = "queued";
  if (attempt.clerk_lookup) {
    try {
      await deleteAuthUser(ctx, start.deletion_job_id);
      authDeleteStatus = "completed";
    } catch {
      // The queued job keeps trying.
    }
  }

  return {
    requestId: start.id,
    authDeleteStatus,
    appleRevocation: start.auth_provider === "apple" ? revocationStatus : "not_required",
    requiresManualAppleRevocation: start.auth_provider === "apple" && revocationStatus === "manual_required",
    ...(revocationErrorCode ? { revocationErrorCode } : {}),
  };
}
