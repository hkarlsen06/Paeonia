/**
 * Tickets come from `widget:create_widget_live_ticket`, `games:create_game_live_ticket`,
 * `calls:create_call_live_ticket` and `appPresence:create_presence_live_ticket` in Convex:
 * `base64url(JSON {c: coupleId, u: userId, e: expiresAtMs, ch?: channel}).hex(hmacSha256(payload))`.
 * Convex already checked that the user may draw with this couple.
 * Without `ch` the socket joins the couple's widget canvas room. With `ch` it joins the
 * couple's room for that channel, so a game or a call does not share the canvas room's socket cap.
 */
export type Ticket = { coupleId: string; userId: string; expiresAt: number; channel?: string };

/**
 * The channels a ticket may name: every game kind, `call` and `presence`. A game's channel is its
 * kind, and Convex issues tickets for every kind in `GAME_KINDS` (backend/convex/lib/validators.ts),
 * so keep the game kinds here the same as that list (scripts/check-repo-rules.mjs checks it). `call`
 * carries the setup messages of a voice or video call. `presence` carries where in the app each
 * partner is, while the app is in front.
 */
export const ALLOWED_CHANNELS: readonly string[] = [
  "draw_and_guess",
  "mind_meld",
  "exquisite_corpse",
  "story_chain",
  "connect_four",
  "dots_and_boxes",
  "ultimate_tic_tac_toe",
  "ludo",
  "consensio",
  "piccante",
  "guess_my_spot",
  "call",
  "presence",
];

/** The Durable Object name for the room of a ticket or a revocation. */
export function roomName(room: { coupleId: string; channel?: string }): string {
  return room.channel === undefined ? room.coupleId : `${room.coupleId}:${room.channel}`;
}

/** Every room of a couple: the widget canvas room and one per channel. */
export function roomNames(coupleId: string): string[] {
  return [coupleId, ...ALLOWED_CHANNELS.map((channel) => `${coupleId}:${channel}`)];
}

/** How long a ticket lasts after Convex signs it (`LIVE_TICKET_TTL_MS` in backend/convex/lib/liveTicket.ts). */
export const TICKET_TTL_MS = 60_000;

/**
 * True when Convex may have signed the ticket before the couple's rooms were revoked, so the
 * membership it vouched for may be gone. Convex dates the revocation once the end has committed, so
 * a ticket signed later comes from a check after the end, which only a couple brought back passes.
 */
export function signedBeforeRevocation(ticketExpiresAt: number, revokedAt: number | undefined): boolean {
  return revokedAt !== undefined && ticketExpiresAt - TICKET_TTL_MS <= revokedAt;
}

const encoder = new TextEncoder();

/** The claims of a token Convex signed with the shared secret, or null. */
async function verifySigned(raw: string, secret: string): Promise<Record<string, unknown> | null> {
  const [payload, signature, extra] = raw.split(".");
  if (!payload || !signature || extra !== undefined || !/^[0-9a-f]{64}$/.test(signature)) return null;
  const key = await crypto.subtle.importKey("raw", encoder.encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["verify"]);
  const signatureBytes = new Uint8Array(signature.match(/../g)!.map((byte) => parseInt(byte, 16)));
  // `verify` compares in constant time.
  if (!(await crypto.subtle.verify("HMAC", key, signatureBytes, encoder.encode(payload)))) return null;
  try {
    const claims: unknown = JSON.parse(atob(payload.replace(/-/g, "+").replace(/_/g, "/")));
    return typeof claims === "object" && claims !== null && !Array.isArray(claims) ? (claims as Record<string, unknown>) : null;
  } catch {
    return null;
  }
}

export async function verifyTicket(raw: string, secret: string, now: number): Promise<Ticket | null> {
  const claims = await verifySigned(raw, secret);
  if (!claims || claims.rv !== undefined) return null;
  if (typeof claims.c !== "string" || typeof claims.u !== "string" || typeof claims.e !== "number") return null;
  if (claims.e <= now) return null;
  if (claims.ch === undefined) return { coupleId: claims.c, userId: claims.u, expiresAt: claims.e };
  if (!isAllowedChannel(claims.ch)) return null;
  return { coupleId: claims.c, userId: claims.u, expiresAt: claims.e, channel: claims.ch };
}

function isAllowedChannel(channel: unknown): channel is string {
  return typeof channel === "string" && ALLOWED_CHANNELS.includes(channel);
}

/**
 * A revocation from Convex (backend/convex/liveRelay.ts): `{c: coupleId, rv: true, at: revokedAtMs,
 * e: expiresAtMs, ch?: channel}`. Without `ch` it reaches every room of the couple, as when their
 * relationship ends. With `ch` it reaches that channel's room only. `rv` keeps a ticket and a
 * revocation apart, so neither works as the other. `at` is by Convex's clock, the clock that dates tickets.
 */
export type Revocation = { coupleId: string; revokedAt: number; channel?: string };

export async function verifyRevocation(raw: string, secret: string, now: number): Promise<Revocation | null> {
  const claims = await verifySigned(raw, secret);
  if (!claims || claims.rv !== true || typeof claims.c !== "string") return null;
  if (typeof claims.at !== "number" || typeof claims.e !== "number" || claims.e <= now) return null;
  if (claims.ch === undefined) return { coupleId: claims.c, revokedAt: claims.at };
  if (!isAllowedChannel(claims.ch)) return null;
  return { coupleId: claims.c, revokedAt: claims.at, channel: claims.ch };
}
