import type { FunctionArgs } from "convex/server";
import { afterEach, beforeEach, expect, test, vi } from "vitest";
import { api } from "./_generated/api";
import {
  acceptance, accountText, challenge, claim, creation, epochText, installation, makePeriod, makeVault, note, paired,
  replacement, request,
} from "./encryptionTrust.testing";
import { sha256Hex } from "./lib/crypto";
import { newUuid } from "./lib/ids";
import { locationPreference } from "./lib/locationPause";
import { nowIso } from "./lib/time";
import { failure } from "./media.testing";
import { createSignedInUser, newTest, type TestConvex } from "./test.setup";

type Certificate = FunctionArgs<typeof api.encryption.enroll_device>["device"];
type Receipt = FunctionArgs<typeof api.encryption.restore_archives>["records"][number];
type Vault = Awaited<ReturnType<typeof makeVault>>;
type Period = Awaited<ReturnType<typeof makePeriod>>;
type Item = NonNullable<FunctionArgs<typeof api.encryption.restore_epoch>["history"]>[number];
type Evidence = Pick<Item, "sender_evidence" | "acceptance_evidence">;

beforeEach(() => {
  vi.useFakeTimers();
  vi.stubEnv("INVITE_CODE_PEPPER", "synthetic-encryption-repair");
  vi.stubEnv("PAEONIA_LEGACY_UNENROLLED", undefined);
});
afterEach(() => {
  vi.useRealTimers();
  vi.unstubAllEnvs();
});

async function refused(result: Promise<unknown>) {
  expect(await failure(result)).toMatchObject({ code: "42501" });
}

async function change(previous: Vault, next: Vault, method: Parameters<typeof replacement>[2]): Promise<Receipt> {
  const { account, device, authorization, proof } = await replacement(previous, next, method);
  const evidence = { kind: authorization.kind, device_id: device.id, proof };
  if (authorization.kind === "rotate") {
    return { account, device, evidence: { ...evidence, previous_device_id: authorization.device_id,
      previous_signature: authorization.signature } };
  }
  if (typeof method === "object") {
    return { account, device, evidence: { ...evidence, request_hash: await sha256Hex(challenge(method)) } };
  }
  return { account, device, evidence };
}

async function signed(records: Receipt[], by: Vault) {
  const digests = [];
  for (const { account, device, evidence: e, previous_device } of records) {
    const item = [await sha256Hex(accountText(account)), account.signature, device.certificate, e.kind,
      e.proof, e.previous_device_id ?? "-", e.previous_signature ?? "-", e.request_hash ?? "-"];
    if (previous_device) item.push(previous_device.certificate);
    digests.push(await sha256Hex(item.join(".")));
  }
  return { records, proof: await by.issuer.sign(["repair1", ...digests].join(".")) };
}

async function accepted(period: Period, recipient: Vault): Promise<Item> {
  const result = await acceptance(period, recipient.phone);
  return { ...period.epoch, accepted_by: result.device_id, acceptance: result.signature };
}

function evidenceFields({ sender_evidence, acceptance_evidence }: Evidence) {
  return sender_evidence || acceptance_evidence
    ? [sender_evidence?.certificate ?? "-", acceptance_evidence?.certificate ?? "-"] : [];
}

async function restore(period: Period, restorer: Vault, recipient: Vault, history: Item[], evidence: Evidence = {}) {
  const signed = await acceptance(period, recipient.phone);
  const parts = await Promise.all(history.map(async item => [
    await sha256Hex(epochText(item)), item.signature, item.accepted_by ?? "-", item.acceptance ?? "-",
    ...evidenceFields(item),
  ].join(".")));
  const proof = await restorer.phone.sign([
    "restore1", await sha256Hex(epochText(period.epoch)), signed.device_id, signed.signature,
    restorer.phone.device.id, ...(parts.length ? [await sha256Hex(parts.join("."))] : []), ...evidenceFields(evidence),
  ].join("."));
  return { epoch: { ...period.epoch, ...evidence }, accepted_by: signed.device_id, acceptance: signed.signature,
    device_id: restorer.phone.device.id, proof, ...(history.length ? { history } : {}) };
}

async function secondary(t: TestConvex, owner: Vault) {
  const phone = await installation(owner.account);
  const pending = await request(owner, phone, "personal");
  const enrollment = await claim(pending, phone, owner.issuer);
  await owner.as.mutation(api.encryption.enroll_device, enrollment);
  const id = await t.run(async ctx => {
    const device = await ctx.db.query("encryption_devices")
      .withIndex("by_uuid", q => q.eq("id", phone.device.id)).unique();
    if (!device) throw new Error("Phone was not enrolled");
    return device._id;
  });
  return {
    user: { ...owner, phone }, certificate: enrollment.device,
    revoke: () => t.run(ctx => ctx.db.patch(id, { revoked_at: nowIso() })),
    rewind: () => t.run(async ctx => {
      const row = await ctx.db.query("encryption_requests").withIndex("by_uuid", q => q.eq("id", pending.id)).unique();
      if (row) await ctx.db.delete(row._id);
      await ctx.db.delete(id);
    }),
  };
}

// Keep the original signing key, changing one claim at a time. Each certificate
// carries a fresh issuer signature, as does each enclosing repair request.
async function mismatchedCertificates(owner: Vault, other: Vault) {
  const device = owner.phone.device;
  const issue = async (fields: Partial<typeof device>, issuer = owner.issuer) =>
    (await creation({ ...owner, issuer, phone: { ...owner.phone, device: { ...device, ...fields } } })).device;
  return Promise.all([
    issue({ id: newUuid() }), issue({ user_id: other.userId }), issue({ archive_id: other.account.archive_id }),
    issue({}, other.issuer),
  ]);
}

test("a restored rotation preserves the missing signer as a retired device", async () => {
  const { t, alice, bob } = await paired();
  const second = await secondary(t, alice);
  const next = await makeVault(alice, alice.account);
  const record = await change(second.user, next, "rotate");
  const receipt = { ...record, previous_device: second.certificate };
  const valid = await signed([receipt], next);
  const apply = (command: typeof valid) => alice.as.mutation(api.encryption.restore_archives, command);
  await refused(apply(valid));
  await second.revoke();
  await refused(apply(valid));
  await refused(apply(await signed([record], next)));
  await second.rewind();
  const original = await alice.as.query(api.encryption.directory_state, {});
  const omitted = await signed([record], next);
  await refused(apply(omitted));
  await refused(apply({ ...valid, proof: omitted.proof }));
  for (const previous_device of await mismatchedCertificates(second.user, bob)) {
    await refused(apply(await signed([{ ...record, previous_device }], next)));
  }
  const reset = await change(second.user, next, "abandon");
  await refused(apply(await signed([{ ...reset, previous_device: second.certificate }], next)));
  const invalid = { ...receipt, evidence: { ...record.evidence, proof: reset.evidence.proof } };
  await refused(apply(await signed([invalid], next)));
  const last = await makeVault(alice, next.account);
  const rotation = await change(next, last, "rotate");
  const invalidTail = { ...rotation, evidence: {
    ...rotation.evidence, previous_signature: record.evidence.previous_signature,
  } };
  await refused(apply(await signed([receipt, invalidTail], last)));
  expect(await alice.as.query(api.encryption.directory_state, {})).toEqual(original);
  await apply(valid);
  const { account } = await alice.as.query(api.encryption.directory_state, {});
  expect(account.devices.find(d => d.id === second.certificate.id)?.revoked_at).toBeDefined();
  expect(account.devices.filter(d => !d.revoked_at).map(d => d.id)).toEqual([next.phone.device.id]);
});

test.each(["proposal", "acceptance", "acceptance of a pending proposal"])(
  "restoring a missing phone's %s does not re-enroll it", async role => {
    const { t, alice, bob, coupleId } = await paired({ accepted: false });
    const second = await secondary(t, bob);
    const sender = role === "proposal";
    const period = sender
      ? await makePeriod(second.user, alice, coupleId)
      : await makePeriod(alice, second.user, coupleId);
    const recipient = sender ? alice : second.user;
    const witness = (device: Certificate) => sender ? { sender_evidence: device } : { acceptance_evidence: device };
    const evidence = witness(second.certificate);
    if (role === "acceptance of a pending proposal") {
      await alice.as.mutation(api.encryption.propose_epoch, { epoch: period.epoch });
    }
    const valid = await restore(period, alice, recipient, [], evidence);
    const apply = (command: typeof valid) => alice.as.mutation(api.encryption.restore_epoch, command);
    await refused(apply(valid));
    await second.revoke();
    await refused(apply(valid));
    await refused(apply(await restore(period, alice, recipient, [])));
    await second.rewind();
    const original = await alice.as.query(api.encryption.directory_state, {});
    const omitted = await restore(period, alice, recipient, []);
    await refused(apply(omitted));
    await refused(apply({ ...omitted, epoch: valid.epoch }));
    const fromMissingPhone = await restore(period, second.user, recipient, [], evidence);
    await refused(bob.as.mutation(api.encryption.restore_epoch, fromMissingPhone));
    for (const wrong of await mismatchedCertificates(second.user, alice)) {
      await refused(apply(await restore(period, alice, recipient, [], witness(wrong))));
    }
    expect(await alice.as.query(api.encryption.directory_state, {})).toEqual(original);
    await apply(valid);
    const { account, epochs } = await bob.as.query(api.encryption.directory_state, {});
    expect(epochs).toMatchObject([{ ...evidence, id: period.epoch.id, acceptance: valid.acceptance }]);
    expect(account.devices.map(d => d.id)).toEqual([bob.phone.device.id]);
    await refused(bob.as.mutation(api.stories.set_note, await note(second.user, period)));
    const live = await note(bob, period);
    expect(await bob.as.mutation(api.stories.set_note, live)).toMatchObject({ text: live.p_text });
  },
);

test("both missing historical signers stay out of the directory, even after a failed repair and retry", async () => {
  const { t, alice, bob, coupleId, period } = await paired();
  const middle = await makeVault(alice, alice.account);
  const latest = await makeVault(alice, middle.account);
  await alice.as.mutation(api.encryption.replace_vault, await replacement(alice, middle, "rotate"));
  const sender = await secondary(t, middle);
  const receiver = await secondary(t, bob);
  const second = await makePeriod(sender.user, receiver.user, coupleId, period);
  const earlier = await accepted(second, receiver.user);
  const evidence = { sender_evidence: sender.certificate, acceptance_evidence: receiver.certificate };
  const history = { ...earlier, ...evidence };
  await sender.rewind();
  await receiver.rewind();
  await alice.as.mutation(api.encryption.replace_vault, await replacement(middle, latest, "rotate"));
  const final = await makePeriod(latest, bob, coupleId, second);
  const apply = (command: Awaited<ReturnType<typeof restore>>) =>
    alice.as.mutation(api.encryption.restore_epoch, command);
  const before = await bob.as.query(api.encryption.directory_state, {});
  const omitted = await restore(final, latest, bob, [earlier]);
  await refused(apply({ ...omitted, history: [history] }));
  for (const invalid of [
    { ...history, sender_evidence: undefined }, { ...history, acceptance_evidence: undefined },
    { ...history, sender_evidence: receiver.certificate }, { ...history, acceptance_evidence: sender.certificate },
    { ...history, accepted_by: undefined, acceptance: undefined },
  ]) {
    await refused(apply(await restore(final, latest, bob, [invalid])));
  }
  // Even valid history rolls back if the new head doesn't extend that history.
  const fork = await makePeriod(latest, bob, coupleId, period);
  await refused(apply(await restore(fork, latest, bob, [history])));
  expect(await bob.as.query(api.encryption.directory_state, {})).toEqual(before);
  // The recipient signed both agreements from the same phone. Its certificate
  // remains separate from the active device list across the whole repair.
  const current = { acceptance_evidence: receiver.certificate };
  const command = await restore(final, latest, receiver.user, [history], current);
  await apply(command);
  const state = await bob.as.query(api.encryption.directory_state, {});
  expect(state.epochs.map(e => e.id)).toEqual([period.epoch.id, second.epoch.id, final.epoch.id]);
  expect(state.epochs[1]).toMatchObject({ ...history, ended_at: expect.any(String) });
  expect(state.epochs[2]).toMatchObject({ ...current, acceptance: command.acceptance });
  expect(state.epochs[2]?.ended_at).toBeUndefined();
  expect(state.account.devices).toEqual(before.account.devices);
  expect(state.partner?.devices).toEqual(before.partner?.devices);
});

test("two rotations restore atomically with only the last installation active and the missing agreement ended", async () => {
  const { alice, bob, coupleId, period } = await paired();
  const middle = await makeVault(alice, alice.account);
  const latest = await makeVault(alice, middle.account);
  const second = await makePeriod(middle, bob, coupleId, period);
  const final = await makePeriod(latest, bob, coupleId, second);
  const first = await change(alice, middle, "rotate");
  const last = await change(middle, latest, "rotate");
  const records = [first, last];
  const valid = await signed(records, latest);
  const repair = (command: typeof valid) => alice.as.mutation(api.encryption.restore_archives, command);
  await refused(bob.as.mutation(api.encryption.restore_archives, valid));
  await refused(repair(await signed(records, middle)));
  await refused(repair(await signed([last], latest)));
  await refused(repair(await signed([first, { ...last, evidence: { ...last.evidence,
    previous_signature: first.evidence.previous_signature } }], latest)));
  const original = await alice.as.query(api.encryption.directory_state, {});
  expect(original.account.accounts).toHaveLength(1);
  expect(original.epochs[0]?.ended_at).toBeUndefined();
  await repair(valid);
  await refused(repair(valid));
  const updated = await alice.as.query(api.encryption.directory_state, {});
  expect(updated.account.accounts).toHaveLength(3);
  expect(updated.account.devices.filter(d => !d.revoked_at).map(d => d.id)).toEqual([latest.phone.device.id]);
  expect(updated.epochs[0]?.ended_at).toBeDefined();

  const intermediate = await accepted(second, bob);
  const apply = (command: Awaited<ReturnType<typeof restore>>) => alice.as.mutation(api.encryption.restore_epoch, command);
  const right = await restore(final, latest, bob, [intermediate]);
  await refused(apply(await restore(final, latest, bob, [{ ...intermediate, couple_id: newUuid() }])));
  await refused(apply(await restore(final, latest, bob, [{ ...intermediate, acceptance: final.epoch.signature }])));
  await refused(apply({ ...right, proof: first.evidence.proof }));
  expect((await alice.as.query(api.encryption.directory_state, {})).epochs).toHaveLength(1);
  await apply(right);
  await refused(apply(right));
  const state = await bob.as.query(api.encryption.directory_state, {});
  expect(state.epochs.map(e => e.id)).toEqual([period.epoch.id, second.epoch.id, final.epoch.id]);
  expect(state.epochs.filter(e => !e.ended_at).map(e => e.id)).toEqual([final.epoch.id]);
  expect(state.epochs[1]?.acceptance).toBe(intermediate.acceptance);
});

test("a lost account between two agreements invalidates consent present in the restored snapshot", async () => {
  const { t, alice, bob, coupleId, period } = await paired();
  const middle = await makeVault(alice, alice.account);
  const latest = await makeVault(alice, middle.account);
  const second = await makePeriod(middle, bob, coupleId, period);
  const final = await makePeriod(latest, bob, coupleId, second);
  const now = nowIso();
  await t.run(ctx => ctx.db.insert("location_sharing_preferences", {
    couple_id: coupleId, user_id: alice.userId, source: "settings_toggle", is_enabled: true,
    choice_at: now, enabled_at: now, updates_while_closed: true, consent_version: "location-sharing-v4",
    created_at: now, updated_at: now,
  }));
  await alice.as.mutation(api.encryption.restore_archives, await signed([
    await change(alice, middle, "abandon"), await change(middle, latest, "rotate"),
  ], latest));
  const choice = () => t.run(ctx => locationPreference(ctx, coupleId, alice.userId));
  expect((await choice())?.is_enabled).toBe(true);
  await alice.as.mutation(api.encryption.restore_epoch, await restore(final, latest, bob, [await accepted(second, bob)]));
  expect((await choice())?.is_enabled).toBe(false);
});

test("a repaired reset must bind the pinned creation and cannot change its installation evidence", async () => {
  const t = newTest();
  const user = await createSignedInUser(t);
  const old = await makeVault(user);
  const current = await makeVault(user, old.account);
  const { account, device, proof } = await creation(old);
  const root: Receipt = { account, device, evidence: { kind: "create", proof, device_id: device.id } };
  const reset = await change(old, current, "abandon");
  const install = async (records: Receipt[]) => user.as.mutation(api.encryption.restore_archives, await signed(records, current));
  await refused(install([reset]));
  await refused(install([root, { ...reset, evidence: { ...reset.evidence, kind: "rotate" } }]));
  await refused(install([root, { ...reset, evidence: { ...reset.evidence, device_id: newUuid() } }]));
  expect((await user.as.query(api.encryption.directory_state, {})).account.accounts).toEqual([]);
  await install([root, reset]);
  const state = await user.as.query(api.encryption.directory_state, {});
  expect(state.account.installation).toEqual(reset.evidence);
  expect(state.account.devices.filter(d => !d.revoked_at)).toHaveLength(1);
});

test("a release receipt restores only its owner's new account, never an expired grant or request", async () => {
  const { t, alice, period } = await paired();
  const next = await makeVault(alice, alice.account);
  const original = await request(alice, next.phone, "released");
  const record = await change(alice, next, original);
  await alice.as.mutation(api.encryption.decline_device, { id: original.id });
  const install = async (item: Receipt) => alice.as.mutation(api.encryption.restore_archives, await signed([item], next));
  await refused(install({ ...record, evidence: { ...record.evidence, request_hash: "0".repeat(64) } }));
  await refused(install({ ...record, evidence: { ...record.evidence, request_hash: undefined } }));
  await install(record);
  const state = await alice.as.query(api.encryption.directory_state, {});
  expect(state.account.history_id).toBeUndefined();
  expect(state.account.history_update).toBeUndefined();
  expect(state.account.installation).toEqual(record.evidence);
  expect(state.epochs.find(e => e.id === period.epoch.id)?.ended_at).toBeDefined();
  await refused(alice.as.query(api.encryption.device_request, { id: original.id }));
  // A previously installed head can predate repair receipts. Its signed
  // account is still readable, but without the original challenge hash
  // there is no replacement command a phone can independently verify.
  await t.run(async ctx => {
    const head = await ctx.db.query("encryption_accounts")
      .withIndex("by_user_current", q => q.eq("user_id", alice.userId).eq("superseded_at", undefined)).unique();
    if (!head?.installation) throw new Error("missing installation");
    await ctx.db.patch(head._id, { installation: { ...head.installation, request_hash: undefined } });
  });
  const earlier = await alice.as.query(api.encryption.directory_state, {});
  expect(earlier.account.installation).toBeUndefined();
  expect(earlier.account.accounts).toEqual(state.account.accounts);
  expect(earlier.account.devices).toEqual(state.account.devices);
});
