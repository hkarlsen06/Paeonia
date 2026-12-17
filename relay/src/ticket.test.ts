import assert from "node:assert/strict";
import { createHmac } from "node:crypto";
import { test } from "node:test";
import { roomName, roomNames, signedBeforeRevocation, TICKET_TTL_MS, verifyRevocation, verifyTicket } from "./ticket.ts";

const secret = "test-relay-secret";
const now = Date.parse("2026-10-10T12:00:00.000Z");
const epoch = "0b6c1a52-8f3e-4f1a-9d2b-6a7c8e9f0a1b";

function sign(claims: object, key = secret): string {
  const payload = Buffer.from(JSON.stringify(claims)).toString("base64url");
  return `${payload}.${createHmac("sha256", key).update(payload).digest("hex")}`;
}

test("accepts a valid ticket", async () => {
  const ticket = sign({ c: "couple-1", u: "user-1", e: now + 60_000, ep: epoch });
  assert.deepEqual(await verifyTicket(ticket, secret, now), {
    coupleId: "couple-1", userId: "user-1", expiresAt: now + 60_000, epochId: epoch,
  });
});

test("rejects expired, forged, and malformed tickets", async () => {
  assert.equal(await verifyTicket(sign({ c: "couple-1", u: "user-1", e: now }), secret, now), null);
  assert.equal(await verifyTicket(sign({ c: "couple-1", u: "user-1", e: now + 60_000 }, "other"), secret, now), null);
  const valid = sign({ c: "couple-1", u: "user-1", e: now + 60_000 });
  const forged = `${Buffer.from(JSON.stringify({ c: "couple-2", u: "user-1", e: now + 60_000 })).toString("base64url")}.${valid.split(".")[1]}`;
  assert.equal(await verifyTicket(forged, secret, now), null);
  assert.equal(await verifyTicket(sign({ c: "couple-1", e: now + 60_000 }), secret, now), null);
  assert.equal(await verifyTicket("", secret, now), null);
  assert.equal(await verifyTicket(`${valid}.x`, secret, now), null);
});

test("a ticket without a channel joins the couple's canvas room", async () => {
  const ticket = await verifyTicket(sign({ c: "couple-1", u: "user-1", e: now + 60_000, ep: epoch }), secret, now);
  assert.equal(ticket?.channel, undefined);
  assert.equal(roomName(ticket!), "couple-1");
});

test("a ticket with an allowed channel joins that channel's room", async () => {
  const ticket = await verifyTicket(sign({ c: "couple-1", u: "user-1", e: now + 60_000, ch: "draw_and_guess", ep: epoch }), secret, now);
  assert.deepEqual(ticket, {
    coupleId: "couple-1", userId: "user-1", expiresAt: now + 60_000, channel: "draw_and_guess", epochId: epoch,
  });
  assert.equal(roomName(ticket!), "couple-1:draw_and_guess");
});

test("rejects a channel that is not on the allowlist, or is not a string", async () => {
  for (const ch of ["canvas", "chess", "", "Call", "call:x", "mind_meld:x", "Mind_Meld", "draw_and_guess:x", "../couple-2", 7, null, ["draw_and_guess"]]) {
    assert.equal(await verifyTicket(sign({ c: "couple-1", u: "user-1", e: now + 60_000, ch }), secret, now), null, JSON.stringify(ch));
  }
});

test("a signed channel cannot be removed or swapped", async () => {
  const valid = sign({ c: "couple-1", u: "user-1", e: now + 60_000, ch: "draw_and_guess" });
  const stripped = `${Buffer.from(JSON.stringify({ c: "couple-1", u: "user-1", e: now + 60_000 })).toString("base64url")}.${valid.split(".")[1]}`;
  assert.equal(await verifyTicket(stripped, secret, now), null);
});

test("a revocation names the couple whose rooms close, and is not a ticket", async () => {
  const revocation = sign({ c: "couple-1", rv: true, at: now - 1_000, e: now + 60_000 });
  assert.deepEqual(await verifyRevocation(revocation, secret, now), { coupleId: "couple-1", revokedAt: now - 1_000 });
  assert.equal(await verifyRevocation(sign({ c: "couple-1", rv: true, e: now + 60_000 }), secret, now), null);
  assert.equal(await verifyTicket(sign({ c: "couple-1", u: "user-1", rv: true, e: now + 60_000 }), secret, now), null);
  assert.equal(await verifyRevocation(sign({ c: "couple-1", u: "user-1", at: now, e: now + 60_000 }), secret, now), null);
  assert.equal(await verifyRevocation(sign({ c: "couple-1", rv: true, at: now, e: now }), secret, now), null);
  assert.equal(await verifyRevocation(sign({ c: "couple-1", rv: true, at: now, e: now + 60_000 }, "other"), secret, now), null);
});

test("a revocation reaches the canvas room and every channel room of the couple", () => {
  const names = roomNames("couple-1");
  assert.equal(names[0], "couple-1");
  assert.ok(names.includes("couple-1:call"));
  assert.ok(names.includes("couple-1:presence"));
  assert.ok(names.includes("couple-1:draw_and_guess"));
});

test("a revocation that names a channel reaches that channel's room only", async () => {
  const revocation = await verifyRevocation(sign({ c: "couple-1", rv: true, at: now, e: now + 60_000, ch: "presence" }), secret, now);
  assert.deepEqual(revocation, { coupleId: "couple-1", revokedAt: now, channel: "presence" });
  assert.equal(roomName(revocation!), "couple-1:presence");
  for (const ch of ["canvas", "", "presence:x", 7, null]) {
    assert.equal(await verifyRevocation(sign({ c: "couple-1", rv: true, at: now, e: now + 60_000, ch }), secret, now), null, JSON.stringify(ch));
  }
  // A presence ticket is not a revocation, and a presence revocation is not a ticket.
  assert.equal(await verifyRevocation(sign({ c: "couple-1", u: "user-1", e: now + 60_000, ch: "presence" }), secret, now), null);
  assert.equal(await verifyTicket(sign({ c: "couple-1", u: "user-1", rv: true, at: now, e: now + 60_000, ch: "presence" }), secret, now), null);
});

test("a ticket that may have been signed before the revocation is refused", () => {
  const revokedAt = now;
  assert.equal(signedBeforeRevocation(now + 30_000, revokedAt), true);
  assert.equal(signedBeforeRevocation(now + TICKET_TTL_MS, revokedAt), true);
  assert.equal(signedBeforeRevocation(now + TICKET_TTL_MS + 1, revokedAt), false);
  assert.equal(signedBeforeRevocation(now + 30_000, undefined), false);
});

test("a ticket names the epoch its socket must seal for, and one without it is refused", async () => {
  const ticket = await verifyTicket(sign({ c: "couple-1", u: "user-1", e: now + 60_000, ch: "call", ep: epoch }), secret, now);
  assert.deepEqual(ticket, { coupleId: "couple-1", userId: "user-1", expiresAt: now + 60_000, channel: "call", epochId: epoch });
  assert.equal(await verifyTicket(sign({ c: "couple-1", u: "user-1", e: now + 60_000 }), secret, now), null);
  for (const ep of ["", "not-a-uuid", epoch.toUpperCase(), 7, null, [epoch]]) {
    assert.equal(await verifyTicket(sign({ c: "couple-1", u: "user-1", e: now + 60_000, ep }), secret, now), null, JSON.stringify(ep));
  }
  // The epoch is signed: stripping it to get a plaintext room breaks the signature.
  const valid = sign({ c: "couple-1", u: "user-1", e: now + 60_000, ep: epoch });
  const stripped = `${Buffer.from(JSON.stringify({ c: "couple-1", u: "user-1", e: now + 60_000 })).toString("base64url")}.${valid.split(".")[1]}`;
  assert.equal(await verifyTicket(stripped, secret, now), null);
});
