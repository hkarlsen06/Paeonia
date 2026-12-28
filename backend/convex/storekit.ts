import { v } from "convex/values";
import { internal } from "./_generated/api";
import type { Doc } from "./_generated/dataModel";
import { httpAction, internalAction, internalMutation, internalQuery } from "./_generated/server";
import { listActiveMembers, userHasDirectEntitlement } from "./lib/access";
import {
  type AppleRenewalInfo,
  type AppleTransactionInfo,
  millisToIsoOrNull,
  requireString,
  revocationReason,
  stringOrNull,
  determineSubscription,
  giveSubscriptionToken,
  hasAppleJwsShape,
  toDatabaseEnvironment,
  autoRenewOff,
} from "./lib/appleStoreKit";
import { getByUuid, withUpdatedAt } from "./lib/db";
import { fail } from "./lib/errors";
import { timestampArg, uuidArg } from "./lib/ids";
import { enqueueNotificationForUser } from "./lib/notifications";
import {
  ENDING_NOTICE_DAYS,
  queueAccessEndingPushes,
  queueSubscriptionRunningPush,
  subscriptionNotificationsEnabled,
} from "./lib/subscriptionNotices";
import { chainIsRunning, recordChainPage } from "./lib/cronRuns";
import { createRelationshipSyncEvent } from "./lib/syncEvents";
import { consumeGlobalRateLimit, consumeRateLimit, rateLimiter } from "./lib/rateLimits";
import {
  findAppAccountTokenOwner,
  orphanedSubscriptionState,
  patchStorekitTransaction,
  recordStorekitServerNotification,
  recordVerifiedStorekitTransaction,
  recordVerifiedStreakRestore,
} from "./lib/storekit";
import { addMs, nowIso } from "./lib/time";

const STREAK_RESTORE_PRODUCT_ID = "no.paeonia.streak.restore";

const nullableString = v.optional(v.union(v.null(), v.string()));
const nullableBoolean = v.optional(v.union(v.null(), v.boolean()));

/**
 * Takes one request from the server-wide `appStoreApi` bucket for a transaction Apple signed, before
 * `verify_purchase` or `redeem_streak_restore` asks Apple about it. It fails the way recording the
 * transaction would when the token is missing or another account holds it, so nobody spends the
 * shared bucket on a purchase that cannot be theirs. A token no account holds is a subscription
 * whose buyer deleted their account, which a new account of theirs may adopt
 * (`adoptOrphanedSubscription`). It passes only when that adoption can succeed, and every account
 * that sends one such transaction shares its `orphanedPurchaseVerify` budget. A subscription without
 * a token, such as an offer code redeemed in the App Store, passes the same way, but only from the
 * buyer's own phone, and also when this server never saw it. A streak restore is bought on the spot
 * with the buyer's own token, so one with no owner is refused.
 */
export const take_app_store_request = internalMutation({
  args: {
    user_id: v.string(),
    app_account_token: v.union(v.null(), v.string()),
    from_buyers_phone: v.optional(v.boolean()),
    environment: v.union(v.literal("sandbox"), v.literal("production")),
    original_transaction_id: v.string(),
    purchase: v.union(v.literal("subscription"), v.literal("streak_restore")),
  },
  handler: async (ctx, args): Promise<null> => {
    const token = args.app_account_token;
    if (token === null && args.from_buyers_phone !== true) {
      return fail("app_account_token_missing", "Apple transaction is missing appAccountToken");
    }
    const owner = token === null ? null : await findAppAccountTokenOwner(ctx, uuidArg(token));
    if (owner !== null && owner !== args.user_id) {
      return fail("purchase_linked_to_another_account", "Apple transaction belongs to a different user");
    }
    if (owner === null) {
      const state =
        args.purchase === "subscription"
          ? await orphanedSubscriptionState(ctx, args.user_id, args.environment, args.original_transaction_id)
          : "unknown";
      if (state === "unknown" && token !== null) {
        return fail("purchase_linked_to_another_account", "Apple appAccountToken is not registered");
      }
      if (state === "held") {
        return fail("purchase_linked_to_another_account", "Apple transaction belongs to a different user");
      }
      await consumeRateLimit(ctx, "orphanedPurchaseVerify", `${args.environment}:${args.original_transaction_id}`);
    }
    await consumeGlobalRateLimit(ctx, "appStoreApi");
    return null;
  },
});

// ---- StoreKit recording (the actions in access.ts and the webhook below call these) ----

export const record_verified_storekit_transaction = internalMutation({
  args: {
    p_user_id: nullableString,
    p_app_account_token: nullableString,
    p_allow_missing_token: nullableBoolean,
    p_apple_product_id: nullableString,
    p_environment: v.string(),
    p_original_transaction_id: v.string(),
    p_transaction_id: v.string(),
    p_web_order_line_item_id: nullableString,
    p_status: nullableString,
    p_purchased_at: nullableString,
    p_original_purchased_at: nullableString,
    p_expires_at: nullableString,
    p_revoked_at: nullableString,
    p_revocation_reason: nullableString,
    p_auto_renew_off: nullableBoolean,
    p_signed_at: nullableString,
    p_signed_payload: nullableString,
    p_payload_json: v.optional(v.any()),
  },
  handler: async (ctx, args) => await recordVerifiedStorekitTransaction(ctx, args),
});

export const record_verified_streak_restore = internalMutation({
  args: {
    p_user_id: nullableString,
    p_app_account_token: nullableString,
    p_apple_product_id: nullableString,
    p_environment: v.string(),
    p_original_transaction_id: v.string(),
    p_transaction_id: v.string(),
    p_purchased_at: nullableString,
    p_revoked_at: nullableString,
    p_signed_payload: nullableString,
    p_payload_json: v.optional(v.any()),
    p_closes_unused: v.optional(v.boolean()),
  },
  handler: async (ctx, args) => await recordVerifiedStreakRestore(ctx, args),
});

export const record_storekit_server_notification = internalMutation({
  args: {
    p_notification_uuid: nullableString,
    p_notification_type: nullableString,
    p_subtype: nullableString,
    p_environment: v.string(),
    p_original_transaction_id: nullableString,
    p_transaction_id: nullableString,
    p_app_account_token: nullableString,
    p_apple_product_id: nullableString,
    p_web_order_line_item_id: nullableString,
    p_status: nullableString,
    p_purchased_at: nullableString,
    p_original_purchased_at: nullableString,
    p_expires_at: nullableString,
    p_revoked_at: nullableString,
    p_revocation_reason: nullableString,
    p_auto_renew_off: nullableBoolean,
    p_signed_at: nullableString,
    p_signed_notification_payload: nullableString,
    p_signed_transaction_info: nullableString,
    p_payload_json: v.optional(v.any()),
  },
  handler: async (ctx, args) => await recordStorekitServerNotification(ctx, args),
});

/** The account token of a user, or null when their account is gone. */
export const app_account_token_of = internalQuery({
  args: { user_id: v.string() },
  handler: async (ctx, args): Promise<string | null> => {
    const row = await ctx.db
      .query("app_account_tokens")
      .withIndex("by_user_id", (q) => q.eq("user_id", args.user_id))
      .unique();
    return row?.token ?? null;
  },
});

/**
 * Tells Apple which account holds a subscription it sold without an account token. The stored rows
 * already decide whose it is, so a failure is only logged, and the next notification that still has
 * no token tries again.
 */
export const give_subscription_token = internalAction({
  args: {
    user_id: v.string(),
    environment: v.union(v.literal("sandbox"), v.literal("production")),
    original_transaction_id: v.string(),
  },
  handler: async (ctx, args): Promise<null> => {
    const token: string | null = await ctx.runQuery(internal.storekit.app_account_token_of, { user_id: args.user_id });
    if (token === null) return null;
    try {
      const environment = args.environment === "production" ? "Production" : "Sandbox";
      await giveSubscriptionToken(args.original_transaction_id, environment, token);
    } catch (error) {
      console.error("[give_subscription_token]", error);
    }
    return null;
  },
});

/** Keeps the restored streak and flags the purchase. */
export const mark_streak_restore_refunded = internalMutation({
  args: { p_environment: v.string(), p_transaction_id: v.string() },
  handler: async (ctx, args) => {
    const restoration = await ctx.db
      .query("streak_restorations")
      .withIndex("by_environment_transaction_id", (q) =>
        q.eq("environment", args.p_environment as Doc<"streak_restorations">["environment"]).eq("transaction_id", args.p_transaction_id),
      )
      .unique();
    if (!restoration || restoration.status === "refunded") {
      return false;
    }
    await ctx.db.patch(restoration._id, { status: "refunded", refunded_at: nowIso() });
    return true;
  },
});

// ---- Expiry ----

/**
 * Apple retries a failed renewal for up to 60 days after the period ends, then sends EXPIRED
 * (or DID_RENEW when a payment goes through). A `billing_retry` row stays until that notification,
 * and the cron expires it this long after its `expires_at` in case the notification never came.
 */
const BILLING_RETRY_DAYS = 60;

/**
 * What the cron does to a transaction whose `expires_at` is at least `afterMs` in the past.
 * An active subscription ends. A grace period ends while Apple still retries the payment, so it
 * becomes `billing_retry`. Both end access at that moment, so their members may need an
 * `entitlement_lost` event. A `billing_retry` row granted nothing already.
 */
const LAPSES = [
  { status: "active", next: "expired", afterMs: 0, endsAccess: true },
  { status: "grace", next: "billing_retry", afterMs: 0, endsAccess: true },
  { status: "billing_retry", next: "expired", afterMs: BILLING_RETRY_DAYS * 86_400_000, endsAccess: false },
] as const;

/** Rows one expiry run handles. See `expire_stale_entitlements`. */
const EXPIRY_BATCH = 50;
/** The wait between expiry runs of one backlog, so they stay under the server's write limit. */
const EXPIRY_GAP_MS = 1000;

/**
 * Moves lapsed StoreKit transactions on (`LAPSES`),
 * expires lapsed grants, and tells the members of a couple that lost its last entitlement.
 * The `expire-stale-entitlements` cron runs it, because queries
 * cannot write and would otherwise report a lapsed row as entitled until the next write.
 * Each run handles at most `EXPIRY_BATCH` transactions and as many grants, and a handled
 * row no longer matches. Every affected person costs a dozen reads to find their couple, so a run
 * that found a full batch runs again a second later until the backlog is gone. A cron start skips
 * while that chain still runs.
 */
export const expire_stale_entitlements = internalMutation({
  args: { p_now: nullableString, p_chained: v.optional(v.boolean()) },
  handler: async (ctx, args) => {
    const now = args.p_now ? timestampArg(args.p_now) : nowIso();
    if (!args.p_chained && (await chainIsRunning(ctx, "entitlement_expiry"))) {
      return [{ storekit_transactions_expired: 0, storekit_transactions_in_billing_retry: 0, entitlement_grants_expired: 0 }];
    }

    const lapsedTransactions: { tx: Doc<"storekit_transactions">; lapse: (typeof LAPSES)[number] }[] = [];
    let more = false;
    for (const lapse of LAPSES) {
      const cutoff = addMs(now, -lapse.afterMs);
      const rows = await ctx.db
        .query("storekit_transactions")
        .withIndex("by_status_expires_at", (q) => q.eq("status", lapse.status).gt("expires_at", "").lte("expires_at", cutoff))
        .take(EXPIRY_BATCH);
      if (rows.length === EXPIRY_BATCH) more = true;
      lapsedTransactions.push(...rows.map((tx) => ({ tx, lapse })));
    }
    if (lapsedTransactions.length > EXPIRY_BATCH) more = true;
    lapsedTransactions.sort((a, b) => (a.tx.expires_at! < b.tx.expires_at! ? -1 : a.tx.expires_at! > b.tx.expires_at! ? 1 : 0));
    const affectedUserIds = new Set<string>();
    let transactionsExpired = 0;
    let transactionsInBillingRetry = 0;
    for (const { tx, lapse } of lapsedTransactions.slice(0, EXPIRY_BATCH)) {
      await patchStorekitTransaction(ctx, tx, { status: lapse.next });
      if (lapse.next === "expired") transactionsExpired += 1;
      else transactionsInBillingRetry += 1;
      if (lapse.endsAccess) affectedUserIds.add(tx.user_id);
    }

    const expiredGrants = await ctx.db
      .query("entitlement_grants")
      .withIndex("by_status_expires_at", (q) => q.eq("status", "active").gt("expires_at", "").lte("expires_at", now))
      .take(EXPIRY_BATCH);
    for (const grant of expiredGrants) {
      await ctx.db.patch(grant._id, withUpdatedAt({ status: "expired" as const }));
      affectedUserIds.add(grant.user_id);
    }
    if (expiredGrants.length === EXPIRY_BATCH) more = true;
    if (more) {
      const next = await ctx.scheduler.runAfter(EXPIRY_GAP_MS, internal.storekit.expire_stale_entitlements, {
        p_now: args.p_now,
        p_chained: true,
      });
      await recordChainPage(ctx, "entitlement_expiry", next);
    }

    const couplesToNotify = new Map<string, Doc<"couples">>();
    for (const userId of affectedUserIds) {
      const memberships = await ctx.db
        .query("couple_members")
        .withIndex("by_user_id_status_couple_id", (q) => q.eq("user_id", userId).eq("status", "active"))
        .collect();
      for (const membership of memberships) {
        const couple = await getByUuid(ctx, "couples", membership.couple_id);
        if (couple?.status === "active") {
          couplesToNotify.set(couple.id, couple);
        }
      }
    }
    for (const couple of couplesToNotify.values()) {
      let someoneEntitled = false;
      for (const member of await listActiveMembers(ctx, couple.id)) {
        if (await userHasDirectEntitlement(ctx, member.user_id)) {
          someoneEntitled = true;
          break;
        }
      }
      if (someoneEntitled) continue;
      const members = await ctx.db
        .query("couple_members")
        .withIndex("by_couple_id_user_id", (q) => q.eq("couple_id", couple.id))
        .collect();
      for (const member of members) {
        await createRelationshipSyncEvent(ctx, {
          user_id: member.user_id,
          couple_id: couple.id,
          event_kind: "entitlement_lost",
          reason: "entitlement_expired",
          relationship_status: couple.status,
          member_status: member.status,
          ended_at: couple.ended_at,
          delete_after: couple.delete_after,
          local_purge_scope: {
            entitlement: "refresh",
            relationship_content: "hide",
            media_cache: "purge",
            widget_cache: "purge",
          },
        });
      }
    }

    return [
      {
        storekit_transactions_expired: transactionsExpired,
        storekit_transactions_in_billing_retry: transactionsInBillingRetry,
        entitlement_grants_expired: expiredGrants.length,
      },
    ];
  },
});

// ---- Trial reminders ----

/** Subscriptions one page of the trial or ending reminders reads. Each costs a few reads per device. */
const NOTICE_PAGE_SIZE = 50;

const TRIAL_REMINDER_DAYS_BEFORE_END = 2;

/**
 * Queues one reminder per
 * device for verified initial free trials that end within the next two days and
 * an hour, unless renewal is off. `prepareNotification` writes the body at the send, and it
 * tells a payer in no couple with a pending invite that their partner has not joined yet. It reads
 * `p_batch_size` trials per mutation (default 50) and schedules the next page. Returns the number
 * of outbox rows this page queued.
 */
export const queue_subscription_trial_reminders = internalMutation({
  args: { p_batch_size: v.optional(v.union(v.null(), v.number())), p_now: nullableString, cursor: nullableString },
  handler: async (ctx, args): Promise<number> => {
    const batchSize = Math.max(args.p_batch_size ?? NOTICE_PAGE_SIZE, 1);
    const now = args.p_now ? timestampArg(args.p_now) : nowIso();
    if (!args.cursor && (await chainIsRunning(ctx, "trial_reminders"))) return 0;
    const reminderMs = TRIAL_REMINDER_DAYS_BEFORE_END * 86_400_000;
    // tx.expires_at - 2 days <= now + 1 hour
    const horizon = addMs(now, reminderMs + 3_600_000);

    // A grace row's expires_at is the end of the grace period, not of the trial.
    const page = await ctx.db
      .query("storekit_transactions")
      .withIndex("by_is_free_trial_status_expires_at", (q) =>
        q.eq("is_free_trial", true).eq("status", "active").gt("expires_at", now).lte("expires_at", horizon),
      )
      .paginate({ numItems: batchSize, cursor: args.cursor ?? null });
    if (!page.isDone) {
      const next = await ctx.scheduler.runAfter(0, internal.storekit.queue_subscription_trial_reminders, {
        p_batch_size: args.p_batch_size,
        p_now: now,
        cursor: page.continueCursor,
      });
      await recordChainPage(ctx, "trial_reminders", next);
    }

    let queued = 0;
    for (const tx of page.page) {
      if (!subscriptionNotificationsEnabled(tx.environment)) continue;
      if (tx.transaction_id !== tx.original_transaction_id || !tx.expires_at) continue;
      // With renewal off the trial ends without a charge, and the payer hears of the end from the
      // ending push (`queue_subscription_ending_reminders`) instead.
      if (tx.auto_renew_off === true) continue;
      const product = await getByUuid(ctx, "subscription_products", tx.product_id);
      if (!product || !product.is_active || product.kind !== "couple_subscription") continue;

      const preference = await ctx.db
        .query("notification_preferences")
        .withIndex("by_user_id", (q) => q.eq("user_id", tx.user_id))
        .unique();
      if (!preference) continue;
      const devices = await ctx.db
        .query("user_devices")
        .withIndex("by_user_id_disabled_at", (q) => q.eq("user_id", tx.user_id).eq("disabled_at", undefined))
        .collect();
      let hasUnqueuedDevice = false;
      for (const device of devices) {
        const existing = await ctx.db
          .query("notification_outbox")
          .withIndex("by_dedupe_key", (q) => q.eq("dedupe_key", `subscription_trial_reminder:${tx.id}:${device.id}`))
          .first();
        if (!existing) {
          hasUnqueuedDevice = true;
          break;
        }
      }
      if (!hasUnqueuedDevice) continue;

      const reminderAt = addMs(tx.expires_at, -reminderMs);
      const deliverAt = reminderAt > now ? reminderAt : now;
      // A trial found late (shorter than two days, or a missed run) says how much time is really left.
      const daysLeft = Math.max(1, Math.ceil((Date.parse(tx.expires_at) - Date.parse(deliverAt)) / 86_400_000));
      queued += await enqueueNotificationForUser(ctx, {
        recipient_user_id: tx.user_id,
        kind: "subscription_trial_reminder",
        payload: {
          type: "subscription_trial_reminder",
          route: "subscription",
          deeplink: "paeonia://settings/subscription",
          subscription_id: tx.id,
          trial_ends_at: tx.expires_at,
          days_left: daysLeft,
        },
        dedupe_key: `subscription_trial_reminder:${tx.id}`,
        apns_push_type: "alert",
        apns_collapse_id: "subscription-trial",
        scheduled_for: deliverAt,
      });
    }
    return queued;
  },
});

// ---- Ending reminders ----

/**
 * Hourly (`queue-subscription-ending-reminders`). Finds subscriptions whose payer turned off
 * auto-renew and whose period ends within `ENDING_NOTICE_DAYS` days and an hour, and queues the
 * ending push for the payer and their partner (`queueAccessEndingPushes`). Each one is deduped per
 * couple and end, so later runs queue nothing new. It reads 50 subscriptions per mutation and
 * schedules the next page. Returns the number of outbox rows this page queued.
 */
export const queue_subscription_ending_reminders = internalMutation({
  args: { p_now: nullableString, cursor: nullableString },
  handler: async (ctx, args): Promise<number> => {
    const now = args.p_now ? timestampArg(args.p_now) : nowIso();
    if (!args.cursor && (await chainIsRunning(ctx, "ending_reminders"))) return 0;
    const horizon = addMs(now, ENDING_NOTICE_DAYS * 86_400_000 + 3_600_000);
    const page = await ctx.db
      .query("storekit_transactions")
      .withIndex("by_auto_renew_off_status_expires_at", (q) =>
        q.eq("auto_renew_off", true).eq("status", "active").gt("expires_at", now).lte("expires_at", horizon),
      )
      .paginate({ numItems: NOTICE_PAGE_SIZE, cursor: args.cursor ?? null });
    if (!page.isDone) {
      const next = await ctx.scheduler.runAfter(0, internal.storekit.queue_subscription_ending_reminders, {
        p_now: now,
        cursor: page.continueCursor,
      });
      await recordChainPage(ctx, "ending_reminders", next);
    }
    let queued = 0;
    for (const payerUserId of new Set(page.page.map((tx) => tx.user_id))) {
      queued += await queueAccessEndingPushes(ctx, payerUserId, now);
    }
    return queued;
  },
});

// ---- The six-month notice ----

const RUNNING_NOTICE_PAGE_SIZE = 50;

/**
 * Daily (`queue-subscription-running-notices`). Reads every active subscription, 50 per mutation,
 * and queues the six-month push for the ones that passed another half-year
 * (`queueSubscriptionRunningPush`). A page that is not the last schedules the next. Returns the
 * number of outbox rows this page queued.
 */
export const queue_subscription_running_notices = internalMutation({
  args: { p_now: nullableString, cursor: nullableString },
  handler: async (ctx, args) => {
    const now = args.p_now ? timestampArg(args.p_now) : nowIso();
    const page = await ctx.db
      .query("storekit_transactions")
      .withIndex("by_status_expires_at", (q) => q.eq("status", "active").gt("expires_at", now))
      .paginate({ numItems: RUNNING_NOTICE_PAGE_SIZE, cursor: args.cursor ?? null });
    let queued = 0;
    for (const tx of page.page) queued += await queueSubscriptionRunningPush(ctx, tx, now);
    if (!page.isDone) {
      await ctx.scheduler.runAfter(0, internal.storekit.queue_subscription_running_notices, {
        p_now: now,
        cursor: page.continueCursor,
      });
    }
    return queued;
  },
});

// ---- Apple App Store Server Notifications webhook ----

/** Takes one from the server-wide `appleServerNotification` bucket. False when it is empty. */
export const take_server_notification = internalMutation({
  args: {},
  handler: async (ctx): Promise<boolean> => (await rateLimiter.limit(ctx, "appleServerNotification")).ok,
});

function jsonResponse(status: number, body: Record<string, unknown>): Response {
  return new Response(JSON.stringify(body), { status, headers: { "Content-Type": "application/json" } });
}

function uuidOrNull(value: unknown): string | null {
  const text = stringOrNull(value);
  return text && /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(text) ? text : null;
}

type NotificationPayload = {
  notificationType: string;
  subtype?: string | null;
  notificationUUID: string;
  signedDate?: number;
  data?: { environment?: "Sandbox" | "Production"; signedTransactionInfo?: string; signedRenewalInfo?: string };
};

function revocationState(
  notificationType: string,
  transactionInfo: AppleTransactionInfo,
): { revokedAt: string | null; reason: string | null } {
  if (transactionInfo.revocationDate) {
    return { revokedAt: millisToIsoOrNull(transactionInfo.revocationDate), reason: revocationReason(transactionInfo) };
  }
  if (notificationType === "REFUND") {
    return { revokedAt: nowIso(), reason: "customer_refund" };
  }
  if (notificationType === "REVOKE") {
    return { revokedAt: nowIso(), reason: "developer_revoked" };
  }
  return { revokedAt: null, reason: null };
}

// Apple's notifications are a few tens of KB: three signed parts, each with its certificate chain.
const MAX_NOTIFICATION_BYTES = 64 * 1024;

/** The body as text, or null when it is longer than `maxBytes`. Stops reading at the limit. */
async function readBodyUpTo(request: Request, maxBytes: number): Promise<string | null> {
  if (Number(request.headers.get("content-length")) > maxBytes) return null;
  if (!request.body) return "";
  const reader = request.body.getReader();
  const chunks: Uint8Array[] = [];
  let size = 0;
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    size += value.byteLength;
    if (size > maxBytes) {
      await reader.cancel();
      return null;
    }
    chunks.push(value);
  }
  return await new Blob(chunks as BlobPart[]).text();
}

/**
 * `POST /apple/server-notifications`. Apple verifies nothing about the caller, so the signed payload
 * is checked against Apple's root certificates before anything is stored.
 */
export const apple_server_notifications = httpAction(async (ctx, request) => {
  if (request.method !== "POST") {
    return jsonResponse(405, { ok: false, error: "Method not allowed" });
  }

  try {
    const text = await readBodyUpTo(request, MAX_NOTIFICATION_BYTES);
    if (text === null) {
      return jsonResponse(413, { ok: false, error: "Request body is too large" });
    }
    let body: Record<string, unknown>;
    try {
      body = JSON.parse(text);
    } catch {
      throw new Error("Request body must be JSON");
    }
    const signedPayload = stringOrNull(body?.signedPayload);
    if (!signedPayload) {
      return jsonResponse(400, { ok: false, error: "Missing signedPayload" });
    }
    // Anyone can post here, and the signature check runs in a Node action, so junk stops first.
    if (!hasAppleJwsShape(signedPayload)) {
      return jsonResponse(400, { ok: false, error: "Invalid Apple notification" });
    }
    if (!(await ctx.runMutation(internal.storekit.take_server_notification, {}))) {
      return jsonResponse(429, { ok: false, error: "Too many requests" });
    }

    const verification = await ctx.runAction(internal.storekitNode.verify_notification, { signedPayload });
    if (verification && "unavailable" in verification) {
      return jsonResponse(503, { ok: false, error: "Apple certificate service unavailable" });
    }
    if (!verification) {
      return jsonResponse(400, { ok: false, error: "Invalid Apple notification" });
    }
    const notification = verification.notification as NotificationPayload;
    const transactionInfo = verification.transactionInfo as AppleTransactionInfo | null;
    const renewalInfo = verification.renewalInfo as AppleRenewalInfo | null;
    const notificationType = requireString(notification.notificationType, "notificationType");

    // The streak-restore consumable lives outside the subscription tables.
    // Refunds are logged; the restored streak is intentionally kept.
    if (transactionInfo?.productId === STREAK_RESTORE_PRODUCT_ID) {
      let processed = false;
      if (notificationType === "REFUND" || notificationType === "REVOKE") {
        try {
          await ctx.runMutation(internal.storekit.mark_streak_restore_refunded, {
            p_environment: toDatabaseEnvironment(transactionInfo.environment),
            p_transaction_id: transactionInfo.transactionId,
          });
          processed = true;
        } catch (error) {
          console.error("[apple-server-notifications] streak restore refund failed", error);
          return jsonResponse(500, {
            received: false,
            processed: false,
            error: "Could not record streak restore refund",
          });
        }
      }
      return jsonResponse(200, { received: true, duplicate: false, processed });
    }

    const environment = toDatabaseEnvironment(transactionInfo?.environment ?? notification.data?.environment);
    const subscription = transactionInfo ? determineSubscription(transactionInfo, renewalInfo, notificationType) : null;
    const revocation = transactionInfo
      ? revocationState(notificationType, transactionInfo)
      : { revokedAt: null, reason: null };

    let result: Record<string, unknown>;
    try {
      result = await ctx.runMutation(internal.storekit.record_storekit_server_notification, {
        p_notification_uuid: requireString(notification.notificationUUID, "notificationUUID"),
        p_notification_type: notificationType,
        p_subtype: stringOrNull(notification.subtype),
        p_environment: environment,
        p_original_transaction_id: transactionInfo?.originalTransactionId ?? null,
        p_transaction_id: transactionInfo?.transactionId ?? null,
        p_app_account_token: uuidOrNull(transactionInfo?.appAccountToken),
        p_apple_product_id: transactionInfo?.productId ?? null,
        p_web_order_line_item_id: transactionInfo?.webOrderLineItemId ?? null,
        p_status: subscription?.status ?? null,
        p_purchased_at: millisToIsoOrNull(transactionInfo?.purchaseDate),
        p_original_purchased_at: millisToIsoOrNull(transactionInfo?.originalPurchaseDate),
        p_expires_at: millisToIsoOrNull(subscription?.expiresAt),
        p_revoked_at: revocation.revokedAt,
        p_revocation_reason: revocation.reason,
        p_auto_renew_off: autoRenewOff(renewalInfo),
        // Apple orders notifications by when it signed the notification, not the transaction inside.
        p_signed_at: millisToIsoOrNull(notification.signedDate),
        p_signed_notification_payload: signedPayload,
        p_signed_transaction_info: notification.data?.signedTransactionInfo ?? null,
        p_payload_json: JSON.parse(
          JSON.stringify({
            notification,
            transactionInfo,
            renewalInfo,
            signedRenewalInfo: notification.data?.signedRenewalInfo ?? null,
            processedAt: nowIso(),
          }),
        ),
      });
    } catch (error) {
      console.error("[apple-server-notifications] mutation failed", error);
      return jsonResponse(500, { received: false, processed: false, error: "Could not record Apple notification" });
    }

    const resultStatus = typeof result.status === "number" ? result.status : 500;
    if (result.ok !== true && resultStatus >= 500) {
      return jsonResponse(resultStatus, {
        received: false,
        processed: false,
        error: typeof result.error === "string" ? result.error : "Could not process Apple notification",
      });
    }
    return jsonResponse(200, {
      received: true,
      duplicate: result.duplicate === true,
      processed: result.processed === true,
    });
  } catch (error) {
    console.error("[apple-server-notifications]", error);
    return jsonResponse(500, { received: false, processed: false, error: "Unexpected error" });
  }
});
