import { type ObjectType, v } from "convex/values";
import { internal } from "./_generated/api";
import { action, internalMutation, internalQuery, query, type ActionCtx } from "./_generated/server";
import { mutation } from "./lib/functions";
import { readAccessSnapshot } from "./lib/accessSnapshot";
import {
  type AppleRenewalInfo,
  type AppleTransactionInfo,
  accountTokenOfSubscription,
  appleBundleId,
  assertAppleEnvironmentConfigured,
  autoRenewOff,
  determineSubscription,
  failWithClientSafeError,
  hasAppleJwsShape,
  millisToIsoOrNull,
  revocationReason,
  stringOrNull,
  toDatabaseEnvironment,
  verifyTransactionWithApple,
} from "./lib/appleStoreKit";
import { activeUserIdForSubject, getCurrentUserId } from "./lib/auth";
import { fail } from "./lib/errors";
import { newUuid, uuidArg } from "./lib/ids";
import { consumeRateLimit } from "./lib/rateLimits";
import { nowIso } from "./lib/time";
import { storekitEnvironment } from "./lib/validators";
import { UNUSABLE_STREAK_PAYMENT } from "./lib/streaks";

// ---- App-callable reads and token handling ----

/**
 * Port of `get_access_snapshot`. One row with the JSON objects the app routes on.
 * A banned account gets `account_status: "banned"` and nothing else, so the app
 * shows the closed-account screen. The app subscribes to this, so a ban reaches
 * an open app at once.
 */
export const get_access_snapshot = query({
  args: {},
  handler: async (ctx) => [await readAccessSnapshot(ctx)],
});

/** Port of `get_or_create_app_account_token`. Returns the uuid the app passes to StoreKit as appAccountToken. */
export const get_or_create_app_account_token = mutation({
  args: { p_user_id: v.string() },
  handler: async (ctx, args) => {
    const userId = await getCurrentUserId(ctx);
    if (!userId || uuidArg(args.p_user_id) !== userId) {
      return fail("42501", "not authorized");
    }
    const existing = await ctx.db
      .query("app_account_tokens")
      .withIndex("by_user_id", (q) => q.eq("user_id", userId))
      .unique();
    if (existing) {
      return existing.token;
    }
    const now = nowIso();
    const token = newUuid();
    await ctx.db.insert("app_account_tokens", { user_id: userId, token, created_at: now, updated_at: now });
    return token;
  },
});

/** Maps a Clerk subject to the Paeonia user id for the actions below. */
export const user_id_for_subject = internalQuery({
  args: { subject: v.string() },
  handler: async (ctx, args) => await activeUserIdForSubject(ctx, args.subject),
});

/** Takes one of the user's purchase verifications, before the action checks the upload. */
export const take_purchase_verification = internalMutation({
  args: { user_id: v.string() },
  handler: async (ctx, args): Promise<null> => {
    await consumeRateLimit(ctx, "purchaseVerify", args.user_id);
    return null;
  },
});

// ---- Purchase actions ----

const STREAK_RESTORE_PRODUCT_ID = "no.paeonia.streak.restore";
const ALLOWED_SUBSCRIPTION_PRODUCTS = new Set(["no.paeonia.couple", "no.paeonia.couple.year"]);

type PurchaseKind = "subscription" | "streak_restore";
const ACCEPTED_PRODUCTS: Record<PurchaseKind, ReadonlySet<string>> = {
  subscription: ALLOWED_SUBSCRIPTION_PRODUCTS,
  streak_restore: new Set([STREAK_RESTORE_PRODUCT_ID]),
};

const purchaseArgs = {
  jws: v.string(),
  transactionId: v.string(),
  originalTransactionId: v.string(),
  productId: v.string(),
  environment: storekitEnvironment,
};

type PurchaseArgs = ObjectType<typeof purchaseArgs> & { priceDisplay?: string; deviceVerificationId?: string };

const MAX_PRICE_DISPLAY_LENGTH = 64;

type SubscriptionResult = {
  entitled: boolean;
  subscription: {
    status: string;
    productId: string;
    expiresAt: string | null;
    environment: "sandbox" | "production";
    originalTransactionId: string;
    transactionId: string;
  };
};

/** Error codes for text the record mutations return. Anything else is `purchase_not_saved`. */
const RECORD_FAILURE_CODES: Record<string, string> = {
  "Invalid user": "not_signed_in",
  "Apple transaction is missing appAccountToken": "app_account_token_missing",
  "Apple appAccountToken is not registered": "purchase_linked_to_another_account",
  "Apple transaction belongs to a different user": "purchase_linked_to_another_account",
  "Apple product is not active in Paeonia": "invalid_transaction",
  "No entitled couple for this user": "no_entitled_couple",
  "No streak is available to restore": "no_streak_to_restore",
  // The app tells a payment it must close from one that waits by the message. 1.0.x and 1.1 know only the code.
  ...Object.fromEntries(Object.values(UNUSABLE_STREAK_PAYMENT).map((message) => [message, "no_streak_to_restore"])),
};

/** The Convex values accepted by mutations have no `undefined` fields, so round-trip through JSON. */
function plain<T>(value: T): T {
  return JSON.parse(JSON.stringify(value)) as T;
}

function failRecord(result: Record<string, unknown>, fallback: string): never {
  const message = typeof result.error === "string" ? result.error : fallback;
  return fail(RECORD_FAILURE_CODES[message] ?? "purchase_not_saved", message);
}

async function signedInUserId(ctx: ActionCtx): Promise<string | null> {
  const identity = await ctx.auth.getUserIdentity();
  if (!identity) {
    return null;
  }
  return await ctx.runQuery(internal.access.user_id_for_subject, { subject: identity.subject });
}

// StoreKit's signed transaction is a few KB, most of it the three certificates.
const MAX_UPLOADED_JWS_LENGTH = 16_384;

/**
 * Everything the two purchase flows share up to the point where Apple has confirmed the transaction.
 * The upload must carry Apple's signature for this app, match the call's product, original
 * transaction and environment, and carry this user's account token (or one they may adopt) before
 * the action asks Apple, so a caller without a real purchase of their own never spends the app's key.
 * A subscription without a token, such as an offer code redeemed in the App Store, must instead be
 * signed for the phone that sends it, whose Apple Account must be the buyer's.
 */
async function verifyUploadedTransaction(ctx: ActionCtx, args: PurchaseArgs, purchase: PurchaseKind) {
  assertAppleEnvironmentConfigured();
  const userId = await signedInUserId(ctx);
  if (!userId) {
    return fail("not_signed_in", "Invalid session");
  }
  if (args.jws.length > MAX_UPLOADED_JWS_LENGTH || !hasAppleJwsShape(args.jws)) {
    return fail("invalid_request", "Invalid Apple JWS format");
  }
  if (!stringOrNull(args.transactionId)) {
    return fail("invalid_request", "Missing transactionId");
  }
  if (args.environment === "xcode") {
    return fail("invalid_request", "Local StoreKit transactions cannot be verified by Apple");
  }
  await ctx.runMutation(internal.access.take_purchase_verification, { user_id: userId });
  const uploaded: Partial<AppleTransactionInfo> | null = await ctx.runAction(internal.storekitNode.verify_transaction, {
    jws: args.jws,
    deviceVerificationId: args.deviceVerificationId,
  });
  if (!uploaded || uploaded.transactionId !== args.transactionId) {
    return fail("invalid_transaction", "Apple did not sign this transaction");
  }
  if (uploaded.originalTransactionId !== args.originalTransactionId) {
    return fail("transaction_mismatch", "Original transaction does not match Apple verification");
  }
  if (uploaded.productId !== args.productId) {
    return fail("transaction_mismatch", "Product does not match Apple verification");
  }
  const appleEnvironment = args.environment === "sandbox" ? "Sandbox" : "Production";
  if (uploaded.environment !== appleEnvironment) {
    return fail("transaction_mismatch", "Environment does not match Apple verification");
  }
  if (!ACCEPTED_PRODUCTS[purchase].has(args.productId)) {
    return fail("invalid_transaction", "Apple product is not supported");
  }
  const fromBuyersPhone = args.deviceVerificationId !== undefined && uploaded.inAppOwnershipType === "PURCHASED";
  await ctx.runMutation(internal.storekit.take_app_store_request, {
    user_id: userId,
    app_account_token: stringOrNull(uploaded.appAccountToken),
    from_buyers_phone: fromBuyersPhone,
    environment: args.environment,
    original_transaction_id: args.originalTransactionId,
    purchase,
  });
  const verified = await verifyTransactionWithApple(args.transactionId, appleEnvironment);
  return { userId, uploaded, verified, fromBuyersPhone };
}

/** `verifyUploadedTransaction` has matched the upload with the request and its product, so this compares Apple's answer with the upload. */
function assertValidSubscription(
  transactionInfo: AppleTransactionInfo,
  renewalInfo: AppleRenewalInfo | undefined,
  uploaded: Partial<AppleTransactionInfo>,
): void {
  const comparedFields = ["transactionId", "originalTransactionId", "bundleId", "productId", "environment"] as const;
  for (const field of comparedFields) {
    const uploadedValue = uploaded[field];
    if (uploadedValue !== undefined && uploadedValue !== transactionInfo[field]) {
      fail("transaction_mismatch", "Uploaded transaction does not match Apple verification");
    }
  }
  if (transactionInfo.bundleId !== appleBundleId()) {
    fail("transaction_mismatch", "Apple transaction bundle does not match Paeonia");
  }
  if (transactionInfo.type !== "Auto-Renewable Subscription") {
    fail("invalid_transaction", "Apple transaction is not a subscription");
  }
  const { status } = determineSubscription(transactionInfo, renewalInfo);
  if ((status === "active" || status === "grace") && !transactionInfo.expiresDate) {
    fail("invalid_transaction", "Apple subscription is missing an expiry date");
  }
}

function assertValidStreakRestore(transactionInfo: AppleTransactionInfo, args: PurchaseArgs): void {
  if (args.productId && args.productId !== transactionInfo.productId) {
    fail("transaction_mismatch", "Product does not match Apple verification");
  }
  if (transactionInfo.bundleId !== appleBundleId()) {
    fail("transaction_mismatch", "Apple transaction bundle does not match Paeonia");
  }
  if (transactionInfo.type !== "Consumable") {
    fail("invalid_transaction", "Apple transaction is not a streak restore");
  }
  if (!transactionInfo.appAccountToken) {
    fail("app_account_token_missing", "Apple transaction is missing appAccountToken");
  }
}

async function runVerifyPurchase(ctx: ActionCtx, args: PurchaseArgs): Promise<SubscriptionResult> {
  // StoreKit's display price, such as "kr 59,00". It is kept with the purchase record for years.
  if (args.priceDisplay !== undefined && args.priceDisplay.length > MAX_PRICE_DISPLAY_LENGTH) {
    return fail("invalid_request", "priceDisplay is too long");
  }
  const { userId, uploaded, verified, fromBuyersPhone } = await verifyUploadedTransaction(ctx, args, "subscription");
  const { transactionInfo, renewalInfo } = verified;
  assertValidSubscription(transactionInfo, renewalInfo, uploaded);
  const appAccountToken =
    transactionInfo.appAccountToken ?? (fromBuyersPhone ? await accountTokenOfSubscription(verified) : null);

  const { status, expiresAt } = determineSubscription(transactionInfo, renewalInfo);
  let result: Record<string, unknown>;
  try {
    result = await ctx.runMutation(internal.storekit.record_verified_storekit_transaction, {
      p_user_id: userId,
      p_app_account_token: appAccountToken,
      p_allow_missing_token: fromBuyersPhone,
      p_apple_product_id: transactionInfo.productId,
      p_environment: toDatabaseEnvironment(transactionInfo.environment),
      p_original_transaction_id: transactionInfo.originalTransactionId,
      p_transaction_id: transactionInfo.transactionId,
      p_web_order_line_item_id: transactionInfo.webOrderLineItemId ?? null,
      p_status: status,
      p_purchased_at: millisToIsoOrNull(transactionInfo.purchaseDate),
      p_original_purchased_at: millisToIsoOrNull(transactionInfo.originalPurchaseDate),
      p_expires_at: millisToIsoOrNull(expiresAt),
      p_revoked_at: millisToIsoOrNull(transactionInfo.revocationDate),
      p_revocation_reason: revocationReason(transactionInfo),
      p_auto_renew_off: autoRenewOff(renewalInfo),
      // The transaction is fetched before the renewal info, so its date is the oldest this state can be.
      p_signed_at: millisToIsoOrNull(transactionInfo.signedDate),
      p_signed_payload: verified.signedTransactionInfo,
      p_payload_json: plain({
        transactionInfo,
        renewalInfo: renewalInfo ?? null,
        signedRenewalInfo: verified.signedRenewalInfo ?? null,
        priceDisplay: stringOrNull(args.priceDisplay),
        verifiedAt: nowIso(),
      }),
    });
  } catch (error) {
    console.error("[verify_purchase] transaction record failed", error);
    return fail("purchase_not_saved", "Could not save subscription");
  }
  if (result.ok !== true) {
    return failRecord(result, "Could not save subscription");
  }

  return {
    entitled: status === "active" || status === "grace",
    subscription: {
      status,
      productId: transactionInfo.productId,
      expiresAt: millisToIsoOrNull(expiresAt),
      environment: toDatabaseEnvironment(transactionInfo.environment),
      originalTransactionId: transactionInfo.originalTransactionId,
      transactionId: transactionInfo.transactionId,
    },
  };
}

async function runRedeemStreakRestore(
  ctx: ActionCtx,
  args: PurchaseArgs & { closesUnusedPayments?: boolean },
): Promise<{ restoredCount: number }> {
  const { userId, verified } = await verifyUploadedTransaction(ctx, args, "streak_restore");
  const { transactionInfo } = verified;
  assertValidStreakRestore(transactionInfo, args);

  let result: Record<string, unknown>;
  try {
    result = await ctx.runMutation(internal.storekit.record_verified_streak_restore, {
      p_user_id: userId,
      p_app_account_token: transactionInfo.appAccountToken ?? null,
      p_apple_product_id: transactionInfo.productId,
      p_environment: toDatabaseEnvironment(transactionInfo.environment),
      p_original_transaction_id: transactionInfo.originalTransactionId,
      p_transaction_id: transactionInfo.transactionId,
      p_purchased_at: millisToIsoOrNull(transactionInfo.purchaseDate),
      p_revoked_at: millisToIsoOrNull(transactionInfo.revocationDate),
      p_signed_payload: verified.signedTransactionInfo,
      p_payload_json: plain({ transactionInfo, verifiedAt: nowIso() }),
      p_closes_unused: args.closesUnusedPayments,
    });
  } catch (error) {
    console.error("[redeem_streak_restore] restore record failed", error);
    return fail("purchase_not_saved", "Could not restore your streak");
  }
  if (result.ok !== true) {
    return failRecord(result, "Could not restore your streak");
  }
  return { restoredCount: typeof result.restoredCount === "number" ? result.restoredCount : 0 };
}

/**
 * Checks a StoreKit subscription purchase with Apple and records it. The caller
 * is the signed-in user. `jws` is the signed transaction from StoreKit, and the
 * other transaction fields must match what Apple returns for `transactionId`.
 *
 * `deviceVerificationId` is `AppStore.deviceVerificationID`, which the app sends only for a purchase
 * without an account token. It shows that the caller holds the phone Apple signed the transaction
 * for. It is checked and dropped, never stored or logged.
 *
 * Returns `{ entitled, subscription }`. Fails with `not_signed_in`,
 * `invalid_request`, `transaction_mismatch`, `invalid_transaction`,
 * `app_account_token_missing`, `purchase_linked_to_another_account`,
 * `apple_verification_failed`, `service_not_ready`, `purchase_not_saved`,
 * `53300` when the user has asked Apple too often (`purchaseVerify`), or
 * `unexpected`. The message is written for the app to show or log.
 */
export const verify_purchase = action({
  args: { ...purchaseArgs, priceDisplay: v.optional(v.string()), deviceVerificationId: v.optional(v.string()) },
  handler: async (ctx, args): Promise<SubscriptionResult> => {
    try {
      return await runVerifyPurchase(ctx, args);
    } catch (error) {
      return failWithClientSafeError("verify_purchase", error);
    }
  },
});

/**
 * Checks a streak restore purchase with Apple and applies it to the caller's
 * couple. Takes the same arguments as `verify_purchase` without `priceDisplay`.
 *
 * Returns `{ restoredCount }`. Fails with the codes of `verify_purchase`, plus `no_entitled_couple` and
 * `no_streak_to_restore`.
 *
 * An app from 1.2.0 on sends `closesUnusedPayments`. Its payment goes to the streak it was made for, by
 * Apple's purchase time. The message of `no_streak_to_restore` then says why the payment can never be
 * used (`UNUSABLE_STREAK_PAYMENT`), and the app closes it, or that no streak is available yet, when it
 * was made on the free save day. `no_entitled_couple` means that it waits for a subscription.
 *
 * An older app never closes a payment, and the App Store hands it the same one at the next purchase.
 * So its payment goes to the streak that can be bought back when it arrives, whichever it was made for.
 */
export const redeem_streak_restore = action({
  args: { ...purchaseArgs, closesUnusedPayments: v.optional(v.boolean()) },
  handler: async (ctx, args): Promise<{ restoredCount: number }> => {
    try {
      return await runRedeemStreakRestore(ctx, args);
    } catch (error) {
      return failWithClientSafeError("redeem_streak_restore", error);
    }
  },
});
