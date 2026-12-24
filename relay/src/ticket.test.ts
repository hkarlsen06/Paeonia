import assert from "node:assert/strict";
import { createHmac } from "node:crypto";
import { test } from "node:test";
import { roomName, roomNames, signedBeforeRevocation, TICKET_TTL_MS, verifyRevocation, verifyTicket } from "./ticket.ts";

const secret = "test-relay-secret";
const now = Date.parse("2026-10-10T12:00:00.000Z");
const epoch = "0b6c1a52-8f3e-4f1a-9d2b-6a7c8e9f0a1b";
const couple = "7b10050d-6f57-4672-8835-1d84387eb50f";
const otherCouple = "3f2a9c1e-5b7d-4e8f-a1b2-c3d4e5f60718";
const user = "d2e55e53-79ea-4539-9e2b-c076b7edbecd";
/** The id the room knows a ticket by: the first half of its signature. */
const idOf = (ticket: string) => ticket.split(".")[1].slice(0, 32);

function sign(claims: object, key = secret): string {
  const payload = Buffer.from(JSON.stringify(claims)).toString("base64url");
  return `${payload}.${createHmac("sha256", key).update(payload).digest("hex")}`;
}

test("accepts a valid ticket", async () => {
  const ticket = sign({ c: couple, u: user, e: now + 60_000, ep: epoch, n: "1" });
  assert.deepEqual(await verifyTicket(ticket, secret, now), {
    coupleId: couple, userId: user, expiresAt: now + 60_000, epochId: epoch, id: idOf(ticket),
  });
  // Two tickets Convex signs in one millisecond differ by `n`, so the room tells them apart.
  const next = await verifyTicket(sign({ c: couple, u: user, e: now + 60_000, ep: epoch, n: "2" }), secret, now);
  assert.match(next!.id, /^[a-f0-9]{32}$/);
  assert.notEqual(next!.id, idOf(ticket));
});

test("a ticket or a revocation whose couple or user is not a UUID is refused", async () => {
  // A couple id with a channel in it would name another couple's room.
  for (const id of ["", "couple-1", `${couple}:call`, `${couple} `, `${couple}\n`, 7, null, [couple]]) {
    assert.equal(await verifyTicket(sign({ c: id, u: user, e: now + 60_000, ep: epoch }), secret, now), null, JSON.stringify(id));
    assert.equal(await verifyTicket(sign({ c: couple, u: id, e: now + 60_000, ep: epoch }), secret, now), null, JSON.stringify(id));
    assert.equal(await verifyRevocation(sign({ c: id, rv: true, at: now, e: now + 60_000 }), secret, now), null, JSON.stringify(id));
  }
  const capitals = await verifyTicket(sign({ c: couple.toUpperCase(), u: user.toUpperCase(), e: now + 60_000, ep: epoch }), secret, now);
  assert.equal(capitals?.coupleId, couple.toUpperCase());
});

test("rejects expired, forged, and malformed tickets", async () => {
  assert.equal(await verifyTicket(sign({ c: couple, u: user, e: now, ep: epoch }), secret, now), null);
  assert.equal(await verifyTicket(sign({ c: couple, u: user, e: now + 60_000, ep: epoch }, "other"), secret, now), null);
  const valid = sign({ c: couple, u: user, e: now + 60_000, ep: epoch });
  assert.notEqual(await verifyTicket(valid, secret, now), null);
  const forged = `${Buffer.from(JSON.stringify({ c: otherCouple, u: user, e: now + 60_000, ep: epoch })).toString("base64url")}.${valid.split(".")[1]}`;
  assert.equal(await verifyTicket(forged, secret, now), null);
  assert.equal(await verifyTicket(sign({ c: couple, e: now + 60_000, ep: epoch }), secret, now), null);
  assert.equal(await verifyTicket("", secret, now), null);
  assert.equal(await verifyTicket(`${valid}.x`, secret, now), null);
});

test("a ticket without a channel joins the couple's canvas room", async () => {
  const ticket = await verifyTicket(sign({ c: couple, u: user, e: now + 60_000, ep: epoch }), secret, now);
  assert.equal(ticket?.channel, undefined);
  assert.equal(roomName(ticket!), couple);
});

test("a ticket with an allowed channel joins that channel's room", async () => {
  const signed = sign({ c: couple, u: user, e: now + 60_000, ch: "draw_and_guess", ep: epoch });
  const ticket = await verifyTicket(signed, secret, now);
  assert.deepEqual(ticket, {
    coupleId: couple, userId: user, expiresAt: now + 60_000, channel: "draw_and_guess", epochId: epoch, id: idOf(signed),
  });
  assert.equal(roomName(ticket!), `${couple}:draw_and_guess`);
});

test("rejects a channel that is not on the allowlist, or is not a string", async () => {
  for (const ch of ["canvas", "chess", "", "Call", "call:x", "mind_meld:x", "Mind_Meld", "draw_and_guess:x", "../couple-2", 7, null, ["draw_and_guess"]]) {
    assert.equal(await verifyTicket(sign({ c: couple, u: user, e: now + 60_000, ch, ep: epoch }), secret, now), null, JSON.stringify(ch));
  }
});

test("a signed channel cannot be removed or swapped", async () => {
  const valid = sign({ c: couple, u: user, e: now + 60_000, ch: "draw_and_guess", ep: epoch });
  const stripped = `${Buffer.from(JSON.stringify({ c: couple, u: user, e: now + 60_000, ep: epoch })).toString("base64url")}.${valid.split(".")[1]}`;
  assert.equal(await verifyTicket(stripped, secret, now), null);
});

test("a revocation names the couple whose rooms close, and is not a ticket", async () => {
  const revocation = sign({ c: couple, rv: true, at: now - 1_000, e: now + 60_000 });
  assert.deepEqual(await verifyRevocation(revocation, secret, now), { coupleId: couple, revokedAt: now - 1_000 });
  assert.equal(await verifyRevocation(sign({ c: couple, rv: true, e: now + 60_000 }), secret, now), null);
  assert.equal(await verifyTicket(sign({ c: couple, u: user, rv: true, e: now + 60_000 }), secret, now), null);
  assert.equal(await verifyRevocation(sign({ c: couple, u: user, at: now, e: now + 60_000 }), secret, now), null);
  assert.equal(await verifyRevocation(sign({ c: couple, rv: true, at: now, e: now }), secret, now), null);
  assert.equal(await verifyRevocation(sign({ c: couple, rv: true, at: now, e: now + 60_000 }, "other"), secret, now), null);
});

test("a revocation reaches the canvas room and every channel room of the couple", () => {
  const names = roomNames(couple);
  assert.equal(names[0], couple);
  assert.ok(names.includes(`${couple}:call`));
  assert.ok(names.includes(`${couple}:presence`));
  assert.ok(names.includes(`${couple}:draw_and_guess`));
});

test("a revocation that names a channel reaches that channel's room only", async () => {
  const revocation = await verifyRevocation(sign({ c: couple, rv: true, at: now, e: now + 60_000, ch: "presence" }), secret, now);
  assert.deepEqual(revocation, { coupleId: couple, revokedAt: now, channel: "presence" });
  assert.equal(roomName(revocation!), `${couple}:presence`);
  for (const ch of ["canvas", "", "presence:x", 7, null]) {
    assert.equal(await verifyRevocation(sign({ c: couple, rv: true, at: now, e: now + 60_000, ch }), secret, now), null, JSON.stringify(ch));
  }
  // A presence ticket is not a revocation, and a presence revocation is not a ticket.
  assert.equal(await verifyRevocation(sign({ c: couple, u: user, e: now + 60_000, ch: "presence" }), secret, now), null);
  assert.equal(await verifyTicket(sign({ c: couple, u: user, rv: true, at: now, e: now + 60_000, ch: "presence" }), secret, now), null);
});

test("a ticket that may have been signed before the revocation is refused", () => {
  const revokedAt = now;
  assert.equal(signedBeforeRevocation(now + 30_000, revokedAt), true);
  assert.equal(signedBeforeRevocation(now + TICKET_TTL_MS, revokedAt), true);
  assert.equal(signedBeforeRevocation(now + TICKET_TTL_MS + 1, revokedAt), false);
  assert.equal(signedBeforeRevocation(now + 30_000, undefined), false);
});

test("a ticket names the epoch its socket must seal for, and one without it is refused", async () => {
  const signed = sign({ c: couple, u: user, e: now + 60_000, ch: "call", ep: epoch });
  const ticket = await verifyTicket(signed, secret, now);
  assert.deepEqual(ticket, { coupleId: couple, userId: user, expiresAt: now + 60_000, channel: "call", epochId: epoch, id: idOf(signed) });
  assert.equal(await verifyTicket(sign({ c: couple, u: user, e: now + 60_000 }), secret, now), null);
  for (const ep of ["", "not-a-uuid", epoch.toUpperCase(), 7, null, [epoch]]) {
    assert.equal(await verifyTicket(sign({ c: couple, u: user, e: now + 60_000, ep }), secret, now), null, JSON.stringify(ep));
  }
  // The epoch is signed: stripping it to get a plaintext room breaks the signature.
  const valid = sign({ c: couple, u: user, e: now + 60_000, ep: epoch });
  const stripped = `${Buffer.from(JSON.stringify({ c: couple, u: user, e: now + 60_000 })).toString("base64url")}.${valid.split(".")[1]}`;
  assert.equal(await verifyTicket(stripped, secret, now), null);
});
