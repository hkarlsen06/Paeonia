import { hmacSha256Hex } from "./crypto";
import type { MediaRole } from "./mediaEncryption";

export function mediaLinkMessage(assetId: string, expiration: string | number, role?: MediaRole, grant?: string) {
  return role ? `${assetId}.${expiration}.${role}.${grant}` : `${assetId}.${expiration}`;
}

/**
 * `GET /media` link for an asset, valid until `expiresAtSeconds` (unix time). The signature is the
 * link's only credential, so check who may read the asset before signing.
 */
export async function signMediaUrl(
  assetId: string, expiresAtSeconds: number, authorized?: { role: MediaRole; grant: string },
): Promise<string> {
  const secret = process.env.PAEONIA_MEDIA_URL_SECRET;
  if (!secret) throw new Error("PAEONIA_MEDIA_URL_SECRET is not set");
  const site = process.env.CONVEX_SITE_URL;
  if (!site) throw new Error("CONVEX_SITE_URL is not set");
  const sig = await hmacSha256Hex(secret, mediaLinkMessage(assetId, expiresAtSeconds, authorized?.role, authorized?.grant));
  const reader = authorized ? `&reader=${authorized.role}&grant=${authorized.grant}` : "";
  return `${site.replace(/\/+$/, "")}/media?asset=${assetId}&exp=${expiresAtSeconds}${reader}&sig=${sig}`;
}
