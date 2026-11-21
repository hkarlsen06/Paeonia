import { DurableObject } from "cloudflare:workers";
import {
  budgetAfterLeaving,
  deliveryFor,
  isExpired,
  MAX_MESSAGE_BYTES,
  MAX_SOCKETS_PER_ROOM,
  messageBytes,
  nextAlarm,
  refillsAt,
  SESSION_MS,
  socketToReplace,
  spend,
  userBudget,
  type Attachment,
  type Budget,
} from "./room.ts";
import { limiterKey, MAP_PREFIX, proxyMap } from "./map.ts";
import { roomName, verifyTicket } from "./ticket.ts";

/**
 * Live drawing relay. Each couple gets one room per channel (a Durable Object): the
 * widget canvas room, and one room for each game channel in the ticket. The room
 * forwards every message from one socket to the other person's sockets as is,
 * and never stores or reads the drawing. The app owns the message format.
 * Sockets of the same user (the Us tab and the canvas on one phone) never
 * hear from each other. A socket past its 10-minute session hears nothing more: the room
 * closes it before forwarding to it, and an alarm closes it when the room is quiet. A socket whose
 * user sends more than their budget (`spend` in room.ts) is closed with 4003.
 *
 * A person's budget lives where hibernation keeps it, because the room's memory does not survive
 * that. Each of their sockets carries it in its attachment, and the newest copy counts
 * (`userBudget`). When their last socket closes before the budget has refilled, the room keeps it in
 * storage under `budget:<user id>`, hands it to their next socket, and the alarm deletes it once it
 * would have refilled.
 *
 * The Worker also answers `/map/...`, the proxy for the Us tab's map (`map.ts`).
 */
interface Env {
  ROOMS: DurableObjectNamespace<CanvasRoom>;
  RELAY_TICKET_SECRET: string;
  MAP_LIMITER: RateLimit;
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
    if (url.pathname !== "/canvas") return new Response("Not found", { status: 404 });
    if (request.headers.get("Upgrade") !== "websocket") return new Response("Expected WebSocket", { status: 426 });
    const bearer = request.headers.get("Authorization")?.match(/^Bearer (.+)$/)?.[1] ?? "";
    const ticket = await verifyTicket(bearer, env.RELAY_TICKET_SECRET, Date.now());
    if (!ticket) return new Response("Unauthorized", { status: 401 });
    // The room trusts this header because only this Worker can reach the room.
    const headers = new Headers(request.headers);
    headers.set("X-Paeonia-User", ticket.userId);
    // Rooms run in the EU only, so what the partners draw and say never leaves it on the way.
    return env.ROOMS.jurisdiction("eu").getByName(roomName(ticket)).fetch(new Request(request, { headers }));
  },
};

export class CanvasRoom extends DurableObject<Env> {
  async fetch(request: Request): Promise<Response> {
    const userId = request.headers.get("X-Paeonia-User") ?? "";
    this.expireSockets(Date.now());
    const now = Date.now();
    let sockets = this.ctx.getWebSockets().filter((socket) => !attachmentOf(socket).hasLeft);
    if (sockets.length >= MAX_SOCKETS_PER_ROOM) {
      // A phone that dropped its connection may have left a half-open socket in the room.
      const replace = socketToReplace(sockets.map(attachmentOf), userId, now);
      const stale = sockets.find((socket) => attachmentOf(socket).socketId === replace);
      if (!stale) return new Response("Room is full", { status: 429 });
      this.close(stale, 4002, "replaced by a newer connection");
      sockets = sockets.filter((socket) => socket !== stale);
    }
    const peers = sockets.filter((socket) => attachmentOf(socket).userId !== userId);
    // A socket that just closed may have handed its budget to storage, so this reads after the closes.
    const kept = await this.ctx.storage.get<Budget>(budgetKey(userId));
    const budget = userBudget(this.ctx.getWebSockets().map(attachmentOf), userId, kept, now);
    if (kept !== undefined) await this.ctx.storage.delete(budgetKey(userId));
    const [client, server] = Object.values(new WebSocketPair());
    this.ctx.acceptWebSocket(server);
    const socketId = crypto.randomUUID();
    server.serializeAttachment({
      userId,
      socketId,
      openedAt: now,
      closesAt: now + SESSION_MS,
      budget,
    } satisfies Attachment);
    server.send(JSON.stringify({ type: "welcome", id: socketId, peers: peers.length }));
    this.broadcast(server, JSON.stringify({ type: "joined", id: socketId }));
    await this.scheduleAlarm(nextAlarm(this.ctx.getWebSockets().map(attachmentOf), []));
    return new Response(null, { status: 101, webSocket: client });
  }

  /** Closes the sockets whose session ended while nobody sent anything, and drops kept budgets that refilled. */
  async alarm(): Promise<void> {
    const now = Date.now();
    this.expireSockets(now);
    const waiting: Budget[] = [];
    for (const [key, budget] of await this.ctx.storage.list<Budget>({ prefix: BUDGET_PREFIX })) {
      if (refillsAt(budget) <= now) await this.ctx.storage.delete(key);
      else waiting.push(budget);
    }
    await this.scheduleAlarm(nextAlarm(this.ctx.getWebSockets().map(attachmentOf), waiting));
  }

  async webSocketMessage(ws: WebSocket, message: string | ArrayBuffer): Promise<void> {
    const now = Date.now();
    const attachment = attachmentOf(ws);
    const bytes = messageBytes(message);
    const current = userBudget(this.ctx.getWebSockets().map(attachmentOf), attachment.userId, undefined, now);
    const budget = spend(current, bytes, now);
    if (budget === null) {
      this.close(ws, 4003, "too many messages");
      return;
    }
    ws.serializeAttachment({ ...attachment, budget } satisfies Attachment);
    if (bytes <= MAX_MESSAGE_BYTES) this.broadcast(ws, message);
    // Forward first: the message may be an erase or a clear, and dropping it
    // would bring the strokes back when the app reconnects.
    if (isExpired(attachment, now)) this.expire(ws);
  }

  async webSocketClose(ws: WebSocket): Promise<void> {
    this.leave(ws);
  }

  async webSocketError(ws: WebSocket): Promise<void> {
    this.leave(ws);
  }

  private expireSockets(now: number): void {
    for (const socket of this.ctx.getWebSockets()) {
      const attachment = attachmentOf(socket);
      if (!attachment.hasLeft && isExpired(attachment, now)) this.expire(socket);
    }
  }

  private expire(ws: WebSocket): void {
    this.close(ws, 4001, "session expired");
  }

  private close(ws: WebSocket, code: number, reason: string): void {
    this.leave(ws);
    try {
      ws.close(code, reason);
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
  private leave(ws: WebSocket): void {
    const attachment = attachmentOf(ws);
    if (attachment.hasLeft) return;
    ws.serializeAttachment({ ...attachment, hasLeft: true } satisfies Attachment);
    const sockets = this.ctx.getWebSockets();
    const next = budgetAfterLeaving(sockets.map(attachmentOf), attachment, Date.now());
    if (next !== null && "socketId" in next) {
      const heir = sockets.find((socket) => attachmentOf(socket).socketId === next.socketId)!;
      heir.serializeAttachment({ ...attachmentOf(heir), budget: attachment.budget } satisfies Attachment);
    } else if (next !== null) {
      // The handler that closed the socket may return before the alarm is set, and without
      // waitUntil the room could be evicted first and keep the budget until it next wakes.
      this.ctx.waitUntil(this.keepBudget(attachment.userId, next.keep));
    }
    this.broadcast(ws, JSON.stringify({ type: "left", id: attachment.socketId }));
  }

  private broadcast(sender: WebSocket, message: string | ArrayBuffer): void {
    const { userId } = attachmentOf(sender);
    const now = Date.now();
    for (const peer of this.ctx.getWebSockets()) {
      const delivery = deliveryFor(attachmentOf(peer), userId, now);
      if (delivery === "expire") {
        this.expire(peer);
      } else if (delivery === "send") {
        try {
          peer.send(message);
        } catch {
          // The peer is closing. Its close handler tells the others.
        }
      }
    }
  }
}

const BUDGET_PREFIX = "budget:";
const budgetKey = (userId: string) => `${BUDGET_PREFIX}${userId}`;

function attachmentOf(socket: WebSocket): Attachment {
  return socket.deserializeAttachment() as Attachment;
}
