import assert from "node:assert/strict";
import { randomBytes, randomUUID } from "node:crypto";
import { test } from "node:test";
import { admitsFrame, type SealedSocket } from "./sealed.ts";

const alice = randomUUID();
const bob = randomUUID();
const couple = randomUUID();
const epoch = randomUUID();
const device = randomUUID();
const archive = randomUUID();
const session = randomUUID();
const b64 = (bytes: number) => randomBytes(bytes).toString("base64");

/** A frame with the shape `PaeoniaEncryption.sealEphemeral` produces. The relay checks the shape, the phones the signature. */
function frame(overrides: Partial<Record<"audience" | "author" | "couple" | "epoch" | "kind" | "object" | "revision" | "owner" | "shared" | "body" | "signature", string>> = {}) {
  const f = {
    audience: "s", author: alice, couple, epoch, kind: "live_frame", object: "canvas", revision: `${session}:1`,
    owner: b64(60), shared: b64(60), body: b64(28 + 120), signature: b64(64), ...overrides,
  };
  return ["p1", f.audience, f.author, f.couple, f.epoch, device, archive, f.kind, f.object, f.revision, f.owner, f.shared, f.body, f.signature].join(".");
}

const room = (channel?: string): SealedSocket => ({ userId: alice, coupleId: couple, epochId: epoch, channel });
/** The JSON `CallSealedEnvelope` that Swift's `JSONEncoder` writes: an uppercase call id and escaped slashes. */
const callFrame = (callId: string, sealed: string, extra: Record<string, unknown> = {}) =>
  JSON.stringify({ call: { call_id: callId.toUpperCase(), sealed, ...extra } }).replace(/\//g, "\\/");

test("a frame sealed by the socket's user for its couple, epoch and room passes", () => {
  assert.equal(admitsFrame(room(), frame()), true);
  assert.equal(admitsFrame(room("draw_and_guess"), frame({ object: "draw_and_guess" })), true);
  assert.equal(admitsFrame(room("presence"), frame({ object: "presence", revision: `${session}:9007199254740991` })), true);
  // Uppercase ids from Convex still match the lowercase header.
  assert.equal(admitsFrame({ ...room(), userId: alice.toUpperCase(), coupleId: couple.toUpperCase() }, frame()), true);
});

test("plaintext from an encrypted account never passes", () => {
  const plaintext = [
    JSON.stringify({ type: "live", id: "s1", points: [[1, 2, 0, 0, 0]] }),
    JSON.stringify({ game: "draw_and_guess", message: { word: "secret" } }),
    JSON.stringify({ presence: { from: "x", here: true, place: { chat: "y" } } }),
    JSON.stringify({ type: "hello", role: "drawing" }),
    "",
    "p1",
  ];
  for (const message of plaintext) assert.equal(admitsFrame(room(), message), false, message);
  assert.equal(admitsFrame(room(), new TextEncoder().encode(frame()).buffer as ArrayBuffer), false);
  // Plaintext dressed in the header with readable text where the ciphertext goes.
  assert.equal(admitsFrame(room(), frame({ body: '{"type":"live","points":[[1,2]]}' })), false);
  assert.equal(admitsFrame(room(), frame({ body: "" })), false);
  assert.equal(admitsFrame(room(), frame({ body: b64(27) })), false);
});

test("a frame for another author, couple, epoch, audience or room is refused", () => {
  assert.equal(admitsFrame(room(), frame({ author: bob })), false);
  assert.equal(admitsFrame(room(), frame({ couple: randomUUID() })), false);
  // A frame sealed before a rotation does not pass on a ticket of the new epoch.
  assert.equal(admitsFrame(room(), frame({ epoch: randomUUID() })), false);
  assert.equal(admitsFrame(room(), frame({ audience: "p", couple: "-", epoch: "-", shared: "-" })), false);
  assert.equal(admitsFrame(room(), frame({ audience: "g" })), false);
  // A game frame replayed into the canvas room or another game's room.
  assert.equal(admitsFrame(room(), frame({ object: "draw_and_guess" })), false);
  assert.equal(admitsFrame(room("mind_meld"), frame({ object: "draw_and_guess" })), false);
  assert.equal(admitsFrame(room("presence"), frame()), false);
  // A durable content kind is not a live frame.
  assert.equal(admitsFrame(room(), frame({ kind: "story_caption" })), false);
});

test("a malformed frame is refused", () => {
  for (const revision of [session, `${session}:0`, `${session}:-1`, `${session}:01`, `x:1`, `${session.toUpperCase()}:1`, `${session}:1:2`]) {
    assert.equal(admitsFrame(room(), frame({ revision })), false, revision);
  }
  assert.equal(admitsFrame(room(), frame({ owner: b64(59) })), false);
  assert.equal(admitsFrame(room(), frame({ shared: b64(61) })), false);
  assert.equal(admitsFrame(room(), frame({ signature: b64(63) })), false);
  assert.equal(admitsFrame(room(), `${frame()}.extra`), false);
  assert.equal(admitsFrame(room(), frame().split(".").slice(0, 13).join(".")), false);
});

test("a call frame passes once, sealed for its call, and is never sealed again", () => {
  const callId = randomUUID();
  const sealed = frame({ kind: "call_signal", object: callId });
  assert.equal(admitsFrame(room("call"), callFrame(callId, sealed)), true);
  // The plaintext signal of an old build.
  assert.equal(admitsFrame(room("call"), JSON.stringify({ call: { call_id: callId, signal: { offer: "v=0" } } })), false);
  // Another call's sealed signal under this call's id, or a live frame in the call room.
  assert.equal(admitsFrame(room("call"), callFrame(randomUUID(), sealed)), false);
  assert.equal(admitsFrame(room("call"), callFrame(callId, frame({ object: callId }))), false);
  assert.equal(admitsFrame(room("call"), frame({ object: "call" })), false);
  // Readable fields beside the sealed text.
  assert.equal(admitsFrame(room("call"), callFrame(callId, sealed, { sdp: "v=0" })), false);
  assert.equal(admitsFrame(room("call"), JSON.stringify({ call: { call_id: callId, sealed }, note: "x" })), false);
  assert.equal(admitsFrame(room("call"), callFrame("not-a-uuid", sealed)), false);
  // A call frame does not pass in a game room.
  assert.equal(admitsFrame(room("draw_and_guess"), callFrame(callId, sealed)), false);
});

test("a call frame is the text Swift's encoder writes and nothing a JSON parser would also take", () => {
  const callId = randomUUID().toUpperCase();
  const sealed = frame({ kind: "call_signal", object: callId.toLowerCase() });
  const written = sealed.replace(/\//g, "\\/");
  // The encoder writes the two keys in either order, and a slash with or without its backslash.
  assert.equal(admitsFrame(room("call"), `{"call":{"call_id":"${callId}","sealed":"${written}"}}`), true);
  assert.equal(admitsFrame(room("call"), `{"call":{"sealed":"${written}","call_id":"${callId}"}}`), true);
  assert.equal(admitsFrame(room("call"), `{"call":{"sealed":"${sealed}","call_id":"${callId}"}}`), true);
  const readableId = "the door code is 4471 see you at ten";
  assert.equal(readableId.length, callId.length);
  const refused = [
    // A key written twice: a parser keeps the last and the relay would forward the readable first.
    `{"call":{"sealed":"v=0 o=- 46117 IN IP4 203.0.113.7","call_id":"${callId}","sealed":"${written}"}}`,
    `{"call":{"call_id":"${callId}","sealed":"v=0","sealed":"${written}"}}`,
    `{"call":{"call_id":"readable","call_id":"${callId}","sealed":"${written}"}}`,
    `{"call":"v=0","call":{"call_id":"${callId}","sealed":"${written}"}}`,
    // Whitespace, which can spell anything in spaces, tabs and line ends.
    `{"call":{"call_id":"${callId}", "sealed":"${written}"}}`,
    `{"call":{"call_id":"${callId}","sealed":"${written}"}} `,
    ` {"call":{"call_id":"${callId}","sealed":"${written}"}}`,
    `{"call":{"call_id":"${callId}","sealed":"${written}"} }`,
    // Another escape for the same text.
    `{"call":{"call_id":"${callId}","sealed":"${sealed.replace(/\//g, "\\u002f")}"}}`,
    `{"call":{"call_id":"${callId}","sealed":"${sealed.replace("p1", "\\u00701")}"}}`,
    `{"call":{"call_id":"${callId}","sealed":"${written}\\\\"}}`,
    // A call id of 36 readable characters, which the sealed text names too.
    `{"call":{"call_id":"${readableId}","sealed":"${frame({ kind: "call_signal", object: readableId }).replace(/\//g, "\\/")}"}}`,
    // Cut short.
    `{"call":{"call_id":"${callId}","sealed":"`,
    `{"call":{"sealed":"","call_id":"${callId}"}}`,
    `{"call":{}}`,
  ];
  for (const message of refused) assert.equal(admitsFrame(room("call"), message), false, message.slice(0, 80));
});

test("the body is padded standard base64 and nothing else, wherever another character sits", () => {
  // The pattern the gate used before it scanned instead, kept as the definition.
  const definition = /^(?:[A-Za-z0-9+/]{4})*(?:[A-Za-z0-9+/]{2}==|[A-Za-z0-9+/]{3}=)?$/;
  const valid = b64(28 + 90);
  const characters = [...Array(128).keys()].map((code) => String.fromCharCode(code)).concat(["é", " ", "😀"]);
  for (const character of characters) {
    for (const at of [0, 1, 57, valid.length - 3, valid.length - 1]) {
      const body = valid.slice(0, at) + character + valid.slice(at + 1);
      const expected = body.length >= 40 && definition.test(body);
      assert.equal(admitsFrame(room(), frame({ body })), expected, JSON.stringify({ character, at }));
    }
  }
  for (const body of [b64(28), b64(29), b64(30), `${b64(30).slice(0, -2)}A=`, `${b64(30).slice(0, -2)}=A`, `${b64(30)}=`, `${b64(30)}==`]) {
    assert.equal(admitsFrame(room(), frame({ body })), body.length >= 40 && definition.test(body), body.slice(-4));
  }
});

test("a frame larger than the relay forwards is read without overflowing the stack", () => {
  // The room drops one this large unread. The gate still answers, where the pattern it used before threw.
  assert.equal(admitsFrame(room(), frame({ body: b64(6 * 1_048_576) })), true);
  assert.equal(admitsFrame(room(), frame({ body: `${b64(6 * 1_048_576)}!` })), false);
});
