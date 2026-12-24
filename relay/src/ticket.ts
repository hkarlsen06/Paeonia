/**
 * Tickets come from `widget:create_widget_live_ticket`, `games:create_game_live_ticket`,
 * `calls:create_call_live_ticket` and `appPresence:create_presence_live_ticket` in Convex:
 * `base64url(JSON {c: coupleId, u: userId, e: expiresAtMs, ch?: channel, ep: epochId, n: nonce}).hex(hmacSha256(payload))`.
 * Convex already checked that the user may draw with this couple.
 * Without `ch` the socket joins the couple's widget canvas room. With `ch` it joins the
 * couple's room for that channel, so a game or a call does not share the canvas room's socket cap.
 * The socket may send only frames sealed for the epoch `ep` names (`admitsFrame` in sealed.ts). A
 * ticket without `ep` is refused, so no room carries readable frames.
 *
 * `id` names the ticket to its room, which opens one socket per ticket (`admitConnect` in room.ts).
 * It is the first half of the signature, so two tickets share one only when Convex signed the same
 * claims twice, and the `n` Convex adds to each ticket keeps those apart.
 */
export type Ticket = { coupleId: string; userId: string; expiresAt: number; channel?: string; epochId: string; id: string };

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
const allowedChannelSet = new Set(ALLOWED_CHANNELS);
let cachedVerifyKey: { secret: string; key: Promise<CryptoKey> } | null = null;

function verifyKeyFor(secret: string): Promise<CryptoKey> {
  if (cachedVerifyKey?.secret === secret) return cachedVerifyKey.key;
  const key = crypto.subtle.importKey("raw", encoder.encode(secret), { name: "HMAC", hash: "SHA-256" }, false, ["verify"]);
  cachedVerifyKey = { secret, key };
  return key;
}

function hexToBytes32(hex: string): Uint8Array<ArrayBuffer> | null {
  if (hex.length !== 64) return null;
  const out = new Uint8Array(new ArrayBuffer(32));
  for (let i = 0; i < 32; i += 1) {
    const hi = hexNibble(hex.charCodeAt(i * 2));
    const lo = hexNibble(hex.charCodeAt(i * 2 + 1));
    if (hi < 0 || lo < 0) return null;
    out[i] = (hi << 4) | lo;
  }
  return out;
}

function hexNibble(code: number): number {
  if (code >= 48 && code <= 57) return code - 48;
  if (code >= 97 && code <= 102) return code - 87;
  return -1;
}

/** The claims of a token Convex signed with the shared secret, or null. */
async function verifySigned(raw: string, secret: string): Promise<Record<string, unknown> | null> {
  const dot = raw.indexOf(".");
  if (dot <= 0 || raw.indexOf(".", dot + 1) !== -1) return null;
  const payload = raw.slice(0, dot);
  const signature = raw.slice(dot + 1);
  const signatureBytes = hexToBytes32(signature);
  if (!signatureBytes) return null;
  const key = await verifyKeyFor(secret);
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
  if (!isId(claims.c) || !isId(claims.u) || typeof claims.e !== "number") return null;
  if (claims.e <= now) return null;
  if (typeof claims.ep !== "string" || !epochPattern.test(claims.ep)) return null;
  if (claims.ch !== undefined && !isAllowedChannel(claims.ch)) return null;
  return {
    coupleId: claims.c,
    userId: claims.u,
    expiresAt: claims.e,
    ...(claims.ch !== undefined && { channel: claims.ch }),
    epochId: claims.ep,
    id: raw.slice(raw.indexOf(".") + 1, raw.indexOf(".") + 1 + TICKET_ID_CHARS),
  };
}

const epochPattern = /^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/;
/** 128 bits of the signature's 256, in hex. */
const TICKET_ID_CHARS = 32;
const idPattern = /^[a-fA-F0-9]{8}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{4}-[a-fA-F0-9]{12}$/;

/**
 * A couple or user id is a UUID. A room is named `<couple>` or `<couple>:<channel>`, so a couple id
 * with a colon in it could name another couple's room, and the phones seal frames for UUIDs only.
 */
function isId(value: unknown): value is string {
  return typeof value === "string" && idPattern.test(value);
}

function isAllowedChannel(channel: unknown): channel is string {
  return typeof channel === "string" && allowedChannelSet.has(channel);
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
  if (!claims || claims.rv !== true || !isId(claims.c)) return null;
  if (typeof claims.at !== "number" || typeof claims.e !== "number" || claims.e <= now) return null;
  if (claims.ch === undefined) return { coupleId: claims.c, revokedAt: claims.at };
  if (!isAllowedChannel(claims.ch)) return null;
  return { coupleId: claims.c, revokedAt: claims.at, channel: claims.ch };
}
