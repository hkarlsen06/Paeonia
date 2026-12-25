"use node";

import { v } from "convex/values";
import { internalAction } from "./_generated/server";
import { appleBundleId } from "./lib/appleStoreKit";
import {
  APPLE_ROOT_CA_URLS,
  isSignedForDevice,
  verifyAppleJws,
  verifyAppleNotificationEnvelope,
} from "./lib/appleNotificationVerifier";

/** How long a failed download of the root certificates stands before the next request tries again. */
const ROOT_CERTIFICATE_RETRY_MS = 60_000;

let rootCertificates: Promise<Buffer[]> | null = null;
let rootCertificatesRetryAt: number | null = null;

/**
 * Apple's root certificates, fetched once per process. A failed download fails every caller for a
 * minute, so a stream of requests while Apple's site is down does not download them each time.
 */
function loadAppleRootCertificates(): Promise<Buffer[]> {
  if (rootCertificatesRetryAt !== null && Date.now() >= rootCertificatesRetryAt) {
    rootCertificates = null;
    rootCertificatesRetryAt = null;
  }
  if (rootCertificates === null) {
    const loading = Promise.all(
      APPLE_ROOT_CA_URLS.map(async (url) => {
        const response = await fetch(url, { signal: AbortSignal.timeout(15_000) });
        if (!response.ok) {
          throw new Error(`Failed to fetch Apple root certificate: ${url}`);
        }
        return Buffer.from(await response.arrayBuffer());
      }),
    );
    loading.catch(() => {
      if (rootCertificates === loading) rootCertificatesRetryAt = Date.now() + ROOT_CERTIFICATE_RETRY_MS;
    });
    rootCertificates = loading;
  }
  return rootCertificates;
}

/**
 * Verifies an App Store Server Notification V2 payload against Apple's root
 * certificates and returns the decoded notification, transaction info, and
 * renewal info. Returns null when the payload is not valid.
 */
export const verify_notification = internalAction({
  args: { signedPayload: v.string() },
  handler: async (_ctx, args) => {
    let roots: Buffer[];
    try {
      roots = await loadAppleRootCertificates();
    } catch (error) {
      console.error("[apple-server-notifications] verification failed", error instanceof Error ? error.message : error);
      return { unavailable: true } as const;
    }
    const verified = verifyAppleNotificationEnvelope(args.signedPayload, {
      roots,
      bundleId: appleBundleId(),
      appAppleIdRaw: process.env.APPLE_APP_APPLE_ID ?? "",
    });
    // Convex values cannot carry undefined fields, so round-trip through JSON.
    return verified ? (JSON.parse(JSON.stringify(verified)) as typeof verified) : null;
  },
});

/**
 * Checks a transaction the app uploaded (StoreKit's `jwsRepresentation`) against Apple's root
 * certificates, and returns its payload when Apple signed it for this app, otherwise null. The
 * purchase actions run it before they ask Apple, so a forged upload costs no request with the
 * app's key. With a `deviceVerificationId`, Apple must also have signed it for that phone. A failure
 * to download the root certificates throws, because it says nothing about the upload.
 */
export const verify_transaction = internalAction({
  args: { jws: v.string(), deviceVerificationId: v.optional(v.string()) },
  handler: async (_ctx, args): Promise<Record<string, any> | null> => {
    const roots = await loadAppleRootCertificates();
    try {
      const transaction = verifyAppleJws(args.jws, roots);
      if (transaction.bundleId !== appleBundleId()) return null;
      if (args.deviceVerificationId !== undefined && !isSignedForDevice(transaction, args.deviceVerificationId)) return null;
      // Convex values cannot carry undefined fields, so round-trip through JSON.
      return JSON.parse(JSON.stringify(transaction)) as Record<string, any>;
    } catch (error) {
      console.warn("[verify_transaction] upload is not an Apple signed transaction", error instanceof Error ? error.message : error);
      return null;
    }
  },
});
