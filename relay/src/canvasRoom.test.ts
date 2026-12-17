import assert from "node:assert/strict";
import { randomBytes, randomUUID } from "node:crypto";
import { readFileSync } from "node:fs";
import { register } from "node:module";
import { test } from "node:test";
import { MAX_MESSAGE_BYTES } from "./room.ts";
import { TICKET_TTL_MS } from "./ticket.ts";

/**
 * Drives the room's own `fetch`, `webSocketMessage` and `revoke` with a stand-in for the Workers runtime:
 * the room's storage and sockets, and `cloudflare:workers`. The frames are ones Swift sealed
 * (`swift-frames.json`, from `LiveFrameSeal` and `CallSignalSeal` with synthetic keys), so the wire the
 * phones send is the wire the room admits.
 */
register(
  "data:text/javascript," +
    encodeURIComponent(`export async function resolve(specifier, context, next) {
      if (specifier !== "cloudflare:workers") return next(specifier, context);
      return { shortCircuit: true, url: "data:text/javascript," + encodeURIComponent("export class DurableObject { constructor(ctx, env) { this.ctx = ctx; this.env = env; } }") };
    }`),
);

class FakeSocket {
  sent: (string | ArrayBuffer)[] = [];
  closeCode: number | undefined;
  private attachment: unknown;
  serializeAttachment(value: unknown) {
    this.attachment = structuredClone(value);
  }
  deserializeAttachment() {
    return structuredClone(this.attachment);
  }
  send(message: string | ArrayBuffer) {
    if (this.closeCode !== undefined) throw new Error("closed");
    this.sent.push(message);
  }
  close(code: number) {
    this.closeCode = code;
  }
}

Object.assign(globalThis, {
  WebSocketPair: class {
    0 = new FakeSocket();
    1 = new FakeSocket();
  },
  WebSocketRequestResponsePair: class {},
});
// Node's Response refuses 101, which the room answers an upgrade with.
const NodeResponse = globalThis.Response;
globalThis.Response = class extends NodeResponse {
  constructor(body?: BodyInit | null, init?: ResponseInit & { webSocket?: unknown }) {
    super(body, init?.status === 101 ? { status: 200 } : init);
    if (init?.status === 101) Object.defineProperty(this, "status", { value: 101 });
  }
} as typeof Response;

class FakeStorage {
  private values = new Map<string, unknown>();
  private alarm: number | null = null;
  async get(key: string | string[]) {
    if (!Array.isArray(key)) return structuredClone(this.values.get(key));
    return new Map(key.filter((k) => this.values.has(k)).map((k) => [k, structuredClone(this.values.get(k))]));
  }
  async put(key: string, value: unknown) {
    this.values.set(key, structuredClone(value));
  }
  async delete(key: string | string[]) {
    for (const k of [key].flat()) this.values.delete(k);
  }
  async list({ prefix }: { prefix: string }) {
    return new Map([...this.values].filter(([k]) => k.startsWith(prefix)));
  }
  async getAlarm() {
    return this.alarm;
  }
  async setAlarm(at: number) {
    this.alarm = at;
  }
}

/** The runtime keeps a socket the room closed until its close completes, so this one keeps them all. */
class FakeState {
  storage = new FakeStorage();
  sockets: FakeSocket[] = [];
  setWebSocketAutoResponse() {}
  getWebSocketAutoResponseTimestamp() {
    return null;
  }
  acceptWebSocket(socket: FakeSocket) {
    this.sockets.push(socket);
  }
  getWebSockets() {
    return this.sockets;
  }
  waitUntil() {}
}

const { CanvasRoom } = await import("./index.ts");
const swift = JSON.parse(readFileSync(new URL("./swift-frames.json", import.meta.url), "utf8")) as Record<string, string>;

type Ticket = { user: string; epoch: string; channel?: string; expiresAt?: number };

function makeRoom() {
  const state = new FakeState();
  const room = new CanvasRoom(state as unknown as DurableObjectState, {} as never);
  async function connect(ticket: Ticket) {
    const headers = new Headers({
      "X-Paeonia-User": ticket.user,
      "X-Paeonia-Ticket-Expires": String(ticket.expiresAt ?? Date.now() + TICKET_TTL_MS),
      "X-Paeonia-Channel": ticket.channel ?? "",
      "X-Paeonia-Couple": swift.couple,
      "X-Paeonia-Epoch": ticket.epoch,
    });
    const response = await room.fetch(new Request("https://relay.test/canvas", { headers }));
    assert.equal(response.status, 101);
    const socket = state.sockets.at(-1)!;
    const welcome = JSON.parse(socket.sent.shift() as string);
    return { socket: socket as unknown as WebSocket & FakeSocket, welcome };
  }
  /** What `socket` heard after its welcome, without the room's `joined` news. */
  const heard = (socket: FakeSocket) => socket.sent.filter((m) => typeof m !== "string" || !m.startsWith('{"type":"joined"'));
  return { room, state, connect, heard };
}

const epoch = () => swift.epoch.toLowerCase();
const b64 = (bytes: number) => randomBytes(bytes).toString("base64");
/** A frame with the shape `LiveFrameSeal` writes, for sizes no fixture holds. */
function shapedFrame(body: string, overrides: { epoch?: string } = {}) {
  return ["p1", "s", swift.user.toLowerCase(), swift.couple.toLowerCase(), overrides.epoch ?? epoch(), randomUUID(), randomUUID(),
    "live_frame", "canvas", `${randomUUID()}:1`, b64(60), b64(60), body, b64(64)].join(".");
}

test("a frame Swift sealed reaches the partner's sockets of the same epoch, and nobody else", async () => {
  const { room, connect, heard } = makeRoom();
  const alice = await connect({ user: swift.user, epoch: swift.epoch });
  const older = await connect({ user: swift.partner, epoch: randomUUID() });
  const bob = await connect({ user: swift.partner, epoch: swift.epoch });
  // The partner's socket of another epoch is neither counted nor heard.
  assert.equal(bob.welcome.peers, 1);
  for (const frame of [swift.canvas, swift.canvasOps]) await room.webSocketMessage(alice.socket, frame);
  assert.deepEqual(heard(bob.socket), [swift.canvas, swift.canvasOps]);
  assert.deepEqual(heard(older.socket), []);
  assert.deepEqual(heard(alice.socket), []);
  assert.equal(alice.socket.closeCode, undefined);
});

test("a socket that names no epoch is refused before it joins", async () => {
  const { room, state } = makeRoom();
  const headers = new Headers({
    "X-Paeonia-User": swift.user, "X-Paeonia-Ticket-Expires": String(Date.now() + TICKET_TTL_MS),
    "X-Paeonia-Channel": "", "X-Paeonia-Couple": swift.couple, "X-Paeonia-Epoch": "",
  });
  assert.equal((await room.fetch(new Request("https://relay.test/canvas", { headers }))).status, 401);
  assert.equal(state.sockets.length, 0);
});

test("a call frame Swift sealed passes in its call's room as it is", async () => {
  const { room, connect, heard } = makeRoom();
  const alice = await connect({ user: swift.user, epoch: swift.epoch, channel: "call" });
  const bob = await connect({ user: swift.partner, epoch: swift.epoch, channel: "call" });
  await room.webSocketMessage(alice.socket, swift.callFrame);
  assert.deepEqual(heard(bob.socket), [swift.callFrame]);
  // A canvas frame is readable as nothing in the call's room, so it closes the socket.
  await room.webSocketMessage(alice.socket, swift.canvas);
  assert.equal(alice.socket.closeCode, 4006);
});

test("plaintext, another room's frame or a rotated epoch's frame closes the socket with 4006, and the partner hears only that it left", async () => {
  const refused = [
    JSON.stringify({ type: "live", id: "s1", points: [[1, 2, 0, 0, 0]] }),
    swift.game,
    swift.presence,
    shapedFrame(b64(120), { epoch: randomUUID() }),
    new TextEncoder().encode(swift.canvas).buffer as ArrayBuffer,
  ];
  for (const message of refused) {
    const { room, connect, heard } = makeRoom();
    const alice = await connect({ user: swift.user, epoch: swift.epoch });
    const bob = await connect({ user: swift.partner, epoch: swift.epoch });
    await room.webSocketMessage(alice.socket, message);
    assert.equal(alice.socket.closeCode, 4006);
    const left = heard(bob.socket).map((m) => JSON.parse(m as string));
    assert.deepEqual(left, [{ type: "left", id: alice.welcome.id, reason: "refused" }]);
    // What the socket had queued reaches nobody.
    await room.webSocketMessage(alice.socket, swift.canvas);
    assert.equal(heard(bob.socket).length, 1);
  }
});

test("a whole canvas passes, and a frame over the limit is dropped unread without closing the socket", async () => {
  const { room, connect, heard } = makeRoom();
  const alice = await connect({ user: swift.user, epoch: swift.epoch });
  const bob = await connect({ user: swift.partner, epoch: swift.epoch });
  const header = shapedFrame("").length;
  const largest = shapedFrame(b64(((MAX_MESSAGE_BYTES - header) / 4 | 0) * 3));
  assert.ok(largest.length <= MAX_MESSAGE_BYTES && largest.length > MAX_MESSAGE_BYTES - 8);
  await room.webSocketMessage(alice.socket, largest);
  assert.equal(heard(bob.socket).length, 1);
  // Malformed, so the gate would refuse it if it read it: the socket stays open, which shows the size came first.
  // The old gate's pattern overflowed the stack on a frame this large.
  const tooLarge = shapedFrame(`!${b64(6 * 1_048_576)}`);
  await room.webSocketMessage(alice.socket, tooLarge);
  assert.equal(alice.socket.closeCode, undefined);
  assert.equal(heard(bob.socket).length, 1);
});

test("after a revocation the couple's sockets close with 4004, hear nothing more, and their tickets are refused", async () => {
  const { room, connect, heard, state } = makeRoom();
  const expiresAt = Date.now() + TICKET_TTL_MS;
  const alice = await connect({ user: swift.user, epoch: swift.epoch, expiresAt });
  const bob = await connect({ user: swift.partner, epoch: swift.epoch, expiresAt });
  await room.revoke(Date.now());
  assert.equal(alice.socket.closeCode, 4004);
  assert.equal(bob.socket.closeCode, 4004);
  const before = state.sockets.map((socket) => socket.sent.length);
  await room.webSocketMessage(alice.socket, swift.canvas);
  assert.deepEqual(state.sockets.map((socket) => socket.sent.length), before);
  assert.deepEqual(heard(bob.socket).filter((m) => !(m as string).includes('"left"')), []);
  const headers = new Headers({
    "X-Paeonia-User": swift.user, "X-Paeonia-Ticket-Expires": String(expiresAt), "X-Paeonia-Channel": "",
    "X-Paeonia-Couple": swift.couple, "X-Paeonia-Epoch": swift.epoch,
  });
  assert.equal((await room.fetch(new Request("https://relay.test/canvas", { headers }))).status, 403);
});
