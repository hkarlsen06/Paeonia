import { hmacSha256Hex } from "./crypto";

/**
 * `GET /media` link for an asset, valid until `expiresAtSeconds` (unix time). The signature is the
 * link's only credential, so check who may read the asset before signing.
 */
export async function signMediaUrl(assetId: string, expiresAtSeconds: number): Promise<string> {
  const secret = process.env.PAEONIA_MEDIA_URL_SECRET;
  if (!secret) throw new Error("PAEONIA_MEDIA_URL_SECRET is not set");
  const site = process.env.CONVEX_SITE_URL;
  if (!site) throw new Error("CONVEX_SITE_URL is not set");
  const sig = await hmacSha256Hex(secret, `${assetId}.${expiresAtSeconds}`);
  return `${site.replace(/\/+$/, "")}/media?asset=${assetId}&exp=${expiresAtSeconds}&sig=${sig}`;
}
