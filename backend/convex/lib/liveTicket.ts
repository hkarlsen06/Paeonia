import { hmacSha256Hex } from "./crypto";

const LIVE_TICKET_TTL_MS = 60_000;

/**
 * Signs a short ticket for the live drawing relay (`relay/` at the repository root).
 * The relay checks the HMAC with the same secret and puts the socket in the couple's
 * room. Without a channel that is the widget canvas room. With one (`ch`), the socket
 * joins the room `<couple>:<channel>`. A game's channel is its kind (`GAME_KINDS`), a call's is
 * `call`, and the relay only accepts channels on its allowlist (`ALLOWED_CHANNELS` in relay/src/ticket.ts).
 * The ticket only has to last until the socket connects.
 * Returns null when the relay is not configured, so the app works without it.
 */
export async function signLiveTicket(args: {
  coupleId: string;
  userId: string;
  channel?: string;
}): Promise<{ url: string; ticket: string; expires_at: string } | null> {
  const url = process.env.PAEONIA_LIVE_RELAY_URL;
  const secret = process.env.PAEONIA_LIVE_RELAY_SECRET;
  if (!url || !secret) return null;
  const expiresAt = Date.now() + LIVE_TICKET_TTL_MS;
  const claims: Record<string, unknown> = { c: args.coupleId, u: args.userId, e: expiresAt };
  if (args.channel !== undefined) claims.ch = args.channel;
  return {
    url,
    ticket: await signClaims(secret, claims),
    expires_at: new Date(expiresAt).toISOString(),
  };
}

/**
 * Signs the call that closes every relay room of a couple whose relationship ended
 * (`verifyRevocation` in relay/src/ticket.ts). `rv` keeps it apart from a ticket. `at` is a time
 * after the end committed, by this server's clock, the clock that dates tickets, so the relay
 * compares the two without skew. Returns null when the relay is not configured.
 */
export async function signRelayRevocation(
  coupleId: string,
  revokedAtMs: number,
): Promise<{ url: string; token: string } | null> {
  const relayUrl = process.env.PAEONIA_LIVE_RELAY_URL;
  const secret = process.env.PAEONIA_LIVE_RELAY_SECRET;
  if (!relayUrl || !secret) return null;
  // wss://relay.paeonia.no/canvas becomes https://relay.paeonia.no/revoke.
  const url = new URL("/revoke", relayUrl.replace(/^ws/, "http")).toString();
  const claims = { c: coupleId, rv: true, at: revokedAtMs, e: Date.now() + LIVE_TICKET_TTL_MS };
  return { url, token: await signClaims(secret, claims) };
}

/** `base64url(JSON claims).hex(hmacSha256(payload))`, which the relay checks with the same secret. */
async function signClaims(secret: string, claims: Record<string, unknown>): Promise<string> {
  const payload = btoa(JSON.stringify(claims)).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
  return `${payload}.${await hmacSha256Hex(secret, payload)}`;
}
