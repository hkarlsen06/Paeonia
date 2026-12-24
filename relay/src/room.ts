/**
 * What a room stores on each socket. `hasLeft` is set once the others were told it left. `budget` is
 * what the socket's user could still send as of the socket's last message (`userBudget`).
 */
export type Attachment = {
  userId: string;
  socketId: string;
  openedAt: number;
  closesAt: number;
  budget: Budget;
  hasLeft?: boolean;
  /** When the socket's ticket expires, by Convex's clock. A revocation closes the sockets whose ticket predates it. */
  ticketExpiresAt: number;
  /**
   * Set on presence sockets, which must show they are alive (`lastSignOfLife`). `heardAt` is when the
   * socket opened or last sent a message.
   */
  liveness?: { heardAt: number };
  /**
   * The socket may send only frames sealed for the epoch its ticket named (`admitsFrame`), and hears
   * only sockets of the same epoch.
   */
  sealed: { coupleId: string; epochId: string; channel?: string };
};

/**
 * Why a socket left, as the `left` event names it, and the code and text the room closes it with.
 * `closed` is the app or the network, so the room sends no close of its own.
 */
export const ROOM_CLOSES = {
  expired: { code: 4001, text: "session expired" },
  replaced: { code: 4002, text: "replaced by a newer connection" },
  budget: { code: 4003, text: "too many messages" },
  revoked: { code: 4004, text: "access revoked" },
  quiet: { code: 4005, text: "no ping" },
  refused: { code: 4006, text: "sealed frames only" },
} as const;
export type RoomClose = keyof typeof ROOM_CLOSES;
export type LeaveReason = RoomClose | "closed";

/** A socket must reconnect with a fresh ticket after this, so Convex checks access again. */
export const SESSION_MS = 10 * 60_000;

export const MAX_SOCKETS_PER_ROOM = 4;
/**
 * The sockets of one person that a full room keeps when the partner connects. The Us tab and the
 * canvas each hold one, so a person can still have both open on one phone while the partner has
 * theirs, and one person can never hold the whole room.
 */
export const MAX_SOCKETS_PER_USER = MAX_SOCKETS_PER_ROOM / 2;

/**
 * The largest message the room forwards. The largest the app sends is a whole canvas for a partner
 * who joins: a drawing of up to 2 MiB (`MAX_WIDGET_PAYLOAD_BYTES` in the backend), base64 in JSON,
 * which is about 2.7 MiB, with the keys of strokes erased on the sender's phone. The app seals up to
 * 3 MiB of it (`LiveFrameSeal.maxFrameBytes`), which base64 and the sealed header make at most about
 * 4 MiB and 1 KiB.
 */
export const MAX_MESSAGE_BYTES = 4 * 1_048_576 + 65_536;

/**
 * What a person may send in a room, as two token buckets that refill every second. All of the
 * person's sockets share it, and a new socket starts where the last one stopped, so reconnecting
 * gives nothing back. The app's busiest sender is a live stroke, at most 30
 * messages a second plus a few at its start and end, and a game's live draft at 20 a second, a few
 * KiB a second in all. A partner who joins gets the whole canvas once per socket, so the burst
 * allows four of the largest at once. The partner's phone downloads all of it, so the bytes refill
 * slowly: 256 KiB a second, which brings back room for a whole canvas in about 12 seconds.
 */
export const MESSAGES_PER_SECOND = 100;
export const MESSAGE_BURST = 300;
export const BYTES_PER_SECOND = 256 * 1024;
export const BYTE_BURST = 4 * MAX_MESSAGE_BYTES;

/** What a person may still send, as of `at`. */
export type Budget = { messages: number; bytes: number; at: number };

export function fullBudget(now: number): Budget {
  return { messages: MESSAGE_BURST, bytes: BYTE_BURST, at: now };
}

/**
 * The budget after a message of `bytes` sent at `now`, or null when the socket has sent more than
 * the budget allows and the room closes it.
 */
export function spend(budget: Budget, bytes: number, now: number): Budget | null {
  const seconds = Math.max(0, now - budget.at) / 1000;
  const messages = Math.min(MESSAGE_BURST, budget.messages + seconds * MESSAGES_PER_SECOND) - 1;
  const left = Math.min(BYTE_BURST, budget.bytes + seconds * BYTES_PER_SECOND) - bytes;
  return messages < 0 || left < 0 ? null : { messages, bytes: left, at: now };
}

/** When a budget left alone has refilled both buckets, so the room no longer needs to keep it. */
export function refillsAt(budget: Budget): number {
  const seconds = Math.max((MESSAGE_BURST - budget.messages) / MESSAGES_PER_SECOND, (BYTE_BURST - budget.bytes) / BYTES_PER_SECOND);
  return budget.at + Math.ceil(seconds * 1000);
}

/**
 * The budget of `userId` in the room: the newest that any of their sockets holds, or the one the room
 * kept when their last socket closed (`kept`), or a full one.
 */
export function userBudget(attachments: Attachment[], userId: string, kept: Budget | undefined, now: number): Budget {
  const candidates = attachments.filter((attachment) => attachment.userId === userId).map((attachment) => attachment.budget);
  if (kept !== undefined) candidates.push(kept);
  const newest = candidates.reduce<Budget | null>((best, budget) => (best === null || isNewer(budget, best) ? budget : best), null);
  return newest ?? fullBudget(now);
}

/** Whether `a` came after `b`. Two messages in one millisecond have the same time, and the later one left fewer messages. */
function isNewer(a: Budget, b: Budget): boolean {
  return a.at > b.at || (a.at === b.at && a.messages < b.messages);
}

/**
 * Where the budget of a socket that leaves must go so the room still knows it: onto another open
 * socket of the same user (`socketId`), into the room's storage when it was the user's last socket
 * and the budget has not refilled yet (`keep`), or nowhere when another socket already holds a newer
 * one or the budget is full again.
 */
export function budgetAfterLeaving(
  attachments: Attachment[],
  leaving: Attachment,
  now: number,
): { socketId: string } | { keep: Budget } | null {
  const others = attachments.filter(
    (attachment) => attachment.userId === leaving.userId && attachment.socketId !== leaving.socketId && !attachment.hasLeft,
  );
  if (others.some((attachment) => !isNewer(leaving.budget, attachment.budget))) return null;
  if (others.length > 0) return { socketId: others[0].socketId };
  return refillsAt(leaving.budget) > now ? { keep: leaving.budget } : null;
}

/**
 * How often a person may open a socket in a room, as a token bucket. Every new socket makes the
 * partner's phone answer it: a call sends its state and an offer, and a drawing the whole canvas. A
 * ticket opens one socket, so Convex's ticket limit already bounds a person (`liveTicket` in
 * backend/convex/lib/rateLimits.ts: 120 saved up, then 10 a minute, across all rooms). The room takes
 * 20 at once and then one every 3 seconds, which is more than Convex gives over time, so it only stops
 * someone spending their saved-up tickets on one room at once. The app waits 1 second before it
 * reconnects and doubles that up to 30, so a phone on a bad network stays far below this.
 */
export const CONNECT_BURST = 20;
export const CONNECT_REFILL_MS = 3_000;
/** A used ticket is remembered until this long after it expires, for a Worker whose clock is behind the room's. */
export const USED_TICKET_MARGIN_MS = 60_000;
/** And never longer than this, so the list stays short whatever expiry a ticket names. */
export const USED_TICKET_KEPT_MS = 5 * 60_000;

/**
 * What a room remembers of a person's connections: the tickets that opened a socket, each with the
 * time the room forgets it, and what is left of their connect budget as of `at`.
 */
export type Connects = { used: Record<string, number>; tokens: number; at: number };

/**
 * Whether the ticket `ticketId` may open a socket at `now`, given what the room remembers of its
 * user: the record to store when it may, `reused` when the ticket already opened one, and `too_many`
 * when the user has no connect budget left. A reused ticket is refused before the budget is read, so
 * replaying a person's ticket costs them nothing.
 */
export function admitConnect(
  kept: Connects | undefined,
  ticketId: string,
  ticketExpiresAt: number,
  now: number,
): Connects | "reused" | "too_many" {
  const used = new Map(Object.entries(kept?.used ?? {}).filter(([, forgetAt]) => forgetAt > now));
  if (used.has(ticketId)) return "reused";
  const tokens = kept === undefined ? CONNECT_BURST : Math.min(CONNECT_BURST, kept.tokens + Math.max(0, now - kept.at) / CONNECT_REFILL_MS);
  if (tokens < 1) return "too_many";
  used.set(ticketId, Math.min(ticketExpiresAt + USED_TICKET_MARGIN_MS, now + USED_TICKET_KEPT_MS));
  return { used: Object.fromEntries(used), tokens: tokens - 1, at: now };
}

/** When the room no longer needs the record: every used ticket is forgotten and the budget is full again. */
export function connectsSettleAt(connects: Connects): number {
  const refilledAt = connects.at + Math.ceil((CONNECT_BURST - connects.tokens) * CONNECT_REFILL_MS);
  return Math.max(refilledAt, ...Object.values(connects.used));
}

const utf8Encoder = new TextEncoder();
const nonAscii = /[^\x00-\x7f]/;

/** A message's size in UTF-8 bytes. Pure ASCII (SDP, ICE, base64 canvas) returns length without allocating. */
export function messageBytes(message: string | ArrayBuffer): number {
  if (typeof message !== "string") return message.byteLength;
  return nonAscii.test(message) ? utf8Encoder.encode(message).length : message.length;
}

/** A socket younger than this is never replaced, so two surfaces of one user cannot push each other out in a loop. */
export const MIN_REPLACE_AGE_MS = 10_000;

/**
 * The socket a full room closes to make space for a new connection of `userId`, or null when the
 * room refuses it.
 *
 * A user with fewer than `MAX_SOCKETS_PER_USER` sockets takes the place of the oldest socket of the
 * user who holds the most, so one person can never lock the partner out. Otherwise it is the user's
 * own oldest socket, as long as that is at least `MIN_REPLACE_AGE_MS` old. A phone that lost its
 * connection leaves a half-open socket behind that nothing closes for up to 10 minutes, and without
 * this its reconnects would be refused until then.
 */
export function socketToReplace(attachments: Attachment[], userId: string, now: number): string | null {
  const open = attachments.filter((attachment) => !attachment.hasLeft);
  const oldestOf = (id: string) =>
    open
      .filter((attachment) => attachment.userId === id)
      .reduce<Attachment | null>((best, attachment) => (best === null || attachment.openedAt < best.openedAt ? attachment : best), null);
  const count = (id: string) => open.filter((attachment) => attachment.userId === id).length;
  if (count(userId) < MAX_SOCKETS_PER_USER) {
    const hog = open.map((attachment) => attachment.userId).find((id) => count(id) > MAX_SOCKETS_PER_USER);
    if (hog !== undefined) return oldestOf(hog)!.socketId;
  }
  const oldest = oldestOf(userId);
  return oldest !== null && now - oldest.openedAt >= MIN_REPLACE_AGE_MS ? oldest.socketId : null;
}

/**
 * A socket past its session hears nothing more. The room still forwards the one message that shows
 * it the session ended, then closes the socket, because that message may be an erase or a clear.
 */
export function isExpired(attachment: Attachment, now: number): boolean {
  return now > attachment.closesAt;
}

/**
 * What a message from `sender` does to one socket in the room. The sender's own sockets, sockets
 * that already left and sockets of another epoch are skipped, and a socket past its session is
 * closed instead of hearing the message.
 */
export function deliveryFor(
  peer: Attachment,
  sender: { userId: string; epochId: string },
  now: number,
): "send" | "expire" | "skip" {
  if (peer.userId === sender.userId || peer.hasLeft) return "skip";
  if (isExpired(peer, now)) return "expire";
  // A sealed frame reaches only a socket that can open it.
  return peer.sealed.epochId === sender.epochId ? "send" : "skip";
}

/**
 * When the room's alarm should next close an expired socket, drop a kept budget that has refilled or
 * drop a record of connections it no longer needs, or null when it has none of them.
 */
export function nextAlarm(attachments: Attachment[], kept: Budget[], connects: Connects[] = []): number | null {
  const times = [
    ...attachments.filter((attachment) => !attachment.hasLeft).map((attachment) => attachment.closesAt + 1),
    ...kept.map(refillsAt),
    ...connects.map(connectsSettleAt),
  ];
  return times.length === 0 ? null : Math.min(...times);
}

/** A presence socket sends `ping` this often. The room answers `pong` and never forwards a ping. */
export const PING = "ping";
export const PONG = "pong";
export const PING_INTERVAL_MS = 4_000;
/** A presence socket silent for longer than this is closed with 4005. Two pings may be lost on the way. */
export const QUIET_MS = 3 * PING_INTERVAL_MS;

/**
 * When a presence socket last showed it is alive: the newest of its open, its last message and
 * `pongAt`, when the runtime last answered its ping. Null for a socket the room does not check.
 */
export function lastSignOfLife(attachment: Attachment, pongAt: number | null): number | null {
  if (attachment.liveness === undefined || attachment.hasLeft) return null;
  return Math.max(attachment.liveness.heardAt, pongAt ?? 0);
}

/**
 * The presence sockets to close because they went quiet, and when to look again, or null when no
 * other socket needs a look. The look comes one ping after a socket could first turn quiet, so a
 * room with presence sockets wakes about every 12 to 16 seconds and closes a quiet socket within 16.
 */
export function livenessCheck(
  signs: { socketId: string; at: number }[],
  now: number,
): { quiet: string[]; nextCheckAt: number | null } {
  const quiet = signs.filter((sign) => now - sign.at > QUIET_MS);
  const alive = signs.filter((sign) => !quiet.includes(sign));
  return {
    quiet: quiet.map((sign) => sign.socketId),
    nextCheckAt: alive.length === 0 ? null : Math.min(...alive.map((sign) => sign.at)) + QUIET_MS + PING_INTERVAL_MS,
  };
}
