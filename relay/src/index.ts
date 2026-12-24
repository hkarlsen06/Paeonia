import { DurableObject } from "cloudflare:workers";
import {
  admitConnect,
  budgetAfterLeaving,
  BYTE_BURST,
  CONNECT_REFILL_MS,
  connectsSettleAt,
  deliveryFor,
  isExpired,
  lastSignOfLife,
  livenessCheck,
  MAX_MESSAGE_BYTES,
  MAX_SOCKETS_PER_ROOM,
  MESSAGE_BURST,
  messageBytes,
  nextAlarm,
  PING,
  PONG,
  refillsAt,
  ROOM_CLOSES,
  SESSION_MS,
  socketToReplace,
  spend,
  userBudget,
  type Attachment,
  type Budget,
  type Connects,
  type LeaveReason,
  type RoomClose,
} from "./room.ts";
import { limiterKey, MAP_PREFIX, proxyMap } from "./map.ts";
import { admitsFrame } from "./sealed.ts";
import { STATUS_PATH, statusResponse } from "./status.ts";
import { roomName, roomNames, signedBeforeRevocation, TICKET_TTL_MS, verifyRevocation, verifyTicket } from "./ticket.ts";

/**
 * Live drawing relay. Each couple gets one room per channel (a Durable Object): the
 * widget canvas room, and one room for each channel in the ticket. The room
 * forwards every message from one socket to the other person's sockets as is,
 * and never stores or reads the drawing. The app owns the message format.
 * Sockets of the same user (the Us tab and the canvas on one phone) never
 * hear from each other. A socket past its 10-minute session hears nothing more: the room
 * closes it before forwarding to it, and an alarm closes it when the room is quiet. A socket whose
 * user sends more than their budget (`spend` in room.ts) is closed with 4003. When a socket leaves, the
 * others hear `{"type":"left","id":<socket id>,"reason":<LeaveReason>}`.
 *
 * The presence room tells the partner at once when the app comes to the front or leaves it, so its
 * sockets must ping (`PING_INTERVAL_MS`). The runtime answers each ping, and the alarm closes a
 * socket that went quiet with 4005.
 *
 * A person's budget lives where hibernation keeps it, because the room's memory does not survive
 * that. Each of their sockets carries it in its attachment, and the newest copy counts
 * (`userBudget`). When their last socket closes before the budget has refilled, the room keeps it in
 * storage under `budget:<user id>`, hands it to their next socket, and the alarm deletes it once it
 * would have refilled.
 *
 * A ticket opens one socket. The room remembers each person's used tickets and how often they
 * connect under `connects:<user id>` (`admitConnect` in room.ts), refuses a ticket it has seen with
 * 401 and a person who connects too often with 429, and the alarm deletes the record once it is no
 * longer needed. So a ticket someone else got hold of is worth nothing once its owner has connected,
 * and one person can make the partner's phone answer `CONNECT_BURST` new sockets in a row and one
 * every three seconds after that, and no more.
 *
 * When a relationship ends, Convex posts to `/revoke`. Every room of the couple then closes its
 * sockets with 4004 and refuses the tickets Convex may have signed before (`signedBeforeRevocation`),
 * so neither partner can keep a live connection to the other. A revocation that names a channel
 * reaches that room only, as when a partner turns "Show when I'm here" on or off.
 *
 * Every ticket names an epoch. Its socket may send only frames sealed by its user for its couple,
 * epoch and room (`admitsFrame` in sealed.ts), and a room closes one that sends anything else with
 * 4006. Sockets of different epochs never hear each other, so no frame of a rotated epoch reaches
 * the new one. Convex revokes every room of the couple when its keys change
 * (`revoke_rooms` in backend/convex/liveRelay.ts), so the sockets reconnect with tickets of the new
 * epoch.
 *
 * The Worker also answers `/map/...`, the proxy for the Us tab's map (`map.ts`), and `/status`, the
 * minimum build and maintenance notice the app obeys while the backend is down (`status.ts`).
 */
interface Env {
  ROOMS: DurableObjectNamespace<CanvasRoom>;
  RELAY_TICKET_SECRET: string;
  MAP_LIMITER: RateLimit;
  /** JSON text set with `scripts/app-status`. A secret, so a deploy does not reset it. */
  APP_STATUS?: string;
}

export default {
  async fetch(request: Request, env: Env, ctx: ExecutionContext): Promise<Response> {
    const url = new URL(request.url);
    if (url.pathname.startsWith(`${MAP_PREFIX}/`)) {
      return proxyMap(request, {
        fetch: (upstream, init) => fetch(upstream, init),
        cache: caches.default,
        waitUntil: (promise) => ctx.waitUntil(promise),
        // Counted per address, or per /64 for IPv6, at Cloudflare's edge. The address is used for the count only.
        allow: async () => (await env.MAP_LIMITER.limit({ key: limiterKey(request.headers.get("CF-Connecting-IP")) })).success,
      });
    }
    if (url.pathname === STATUS_PATH) return statusResponse(request, env.APP_STATUS);
    if (url.pathname === "/revoke") {
      if (request.method !== "POST") return new Response("Method not allowed", { status: 405 });
      const token = request.headers.get("Authorization")?.match(/^Bearer (.+)$/)?.[1] ?? "";
      const revocation = await verifyRevocation(token, env.RELAY_TICKET_SECRET, Date.now());
      if (!revocation) return new Response("Unauthorized", { status: 401 });
      const names = revocation.channel === undefined ? roomNames(revocation.coupleId) : [roomName(revocation)];
      const rooms = names.map((name) => env.ROOMS.jurisdiction("eu").getByName(name));
      await Promise.all(rooms.map((room) => room.revoke(revocation.revokedAt)));
      return new Response(null, { status: 204 });
    }
    if (url.pathname !== "/canvas") return new Response("Not found", { status: 404 });
    if (request.headers.get("Upgrade") !== "websocket") return new Response("Expected WebSocket", { status: 426 });
    const bearer = request.headers.get("Authorization")?.match(/^Bearer (.+)$/)?.[1] ?? "";
    const ticket = await verifyTicket(bearer, env.RELAY_TICKET_SECRET, Date.now());
    if (!ticket) return new Response("Unauthorized", { status: 401 });
    // The room trusts this header because only this Worker can reach the room.
    const headers = new Headers(request.headers);
    headers.set("X-Paeonia-User", ticket.userId);
    headers.set("X-Paeonia-Ticket-Expires", String(ticket.expiresAt));
    headers.set("X-Paeonia-Channel", ticket.channel ?? "");
    headers.set("X-Paeonia-Couple", ticket.coupleId);
    headers.set("X-Paeonia-Epoch", ticket.epochId);
    headers.set("X-Paeonia-Ticket-Id", ticket.id);
    // Rooms run in the EU only, so what the partners draw and say never leaves it on the way.
    return env.ROOMS.jurisdiction("eu").getByName(roomName(ticket)).fetch(new Request(request, { headers }));
  },
};

export class CanvasRoom extends DurableObject<Env> {
  /** In-memory mirror of socket attachments while the DO stays awake, avoiding repeated deserialization. */
  private readonly attachments = new WeakMap<WebSocket, Attachment>();
  /** Tracks messages since last hibernation-attachment flush per socket. */
  private readonly persistState = new WeakMap<WebSocket, { count: number; heardAt: number }>();
  private revocationLoaded = false;
  private cachedRevocation: KeptRevocation | undefined = undefined;

  constructor(ctx: DurableObjectState, env: Env) {
    super(ctx, env);
    // Every room answers: presence sockets ping as a sign of life (`checkLiveness`), and a call's sockets to time
    // their round trip.
    ctx.setWebSocketAutoResponse(new WebSocketRequestResponsePair(PING, PONG));
  }

  private getAttachment(socket: WebSocket): Attachment {
    let attachment = this.attachments.get(socket);
    if (!attachment) {
      attachment = socket.deserializeAttachment() as Attachment;
      this.attachments.set(socket, attachment);
    }
    return attachment;
  }

  private setAttachment(socket: WebSocket, attachment: Attachment, persist = true): void {
    this.attachments.set(socket, attachment);
    if (persist) {
      socket.serializeAttachment(attachment);
      this.persistState.set(socket, { count: 0, heardAt: attachment.liveness?.heardAt ?? 0 });
    }
  }

  private async getRevocation(): Promise<KeptRevocation | undefined> {
    if (!this.revocationLoaded) {
      this.cachedRevocation = await this.ctx.storage.get<KeptRevocation>(REVOCATION_KEY);
      this.revocationLoaded = true;
    }
    return this.cachedRevocation;
  }

  async fetch(request: Request): Promise<Response> {
    const userId = request.headers.get("X-Paeonia-User") ?? "";
    const ticketExpiresAt = Number(request.headers.get("X-Paeonia-Ticket-Expires"));
    const channel = request.headers.get("X-Paeonia-Channel") || undefined;
    const checksLiveness = channel === "presence";
    const epochId = request.headers.get("X-Paeonia-Epoch");
    const ticketId = request.headers.get("X-Paeonia-Ticket-Id");
    if (!epochId || !ticketId) return new Response("Unauthorized", { status: 401 });
    const coupleId = request.headers.get("X-Paeonia-Couple") ?? "";
    const key = budgetKey(userId);
    const connectsAt = connectsKey(userId);
    let revocation: KeptRevocation | undefined;
    let prefetchedKept: Budget | undefined;
    let usedPrefetchedKept = false;
    let keptConnects: Connects | undefined;

    if (!this.revocationLoaded) {
      // Cold DO wake: batch revocation, kept budget and connections in one storage read.
      const batch = await this.ctx.storage.get<KeptRevocation | Budget | Connects>([REVOCATION_KEY, key, connectsAt]);
      revocation = batch.get(REVOCATION_KEY) as KeptRevocation | undefined;
      this.cachedRevocation = revocation;
      this.revocationLoaded = true;
      prefetchedKept = batch.get(key) as Budget | undefined;
      usedPrefetchedKept = true;
      keptConnects = batch.get(connectsAt) as Connects | undefined;
    } else {
      revocation = this.cachedRevocation;
      keptConnects = await this.ctx.storage.get<Connects>(connectsAt);
    }
    if (signedBeforeRevocation(ticketExpiresAt, revocation?.at)) {
      return new Response("Access revoked", { status: 403 });
    }

    const now = Date.now();
    // The record is read here and written once the socket is accepted. Only storage is awaited in
    // between, and the room takes no other request while it waits for storage, so two requests
    // with one ticket cannot both pass.
    const connects = admitConnect(keptConnects, ticketId, ticketExpiresAt, now);
    if (connects === "reused") return new Response("Ticket already used", { status: 401 });
    if (connects === "too_many") {
      return new Response("Too many connections", { status: 429, headers: { "Retry-After": String(CONNECT_REFILL_MS / 1000) } });
    }
    const closedAnyBefore = this.expireSockets(now);
    const nextLivenessCheck = this.checkLiveness(now);
    let sockets = this.ctx.getWebSockets().filter((socket) => !this.getAttachment(socket).hasLeft);
    let replacedAny = false;
    if (sockets.length >= MAX_SOCKETS_PER_ROOM) {
      // A phone that dropped its connection may have left a half-open socket in the room.
      const replace = socketToReplace(sockets.map((socket) => this.getAttachment(socket)), userId, now);
      const stale = sockets.find((socket) => this.getAttachment(socket).socketId === replace);
      if (!stale) return new Response("Room is full", { status: 429 });
      this.close(stale, "replaced");
      sockets = sockets.filter((socket) => socket !== stale);
      replacedAny = true;
    }
    const peers = sockets.filter((socket) => {
      const peer = this.getAttachment(socket);
      return peer.userId !== userId && peer.sealed.epochId === epochId;
    });
    // If a socket just closed above, it may have written a newer budget to storage; otherwise reuse prefetched value.
    const kept =
      usedPrefetchedKept && !closedAnyBefore && !replacedAny
        ? prefetchedKept
        : await this.ctx.storage.get<Budget>(key);
    const allSockets = this.ctx.getWebSockets();
    const budget = userBudget(allSockets.map((socket) => this.getAttachment(socket)), userId, kept, now);
    const [client, server] = Object.values(new WebSocketPair());
    this.ctx.acceptWebSocket(server);
    const socketId = crypto.randomUUID();
    const newAttachment: Attachment = {
      userId,
      socketId,
      openedAt: now,
      closesAt: now + SESSION_MS,
      budget,
      ticketExpiresAt,
      ...(checksLiveness && { liveness: { heardAt: now } }),
      sealed: { coupleId, epochId, ...(channel !== undefined && { channel }) },
    };
    this.setAttachment(server, newAttachment, true);
    server.send(JSON.stringify({ type: "welcome", id: socketId, peers: peers.length }));
    this.broadcast(server, JSON.stringify({ type: "joined", id: socketId }));

    const allAttachments = [...allSockets.map((socket) => this.getAttachment(socket)), newAttachment];
    const nextPresenceCheck = checksLiveness
      ? earliest(nextLivenessCheck, now + 16_000)
      : nextLivenessCheck;
    const alarmAt = earliest(nextAlarm(allAttachments, [], [connects]), nextPresenceCheck);
    const writes: Promise<unknown>[] = [this.ctx.storage.put(connectsAt, connects), this.scheduleAlarm(alarmAt)];
    if (kept !== undefined) writes.push(this.ctx.storage.delete(key));
    await Promise.all(writes);
    return new Response(null, { status: 101, webSocket: client });
  }

  /**
   * The room was revoked at `at`, by Convex's clock: closes the sockets opened with a ticket signed
   * before then, and refuses such tickets. A couple brought back keeps the sockets it opened since,
   * even when the revocation arrives late.
   */
  async revoke(at: number): Promise<void> {
    const kept = await this.getRevocation();
    const revocation = { at: Math.max(at, kept?.at ?? 0), forgetAt: Date.now() + REVOCATION_KEPT_MS };
    this.cachedRevocation = revocation;
    this.revocationLoaded = true;
    await Promise.all([this.ctx.storage.put(REVOCATION_KEY, revocation), this.scheduleAlarm(revocation.forgetAt)]);
    for (const socket of this.ctx.getWebSockets()) {
      const attachment = this.getAttachment(socket);
      if (!attachment.hasLeft && signedBeforeRevocation(attachment.ticketExpiresAt, revocation.at)) {
        this.close(socket, "revoked");
      }
    }
  }

  /**
   * Closes the sockets whose session ended while nobody sent anything and the presence sockets that
   * went quiet, drops kept budgets that refilled and records of connections the room no longer needs,
   * and forgets a revocation once every ticket signed before it has expired.
   */
  async alarm(): Promise<void> {
    const now = Date.now();
    this.expireSockets(now);
    const nextLivenessCheck = this.checkLiveness(now);
    const [budgetEntries, connectEntries, revocation] = await Promise.all([
      this.ctx.storage.list<Budget>({ prefix: BUDGET_PREFIX }),
      this.ctx.storage.list<Connects>({ prefix: CONNECTS_PREFIX }),
      this.getRevocation(),
    ]);
    const waiting: Budget[] = [];
    const remembered: Connects[] = [];
    const keysToDelete: string[] = [];
    for (const [key, budget] of budgetEntries) {
      if (refillsAt(budget) <= now) keysToDelete.push(key);
      else waiting.push(budget);
    }
    for (const [key, connects] of connectEntries) {
      if (connectsSettleAt(connects) <= now) keysToDelete.push(key);
      else remembered.push(connects);
    }
    let forgetRevocationAt: number | null = null;
    if (revocation !== undefined && revocation.forgetAt <= now) {
      keysToDelete.push(REVOCATION_KEY);
      this.cachedRevocation = undefined;
    } else if (revocation !== undefined) {
      forgetRevocationAt = revocation.forgetAt;
    }
    const alarmAt = earliest(
      nextAlarm(this.ctx.getWebSockets().map((socket) => this.getAttachment(socket)), waiting, remembered),
      forgetRevocationAt,
      nextLivenessCheck,
    );
    await Promise.all([
      keysToDelete.length > 0 ? this.ctx.storage.delete(keysToDelete) : Promise.resolve(),
      this.scheduleAlarm(alarmAt),
    ]);
  }

  async webSocketMessage(ws: WebSocket, message: string | ArrayBuffer): Promise<void> {
    const now = Date.now();
    const attachment = this.getAttachment(ws);
    // A socket the room already closed may still deliver what it had queued. It reaches nobody.
    if (attachment.hasLeft) return;
    const bytes = messageBytes(message);
    const sockets = this.ctx.getWebSockets();
    const current = userBudget(sockets.map((socket) => this.getAttachment(socket)), attachment.userId, undefined, now);
    const budget = spend(current, bytes, now);
    if (budget === null) {
      this.close(ws, "budget");
      return;
    }
    const updated: Attachment = {
      ...attachment,
      budget,
      ...(attachment.liveness && { liveness: { heardAt: now } }),
    };
    const state = this.persistState.get(ws) ?? { count: 0, heardAt: 0 };
    const nextCount = state.count + 1;
    const shouldPersist =
      bytes >= 32_768 ||
      nextCount >= 8 ||
      budget.messages < MESSAGE_BURST * 0.5 ||
      budget.bytes < BYTE_BURST * 0.75 ||
      (attachment.liveness !== undefined && now - state.heardAt >= 2_000);
    if (shouldPersist) {
      this.setAttachment(ws, updated, true);
    } else {
      this.setAttachment(ws, updated, false);
      this.persistState.set(ws, { count: nextCount, heardAt: state.heardAt });
    }
    // The runtime answers a ping before it gets here, unless the answer was not set yet.
    if (message === PING) {
      trySend(ws, PONG);
    } else if (bytes > MAX_MESSAGE_BYTES) {
      // Dropped unread, so the gate's time is bounded by the largest frame the room forwards. The app
      // never seals one this large (`LiveFrameSeal.maxSealedBytes`).
    } else if (!admitsFrame({ userId: attachment.userId, ...attachment.sealed }, message)) {
      // The socket sent something readable, or a frame for another couple, epoch or room.
      this.close(ws, "refused");
      return;
    } else {
      this.broadcast(ws, message, sockets, attachment, now);
    }
    // Forward first: the message may be an erase or a clear, and dropping it
    // would bring the strokes back when the app reconnects.
    if (isExpired(attachment, now)) this.expire(ws);
  }

  async webSocketClose(ws: WebSocket): Promise<void> {
    this.leave(ws, "closed");
  }

  async webSocketError(ws: WebSocket): Promise<void> {
    this.leave(ws, "closed");
  }

  private expireSockets(now: number): boolean {
    let closedAny = false;
    for (const socket of this.ctx.getWebSockets()) {
      const attachment = this.getAttachment(socket);
      if (!attachment.hasLeft && isExpired(attachment, now)) {
        this.expire(socket);
        closedAny = true;
      }
    }
    return closedAny;
  }

  /** Closes the presence sockets that went quiet, and returns when to look again. */
  private checkLiveness(now: number): number | null {
    const sockets = this.ctx.getWebSockets();
    const signs: { socketId: string; at: number }[] = [];
    const byId = new Map<string, WebSocket>();
    for (const socket of sockets) {
      const attachment = this.getAttachment(socket);
      const at = lastSignOfLife(attachment, this.ctx.getWebSocketAutoResponseTimestamp(socket)?.getTime() ?? null);
      if (at !== null) {
        signs.push({ socketId: attachment.socketId, at });
        byId.set(attachment.socketId, socket);
      }
    }
    const { quiet, nextCheckAt } = livenessCheck(signs, now);
    for (const socketId of quiet) {
      const socket = byId.get(socketId);
      if (socket) this.close(socket, "quiet");
    }
    return nextCheckAt;
  }

  private expire(ws: WebSocket): void {
    this.close(ws, "expired");
  }

  private close(ws: WebSocket, reason: RoomClose): void {
    this.leave(ws, reason);
    try {
      ws.close(ROOM_CLOSES[reason].code, ROOM_CLOSES[reason].text);
    } catch {
      // Already closing.
    }
  }

  /** Moves the alarm earlier to `next`, and never later. */
  private async scheduleAlarm(next: number | null): Promise<void> {
    if (next === null) return;
    const current = await this.ctx.storage.getAlarm();
    if (current === null || current > next) await this.ctx.storage.setAlarm(next);
  }

  /** The put starts before the first await, so a connection that reads storage next finds the budget. */
  private async keepBudget(userId: string, budget: Budget): Promise<void> {
    try {
      await this.ctx.storage.put(budgetKey(userId), budget);
      await this.scheduleAlarm(refillsAt(budget));
    } catch (error) {
      console.error("relay budget was not kept", error);
    }
  }

  /**
   * Tells the others once, even when both the error and the close handler run, and passes the
   * user's budget on, so a new socket does not start with a full one.
   */
  private leave(ws: WebSocket, reason: LeaveReason): void {
    const attachment = this.getAttachment(ws);
    if (attachment.hasLeft) return;
    const leftAttachment: Attachment = { ...attachment, hasLeft: true };
    this.setAttachment(ws, leftAttachment, true);
    const sockets = this.ctx.getWebSockets();
    const next = budgetAfterLeaving(sockets.map((socket) => this.getAttachment(socket)), attachment, Date.now());
    if (next !== null && "socketId" in next) {
      const heir = sockets.find((socket) => this.getAttachment(socket).socketId === next.socketId)!;
      this.setAttachment(heir, { ...this.getAttachment(heir), budget: attachment.budget }, true);
    } else if (next !== null) {
      // The handler that closed the socket may return before the alarm is set, and without
      // waitUntil the room could be evicted first and keep the budget until it next wakes.
      this.ctx.waitUntil(this.keepBudget(attachment.userId, next.keep));
    }
    this.broadcast(ws, JSON.stringify({ type: "left", id: attachment.socketId, reason }), sockets, attachment);
  }

  private broadcast(
    sender: WebSocket,
    message: string | ArrayBuffer,
    sockets: WebSocket[] = this.ctx.getWebSockets(),
    from: Attachment = this.getAttachment(sender),
    now: number = Date.now(),
  ): void {
    const origin = { userId: from.userId, epochId: from.sealed.epochId };
    for (const peer of sockets) {
      const delivery = deliveryFor(this.getAttachment(peer), origin, now);
      if (delivery === "expire") {
        this.expire(peer);
      } else if (delivery === "send") {
        trySend(peer, message);
      }
    }
  }
}

const BUDGET_PREFIX = "budget:";
const CONNECTS_PREFIX = "connects:";
/**
 * The couple's last revocation: `at`, when the relationship ended by Convex's clock, and `forgetAt`,
 * when the room drops it by its own. Tickets Convex signed before `at` are refused until then.
 */
type KeptRevocation = { at: number; forgetAt: number };
const REVOCATION_KEY = "revocation";
/**
 * Every ticket signed before a revocation expires within `TICKET_TTL_MS`, and the relay refuses an
 * expired one anyway, so the room forgets the revocation after that, with room for clocks that differ.
 */
const REVOCATION_KEPT_MS = TICKET_TTL_MS + 4 * 60_000;
const budgetKey = (userId: string) => `${BUDGET_PREFIX}${userId}`;
const connectsKey = (userId: string) => `${CONNECTS_PREFIX}${userId}`;

/** The earliest of the times, or null when there is none. */
function earliest(...times: (number | null)[]): number | null {
  const due = times.filter((at) => at !== null);
  return due.length > 0 ? Math.min(...due) : null;
}

function trySend(socket: WebSocket, message: string | ArrayBuffer): void {
  try {
    socket.send(message);
  } catch {
    // The socket is closing. Its close handler tells the others.
  }
}
