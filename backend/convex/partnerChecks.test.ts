import { afterEach, beforeEach, expect, test, vi } from "vitest";
import { api } from "./_generated/api";
import { b64 } from "./encryption.testHelpers";
import { makeVault, paired, provision, replacement } from "./encryptionTrust.testing";
import { getByUuid } from "./lib/db";
import { newUuid } from "./lib/ids";
import { reopenCouple } from "./lib/relationshipRestore";
import { nowIso } from "./lib/time";
import { failure, op } from "./media.testing";
import { drainRateLimit } from "./test.setup";

beforeEach(() => {
  vi.useFakeTimers();
  vi.stubEnv("INVITE_CODE_PEPPER", "synthetic-partner-checks");
  vi.stubEnv("PAEONIA_LEGACY_UNENROLLED", undefined);
});

afterEach(() => {
  vi.useRealTimers();
  vi.unstubAllEnvs();
});

type Vault = Awaited<ReturnType<typeof makeVault>>;
const packet = (length = 29) => b64(crypto.getRandomValues(new Uint8Array(length)).buffer);
const denied = async (p: Promise<unknown>) => expect(await failure(p)).toMatchObject({ code: "42501" });

async function fixture(accepted = false) {
  const pair = await paired({ accepted });
  const channel = { couple_id: pair.coupleId, scope: "a".repeat(64) };
  const rows = () => pair.t.run(ctx => ctx.db.query("partner_check_choices").collect());
  return { ...pair, channel, rows };
}

type Channel = { couple_id: string; scope: string };

async function signed(user: Vault, channel: Channel, id: string, body: string) {
  const device_id = user.phone.device.id;
  const text = ["partner-check1", channel.couple_id, channel.scope, id, device_id, body].join(".");
  return { ...channel, id, device_id, signature: await user.phone.sign(text) };
}

async function pick(user: Vault, channel: Channel, sealed = packet(), id = newUuid()) {
  const args = await signed(user, channel, id, sealed);
  return { args: { ...args, sealed }, result: { choice: { id, device_id: args.device_id, sealed } } };
}

test.each([false, true])("the first choice wins on both phones without changing trust (accepted %s)", async accepted => {
  const { alice, bob, channel, rows } = await fixture(accepted);
  const directory = () => alice.as.query(api.encryption.directory_state, {});
  const before = await directory();
  const a = await pick(alice, channel);
  const b = await pick(bob, channel);
  expect(await bob.as.query(api.partnerChecks.state, channel)).toEqual({ choice: null });
  expect(await alice.as.mutation(api.partnerChecks.choose, a.args)).toEqual(a.result);
  expect(await bob.as.mutation(api.partnerChecks.choose, b.args)).toEqual(a.result);
  expect(await alice.as.mutation(api.partnerChecks.choose, a.args)).toEqual(a.result);
  expect(await bob.as.query(api.partnerChecks.state, channel)).toEqual(a.result);
  expect(await rows()).toHaveLength(1);
  const dismiss = await signed(bob, channel, a.args.id, "-");
  expect(await bob.as.mutation(api.partnerChecks.clear, dismiss)).toEqual({ choice: null });
  expect(await bob.as.mutation(api.partnerChecks.choose, b.args)).toEqual(b.result);
  expect(await bob.as.mutation(api.partnerChecks.clear, dismiss)).toEqual(b.result);
  expect(await alice.as.query(api.partnerChecks.state, channel)).toEqual(b.result);
  expect(await directory()).toEqual(before);
});

test("simultaneous picks settle on a single method", async () => {
  const { alice, bob, channel, rows } = await fixture();
  const [a, b] = await Promise.all([pick(alice, channel), pick(bob, channel)]);
  const [left, right] = await Promise.all([
    alice.as.mutation(api.partnerChecks.choose, a.args), bob.as.mutation(api.partnerChecks.choose, b.args),
  ]);
  expect(left).toEqual(right);
  expect([a.result, b.result]).toContainEqual(left);
  expect(await rows()).toHaveLength(1);
});

test("a switch of methods replaces a dismissed choice and ignores the old timer", async () => {
  const { alice, bob, channel, rows, t } = await fixture();
  const first = await pick(alice, channel);
  await alice.as.mutation(api.partnerChecks.choose, first.args);
  await vi.advanceTimersByTimeAsync(300_000);
  await t.finishInProgressScheduledFunctions();
  const second = await pick(alice, channel);
  await alice.as.mutation(api.partnerChecks.clear, await signed(alice, channel, first.args.id, "-"));
  await alice.as.mutation(api.partnerChecks.choose, second.args);
  await vi.advanceTimersByTimeAsync(300_001);
  await t.finishInProgressScheduledFunctions();
  expect(await bob.as.query(api.partnerChecks.state, channel)).toEqual(second.result);
  await vi.advanceTimersByTimeAsync(300_000);
  await t.finishInProgressScheduledFunctions();
  expect(await rows()).toEqual([]);
  expect(await bob.as.query(api.partnerChecks.state, channel)).toEqual({ choice: null });
});

test("a delayed cleanup does not prolong a choice and a retry never restarts its lifetime", async () => {
  const { alice, bob, channel, rows } = await fixture();
  const first = await pick(alice, channel);
  await alice.as.mutation(api.partnerChecks.choose, first.args);
  const deadline = Date.parse((await rows())[0].expires_at);
  vi.setSystemTime(deadline - 1);
  expect(await alice.as.mutation(api.partnerChecks.choose, first.args)).toEqual(first.result);
  vi.setSystemTime(deadline);
  expect(await bob.as.query(api.partnerChecks.state, channel)).toEqual({ choice: null });
  const other = await pick(bob, channel);
  expect(await bob.as.mutation(api.partnerChecks.choose, other.args)).toEqual(other.result);
  expect(await rows()).toHaveLength(1);
});

test("another screen cannot read or dismiss the active choice or flood the couple with scopes", async () => {
  const { alice, bob, channel, rows, t } = await fixture();
  const first = await pick(alice, channel);
  await alice.as.mutation(api.partnerChecks.choose, first.args);
  const other = { ...channel, scope: "b".repeat(64) };
  expect(await bob.as.query(api.partnerChecks.state, other)).toEqual({ choice: null });
  expect(await bob.as.mutation(api.partnerChecks.clear, await signed(bob, other, first.args.id, "-"))).toEqual({ choice: null });
  for (const prefix of ["b", "c", "d"]) {
    const next = await pick(bob, { ...channel, scope: prefix.repeat(64) });
    expect(await bob.as.mutation(api.partnerChecks.choose, next.args)).toEqual(next.result);
  }
  const more = await pick(bob, { ...channel, scope: "e".repeat(64) });
  expect(await failure(bob.as.mutation(api.partnerChecks.choose, more.args))).toMatchObject({ code: "53300" });
  expect(await rows()).toHaveLength(4);
  expect(await bob.as.query(api.partnerChecks.state, channel)).toEqual(first.result);
  const dismiss = await signed(alice, channel, first.args.id, "-");
  await drainRateLimit(t, "partnerCheckChoice", alice.userId);
  expect(await alice.as.mutation(api.partnerChecks.choose, first.args)).toEqual(first.result);
  await alice.as.mutation(api.partnerChecks.clear, dismiss);
  expect(await failure(alice.as.mutation(api.partnerChecks.choose, first.args))).toMatchObject({ code: "53300" });
});

test("a current device must sign every field and a choice signature cannot cancel a check", async () => {
  const { alice, bob, t, channel } = await fixture();
  const outsider = await provision(t);
  const a = await pick(alice, channel);
  await denied(outsider.as.query(api.partnerChecks.state, channel));
  await denied(outsider.as.mutation(api.partnerChecks.choose, a.args));
  await denied(bob.as.mutation(api.partnerChecks.choose, a.args));
  await denied(alice.as.mutation(api.partnerChecks.choose, { ...a.args, id: newUuid() }));
  await denied(alice.as.mutation(api.partnerChecks.choose, { ...a.args, device_id: bob.phone.device.id }));
  await denied(alice.as.mutation(api.partnerChecks.choose, { ...a.args, sealed: packet() }));
  await denied(alice.as.mutation(api.partnerChecks.choose, { ...a.args, scope: "b".repeat(64) }));
  await denied(alice.as.mutation(api.partnerChecks.choose, (await pick(alice, { ...channel, couple_id: newUuid() })).args));
  await denied(alice.as.mutation(api.partnerChecks.choose, (await pick(alice, { ...channel, scope: "A".repeat(64) })).args));
  await denied(alice.as.mutation(api.partnerChecks.choose, (await pick(alice, channel, packet(), "A".repeat(32))).args));
  await denied(alice.as.mutation(api.partnerChecks.choose, (await pick(alice, channel, packet(28))).args));
  await denied(alice.as.mutation(api.partnerChecks.choose, (await pick(alice, channel, packet(30))).args));
  await alice.as.mutation(api.partnerChecks.choose, a.args);
  const clearArgs = await signed(alice, channel, a.args.id, "-");
  await denied(alice.as.mutation(api.partnerChecks.clear, { ...clearArgs, signature: a.args.signature }));
  await denied(bob.as.mutation(api.partnerChecks.clear, clearArgs));
  await denied(alice.as.mutation(api.partnerChecks.choose, { ...a.args, signature: packet(64) }));
  expect(await bob.as.query(api.partnerChecks.state, channel)).toEqual(a.result);
});

test("replacing either archive discards the choice and the old signer cannot retry or clear", async () => {
  const { alice, bob, channel, rows } = await fixture();
  const a = await pick(alice, channel);
  await alice.as.mutation(api.partnerChecks.choose, a.args);
  const next = await makeVault(bob, bob.account);
  await bob.as.mutation(api.encryption.replace_vault, await replacement(bob, next, "rotate"));
  expect(await rows()).toEqual([]);
  expect(await alice.as.query(api.partnerChecks.state, channel)).toEqual({ choice: null });
  await denied(bob.as.mutation(api.partnerChecks.choose, (await pick(bob, channel)).args));
  const fresh = await pick(next, channel);
  expect(await next.as.mutation(api.partnerChecks.choose, fresh.args)).toEqual(fresh.result);
  await denied(bob.as.mutation(api.partnerChecks.clear, await signed(bob, channel, fresh.args.id, "-")));
  expect(await alice.as.query(api.partnerChecks.state, channel)).toEqual(fresh.result);
});

test("a withdrawn signing device cannot direct the other phone, even if its row still exists", async () => {
  const { alice, bob, channel, t } = await fixture();
  const a = await pick(alice, channel);
  await alice.as.mutation(api.partnerChecks.choose, a.args);
  await t.run(async ctx => {
    const signer = await getByUuid(ctx, "encryption_devices", a.args.device_id);
    await ctx.db.patch(signer!._id, { revoked_at: nowIso() });
  });
  expect(await bob.as.query(api.partnerChecks.state, channel)).toEqual({ choice: null });
  await denied(alice.as.mutation(api.partnerChecks.choose, a.args));
  const b = await pick(bob, channel);
  expect(await bob.as.mutation(api.partnerChecks.choose, b.args)).toEqual(b.result);
  await denied(alice.as.mutation(api.partnerChecks.clear, await signed(alice, channel, b.args.id, "-")));
});

test.each(["separate", "delete", "block"])("neither side can use a choice after %s", async action => {
  const { alice, bob, channel, rows, t, coupleId } = await fixture();
  const a = await pick(alice, channel);
  await alice.as.mutation(api.partnerChecks.choose, a.args);
  if (action === "block") {
    await t.run(async ctx => {
      const couple = await getByUuid(ctx, "couples", coupleId);
      await ctx.db.insert("relationship_blocks", {
        id: newUuid(), pair_id: couple!.pair_id, blocked_by_user_id: bob.userId,
        blocked_user_id: alice.userId, created_at: nowIso(),
      });
    });
  } else if (action === "delete") {
    await bob.as.mutation(api.identity.request_account_deletion, {});
  } else {
    await bob.as.mutation(api.relationship.leave_relationship, op());
  }
  await denied(bob.as.query(api.partnerChecks.state, channel));
  await denied(alice.as.query(api.partnerChecks.state, channel));
  await denied(alice.as.mutation(api.partnerChecks.choose, a.args));
  if (action !== "block") expect(await rows()).toEqual([]);
  if (action === "separate") {
    await t.run(async ctx => reopenCouple(ctx, (await getByUuid(ctx, "couples", coupleId))!, alice.userId));
    expect(await alice.as.query(api.partnerChecks.state, channel)).toEqual({ choice: null });
  }
});
