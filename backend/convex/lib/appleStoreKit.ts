// App Store Server API primitives shared by access.ts (verify_purchase,
// redeem_streak_restore) and storekit.ts (server notifications). Uses only
// fetch and WebCrypto, so it runs in the default Convex runtime. Verifying
// Apple's signed notification payloads needs Node's X.509 support and lives
// in storekitNode.ts.
import { ConvexError } from "convex/values";
import { signEs256Jwt } from "./apns";
import { fail } from "./errors";

export const APPLE_PRODUCTION_URL = "https://api.storekit.itunes.apple.com";
export const APPLE_SANDBOX_URL = "https://api.storekit-sandbox.itunes.apple.com";
export const APPLE_API_TIMEOUT_MS = 15_000;

export type AppleEnvironment = "Sandbox" | "Production";
export type StoreKitStatus = "active" | "grace" | "billing_retry" | "expired" | "revoked" | "refunded";

export interface AppleTransactionInfo {
  transactionId: string;
  originalTransactionId: string;
  bundleId: string;
  productId: string;
  purchaseDate?: number;
  originalPurchaseDate?: number;
  expiresDate?: number;
  revocationDate?: number;
  revocationReason?: number;
  environment: AppleEnvironment;
  appAccountToken?: string;
  webOrderLineItemId?: string;
  offerType?: number;
  offerDiscountType?: string;
  type?: "Auto-Renewable Subscription" | "Non-Consumable" | "Consumable" | "Non-Renewing Subscription";
  signedDate?: number;
  /** `PURCHASED` for the buyer, and something else for a person the buyer shares it with. */
  inAppOwnershipType?: string;
  /** Only in a transaction StoreKit hands the app. See `isSignedForDevice` in `appleNotificationVerifier.ts`. */
  deviceVerification?: string;
  deviceVerificationNonce?: string;
}

export interface AppleRenewalInfo {
  originalTransactionId: string;
  /** The account token the next renewal will carry. */
  appAccountToken?: string;
  autoRenewProductId?: string;
  autoRenewStatus?: number;
  expirationIntent?: number;
  gracePeriodExpiresDate?: number;
  isInBillingRetryPeriod?: boolean;
}

export interface VerifiedAppleTransaction {
  signedTransactionInfo: string;
  signedRenewalInfo?: string;
  transactionInfo: AppleTransactionInfo;
  renewalInfo?: AppleRenewalInfo;
}

export class PurchaseVerifierConfigurationError extends Error {
  override name = "PurchaseVerifierConfigurationError";
}

/** An error whose message is safe to return to the app. `code` is the `ConvexError` code the purchase actions use. */
export class ClientFacingError extends Error {
  override name = "ClientFacingError";
  readonly code: string;
  constructor(message: string, code = "invalid_request") {
    super(message);
    this.code = code;
  }
}

/** Bundle id of the app. */
export function appleBundleId(): string {
  return process.env.APPLE_BUNDLE_ID || "no.paeonia.app";
}

export function assertAppleEnvironmentConfigured(): void {
  const missing: string[] = [];
  if (!process.env.APPLE_IAP_KEY_ID) missing.push("APPLE_IAP_KEY_ID");
  if (!process.env.APPLE_IAP_ISSUER_ID) missing.push("APPLE_IAP_ISSUER_ID");
  if (!process.env.APPLE_IAP_PRIVATE_KEY) missing.push("APPLE_IAP_PRIVATE_KEY");
  if (missing.length > 0) {
    throw new PurchaseVerifierConfigurationError(`Missing required environment: ${missing.join(", ")}`);
  }
}

/**
 * Turns an error from a purchase action into a `ConvexError` whose text is safe to show the app.
 * Errors thrown with `fail` pass through. `name` labels the log line for anything else.
 */
export function failWithClientSafeError(name: string, error: unknown): never {
  if (error instanceof ConvexError) {
    throw error;
  }
  console.error(`[${name}]`, error);
  if (error instanceof PurchaseVerifierConfigurationError) {
    return fail("service_not_ready", "Purchase verification is not ready yet.");
  }
  if (error instanceof ClientFacingError) {
    return fail(error.code, error.message);
  }
  return fail("unexpected", "Unexpected error");
}

export function stringOrNull(value: unknown): string | null {
  return typeof value === "string" && value.trim().length > 0 ? value.trim() : null;
}

export function requireString(value: unknown, name: string): string {
  const stringValue = stringOrNull(value);
  if (!stringValue) {
    throw new ClientFacingError(`Missing ${name}`);
  }
  return stringValue;
}

export function millisToIsoOrNull(value: number | undefined | null): string | null {
  return typeof value === "number" ? new Date(value).toISOString() : null;
}

export function toDatabaseEnvironment(environment: AppleEnvironment | undefined): "sandbox" | "production" {
  return environment === "Production" ? "production" : "sandbox";
}

/** Reads the payload of a JWS without verifying it. Callers either fetched it from Apple over TLS or verified it first. */
export function decodeAppleJWS(jws: string): Record<string, unknown> {
  const parts = jws.split(".");
  if (parts.length !== 3) {
    throw new ClientFacingError("Invalid Apple JWS format");
  }
  try {
    return JSON.parse(new TextDecoder().decode(base64UrlDecode(parts[1]))) as Record<string, unknown>;
  } catch {
    throw new ClientFacingError("Invalid Apple JWS format");
  }
}

/**
 * True when `jws` has the shape of an Apple signed payload: three base64url parts and a header that
 * carries three certificates. It checks no signature, so it only turns away junk before the Node
 * action that does.
 */
export function hasAppleJwsShape(jws: string): boolean {
  const parts = jws.split(".");
  if (parts.length !== 3 || parts.some((part) => !/^[A-Za-z0-9_-]+$/.test(part))) return false;
  try {
    const header: unknown = JSON.parse(new TextDecoder().decode(base64UrlDecode(parts[0]!)));
    const chain = (header as { x5c?: unknown } | null)?.x5c;
    return Array.isArray(chain) && chain.length === 3 && chain.every((item) => typeof item === "string");
  } catch {
    return false;
  }
}

function base64UrlDecode(value: string): Uint8Array {
  const normalized = value.replace(/-/g, "+").replace(/_/g, "/");
  const padded = normalized.padEnd(normalized.length + ((4 - (normalized.length % 4)) % 4), "=");
  return Uint8Array.from(atob(padded), (char) => char.charCodeAt(0));
}

/** Signs the ES256 JWT the App Store Server API expects. */
export async function generateAppleJWT(): Promise<string> {
  const issuedAt = Math.floor(Date.now() / 1000);
  return await signEs256Jwt(
    { alg: "ES256", kid: process.env.APPLE_IAP_KEY_ID, typ: "JWT" },
    {
      bid: appleBundleId(),
      nonce: crypto.randomUUID(),
      iss: process.env.APPLE_IAP_ISSUER_ID,
      aud: "appstoreconnect-v1",
      iat: issuedAt,
      exp: issuedAt + 20 * 60,
    },
    process.env.APPLE_IAP_PRIVATE_KEY ?? "",
  );
}

async function fetchWithTimeout(input: string, init: RequestInit = {}): Promise<Response> {
  // Keep the deadline active while the caller reads the response body.
  return fetch(input, { ...init, signal: AbortSignal.timeout(APPLE_API_TIMEOUT_MS) });
}

async function safeResponseText(response: Response): Promise<string> {
  try {
    return await response.text();
  } catch {
    return "";
  }
}

async function appleErrorMessage(response: Response): Promise<string> {
  const body = await safeResponseText(response);
  return body
    ? `Apple verification failed (${response.status}): ${body}`
    : `Apple verification failed (${response.status})`;
}

type FetchResult =
  | { ok: true; value: VerifiedAppleTransaction }
  | { ok: false; status: number; error: string };

async function fetchAppleTransaction(transactionId: string, environment: AppleEnvironment): Promise<FetchResult> {
  const jwt = await generateAppleJWT();
  const baseUrl = environment === "Sandbox" ? APPLE_SANDBOX_URL : APPLE_PRODUCTION_URL;
  const headers = { Authorization: `Bearer ${jwt}` };

  const transactionResponse = await fetchWithTimeout(
    `${baseUrl}/inApps/v1/transactions/${encodeURIComponent(transactionId)}`,
    { headers },
  );
  if (!transactionResponse.ok) {
    return { ok: false, status: transactionResponse.status, error: await appleErrorMessage(transactionResponse) };
  }

  const transactionBody = await transactionResponse.json();
  const signedTransactionInfo = transactionBody.signedTransactionInfo;
  if (typeof signedTransactionInfo !== "string") {
    return { ok: false, status: 502, error: "Apple response did not include signed transaction info" };
  }

  const transactionInfo = decodeAppleJWS(signedTransactionInfo) as unknown as AppleTransactionInfo;

  if (transactionInfo.type === "Auto-Renewable Subscription") {
    const renewalResponse = await fetchWithTimeout(
      `${baseUrl}/inApps/v1/subscriptions/${encodeURIComponent(transactionInfo.originalTransactionId)}`,
      { headers },
    );
    if (renewalResponse.ok) {
      const renewalBody = await renewalResponse.json();
      // Apple returns all of this customer's subscriptions. Another one can have a different account token.
      for (const group of renewalBody.data ?? []) {
        for (const { signedRenewalInfo } of group.lastTransactions ?? []) {
          if (typeof signedRenewalInfo !== "string") continue;
          const renewalInfo = decodeAppleJWS(signedRenewalInfo) as unknown as AppleRenewalInfo;
          if (renewalInfo.originalTransactionId === transactionInfo.originalTransactionId) {
            return { ok: true, value: { signedTransactionInfo, signedRenewalInfo, transactionInfo, renewalInfo } };
          }
        }
      }
    } else {
      console.warn("[appleStoreKit] renewal lookup failed", renewalResponse.status, await safeResponseText(renewalResponse));
    }
  }

  return { ok: true, value: { signedTransactionInfo, transactionInfo } };
}

/** Looks the transaction up with Apple, trying the preferred environment first and the other on a 404. */
export async function verifyTransactionWithApple(
  transactionId: string,
  preferredEnvironment: AppleEnvironment,
): Promise<VerifiedAppleTransaction> {
  const attempts: AppleEnvironment[] =
    preferredEnvironment === "Sandbox" ? ["Sandbox", "Production"] : ["Production", "Sandbox"];
  let lastError = "Apple transaction verification failed";

  for (const environment of attempts) {
    const result = await fetchAppleTransaction(transactionId, environment);
    if (result.ok) {
      return result.value;
    }
    lastError = result.error;
    if (result.status !== 404) {
      break;
    }
  }

  // Apple's error bodies can include request detail clients should not see.
  console.error("[appleStoreKit] transaction verification failed", lastError);
  throw new ClientFacingError("Apple could not verify this purchase", "apple_verification_failed");
}

/**
 * The account token Apple knows for the subscription of a transaction that carries none: the one its
 * next renewal gets, or the one from its first purchase. Null when Apple knows none, and an error
 * when it did not answer, because the subscription may then be tied to an account after all.
 */
export async function accountTokenOfSubscription(verified: VerifiedAppleTransaction): Promise<string | null> {
  const { transactionInfo, renewalInfo } = verified;
  if (!renewalInfo) throw new ClientFacingError("Apple could not verify this purchase", "apple_verification_failed");
  if (renewalInfo.appAccountToken) return renewalInfo.appAccountToken;
  if (transactionInfo.transactionId === transactionInfo.originalTransactionId) return null;
  const first = await verifyTransactionWithApple(transactionInfo.originalTransactionId, transactionInfo.environment);
  return first.transactionInfo.appAccountToken ?? null;
}

/**
 * Puts `token` on a subscription that Apple sold without one, so its later renewals carry it. Apple
 * would replace a token that is already there, so this asks first and leaves that one alone.
 * https://developer.apple.com/documentation/appstoreserverapi/set-app-account-token
 */
export async function giveSubscriptionToken(
  originalTransactionId: string,
  environment: AppleEnvironment,
  token: string,
): Promise<void> {
  const current = await fetchAppleTransaction(originalTransactionId, environment);
  if (!current.ok) throw new Error(current.error);
  if (!current.value.renewalInfo) throw new Error("Apple did not say which token the next renewal gets");
  if (current.value.renewalInfo.appAccountToken) return;
  const baseUrl = environment === "Sandbox" ? APPLE_SANDBOX_URL : APPLE_PRODUCTION_URL;
  const response = await fetchWithTimeout(
    `${baseUrl}/inApps/v1/transactions/${encodeURIComponent(originalTransactionId)}/appAccountToken`,
    {
      method: "PUT",
      headers: { Authorization: `Bearer ${await generateAppleJWT()}`, "Content-Type": "application/json" },
      body: JSON.stringify({ appAccountToken: token }),
    },
  );
  if (!response.ok) throw new Error(await appleErrorMessage(response));
}

/**
 * Subscription status from the transaction and renewal info, and when its access ends.
 * `notificationType` REFUND and REVOKE win. During billing grace the transaction's
 * `expiresDate` has already passed, and access runs until the grace period ends.
 */
export function determineSubscription(
  transactionInfo: AppleTransactionInfo,
  renewalInfo?: AppleRenewalInfo | null,
  notificationType?: string,
  now: number = Date.now(),
): { status: StoreKitStatus; expiresAt: number | undefined } {
  const atTransactionExpiry = (status: StoreKitStatus) => ({ status, expiresAt: transactionInfo.expiresDate });
  if (notificationType === "REFUND") return atTransactionExpiry("refunded");
  if (notificationType === "REVOKE") return atTransactionExpiry("revoked");
  if (transactionInfo.revocationDate) {
    return atTransactionExpiry(transactionInfo.revocationReason === 1 ? "refunded" : "revoked");
  }
  if (renewalInfo?.gracePeriodExpiresDate && renewalInfo.gracePeriodExpiresDate > now) {
    return { status: "grace", expiresAt: renewalInfo.gracePeriodExpiresDate };
  }
  if (transactionInfo.expiresDate && transactionInfo.expiresDate > now) {
    return atTransactionExpiry("active");
  }
  if (renewalInfo?.isInBillingRetryPeriod) {
    return atTransactionExpiry("billing_retry");
  }
  return atTransactionExpiry("expired");
}

/** Whether the payer turned off auto-renew (`autoRenewStatus` 0), or null when Apple did not say. */
export function autoRenewOff(renewalInfo: AppleRenewalInfo | null | undefined): boolean | null {
  const status = renewalInfo?.autoRenewStatus;
  return status === 0 ? true : status === 1 ? false : null;
}

export function revocationReason(transactionInfo: AppleTransactionInfo): string | null {
  if (!transactionInfo.revocationDate) return null;
  if (transactionInfo.revocationReason === 1) return "customer_refund";
  if (transactionInfo.revocationReason === 0) return "developer_revoked";
  return transactionInfo.revocationReason === undefined
    ? "revoked"
    : `apple_revocation_${transactionInfo.revocationReason}`;
}
