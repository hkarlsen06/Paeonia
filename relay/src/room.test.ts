import assert from "node:assert/strict";
import { test } from "node:test";
import {
  admitConnect,
  budgetAfterLeaving,
  BYTE_BURST,
  BYTES_PER_SECOND,
  CONNECT_BURST,
  CONNECT_REFILL_MS,
  connectsSettleAt,
  deliveryFor,
  fullBudget,
  isExpired,
  lastSignOfLife,
  livenessCheck,
  MAX_MESSAGE_BYTES,
  MESSAGE_BURST,
  MESSAGES_PER_SECOND,
  messageBytes,
  MIN_REPLACE_AGE_MS,
  nextAlarm,
  PING_INTERVAL_MS,
  QUIET_MS,
  refillsAt,
  socketToReplace,
  spend,
  userBudget,
  type Attachment,
  type Budget,
  type Connects,
  USED_TICKET_KEPT_MS,
  USED_TICKET_MARGIN_MS,
} from "./room.ts";

const now = Date.parse("2026-10-10T12:00:00.000Z");
const socket = (userId: string, closesAt: number, hasLeft?: boolean, openedAt = now): Attachment => ({
  userId,
  socketId: `${userId}-${closesAt}`,
  openedAt,
  closesAt,
  budget: fullBudget(openedAt),
  hasLeft,
  ticketExpiresAt: openedAt + 60_000,
  sealed: { coupleId: "c", epochId: "e1" },
});

test("a socket expires only after its session ends", () => {
  assert.equal(isExpired(socket("a", now), now), false);
  assert.equal(isExpired(socket("a", now), now + 1), true);
});

const from = (userId: string, epochId = "e1") => ({ userId, epochId });
const socketOfEpoch = (userId: string, epochId: string): Attachment => ({
  ...socket(userId, now + 1),
  sealed: { coupleId: "c", epochId },
});

test("a message reaches the other person's open sockets only", () => {
  assert.equal(deliveryFor(socket("b", now + 1), from("a"), now), "send");
  assert.equal(deliveryFor(socket("a", now + 1), from("a"), now), "skip");
  assert.equal(deliveryFor(socket("b", now + 1, true), from("a"), now), "skip");
});

test("a watcher past its session is closed instead of hearing the message", () => {
  assert.equal(deliveryFor(socket("b", now - 1), from("a"), now), "expire");
  // The sender's own expired socket is left to the sender's own check.
  assert.equal(deliveryFor(socket("a", now - 1), from("a"), now), "skip");
});

test("sockets of different epochs never hear each other", () => {
  assert.equal(deliveryFor(socketOfEpoch("b", "e1"), from("a", "e1"), now), "send");
  assert.equal(deliveryFor(socketOfEpoch("b", "e2"), from("a", "e1"), now), "skip");
});

test("the alarm wakes just after the first open socket expires", () => {
  assert.equal(nextAlarm([], []), null);
  assert.equal(nextAlarm([socket("a", now + 5_000, true)], []), null);
  assert.equal(nextAlarm([socket("a", now + 5_000), socket("b", now + 2_000), socket("c", now + 1_000, true)], []), now + 2_001);
});

test("the alarm also wakes when a kept budget has refilled", () => {
  const spent = spend(fullBudget(now), MAX_MESSAGE_BYTES, now)!;
  assert.equal(nextAlarm([], [spent]), refillsAt(spent));
  assert.equal(nextAlarm([socket("a", now + 1_000)], [spent]), now + 1_001);
  // By then both buckets are full again.
  assert.deepEqual(spend(spent, 0, refillsAt(spent))?.bytes, BYTE_BURST);
});

test("a message is measured in UTF-8 bytes", () => {
  assert.equal(messageBytes("abc"), 3);
  // Two bytes per UTF-16 unit.
  assert.equal(messageBytes("é".repeat(10)), 20);
  assert.equal(messageBytes(new ArrayBuffer(7)), 7);
});

test("the whole canvas the app sends to a partner who joins fits in one message", () => {
  // A drawing of 2 MiB, the most the server saves, as base64 in the app's JSON.
  const drawing = 2 * 1_048_576;
  const snapshot = `{"type":"ops","side":390,"snapshot":true,"upserts":"${"A".repeat(Math.ceil(drawing / 3) * 4)}"}`;
  assert.ok(messageBytes(snapshot) <= MAX_MESSAGE_BYTES);
});

/** Sends `count` messages of `bytes` each, `gapMs` apart. Returns the budget, or null once the socket is closed. */
function sendMany(budget: Budget | null, count: number, bytes: number, gapMs: number): Budget | null {
  for (let index = 0; index < count && budget !== null; index += 1) budget = spend(budget, bytes, budget.at + gapMs);
  return budget;
}

test("a live stroke at 30 messages a second never runs out", () => {
  // About 400 bytes each, for ten minutes, the whole session.
  assert.notEqual(sendMany(fullBudget(now), 30 * 600, 400, 1000 / 30), null);
});

test("a partner who joins gets a few whole canvases at once", () => {
  assert.notEqual(sendMany(fullBudget(now), 4, MAX_MESSAGE_BYTES, 0), null);
});

test("after a burst of whole canvases, one more fits once the bytes refilled", () => {
  const drained = sendMany(fullBudget(now), 4, MAX_MESSAGE_BYTES, 0)!;
  assert.equal(spend(drained, MAX_MESSAGE_BYTES, now + 1000), null);
  assert.notEqual(spend(drained, MAX_MESSAGE_BYTES, now + (1000 * MAX_MESSAGE_BYTES) / BYTES_PER_SECOND), null);
});

/** A socket of `userId` that has sent until `budget`. */
const sentBy = (userId: string, socketId: string, budget: Budget): Attachment => ({
  userId,
  socketId,
  openedAt: now,
  closesAt: now + 600_000,
  budget,
});

test("a reconnect does not refill the budget", () => {
  const drained = sendMany(fullBudget(now), 4, MAX_MESSAGE_BYTES, 0)!;
  const leaving = sentBy("a", "a1", drained);
  const next = budgetAfterLeaving([{ ...leaving, hasLeft: true }], leaving, now);
  assert.ok(next !== null && "keep" in next);
  const reconnected = userBudget([], "a", next.keep, now + 100);
  assert.equal(spend(reconnected, MAX_MESSAGE_BYTES, now + 100), null);
  // Without a kept budget, a new user starts full.
  assert.deepEqual(userBudget([], "b", undefined, now), fullBudget(now));
});

test("two sockets of one user share one budget", () => {
  let first = sentBy("a", "a1", fullBudget(now));
  let second = sentBy("a", "a2", fullBudget(now));
  const partner = sentBy("b", "b1", sendMany(fullBudget(now), 4, MAX_MESSAGE_BYTES, 0)!);
  const sendFrom = (which: "first" | "second", at: number) => {
    const budget = spend(userBudget([first, second, partner], "a", undefined, at), MAX_MESSAGE_BYTES, at);
    if (budget === null) return false;
    if (which === "first") first = { ...first, budget };
    else second = { ...second, budget };
    return true;
  };
  // Four whole canvases at once still fit, sent from either socket.
  assert.equal(sendFrom("first", now), true);
  assert.equal(sendFrom("second", now), true);
  assert.equal(sendFrom("first", now), true);
  assert.equal(sendFrom("second", now), true);
  assert.equal(sendFrom("second", now), false);
  assert.equal(sendFrom("first", now), false);
});

test("a socket that leaves hands a newer budget to the user's other socket, and nothing older", () => {
  const older = sentBy("a", "a1", fullBudget(now));
  const newer = sentBy("a", "a2", spend(fullBudget(now), 10, now + 50)!);
  assert.deepEqual(budgetAfterLeaving([older, newer], newer, now + 51), { socketId: "a1" });
  assert.equal(budgetAfterLeaving([older, newer], older, now + 51), null);
  // A partner's socket never takes it.
  assert.deepEqual(budgetAfterLeaving([sentBy("b", "b1", fullBudget(now)), newer], newer, now + 51), { keep: newer.budget });
});

test("the room keeps nothing for a budget that has already refilled", () => {
  const spent = sentBy("a", "a1", spend(fullBudget(now), MAX_MESSAGE_BYTES, now)!);
  assert.deepEqual(budgetAfterLeaving([spent], spent, now + 1), { keep: spent.budget });
  assert.equal(budgetAfterLeaving([spent], spent, refillsAt(spent.budget)), null);
});

test("a ten minute live stroke still fits across a reconnect", () => {
  const halfway = sendMany(fullBudget(now), 30 * 300, 400, 1000 / 30)!;
  const leaving = sentBy("a", "a1", halfway);
  const next = budgetAfterLeaving([leaving], leaving, halfway.at);
  const kept = next !== null && "keep" in next ? next.keep : undefined;
  assert.notEqual(sendMany(userBudget([], "a", kept, halfway.at), 30 * 300, 400, 1000 / 30), null);
});

test("a socket that sends faster than the budget runs out", () => {
  assert.equal(sendMany(fullBudget(now), MESSAGE_BURST + 1, 10, 0), null);
  // Past the burst, the rate is what refills.
  const drained = sendMany(fullBudget(now), MESSAGE_BURST, 10, 0)!;
  assert.notEqual(spend(drained, 10, now + 1000 / MESSAGES_PER_SECOND), null);
  assert.equal(sendMany(drained, 2 * MESSAGES_PER_SECOND, 10, 1000 / (2 * MESSAGES_PER_SECOND)), null);
});

test("a socket that sends more bytes than the budget runs out", () => {
  assert.equal(sendMany(fullBudget(now), 5, MAX_MESSAGE_BYTES, 0), null);
  // Large messages at twice the byte rate drain the burst and then fail.
  assert.equal(sendMany(fullBudget(now), 100, 2 * BYTES_PER_SECOND, 1000), null);
  assert.notEqual(sendMany(fullBudget(now), 100, BYTES_PER_SECOND, 1000), null);
});

test("a full room replaces the connecting user's oldest open socket, and nobody else's", () => {
  const old = now - MIN_REPLACE_AGE_MS;
  const sockets = [
    socket("a", 1, false, old - 5_000),
    socket("a", 2, false, old),
    socket("b", 3, false, old - 9_000),
    socket("b", 4, false, old - 8_000),
  ];
  assert.equal(socketToReplace(sockets, "a", now), "a-1");
  assert.equal(socketToReplace(sockets, "b", now), "b-3");
  assert.equal(socketToReplace(sockets, "c", now), null);
  // A socket that left is already gone, so the next one is the oldest.
  assert.equal(socketToReplace([socket("a", 1, true, old - 5_000), ...sockets.slice(1)], "a", now), "a-2");
});

test("a user with fewer than two sockets takes the place of the oldest socket of the user who holds more", () => {
  const young = now - 1_000;
  const hogged = [socket("a", 1, false, young - 3), socket("a", 2, false, young - 2), socket("a", 3, false, young - 1), socket("a", 4, false, young)];
  // Age does not protect a user who holds more than their share.
  assert.equal(socketToReplace(hogged, "b", now), "a-1");
  assert.equal(socketToReplace([...hogged.slice(1), socket("b", 5, false, now)], "b", now), "a-2");
  // At their share, each user replaces only their own.
  const aged = now - MIN_REPLACE_AGE_MS;
  const shared = [socket("a", 3, false, aged), socket("a", 4, false, aged), socket("b", 5, false, aged - 1), socket("b", 6, false, aged)];
  assert.equal(socketToReplace(shared, "b", now), "b-5");
  // The user who held the room cannot take the partner's places back.
  assert.equal(socketToReplace([...hogged.slice(2), socket("b", 5, false, young), socket("b", 6, false, young)], "a", now), null);
});

test("a socket younger than the replace age is kept, so two surfaces cannot evict each other in a loop", () => {
  const young = now - MIN_REPLACE_AGE_MS + 1;
  assert.equal(socketToReplace([socket("a", 1, false, young), socket("a", 2, false, young + 1)], "a", now), null);
});

test("a presence socket's last sign of life is the newest of its open, its last message and its last pong", () => {
  const presence = (heardAt: number, hasLeft?: boolean): Attachment => ({ ...socket("a", now + 600_000, hasLeft), liveness: { heardAt } });
  assert.equal(lastSignOfLife(presence(now), null), now);
  assert.equal(lastSignOfLife(presence(now), now + 8_000), now + 8_000);
  assert.equal(lastSignOfLife(presence(now + 9_000), now + 8_000), now + 9_000);
  // Sockets of other rooms, and sockets that already left, are not checked.
  assert.equal(lastSignOfLife(socket("a", now + 600_000), now + 8_000), null);
  assert.equal(lastSignOfLife(presence(now, true), null), null);
});

test("a presence socket silent for longer than three pings is quiet", () => {
  const signs = [
    { socketId: "a1", at: now - QUIET_MS },
    { socketId: "b1", at: now - QUIET_MS - 1 },
  ];
  assert.deepEqual(livenessCheck(signs, now).quiet, ["b1"]);
  // A room with no presence socket left is not woken for them.
  assert.equal(livenessCheck(signs.slice(1), now).nextCheckAt, null);
  assert.deepEqual(livenessCheck([], now), { quiet: [], nextCheckAt: null });
});

test("a socket that pings is kept, and one that stops is closed 12 to 16 seconds after its last sign of life", () => {
  // The alarm runs `livenessCheck` at each `nextCheckAt`, with the newest pong the runtime gave by then.
  const closesAt = (lastPing: number) => {
    const pongs = Array.from({ length: lastPing / PING_INTERVAL_MS }, (_, index) => now + (index + 1) * PING_INTERVAL_MS);
    let at = now + QUIET_MS + PING_INTERVAL_MS;
    for (let checks = 0; checks < 1_000; checks += 1) {
      const heard = Math.max(now, ...pongs.filter((pong) => pong <= at));
      const { quiet, nextCheckAt } = livenessCheck([{ socketId: "a1", at: heard }], at);
      if (quiet.length > 0) return { at, heard };
      at = nextCheckAt!;
    }
    assert.fail("never closed");
  };
  for (const lastPing of [0, 4_000, 60_000, 3_600_000]) {
    const closed = closesAt(lastPing);
    assert.equal(closed.heard, now + lastPing);
    assert.ok(closed.at - closed.heard > QUIET_MS && closed.at - closed.heard <= QUIET_MS + PING_INTERVAL_MS, String(lastPing));
  }
});

test("a ticket is admitted once, and stays refused until a minute after it expires", () => {
  const expiresAt = now + 60_000;
  const first = admitConnect(undefined, "ticket-1", expiresAt, now) as Connects;
  assert.deepEqual(first, { used: { "ticket-1": expiresAt + USED_TICKET_MARGIN_MS }, tokens: CONNECT_BURST - 1, at: now });
  assert.equal(admitConnect(first, "ticket-1", expiresAt, now + 1), "reused");
  assert.equal(admitConnect(first, "ticket-1", expiresAt, expiresAt + USED_TICKET_MARGIN_MS - 1), "reused");
  // The Worker refuses an expired ticket, so by now the room needs no memory of it.
  assert.notEqual(admitConnect(first, "ticket-1", expiresAt, expiresAt + USED_TICKET_MARGIN_MS), "reused");
  // A ticket that names a far expiry is not kept for all of it.
  const far = admitConnect(undefined, "ticket-2", now + 86_400_000, now) as Connects;
  assert.equal(far.used["ticket-2"], now + USED_TICKET_KEPT_MS);
});

test("a person out of connect budget is refused, a used ticket costs them nothing, and the budget refills", () => {
  let connects: Connects | undefined;
  for (let i = 0; i < CONNECT_BURST; i += 1) connects = admitConnect(connects, `ticket-${i}`, now + 60_000, now) as Connects;
  assert.equal(connects!.tokens, 0);
  assert.equal(admitConnect(connects, "one-more", now + 60_000, now), "too_many");
  assert.equal(admitConnect(connects, "one-more", now + 60_000, now + CONNECT_REFILL_MS - 1), "too_many");
  // Someone replaying a used ticket is told so, with or without budget, and the record is not written.
  assert.equal(admitConnect(connects, "ticket-0", now + 60_000, now), "reused");
  const refilled = admitConnect(connects, "one-more", now + 60_000, now + CONNECT_REFILL_MS) as Connects;
  assert.equal(refilled.tokens, 0);
  // Left alone, the budget is never more than a full one.
  const later = admitConnect(connects, "much-later", now + 86_460_000, now + 86_400_000) as Connects;
  assert.equal(later.tokens, CONNECT_BURST - 1);
  assert.deepEqual(Object.keys(later.used), ["much-later"]);
});

test("the room keeps a record of connections until its tickets are forgotten and its budget is full", () => {
  const one = admitConnect(undefined, "ticket-1", now + 60_000, now) as Connects;
  assert.equal(connectsSettleAt(one), now + 60_000 + USED_TICKET_MARGIN_MS);
  let spent: Connects | undefined;
  for (let i = 0; i < CONNECT_BURST; i += 1) spent = admitConnect(spent, `ticket-${i}`, now - 59_000, now) as Connects;
  assert.equal(connectsSettleAt(spent!), now + CONNECT_BURST * CONNECT_REFILL_MS);
  assert.equal(nextAlarm([], [], [one, spent!]), now + CONNECT_BURST * CONNECT_REFILL_MS);
});
