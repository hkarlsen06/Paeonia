import { afterEach, beforeEach, expect, test, vi } from "vitest";
import { api, internal } from "./_generated/api";
import { b64 } from "./encryption.testHelpers";
import { acceptance, claim, installation, makePeriod, makeVault, provision, replacement, request } from "./encryptionTrust.testing";
import { getByUuid } from "./lib/db";
import { revokeEntitlementGrant } from "./lib/entitlements";
import { newUuid } from "./lib/ids";
import { pairingInviteCodeFor, unusedInviteId } from "./lib/inviteCodes";
import { deletePairingInvite } from "./lib/relationshipRecords";
import { nowIso } from "./lib/time";
import { failure, op } from "./media.testing";
import { drainRateLimit, grantLifetime, newTest, type TestUser } from "./test.setup";

beforeEach(() => {
  vi.useFakeTimers();
  vi.stubEnv("INVITE_CODE_PEPPER", "synthetic-typed-invites");
  vi.stubEnv("PAEONIA_LEGACY_UNENROLLED", undefined);
});

afterEach(() => {
  vi.useRealTimers();
  vi.unstubAllEnvs();
});

type User = Awaited<ReturnType<typeof provision>>;
type Address = { couple_id: string; invite_id: string; id: string };
type Step = "offer" | "reply" | "confirmation" | "fail";
const { accept_pairing_invite: join, preview_pairing_invite: preview } = api.pairing;
const directory = (user: TestUser) => user.as.query(api.encryption.directory_state, {});
const packet = (length: number) => b64(crypto.getRandomValues(new Uint8Array(length)).buffer);
const denied = async (p: Promise<unknown>) => expect(await failure(p)).toMatchObject({ code: "42501" });

async function registration(owner: User, invite_id: string) {
  const device_id = owner.phone.device.id;
  const signature = await owner.phone.sign(["typed-register1", invite_id, device_id].join("."));
  return { invite_id, device_id, signature };
}

async function signed(user: User, addr: Address, step: Step, value: string) {
  const device_id = user.phone.device.id;
  const signature = await user.phone.sign(
    ["typed-exchange1", addr.couple_id, addr.invite_id, addr.id, device_id, step, value].join("."),
  );
  return { ...addr, device_id, step, packet: value, signature };
}

async function extra(user: User) {
  const phone = await installation(user.account);
  const pending = await request(user, phone, "personal");
  await user.as.mutation(api.encryption.enroll_device, await claim(pending, phone, user.issuer));
  return { ...user, phone };
}

async function pending() {
  const t = newTest({ enforceLimits: true });
  const alice = await provision(t);
  const bob = await provision(t);
  await grantLifetime(t, alice.userId);
  const expires = new Date(Date.now() + 60_000).toISOString();
  const invite = await alice.as.mutation(api.pairing.create_pairing_invite, { ...op(), p_expires_at: expires });
  const registrationArgs = await registration(alice, invite.invite_id);
  const alias = await alice.as.mutation(api.typedInvites.register, registrationArgs);
  const args = { ...op(), p_invite_code: alias.locator, p_private_invite_id: invite.invite_id };
  return { t, alice, bob, invite, registrationArgs, alias, args, expires };
}

async function joined() {
  const pair = await pending();
  const { alice, bob, args, alias, invite } = pair;
  const { couple_id } = await bob.as.mutation(join, args);
  if (!couple_id) throw new Error("Expected a new couple");
  const addr = { couple_id, invite_id: invite.invite_id, id: alias.id };
  const offer = await signed(bob, addr, "offer", packet(48));
  const reply = await signed(alice, addr, "reply", packet(96));
  const confirmation = await signed(bob, addr, "confirmation", packet(64));
  return { ...pair, addr, offer, reply, confirmation };
}

test("the code belongs to one installation and cannot shadow the original or App Review", async () => {
  const { t, alice, bob, registrationArgs, invite, alias, expires } = await pending();
  const tablet = await extra(alice);
  const second = await tablet.as.mutation(api.typedInvites.register, await registration(tablet, invite.invite_id));
  expect(new Set([invite.invite_code, alias.locator, second.locator]).size).toBe(3);
  expect(await alice.as.mutation(api.typedInvites.register, registrationArgs)).toEqual(alias);
  for (const { id, locator } of [alias, second]) {
    expect(await bob.as.mutation(preview, { p_invite_code: locator })).toMatchObject([{ invite_id: invite.invite_id, typed_id: id }]);
    expect((await bob.as.mutation(join, { ...op(), p_invite_code: locator })).couple_id).toBeNull();
    const conflict = t.mutation(internal.review.issue_review_access_code,
      { p_code: locator, p_seeded_partner_user_id: alice.userId });
    expect(await failure(conflict)).toMatchObject({ code: "23505" });
  }
  const rows = await t.run(ctx => ctx.db.query("typed_invite_locators").collect());
  expect(rows).toHaveLength(2);
  expect(rows.every(row => row.code_hash.length === 64)).toBe(true);
  expect(JSON.stringify(rows)).not.toContain(alias.locator);
  expect(await alice.as.query(api.pairing.validate_my_pairing_invite,
    { p_invite_id: invite.invite_id, p_invite_code: invite.invite_code })).toMatchObject([{ status: "pending" }]);
  expect((await bob.as.mutation(preview, { p_invite_code: invite.invite_code }))[0]).not.toHaveProperty("typed_id");
  const old = { ...op(), p_invite_code: invite.invite_code, p_private_invite_id: invite.invite_id };
  expect((await bob.as.mutation(join, old)).couple_id).toBeTruthy();
  expect((await bob.as.mutation(join, { ...old, ...op(), p_invite_code: alias.locator })).couple_id).toBeNull();
  expect((await directory(bob)).private_invite).toEqual({
    id: invite.invite_id, inviter_id: alice.userId, joiner_id: bob.userId, expires_at: expires,
  });
});

test("registration checks ownership, current signer, entitlement and rate before allocating a new slot", async () => {
  const { t, alice, bob, registrationArgs, invite, alias } = await pending();
  await denied(bob.as.mutation(api.typedInvites.register, registrationArgs));
  await denied(bob.as.mutation(api.typedInvites.register, await registration(bob, invite.invite_id)));
  await denied(alice.as.mutation(api.typedInvites.register, { ...registrationArgs, signature: packet(64) }));
  const tablet = await extra(alice);
  const second = await registration(tablet, invite.invite_id);
  await drainRateLimit(t, "typedInviteCreate", alice.userId);
  expect(await failure(tablet.as.mutation(api.typedInvites.register, second))).toMatchObject({ code: "53300" });
  expect(await alice.as.mutation(api.typedInvites.register, registrationArgs)).toEqual(alias);
  await drainRateLimit(t, "pairingInviteAttempt", bob.userId);
  expect(await failure(bob.as.mutation(preview, { p_invite_code: alias.locator }))).toMatchObject({ code: "53300" });
  await t.run(async ctx => revokeEntitlementGrant(ctx, (await ctx.db.query("entitlement_grants").unique())!, "test"));
  await denied(alice.as.mutation(api.typedInvites.register, registrationArgs));
});

test("the accepted locator is immutable and the phones exchange one ordered set of packets", async () => {
  const { t, alice, bob, alias, args, invite, registrationArgs, addr, offer, reply, confirmation } = await joined();
  expect((await bob.as.mutation(join, args)).couple_id).toBe(addr.couple_id);
  expect((await bob.as.mutation(join, { ...args, ...op() })).couple_id).toBe(addr.couple_id);
  expect(await t.run(ctx => ctx.db.query("typed_invite_locators").unique())).not.toHaveProperty("slot");
  await denied(alice.as.mutation(api.typedInvites.register, registrationArgs));
  const route = { id: alias.id, inviter_device_id: alice.phone.device.id };
  expect((await directory(alice)).private_invite?.typed).toEqual(route);
  expect((await directory(bob)).private_invite?.typed).toEqual(route);
  await denied(alice.as.mutation(api.typedInvites.exchange, reply));
  await denied(bob.as.mutation(api.typedInvites.exchange, confirmation));
  await bob.as.mutation(api.typedInvites.exchange, offer);
  await denied(bob.as.mutation(api.typedInvites.exchange, confirmation));
  await alice.as.mutation(api.typedInvites.exchange, reply);
  await bob.as.mutation(api.typedInvites.exchange, confirmation);
  for (const person of [alice, bob]) {
    const snapshot = await directory(person);
    expect(snapshot.epochs).toEqual([]);
    expect(snapshot.private_invite?.typed).toEqual({
      ...route, joiner_device_id: bob.phone.device.id, offer: offer.packet, reply: reply.packet, confirmation: confirmation.packet,
    });
  }
  const epoch = await makePeriod(bob, alice, addr.couple_id);
  await bob.as.mutation(api.encryption.propose_epoch, { epoch: epoch.epoch });
  await alice.as.mutation(api.encryption.accept_epoch, await acceptance(epoch, alice.phone));
  for (const step of [offer, reply, confirmation]) {
    const user = step === reply ? alice : bob;
    await user.as.mutation(api.typedInvites.exchange, step);
    await denied(user.as.mutation(api.typedInvites.exchange, await signed(user, addr, step.step, packet(atob(step.packet).length))));
  }
  await denied(alice.as.mutation(api.typedInvites.exchange, await signed(alice, addr, "fail", "-")));
  await bob.as.mutation(join, { ...op(), p_invite_code: invite.invite_code, p_private_invite_id: invite.invite_id });
  expect((await directory(alice)).private_invite?.typed?.confirmation).toBe(confirmation.packet);
});

test("other installations on both accounts cannot answer, replace a packet or end someone else's exchange", async () => {
  const { t, alice, bob, addr, reply, confirmation, offer } = await joined();
  const otherAlice = await extra(alice);
  const otherBob = await extra(bob);
  const carol = await provision(t);
  await denied(carol.as.mutation(api.typedInvites.exchange, offer));
  await denied(alice.as.mutation(api.typedInvites.exchange, await signed(alice, addr, "offer", offer.packet)));
  await denied(bob.as.mutation(api.typedInvites.exchange, await signed(bob, addr, "fail", "-")));
  for (const input of [
    { ...offer, signature: packet(64) }, { ...offer, packet: packet(48) },
    await signed(bob, addr, "offer", packet(47)),
    await signed(bob, addr, "offer", offer.packet + "="),
    await signed(bob, { ...addr, couple_id: newUuid() }, "offer", offer.packet),
    await signed(bob, { ...addr, invite_id: newUuid() }, "offer", offer.packet),
    await signed(bob, { ...addr, id: newUuid() }, "offer", offer.packet),
  ]) await denied(bob.as.mutation(api.typedInvites.exchange, input));
  await bob.as.mutation(api.typedInvites.exchange, offer);
  await denied(bob.as.mutation(api.typedInvites.exchange, await signed(bob, addr, "offer", packet(48))));
  await denied(bob.as.mutation(api.typedInvites.exchange, await signed(bob, addr, "reply", reply.packet)));
  await denied(otherAlice.as.mutation(api.typedInvites.exchange, await signed(otherAlice, addr, "reply", reply.packet)));
  await denied(otherBob.as.mutation(api.typedInvites.exchange, await signed(otherBob, addr, "offer", offer.packet)));
  await alice.as.mutation(api.typedInvites.exchange, reply);
  await denied(alice.as.mutation(api.typedInvites.exchange, await signed(alice, addr, "reply", packet(96))));
  await denied(otherBob.as.mutation(api.typedInvites.exchange, await signed(otherBob, addr, "confirmation", confirmation.packet)));
  for (const other of [otherAlice, otherBob]) {
    await denied(other.as.mutation(api.typedInvites.exchange, await signed(other, addr, "fail", "-")));
  }
  await bob.as.mutation(api.typedInvites.exchange, confirmation);
  expect((await directory(alice)).private_invite?.typed?.joiner_device_id).toBe(bob.phone.device.id);
});

test("only one of two concurrent requests can bind the joining account", async () => {
  const { alice, bob, addr, offer } = await joined();
  const tablet = await extra(bob);
  const another = await signed(tablet, addr, "offer", packet(48));
  const results = await Promise.allSettled([bob.as.mutation(api.typedInvites.exchange, offer), tablet.as.mutation(api.typedInvites.exchange, another)]);
  expect(results.filter(result => result.status === "fulfilled")).toHaveLength(1);
  const winner = results[0].status === "fulfilled" ? offer : another;
  expect((await directory(alice)).private_invite?.typed).toMatchObject({
    joiner_device_id: winner.device_id, offer: winner.packet,
  });
});

test.each(["alice", "bob"])("a failed exchange stays failed for both phones when %s stops it", async who => {
  const { alice, bob, addr, reply, confirmation, offer } = await joined();
  const owner = who === "alice" ? alice : bob;
  await bob.as.mutation(api.typedInvites.exchange, offer);
  await alice.as.mutation(api.typedInvites.exchange, reply);
  await denied(owner.as.mutation(api.typedInvites.exchange, await signed(owner, addr, "fail", reply.packet)));
  const stop = await signed(owner, addr, "fail", "-");
  await owner.as.mutation(api.typedInvites.exchange, stop);
  await owner.as.mutation(api.typedInvites.exchange, stop);
  await denied(bob.as.mutation(api.typedInvites.exchange, confirmation));
  await denied(bob.as.mutation(api.typedInvites.exchange, offer));
  for (const person of [alice, bob]) {
    expect((await directory(person)).private_invite?.typed).toEqual({
      id: addr.id, inviter_device_id: alice.phone.device.id, joiner_device_id: bob.phone.device.id, failed: true,
    });
  }
  const manual = await makePeriod(bob, alice, addr.couple_id);
  await bob.as.mutation(api.encryption.propose_epoch, { epoch: manual.epoch });
  expect(await directory(alice)).not.toHaveProperty("private_invite");
  await alice.as.mutation(api.encryption.accept_epoch, await acceptance(manual, alice.phone));
  expect((await directory(bob)).epochs[0].accepted_by).toBe(alice.phone.device.id);
});

test("the inviter can report a wrong confirmation after the joiner proposes", async () => {
  const { alice, bob, addr, offer, reply, confirmation } = await joined();
  await bob.as.mutation(api.typedInvites.exchange, offer);
  await alice.as.mutation(api.typedInvites.exchange, reply);
  await bob.as.mutation(api.typedInvites.exchange, confirmation);
  const epoch = await makePeriod(bob, alice, addr.couple_id);
  await bob.as.mutation(api.encryption.propose_epoch, { epoch: epoch.epoch });
  await denied(bob.as.mutation(api.typedInvites.exchange, await signed(bob, addr, "confirmation", packet(64))));
  await alice.as.mutation(api.typedInvites.exchange, await signed(alice, addr, "fail", "-"));
  for (const person of [alice, bob]) expect(await directory(person)).not.toHaveProperty("private_invite");
  await alice.as.mutation(api.encryption.accept_epoch, await acceptance(epoch, alice.phone));
  expect((await directory(bob)).epochs[0].accepted_by).toBe(alice.phone.device.id);
});

test("a manual proposal before confirmation closes the typed route", async () => {
  const { alice, bob, offer, reply, addr } = await joined();
  await bob.as.mutation(api.typedInvites.exchange, offer);
  const manual = await makePeriod(bob, alice, addr.couple_id);
  await bob.as.mutation(api.encryption.propose_epoch, { epoch: manual.epoch });
  await denied(alice.as.mutation(api.typedInvites.exchange, reply));
  expect(await directory(alice)).not.toHaveProperty("private_invite");
});

test.each(["inviter", "joiner"])("replacement of the %s's account closes the route", async who => {
  const { alice, bob, offer, reply } = await joined();
  await bob.as.mutation(api.typedInvites.exchange, offer);
  const owner = who === "inviter" ? alice : bob;
  const next = await makeVault(owner, owner.account);
  await owner.as.mutation(api.encryption.replace_vault, await replacement(owner, next, "rotate"));
  await denied(bob.as.mutation(api.typedInvites.exchange, offer));
  await denied(alice.as.mutation(api.typedInvites.exchange, reply));
  expect(await directory(alice)).not.toHaveProperty("private_invite");
  expect(await directory(bob)).not.toHaveProperty("private_invite");
});

test.each(["separate", "delete", "block", "revoke"])("the route closes on %s", async event => {
  const { alice, bob, t, addr, offer, reply } = await joined();
  await bob.as.mutation(api.typedInvites.exchange, offer);
  if (event === "block") {
    await t.run(async ctx => {
      const couple = await getByUuid(ctx, "couples", addr.couple_id);
      await ctx.db.insert("relationship_blocks", {
        id: newUuid(), pair_id: couple!.pair_id, blocked_by_user_id: alice.userId,
        blocked_user_id: bob.userId, created_at: nowIso(),
      });
    });
  } else if (event === "revoke") {
    await t.run(async ctx => {
      const phone = await getByUuid(ctx, "encryption_devices", bob.phone.device.id);
      await ctx.db.patch(phone!._id, { revoked_at: nowIso() });
    });
  } else if (event === "delete") {
    await bob.as.mutation(api.identity.request_account_deletion, {});
  } else {
    await bob.as.mutation(api.relationship.leave_relationship, op());
  }
  expect(await directory(alice)).not.toHaveProperty("private_invite");
  await denied(alice.as.mutation(api.typedInvites.exchange, reply));
  if (event === "separate" || event === "delete") {
    const secret = await t.run(ctx => ctx.db.query("pairing_invite_secrets")
      .withIndex("by_invite_id", q => q.eq("invite_id", addr.invite_id)).unique());
    expect(secret?.private_pair).toBeUndefined();
  }
});

test("an expired route refuses retries before the scheduled cleanup and drops the packets afterwards", async () => {
  const { t, alice, bob, offer, reply, expires } = await joined();
  await bob.as.mutation(api.typedInvites.exchange, offer);
  vi.setSystemTime(new Date(expires));
  await denied(alice.as.mutation(api.typedInvites.exchange, reply));
  expect(await directory(bob)).not.toHaveProperty("private_invite");
  await vi.advanceTimersByTimeAsync(60_001);
  await t.finishInProgressScheduledFunctions();
  const secret = await t.run(ctx => ctx.db.query("pairing_invite_secrets").unique());
  expect(secret?.private_pair).toBeUndefined();
  expect((await t.run(ctx => ctx.db.query("typed_invite_locators").unique()))?.slot).toBeUndefined();
});

test.each(["rotate", "delete"])("a pending lookup stops working after %s and its hash follows invite retention", async what => {
  const { t, alice, bob, alias, invite, args } = await pending();
  if (what === "rotate") {
    const rotated = await alice.as.mutation(api.pairing.rotate_pairing_invite, {
      ...op(), p_current_invite_id: invite.invite_id,
    });
    const replacement = await alice.as.mutation(api.typedInvites.register, await registration(alice, rotated.invite_id));
    expect(replacement.locator).not.toBe(alias.locator);
  } else {
    await alice.as.mutation(api.identity.request_account_deletion, {});
  }
  const slot = () => t.run(ctx => ctx.db.query("typed_invite_locators")
    .withIndex("by_invite_id", q => q.eq("invite_id", invite.invite_id)).unique());
  expect(await slot()).not.toHaveProperty("slot");
  expect(await bob.as.mutation(preview, { p_invite_code: alias.locator })).toEqual([]);
  expect((await bob.as.mutation(join, args)).couple_id).toBeNull();
  await t.run(async ctx => deletePairingInvite(ctx, (await getByUuid(ctx, "pairing_invites", invite.invite_id))!));
  expect(await slot()).toBeNull();
});

test("typed invitations of a prior pair take the manual restore path", async () => {
  const { alice, bob, addr } = await joined();
  await bob.as.mutation(api.relationship.leave_relationship, op());
  const invite = await alice.as.mutation(api.pairing.create_pairing_invite, op());
  const alias = await alice.as.mutation(api.typedInvites.register, await registration(alice, invite.invite_id));
  expect(await bob.as.mutation(preview, { p_invite_code: alias.locator })).toMatchObject([{
    can_restore: true, typed_id: alias.id,
  }]);
  expect(await bob.as.mutation(join, { ...op(), p_invite_code: alias.locator, p_restore: true }))
    .toEqual({ couple_id: null, refusal: null });
  expect(await alice.as.mutation(api.pairing.answer_relationship_restore, {
    ...op(), p_requester_user_id: bob.userId, p_invite_id: invite.invite_id, p_restore: true,
  })).toMatchObject({ couple_id: addr.couple_id, restored: true });
  expect(await directory(alice)).not.toHaveProperty("private_invite");
});

test("a pending slot becomes unusable after the issuer rotates, even when the invitation itself stays active", async () => {
  const { alice, bob, alias, args, invite } = await pending();
  const next = await makeVault(alice, alice.account);
  await alice.as.mutation(api.encryption.replace_vault, await replacement(alice, next, "rotate"));
  expect(await bob.as.mutation(preview, { p_invite_code: alias.locator })).toEqual([]);
  expect((await bob.as.mutation(join, args)).couple_id).toBeNull();
  await denied(alice.as.mutation(api.typedInvites.register, await registration(alice, invite.invite_id)));
  const fresh = await alice.as.mutation(api.typedInvites.register, await registration(next, invite.invite_id));
  expect(fresh.locator).not.toBe(alias.locator);
  expect((await bob.as.mutation(join, { ...args, ...op(), p_invite_code: fresh.locator })).couple_id).toBeTruthy();
  expect((await directory(bob)).private_invite?.typed?.inviter_device_id).toBe(next.phone.device.id);
});

test("partial or mismatched credentials do not bring up a new pair as a regular invitation", async () => {
  const { t, alice, bob, alias, args, invite, registrationArgs } = await pending();
  expect(await failure(bob.as.mutation(preview, { p_invite_code: alias.locator + "ABC123" }))).toMatchObject({ code: "23514" });
  expect((await bob.as.mutation(join, { ...args, p_private_invite_id: newUuid() })).couple_id).toBeNull();
  expect((await bob.as.mutation(join, { ...args, ...op(), p_restore: true })).couple_id).toBeNull();
  await t.run(async ctx => {
    const secret = await ctx.db.query("pairing_invite_secrets")
      .withIndex("by_invite_id", q => q.eq("invite_id", invite.invite_id)).unique();
    await ctx.db.delete(secret!._id);
  });
  expect((await bob.as.mutation(join, { ...args, ...op() })).couple_id).toBeNull();
  expect((await directory(bob)).couple_id).toBeUndefined();
  await denied(alice.as.mutation(api.typedInvites.register, registrationArgs));
});

test("future public codes skip both an existing device lookup and an App Review code", async () => {
  const { t, alice, alias, invite } = await pending();
  const review = crypto.randomUUID();
  const next = crypto.randomUUID();
  await t.mutation(internal.review.issue_review_access_code, {
    p_seeded_partner_user_id: alice.userId, p_code: await pairingInviteCodeFor(review),
  });
  const result = await t.run(async ctx => {
    type Uuid = ReturnType<typeof crypto.randomUUID>;
    const ids = vi.spyOn(crypto, "randomUUID")
      .mockReturnValueOnce(alias.id as Uuid)
      .mockReturnValueOnce(invite.invite_id as Uuid)
      .mockReturnValueOnce(review)
      .mockReturnValueOnce(next);
    try {
      return await unusedInviteId(ctx);
    } finally {
      ids.mockRestore();
    }
  });
  expect(result.id).toBe(next);
});

test("registration, preview and join all stop at expiry, before scheduled cleanup", async () => {
  const { alice, bob, registrationArgs, alias, args, expires } = await pending();
  vi.setSystemTime(new Date(expires));
  await denied(alice.as.mutation(api.typedInvites.register, registrationArgs));
  expect(await bob.as.mutation(preview, { p_invite_code: alias.locator })).toEqual([]);
  expect((await bob.as.mutation(join, args)).couple_id).toBeNull();
});

test("a different joining installation cannot inherit the completed exchange in its first proposal", async () => {
  const { bob, alice, offer, reply, confirmation, addr } = await joined();
  const tablet = await extra(bob);
  await bob.as.mutation(api.typedInvites.exchange, offer);
  await alice.as.mutation(api.typedInvites.exchange, reply);
  await bob.as.mutation(api.typedInvites.exchange, confirmation);
  const proposal = await makePeriod(tablet, alice, addr.couple_id);
  await tablet.as.mutation(api.encryption.propose_epoch, { epoch: proposal.epoch });
  expect(await directory(alice)).not.toHaveProperty("private_invite");
  await denied(bob.as.mutation(api.typedInvites.exchange, offer));
});

test("bulk account deletion removes locators in pages without touching another issuer's invite", async () => {
  const { t, alice, bob, alias } = await pending();
  await grantLifetime(t, bob.userId);
  const other = await bob.as.mutation(api.pairing.create_pairing_invite, op());
  const otherAlias = await bob.as.mutation(api.typedInvites.register, await registration(bob, other.invite_id));
  await t.run(async ctx => {
    for (let i = 0; i < 100; i++) {
      const id = newUuid();
      await ctx.db.insert("pairing_invites", {
        id, created_by_user_id: alice.userId, status: "revoked", revoked_at: nowIso(),
        created_at: nowIso(), updated_at: nowIso(), expires_at: nowIso(),
      });
      await ctx.db.insert("pairing_invite_secrets", { invite_id: id, code_hash: String(i), created_at: nowIso() });
      await ctx.db.insert("typed_invite_locators", { invite_id: id, code_hash: String(i + 100) });
    }
  });
  await alice.as.mutation(api.identity.request_account_deletion, {});
  const job = await t.run(ctx => ctx.db.query("account_deletion_jobs").unique());
  await t.mutation(internal.accountDeletion.mark_account_deletion_completed, { p_job_id: job!.id });
  const slots = () => t.run(ctx => ctx.db.query("typed_invite_locators").collect());
  expect((await slots()).length).toBeGreaterThan(1);
  await vi.advanceTimersByTimeAsync(1100);
  await t.finishInProgressScheduledFunctions();
  expect(await slots()).toMatchObject([{ invite_id: other.invite_id, slot: { id: otherAlias.id } }]);
  expect(await bob.as.mutation(preview, { p_invite_code: alias.locator })).toEqual([]);
});

test("the issuing device can stop the attempt before an offer, with no restart on another device", async () => {
  const { alice, bob, addr, offer, reply } = await joined();
  const other = await extra(alice);
  await denied(other.as.mutation(api.typedInvites.exchange, await signed(other, addr, "fail", "-")));
  const stop = await signed(alice, addr, "fail", "-");
  await alice.as.mutation(api.typedInvites.exchange, stop);
  await alice.as.mutation(api.typedInvites.exchange, stop);
  await denied(bob.as.mutation(api.typedInvites.exchange, offer));
  await denied(alice.as.mutation(api.typedInvites.exchange, reply));
  expect((await directory(bob)).private_invite?.typed).toEqual({
    id: addr.id, inviter_device_id: alice.phone.device.id, failed: true,
  });
});

test("a typed invitation cannot inherit acceptance from a different installation", async () => {
  const { bob, alice, offer, reply, confirmation, addr } = await joined();
  const tablet = await extra(alice);
  await bob.as.mutation(api.typedInvites.exchange, offer);
  await alice.as.mutation(api.typedInvites.exchange, reply);
  await bob.as.mutation(api.typedInvites.exchange, confirmation);
  const proposal = await makePeriod(bob, alice, addr.couple_id);
  await bob.as.mutation(api.encryption.propose_epoch, { epoch: proposal.epoch });
  expect((await directory(alice)).private_invite?.typed?.confirmation).toBe(confirmation.packet);
  await tablet.as.mutation(api.encryption.accept_epoch, await acceptance(proposal, tablet.phone));
  expect(await directory(bob)).not.toHaveProperty("private_invite");
  await denied(bob.as.mutation(api.typedInvites.exchange, confirmation));
});

test("expiry between the reply and the confirmation closes the route for both phones and refuses every later step", async () => {
  const { alice, bob, addr, offer, reply, confirmation, expires } = await joined();
  await bob.as.mutation(api.typedInvites.exchange, offer);
  await alice.as.mutation(api.typedInvites.exchange, reply);
  vi.setSystemTime(new Date(expires));
  await denied(bob.as.mutation(api.typedInvites.exchange, confirmation));
  await denied(bob.as.mutation(api.typedInvites.exchange, offer));
  await denied(alice.as.mutation(api.typedInvites.exchange, reply));
  for (const person of [alice, bob]) {
    await denied(person.as.mutation(api.typedInvites.exchange, await signed(person, addr, "fail", "-")));
    expect(await directory(person)).not.toHaveProperty("private_invite");
  }
});

test("an issuer rotation after the reply closes the route for both phones, including for the new installation", async () => {
  const { alice, bob, addr, offer, reply, confirmation } = await joined();
  await bob.as.mutation(api.typedInvites.exchange, offer);
  await alice.as.mutation(api.typedInvites.exchange, reply);
  const next = await makeVault(alice, alice.account);
  await alice.as.mutation(api.encryption.replace_vault, await replacement(alice, next, "rotate"));
  await denied(bob.as.mutation(api.typedInvites.exchange, confirmation));
  await denied(next.as.mutation(api.typedInvites.exchange, await signed(next, addr, "reply", reply.packet)));
  await denied(next.as.mutation(api.typedInvites.exchange, await signed(next, addr, "fail", "-")));
  for (const person of [alice, bob]) expect(await directory(person)).not.toHaveProperty("private_invite");
});
