import { hmacSha256Hex } from "./crypto";
import type { ReaderCtx } from "./db";
import { currentEncryptionEpoch, encryptionAccount, refuseEncryption } from "./encryption";
import { newUuid } from "./ids";

/**
 * The relay holds the same number as `TICKET_TTL_MS` (relay/src/ticket.ts) to tell which tickets a
 * revocation predates, so change both together (scripts/check-repo-rules.mjs checks it).
 */
const LIVE_TICKET_TTL_MS = 60_000;

/**
 * Signs a short ticket for the live drawing relay (`relay/` at the repository root).
 * The relay checks the HMAC with the same secret and puts the socket in the couple's
 * room. Without a channel that is the widget canvas room. With one (`ch`), the socket
 * joins the room `<couple>:<channel>`: a game's kind (`GAME_KINDS`), `call` or `presence`. The
 * relay only accepts channels on its allowlist (`ALLOWED_CHANNELS` in relay/src/ticket.ts).
 * The ticket only has to last until the socket connects, and the relay opens one socket per ticket
 * (`admitConnect` in relay/src/room.ts). It knows a ticket by its signature, so `n` makes every
 * ticket differ, also two signed for one room in the same millisecond.
 *
 * The ticket names the couple's current accepted epoch (`ep`), and the relay then forwards only
 * frames sealed by this user for this couple and epoch (relay/src/sealed.ts). Without such an epoch,
 * or while the user's archive is not the one the epoch was made for, the ticket is refused, so nobody
 * gets a plaintext room.
 * Returns null when the relay is not configured, so the app works without it.
 */
export async function signLiveTicket(ctx: ReaderCtx, args: {
  coupleId: string;
  userId: string;
  channel?: string;
}): Promise<{ url: string; ticket: string; expires_at: string } | null> {
  const url = process.env.PAEONIA_LIVE_RELAY_URL;
  const secret = process.env.PAEONIA_LIVE_RELAY_SECRET;
  if (!url || !secret) return null;
  const epochId = await liveEpoch(ctx, args.userId, args.coupleId);
  const expiresAt = Date.now() + LIVE_TICKET_TTL_MS;
  const claims: Record<string, unknown> = { c: args.coupleId, u: args.userId, e: expiresAt };
  if (args.channel !== undefined) claims.ch = args.channel;
  claims.ep = epochId;
  claims.n = newUuid();
  return {
    url,
    ticket: await signClaims(secret, claims),
    expires_at: new Date(expiresAt).toISOString(),
  };
}

/** The epoch the user's live frames must name. */
async function liveEpoch(ctx: ReaderCtx, userId: string, coupleId: string): Promise<string> {
  const [epoch, account] = await Promise.all([currentEncryptionEpoch(ctx, coupleId), encryptionAccount(ctx, userId)]);
  if (!epoch?.accepted_by || !account) return refuseEncryption();
  const archive = epoch.creator_id === userId ? epoch.creator_archive_id : epoch.partner_archive_id;
  if (archive !== account.archive_id) return refuseEncryption();
  return epoch.id;
}

/**
 * Signs the call that closes a couple's relay rooms (`verifyRevocation` in relay/src/ticket.ts):
 * every room, or only the room of `channel`. `rv` keeps it apart from a ticket. `at` is a time after
 * the change committed, by this server's clock, the clock that dates tickets, so the relay compares
 * the two without skew. Returns null when the relay is not configured.
 */
export async function signRelayRevocation(args: {
  coupleId: string;
  revokedAtMs: number;
  channel?: string;
}): Promise<{ url: string; token: string } | null> {
  const relayUrl = process.env.PAEONIA_LIVE_RELAY_URL;
  const secret = process.env.PAEONIA_LIVE_RELAY_SECRET;
  if (!relayUrl || !secret) return null;
  // wss://relay.paeonia.no/canvas becomes https://relay.paeonia.no/revoke.
  const url = new URL("/revoke", relayUrl.replace(/^ws/, "http")).toString();
  const claims: Record<string, unknown> = {
    c: args.coupleId,
    rv: true,
    at: args.revokedAtMs,
    e: Date.now() + LIVE_TICKET_TTL_MS,
  };
  if (args.channel !== undefined) claims.ch = args.channel;
  return { url, token: await signClaims(secret, claims) };
}

/** `base64url(JSON claims).hex(hmacSha256(payload))`, which the relay checks with the same secret. */
async function signClaims(secret: string, claims: Record<string, unknown>): Promise<string> {
  const payload = btoa(JSON.stringify(claims)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
  return `${payload}.${await hmacSha256Hex(secret, payload)}`;
}
