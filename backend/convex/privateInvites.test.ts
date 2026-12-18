import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api, internal } from "./_generated/api";
import { acceptance, creation, makePeriod, makeVault, provision, replacement } from "./encryptionTrust.testing";
import { getByUuid } from "./lib/db";
import { newUuid } from "./lib/ids";
import { failure, op } from "./media.testing";
import { createSignedInUser, grantLifetime, newTest, revokeInvite, type TestUser } from "./test.setup";

beforeEach(() => {
  vi.useFakeTimers();
  vi.stubEnv("INVITE_CODE_PEPPER", "synthetic-invite-test-pepper");
});

afterEach(() => {
  vi.useRealTimers();
  vi.unstubAllEnvs();
});

const directory = (user: TestUser) => user.as.query(api.encryption.directory_state, {});
const join = api.pairing.accept_pairing_invite;
const create = api.pairing.create_pairing_invite;
const request = (invite: { invite_id: string; invite_code: string }) => ({
  ...op(), p_invite_code: invite.invite_code, p_private_invite_id: invite.invite_id,
});

async function pending() {
  const t = newTest({ enforceLimits: true });
  const alice = await provision(t);
  const bob = await provision(t);
  await grantLifetime(t, alice.userId);
  const expires = new Date(Date.now() + 60_000).toISOString();
  const invite = await alice.as.mutation(create, { ...op(), p_expires_at: expires });
  const args = request(invite);
  const expected = {
    id: invite.invite_id, inviter_id: alice.userId, joiner_id: bob.userId, expires_at: expires,
  };
  return { t, alice, bob, invite, args, expected };
}

async function accepted() {
  const setup = await pending();
  const { couple_id } = await setup.bob.as.mutation(join, setup.args);
  if (!couple_id) throw new Error("Expected a new couple");
  return { ...setup, coupleId: couple_id };
}

describe("private invitation eligibility", () => {
  test("only the two members see the accepted invite, through their first signed exchange", async () => {
    const { t, alice, bob, args, expected } = await pending();
    const other = await provision(t);
    await bob.as.mutation(api.pairing.preview_pairing_invite, { p_invite_code: args.p_invite_code });
    for (const person of [alice, bob]) expect(await directory(person)).not.toHaveProperty("private_invite");
    const result = await bob.as.mutation(join, { ...args, p_private_invite_id: expected.id.toUpperCase() });
    expect(result.couple_id).toBeTruthy();
    expect(await bob.as.mutation(join, args)).toEqual(result);
    for (const person of [alice, bob]) expect((await directory(person)).private_invite).toEqual(expected);
    expect(await other.as.mutation(join, { ...args, ...op() })).toMatchObject({ couple_id: null, refusal: expect.any(String) });
    expect(await directory(other)).not.toHaveProperty("private_invite");
    const proposal = await makePeriod(bob, alice, result.couple_id!);
    await bob.as.mutation(api.encryption.propose_epoch, { epoch: proposal.epoch });
    expect((await directory(alice)).private_invite).toEqual(expected);
    await alice.as.mutation(api.encryption.accept_epoch, await acceptance(proposal, alice.phone));
    expect((await directory(bob)).private_invite).toEqual(expected);
  });

  test("an old client can pair and retry but an ID added later cannot enable verification", async () => {
    const { alice, bob, args } = await pending();
    const legacy = { ...op(), p_invite_code: args.p_invite_code };
    const result = await bob.as.mutation(join, legacy);
    expect(result.couple_id).toBeTruthy();
    expect(await bob.as.mutation(join, legacy)).toEqual(result);
    expect(await failure(bob.as.mutation(join, { ...legacy, p_private_invite_id: args.p_private_invite_id })))
      .toMatchObject({ code: "23505" });
    expect(await bob.as.mutation(join, args)).toEqual(result);
    expect(await directory(alice)).not.toHaveProperty("private_invite");
  });

  test.each(["inviter", "joiner"])("enrolling the %s after a mixed-client join cannot retroactively qualify", async missing => {
    const t = newTest();
    const old = await makeVault(await createSignedInUser(t));
    const current = await provision(t);
    const [alice, bob] = missing === "inviter" ? [old, current] : [current, old];
    await grantLifetime(t, alice.userId);
    const invite = await alice.as.mutation(create, op());
    expect((await bob.as.mutation(join, request(invite))).couple_id).toBeTruthy();
    await old.as.mutation(api.encryption.create_vault, await creation(old));
    for (const person of [alice, bob]) expect(await directory(person)).not.toHaveProperty("private_invite");
  });

  test("rotated, mismatched and malformed IDs cannot claim the current code", async () => {
    const { alice, bob, invite, args } = await pending();
    const next = await alice.as.mutation(api.pairing.rotate_pairing_invite, {
      ...op(), p_current_invite_id: invite.invite_id,
    });
    expect((await bob.as.mutation(join, args)).couple_id).toBeNull();
    const valid = request(next);
    const mismatch = { ...valid, p_private_invite_id: invite.invite_id };
    expect(await bob.as.mutation(join, mismatch)).toMatchObject({ couple_id: null, refusal: expect.any(String) });
    expect(await failure(bob.as.mutation(join, valid))).toMatchObject({ code: "23505" });
    expect(await failure(bob.as.mutation(join, { ...valid, ...op(), p_private_invite_id: "invalid" })))
      .toMatchObject({ code: "22P02" });
    expect((await bob.as.mutation(join, request(next))).couple_id).toBeTruthy();
    expect((await directory(alice)).private_invite?.id).toBe(next.invite_id);
  });

  test("the winning invitation alone is visible when both partners created a code", async () => {
    const { t, alice, bob, args, expected } = await pending();
    await grantLifetime(t, bob.userId);
    const competing = await bob.as.mutation(create, op());
    expect((await bob.as.mutation(join, args)).couple_id).toBeTruthy();
    expect((await alice.as.mutation(join, request(competing))).couple_id).toBeNull();
    for (const person of [alice, bob]) expect((await directory(person)).private_invite).toEqual(expected);
  });

  test("the deadline stops pending and accepted invites without waiting for a cron job", async () => {
    const fresh = await pending();
    const { alice, bob, args, expected, coupleId } = await accepted();
    vi.setSystemTime(new Date(expected.expires_at));
    expect((await fresh.bob.as.mutation(join, fresh.args)).couple_id).toBeNull();
    expect((await bob.as.mutation(join, args)).couple_id).toBe(coupleId);
    for (const person of [alice, bob]) expect(await directory(person)).not.toHaveProperty("private_invite");
  });

  test("revoking the underlying invite removes it from both directories", async () => {
    const { t, alice, bob, invite } = await accepted();
    await revokeInvite(t, invite.invite_id);
    for (const person of [alice, bob]) expect(await directory(person)).not.toHaveProperty("private_invite");
  });

  test("a partial membership or inactive peer hides the invite", async () => {
    const { t, alice, bob, coupleId } = await accepted();
    const member = await t.run(ctx => ctx.db.query("couple_members").withIndex("by_couple_id_user_id",
      q => q.eq("couple_id", coupleId).eq("user_id", bob.userId)).unique());
    const now = new Date().toISOString();
    await t.run(ctx => ctx.db.patch(member!._id, { left_at: now }));
    expect(await directory(alice)).not.toHaveProperty("private_invite");
    await t.run(async ctx => {
      await ctx.db.patch(member!._id, { left_at: undefined });
      const user = await getByUuid(ctx, "users", bob.userId);
      await ctx.db.patch(user!._id, { banned_at: now });
    });
    expect(await directory(alice)).not.toHaveProperty("private_invite");
  });

  test("an inviter's manual proposal cannot be treated as the joiner's proof", async () => {
    const { alice, bob, coupleId } = await accepted();
    const manual = await makePeriod(alice, bob, coupleId);
    await alice.as.mutation(api.encryption.propose_epoch, { epoch: manual.epoch });
    expect(await directory(bob)).not.toHaveProperty("private_invite");
    await bob.as.mutation(api.encryption.accept_epoch, await acceptance(manual, bob.phone));
    expect((await directory(alice)).epochs[0].accepted_by).toBe(bob.phone.device.id);
  });

  test("an ended first epoch stays ineligible through a subsequent proposal", async () => {
    const { t, alice, bob, coupleId } = await accepted();
    const first = await makePeriod(bob, alice, coupleId);
    await bob.as.mutation(api.encryption.propose_epoch, { epoch: first.epoch });
    await t.run(async ctx => {
      const stored = await getByUuid(ctx, "encryption_epochs", first.epoch.id);
      await ctx.db.patch(stored!._id, { ended_at: new Date().toISOString() });
    });
    expect(await directory(alice)).not.toHaveProperty("private_invite");
    const second = await makePeriod(bob, alice, coupleId, first);
    await bob.as.mutation(api.encryption.propose_epoch, { epoch: second.epoch });
    expect(await directory(alice)).not.toHaveProperty("private_invite");
  });

  test.each(["inviter", "joiner"])("replacing the %s's keys before an epoch retires eligibility", async who => {
    const { alice, bob, args, coupleId } = await accepted();
    const changed = who === "inviter" ? alice : bob;
    const next = await makeVault(changed, changed.account);
    await changed.as.mutation(api.encryption.replace_vault, await replacement(changed, next, "rotate"));
    expect((await bob.as.mutation(join, { ...args, ...op() })).couple_id).toBe(coupleId);
    for (const person of [alice, bob]) expect(await directory(person)).not.toHaveProperty("private_invite");
  });

  test("leaving before an epoch and reopening the same couple cannot bring back either invite", async () => {
    const { alice, bob, args, coupleId } = await accepted();
    expect(await bob.as.mutation(api.relationship.leave_relationship, op())).toBe(true);
    expect(await directory(alice)).not.toHaveProperty("private_invite");
    const invite = await alice.as.mutation(create, op());
    expect(await bob.as.mutation(join, { ...request(invite), p_restore: true })).toEqual({ couple_id: null, refusal: null });
    expect(await alice.as.mutation(api.pairing.answer_relationship_restore, {
      ...op(), p_invite_id: invite.invite_id, p_requester_user_id: bob.userId, p_restore: true,
    })).toEqual({ couple_id: coupleId, restored: true });
    expect((await bob.as.mutation(join, args)).couple_id).toBe(coupleId);
    for (const person of [alice, bob]) expect(await directory(person)).not.toHaveProperty("private_invite");
  });

  test("a restore request that falls back to a new relationship still uses manual verification", async () => {
    const { alice, bob, args } = await pending();
    const result = await bob.as.mutation(join, { ...args, p_restore: true });
    expect(result.couple_id).toBeTruthy();
    expect(await directory(alice)).not.toHaveProperty("private_invite");
  });

  test("a start fresh after leaving is a new couple but still requires a manual check", async () => {
    const { alice, bob, coupleId } = await accepted();
    await bob.as.mutation(api.relationship.leave_relationship, op());
    const invite = await alice.as.mutation(create, op());
    const next = await bob.as.mutation(join, request(invite));
    expect(next.couple_id).toBeTruthy();
    expect(next.couple_id).not.toBe(coupleId);
    expect(await directory(bob)).not.toHaveProperty("private_invite");
  });
});

describe("sealed invite preview", () => {
  const sealed = "pv1." + "A".repeat(56_038);
  const set = api.pairing.set_invite_preview;
  const lookup = api.pairing.preview_pairing_invite;
  const stored = (t: Awaited<ReturnType<typeof pending>>["t"], inviteId: string) => t.run(ctx =>
    ctx.db.query("pairing_invite_secrets").withIndex("by_invite_id", q => q.eq("invite_id", inviteId)).unique());

  test("only the inviter stores a well-formed preview, and the person with the code gets it back", async () => {
    const { t, alice, bob, invite } = await pending();
    const args = { p_invite_id: invite.invite_id, p_preview: sealed };
    expect(await failure(bob.as.mutation(set, args))).toMatchObject({ code: "22023" });
    for (const bad of ["pv2.AAAA", "pv1.", "pv1.AA+A", "pv1.AA=", "pv1." + "A".repeat(64_000)]) {
      expect(await failure(alice.as.mutation(set, { ...args, p_preview: bad }))).toMatchObject({ code: "22023" });
    }
    expect(await alice.as.mutation(set, { ...args, p_invite_id: invite.invite_id.toUpperCase() }))
      .toEqual({ invite_id: invite.invite_id });
    const [preview] = await bob.as.mutation(lookup, { p_invite_code: invite.invite_code });
    expect(preview).toMatchObject({ sealed_preview: sealed, inviter_display_name: null, inviter_photo_url: null });
    expect((await stored(t, invite.invite_id))?.sealed_preview).toBe(sealed);
  });

  test("an invite that can't be joined drops its preview and takes no new one", async () => {
    const { t, alice, bob, invite, args } = await pending();
    await alice.as.mutation(set, { p_invite_id: invite.invite_id, p_preview: sealed });
    expect((await bob.as.mutation(join, args)).couple_id).toBeTruthy();
    expect((await stored(t, invite.invite_id))?.sealed_preview).toBeUndefined();
    expect(await failure(alice.as.mutation(set, { p_invite_id: invite.invite_id, p_preview: sealed })))
      .toMatchObject({ code: "22023" });
  });

  test("a new invite drops the preview of the one it replaces", async () => {
    const { t, alice, invite } = await pending();
    await alice.as.mutation(set, { p_invite_id: invite.invite_id, p_preview: sealed });
    await alice.as.mutation(create, { ...op(), p_expires_at: new Date(Date.now() + 60_000).toISOString() });
    expect((await stored(t, invite.invite_id))?.sealed_preview).toBeUndefined();
  });

  test("a lookup before the inviter sealed one says so", async () => {
    const { bob, invite } = await pending();
    const [preview] = await bob.as.mutation(lookup, { p_invite_code: invite.invite_code });
    expect(preview).toMatchObject({ sealed_preview: null });
  });
});
