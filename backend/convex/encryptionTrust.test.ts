import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api, internal } from "./_generated/api";
import { b64 } from "./encryption.testHelpers";
import {
  acceptance, activate, approval, begin, claim, creation, installation, makePeriod, makeVault,
  note, pair, paired, provision, recoverIssuer, replacement, request,
} from "./encryptionTrust.testing";
import { newUuid } from "./lib/ids";
import { failure, op } from "./media.testing";
import { createSignedInUser, grantLifetime, newTest, type TestUser } from "./test.setup";

const directory = (user: TestUser) => user.as.query(api.encryption.directory_state, {});
const readRequest = (user: TestUser, id: string) => user.as.query(api.encryption.device_request, { id });

async function denied(call: Promise<unknown>) {
  expect(await failure(call)).toMatchObject({ code: "42501" });
}

beforeEach(() => {
  vi.useFakeTimers();
  vi.stubEnv("INVITE_CODE_PEPPER", "synthetic-encryption-pairing-pepper");
  vi.stubEnv("PAEONIA_LEGACY_UNENROLLED", undefined);
});

afterEach(() => {
  vi.useRealTimers();
  vi.unstubAllEnvs();
});

describe("vault and relationship trust", () => {
  test("refuses signed accounts and installation proposals with a point outside P-256", async () => {
    const user = await createSignedInUser(newTest());
    const invalidPoint = new Uint8Array(65);
    invalidPoint[0] = 4;
    const agreement_key = b64(invalidPoint.buffer);
    const invalid = await makeVault(user, undefined, { agreement_key });
    await denied(user.as.mutation(api.encryption.create_vault, await creation(invalid)));
    const alice = await makeVault(user);
    await user.as.mutation(api.encryption.create_vault, await creation(alice));
    const phone = await installation(alice.account);
    await denied(request(user, { ...phone, device: { ...phone.device, agreement_key } }, "personal"));
    expect((await directory(user)).requests).toEqual([]);
  });

  test("checks the account, backup, device certificate and proof before installing the first vault once", async () => {
    const t = newTest();
    const alice = await makeVault(await createSignedInUser(t));
    const bob = await createSignedInUser(t);
    const valid = await creation(alice);
    const other = await makeVault(alice);
    const competing = await creation(other);

    await denied(t.query(api.encryption.directory_state, {}));
    await denied(t.mutation(api.encryption.create_vault, valid));
    await denied(bob.as.mutation(api.encryption.create_vault, valid));
    await denied(alice.as.mutation(api.encryption.create_vault, { ...valid, proof: competing.proof }));
    await denied(alice.as.mutation(api.encryption.create_vault, {
      ...valid, account: { ...valid.account, backup: competing.account.backup },
    }));
    await denied(alice.as.mutation(api.encryption.create_vault, await creation({ ...alice, issuer: other.issuer })));
    expect((await directory(alice)).account).toMatchObject({ accounts: [], devices: [] });

    await alice.as.mutation(api.encryption.create_vault, valid);
    await denied(alice.as.mutation(api.encryption.create_vault, competing));
    expect((await directory(alice)).account).toMatchObject({ accounts: [valid.account], devices: [valid.device] });
  });

  test("the first vault in an existing pair closes legacy writes and retries for both people", async () => {
    vi.stubEnv("PAEONIA_LEGACY_UNENROLLED", "1");
    const t = newTest();
    const alice = await makeVault(await createSignedInUser(t));
    const bob = await makeVault(await createSignedInUser(t));
    await grantLifetime(t, alice.userId);
    const coupleId = await pair(alice, bob);
    const legacy = { ...op(), p_text: "legacy note" };
    expect(await bob.as.mutation(api.stories.set_note, legacy)).toMatchObject({ text: legacy.p_text });
    await alice.as.mutation(api.encryption.create_vault, await creation(alice));
    await denied(bob.as.mutation(api.stories.set_note, legacy));
    for (const member of [alice, bob]) {
      await denied(member.as.mutation(api.stories.set_note, { ...op(), p_text: "plain update" }));
    }
    const period = await makePeriod(alice, bob, coupleId);
    await denied(alice.as.mutation(api.encryption.propose_epoch, { epoch: period.epoch }));
    await bob.as.mutation(api.encryption.create_vault, await creation(bob));
    await activate(alice, bob, period);
    const write = await note(bob, period);
    expect(await bob.as.mutation(api.stories.set_note, write)).toMatchObject({ text: write.p_text });
  });

  test("an invite exposes public identities but only the other member can countersign the exact proposal", async () => {
    const { alice, bob, coupleId, period } = await paired({ accepted: false });
    const { epoch } = period;
    const state = await directory(alice);
    expect(state).toMatchObject({ couple_id: coupleId, epochs: [], partner: { user_id: bob.userId } });
    expect(state.partner?.accounts[0]).toMatchObject({ signing_key: bob.account.signing_key });
    expect(state.partner?.accounts[0]).not.toHaveProperty("backup");
    expect(state.partner?.accounts[0]).not.toHaveProperty("signature");
    const write = await note(alice, period);
    await denied(alice.as.mutation(api.stories.set_note, write));
    await denied(bob.as.mutation(api.encryption.propose_epoch, { epoch }));
    for (const changes of [{ partner_archive_id: newUuid() }, { couple_id: newUuid() }, { generation: 2 }]) {
      const invalid = await makePeriod(alice, bob, coupleId, undefined, changes);
      await denied(alice.as.mutation(api.encryption.propose_epoch, { epoch: invalid.epoch }));
    }
    const rival = await makePeriod(bob, alice, coupleId);
    await denied(alice.as.mutation(api.encryption.propose_epoch, { epoch: { ...epoch, envelope: rival.epoch.envelope } }));
    await alice.as.mutation(api.encryption.propose_epoch, { epoch });
    await denied(bob.as.mutation(api.encryption.propose_epoch, { epoch: rival.epoch }));
    await denied(alice.as.mutation(api.encryption.accept_epoch, await acceptance(period, alice.phone)));
    await denied(bob.as.mutation(api.encryption.accept_epoch, await acceptance(period, alice.phone)));
    await denied(bob.as.mutation(api.encryption.accept_epoch, { ...await acceptance(rival, bob.phone), id: epoch.id }));
    await denied(alice.as.mutation(api.stories.set_note, write));
    const next = await makeVault(alice, alice.account);
    await denied(request(alice, next.phone, "released"));

    const accept = await acceptance(period, bob.phone);
    await bob.as.mutation(api.encryption.accept_epoch, accept);
    await denied(bob.as.mutation(api.encryption.accept_epoch, accept));
    expect((await directory(alice)).epochs).toMatchObject([
      { ...epoch, accepted_by: bob.phone.device.id, acceptance: accept.signature },
    ]);
    await alice.as.mutation(api.stories.set_note, write);
    expect((await bob.as.query(api.stories.get_stories, {})).notes).toMatchObject([
      { user_id: alice.userId, text: write.p_text, text_revision: write.p_client_operation_id },
    ]);
  });
});

describe("personal recovery", () => {
  test("a fresh login needs the backup secret or a personal transfer before a new signing key can write", async () => {
    const { t, alice, bob, period } = await paired();
    const fresh = await createSignedInUser(t, { subject: alice.subject });
    const phone = await installation(alice.account);
    const write = await note(alice, period, phone);
    const [backup] = (await directory(fresh)).account.accounts;
    if (!("backup" in backup)) throw new Error("Current owner backup missing");
    await expect(recoverIssuer(backup, bob.secret)).rejects.toThrow();
    await denied(fresh.as.mutation(api.stories.set_note, write));
    const impersonation = await note(alice, period, { device: alice.phone.device, sign: phone.sign });
    await denied(fresh.as.mutation(api.stories.set_note, impersonation));
    await denied(fresh.as.mutation(api.stories.set_note, { ...op(), p_text: "plaintext" }));
    await denied(request(fresh, alice.phone, "personal"));
    await denied(request(bob, phone, "personal"));
    await denied(request(fresh, phone, "released"));
    const start = await begin(phone, "personal");
    await denied(fresh.as.mutation(api.encryption.request_device, {
      ...start, commitment: b64(crypto.getRandomValues(new Uint8Array(32)).buffer),
    }));
    await denied(fresh.as.mutation(api.encryption.request_device, {
      ...start, device: { ...start.device, agreement_key: bob.phone.device.agreement_key },
    }));
    const r = await fresh.as.mutation(api.encryption.request_device, start);
    expect(r).toMatchObject({ device: phone.device, user_id: alice.userId, approver_id: alice.userId, scope: "personal" });
    await denied(fresh.as.mutation(api.encryption.approve_device, await approval(r, phone)));
    await denied(fresh.as.mutation(api.encryption.enroll_device, await claim(r, phone, phone)));
    await denied(fresh.as.mutation(api.encryption.enroll_device, await claim(r, phone, bob.issuer)));
    expect((await directory(fresh)).account.devices).toHaveLength(1);

    // No approver participates in this route. The device signs with the key recovered from its own backup.
    const issuer = await recoverIssuer(backup, alice.secret);
    const enrollment = await claim(r, phone, issuer);
    await denied(bob.as.mutation(api.encryption.enroll_device, enrollment));
    await fresh.as.mutation(api.encryption.enroll_device, enrollment);
    expect((await directory(bob)).partner?.devices).toContainEqual(expect.objectContaining(enrollment.device));
    expect(await fresh.as.mutation(api.stories.set_note, write)).toMatchObject({ text: write.p_text });
    await denied(readRequest(fresh, r.id));
    await denied(fresh.as.mutation(api.encryption.enroll_device, enrollment));
  });

  test("only a trusted owner can approve the exact challenge, and the certified installation claims it once", async () => {
    const { t, alice, bob, period } = await paired();
    const phone = await installation(alice.account);
    const r = await request(alice, phone, "personal");
    const grant = await approval(r, alice.phone);
    expect((await directory(alice)).requests).toMatchObject([r]);
    expect((await directory(bob)).requests).toEqual([]);
    await denied(readRequest(bob, r.id));
    await denied(bob.as.mutation(api.encryption.approve_device, grant));
    await denied(alice.as.mutation(api.encryption.approve_device, await approval(r, bob.phone)));
    for (const altered of [
      { ...r, commitment: b64(crypto.getRandomValues(new Uint8Array(32)).buffer) },
      { ...r, challenge: newUuid() },
      { ...r, expires_at: new Date(Date.parse(r.expires_at) + 1).toISOString() },
      { ...r, device: { ...r.device, agreement_key: bob.phone.device.agreement_key } },
      { ...r, scope: "released" as const },
    ]) {
      await denied(alice.as.mutation(api.encryption.approve_device, await approval(altered, alice.phone)));
    }
    await denied(alice.as.mutation(api.encryption.approve_device, { ...grant, approval: bob.account.backup }));
    await alice.as.mutation(api.encryption.approve_device, grant);
    await denied(alice.as.mutation(api.encryption.approve_device, grant));
    expect((await directory(alice)).requests).toEqual([]);
    expect(await readRequest(alice, r.id)).toMatchObject({
      ...r, approval: grant.approval, approved_by: grant.device_id, signature: grant.signature,
    });
    const wrongPhone = await installation(alice.account);
    await denied(alice.as.mutation(api.encryption.enroll_device, await claim(r, wrongPhone, alice.issuer)));
    await denied(alice.as.mutation(api.encryption.enroll_device, await claim({ ...r, challenge: newUuid() }, phone, alice.issuer)));
    const write = await note(alice, period, phone);
    await denied(alice.as.mutation(api.stories.set_note, write));
    const enrollment = await claim(r, phone, alice.issuer);
    await alice.as.mutation(api.encryption.enroll_device, enrollment);
    await denied(alice.as.mutation(api.encryption.enroll_device, enrollment));
    await denied(readRequest(alice, r.id));
    const stored = await t.run((ctx) => ctx.db.query("encryption_requests").collect());
    expect(stored.map((row) => row.approval)).not.toContain(grant.approval);
    expect(await alice.as.mutation(api.stories.set_note, write)).toMatchObject({ text: write.p_text });
  });

  test("expiry closes both pending and approved requests, even with a valid device proof", async () => {
    const t = newTest();
    const alice = await provision(t);
    const phone = await installation(alice.account);
    const pending = await request(alice, await installation(alice.account), "personal");
    const approved = await request(alice, phone, "personal");
    await alice.as.mutation(api.encryption.approve_device, await approval(approved, alice.phone));
    const enrollment = await claim(approved, phone, alice.issuer);
    vi.setSystemTime(Date.parse(approved.expires_at));
    expect((await directory(alice)).requests).toEqual([]);
    await denied(alice.as.mutation(api.encryption.approve_device, await approval(pending, alice.phone)));
    await denied(readRequest(alice, approved.id));
    await denied(alice.as.mutation(api.encryption.enroll_device, enrollment));
    expect((await directory(alice)).account.devices).toHaveLength(1);
    const live = await request(alice, phone, "personal");
    await t.mutation(internal.retention.prune_expired_rows, {});
    expect(await t.run((ctx) => ctx.db.query("encryption_requests").collect())).toMatchObject([live]);
  });

  test("canceling a personal transfer removes its packet and invalidates an already signed claim", async () => {
    const t = newTest();
    const alice = await provision(t);
    const phone = await installation(alice.account);
    const r = await request(alice, phone, "personal");
    const enrollment = await claim(r, phone, alice.issuer);
    const grant = await approval(r, alice.phone);
    await alice.as.mutation(api.encryption.approve_device, grant);
    expect((await readRequest(alice, r.id)).approval).toBe(grant.approval);
    await alice.as.mutation(api.encryption.decline_device, { id: r.id });
    await denied(readRequest(alice, r.id));
    await denied(alice.as.mutation(api.encryption.enroll_device, enrollment));
    expect(await t.run((ctx) => ctx.db.query("encryption_requests").collect())).toEqual([]);
  });

  test("the export exception for a banned account never opens the pairing directory", async () => {
    const { t, alice } = await paired();
    expect((await directory(alice)).epochs).toHaveLength(1);
    await t.mutation(internal.admin.operator_ban_user, {
      p_user_id: alice.userId, p_reason: "fixture", p_operator: "fixture",
    });
    await denied(directory(alice));
  });

  test("starting account deletion stops retrieval and enrollment before the provider finishes deletion", async () => {
    const { t, alice, bob } = await paired();
    const phone = await installation(alice.account);
    const r = await request(alice, phone, "personal");
    const grant = await approval(r, alice.phone);
    const enrollment = await claim(r, phone, alice.issuer);
    await alice.as.mutation(api.encryption.approve_device, grant);
    expect((await readRequest(alice, r.id)).approval).toBe(grant.approval);
    const [job] = await alice.as.mutation(api.identity.request_account_deletion, {});
    await denied(directory(alice));
    await denied(readRequest(alice, r.id));
    await denied(alice.as.mutation(api.encryption.enroll_device, enrollment));
    await denied(request(alice, phone, "personal"));
    expect(await directory(bob)).not.toHaveProperty("partner");

    // Simulate provider completion and run only the local purge step. No external jobs run.
    await t.mutation(internal.accountDeletion.mark_account_deletion_completed, { p_job_id: job.deletion_job_id });
    await denied(directory(alice));
    await t.mutation(internal.accountDeletion.purge_deleted_user_rows, { user_id: alice.userId, step: 0 });
    const remaining = await t.run(async (ctx) => ({
      accounts: await ctx.db.query("encryption_accounts").collect(),
      devices: await ctx.db.query("encryption_devices").collect(),
      requests: await ctx.db.query("encryption_requests").collect(),
    }));
    expect(remaining).toMatchObject({ accounts: [bob.account], devices: [bob.phone.device], requests: [] });
  });
});

describe("partner recovery", () => {
  test("a current partner approves a fresh identity for one challenge, never a personal enrollment", async () => {
    const { alice, bob, coupleId, period } = await paired();
    const next = await makeVault(alice, alice.account);
    await denied(request(alice, next.phone, "personal"));
    const r = await request(alice, next.phone, "released");
    expect(r).toMatchObject({
      scope: "released", couple_id: coupleId, epoch_id: period.epoch.id, user_id: alice.userId,
      archive_id: alice.account.archive_id, approver_id: bob.userId, approver_archive_id: bob.account.archive_id,
      device: next.phone.device,
    });
    expect((await directory(alice)).requests).toEqual([]);
    expect((await directory(bob)).requests).toMatchObject([r]);
    await denied(readRequest(bob, r.id));
    const replace = await replacement(alice, next, r);
    await denied(alice.as.mutation(api.encryption.replace_vault, replace));
    await denied(alice.as.mutation(api.encryption.approve_device, await approval(r, alice.phone)));
    await denied(bob.as.mutation(api.encryption.approve_device, await approval({ ...r, epoch_id: newUuid() }, bob.phone)));
    const grant = await approval(r, bob.phone);
    await bob.as.mutation(api.encryption.approve_device, grant);
    expect((await readRequest(alice, r.id)).approval).toBe(grant.approval);
    await denied(bob.as.mutation(api.encryption.approve_device, grant));
    await denied(alice.as.mutation(api.encryption.enroll_device, await claim(r, next.phone, next.issuer)));
    await denied(bob.as.mutation(api.encryption.replace_vault, replace));
    const different = await makeVault(alice, alice.account);
    await denied(alice.as.mutation(api.encryption.replace_vault, await replacement(alice, different, r)));

    // Two live grants to the same public keys still require distinct proofs.
    const second = await request(alice, next.phone, "released");
    await bob.as.mutation(api.encryption.approve_device, await approval(second, bob.phone));
    const unbound = await next.phone.sign([
      "replace1", "released", alice.account.archive_id, replace.account.signature, replace.device.certificate,
    ].join("."));
    await denied(alice.as.mutation(api.encryption.replace_vault, { ...replace, proof: unbound }));
    await denied(alice.as.mutation(api.encryption.replace_vault, {
      ...replace, authorization: { kind: "released", request_id: second.id },
    }));
    await alice.as.mutation(api.encryption.replace_vault, replace);
    await denied(alice.as.mutation(api.encryption.replace_vault, replace));
    await denied(readRequest(alice, r.id));
    await denied(readRequest(alice, second.id));
    const state = await directory(alice);
    expect(state.account.accounts).toContainEqual(next.account);
    expect(state.epochs).toMatchObject([{ ...period.epoch, ended_at: expect.any(String) }]);
    await denied(alice.as.mutation(api.stories.set_note, await note(next, period)));
    const current = await makePeriod(next, bob, coupleId, period);
    await activate(next, bob, current);
    const write = await note(next, current);
    expect(await alice.as.mutation(api.stories.set_note, write)).toMatchObject({ text: write.p_text });
  });

  test.each(["requester", "approver"])("the %s can cancel a transfer while an unrelated user cannot", async (role) => {
    const { t, alice, bob } = await paired();
    const other = await createSignedInUser(t);
    const next = await makeVault(alice, alice.account);
    const r = await request(alice, next.phone, "released");
    const grant = await approval(r, bob.phone);
    await denied(other.as.mutation(api.encryption.decline_device, { id: r.id }));
    if (role === "requester") await bob.as.mutation(api.encryption.approve_device, grant);
    const actor = role === "requester" ? alice : bob;
    await actor.as.mutation(api.encryption.decline_device, { id: r.id });
    expect((await directory(bob)).requests).toEqual([]);
    await denied(readRequest(alice, r.id));
    await denied(bob.as.mutation(api.encryption.approve_device, grant));
    await denied(alice.as.mutation(api.encryption.replace_vault, await replacement(alice, next, r)));
    expect((await directory(alice)).account.accounts).toEqual([alice.account]);
  });

  test("an approved replacement expires even if its proof was prepared in time", async () => {
    const { alice, bob } = await paired();
    const next = await makeVault(alice, alice.account);
    const r = await request(alice, next.phone, "released");
    await bob.as.mutation(api.encryption.approve_device, await approval(r, bob.phone));
    const replace = await replacement(alice, next, r);
    vi.setSystemTime(Date.parse(r.expires_at));
    await denied(readRequest(alice, r.id));
    await denied(alice.as.mutation(api.encryption.replace_vault, replace));
    expect((await directory(alice)).account.accounts).toEqual([alice.account]);
  });
});

describe("replacement and revocation", () => {
  test("rotation requires both signatures and an unbroken account history", async () => {
    const alice = await provision(newTest());
    const next = await makeVault(alice, alice.account);
    const rotate = await replacement(alice, next, "rotate");
    const rogue = await installation(alice.account);
    const forged = { ...alice, phone: { ...alice.phone, sign: rogue.sign } };
    await denied(alice.as.mutation(api.encryption.replace_vault, await replacement(forged, next, "rotate")));
    const unproven = { ...next, phone: { ...next.phone, sign: rogue.sign } };
    await denied(alice.as.mutation(api.encryption.replace_vault, await replacement(alice, unproven, "rotate")));
    for (const changes of [{ generation: 3 }, { predecessor: "-" }]) {
      const fork = await makeVault(alice, alice.account, changes);
      await denied(alice.as.mutation(api.encryption.replace_vault, await replacement(alice, fork, "rotate")));
    }
    expect((await directory(alice)).account.accounts).toEqual([alice.account]);
    await alice.as.mutation(api.encryption.replace_vault, rotate);
    await denied(alice.as.mutation(api.encryption.replace_vault, rotate));
    const later = await makeVault(next, next.account);
    const retired = { ...next, phone: alice.phone };
    await denied(alice.as.mutation(api.encryption.replace_vault, await replacement(retired, later, "rotate")));
    const { accounts } = (await directory(alice)).account;
    expect(accounts).toContainEqual(next.account);
    const old = accounts.find((a) => a.archive_id === alice.account.archive_id);
    expect(old).toMatchObject({ signing_key: alice.account.signing_key, superseded_at: expect.any(String) });
    expect(old).not.toHaveProperty("backup");
    expect(old).not.toHaveProperty("signature");
  });

  test("rotation retires every old device, pending transfer, partner grant and cached write", async () => {
    const { alice, bob, period, coupleId } = await paired();
    const second = await installation(alice.account);
    const addition = await request(alice, second, "personal");
    await alice.as.mutation(api.encryption.enroll_device, await claim(addition, second, alice.issuer));
    const committed = await note(alice, period, second);
    await alice.as.mutation(api.stories.set_note, committed);
    const queued = await note(bob, period);
    const pending = await request(alice, await installation(alice.account), "personal");
    const phone = await installation(alice.account);
    const transfer = await request(alice, phone, "personal");
    await alice.as.mutation(api.encryption.approve_device, await approval(transfer, second));
    const nextBob = await makeVault(bob, bob.account);
    const release = await request(bob, nextBob.phone, "released");
    await alice.as.mutation(api.encryption.approve_device, await approval(release, alice.phone));
    expect((await directory(alice)).requests).toMatchObject([pending]);

    const next = await makeVault(alice, alice.account);
    await alice.as.mutation(api.encryption.replace_vault, await replacement(alice, next, "rotate"));
    const state = await directory(alice);
    expect(state.requests).toEqual([]);
    expect(state.account.devices.filter((d) => d.revoked_at).map((d) => d.id).sort())
      .toEqual([alice.phone.device.id, second.device.id].sort());
    expect(state.account.devices.filter((d) => !d.revoked_at)).toMatchObject([next.phone.device]);
    await denied(alice.as.mutation(api.encryption.approve_device, await approval(pending, next.phone)));
    await denied(alice.as.mutation(api.encryption.enroll_device, await claim(transfer, phone, alice.issuer)));
    await denied(readRequest(bob, release.id));
    await denied(bob.as.mutation(api.encryption.replace_vault, await replacement(bob, nextBob, release)));
    await denied(alice.as.mutation(api.stories.set_note, committed));
    await denied(bob.as.mutation(api.stories.set_note, queued));
    expect((await bob.as.query(api.stories.get_stories, {})).notes).toMatchObject([{ text: committed.p_text }]);

    const fork = await makePeriod(bob, next, coupleId, period, { predecessor: "-" });
    await denied(bob.as.mutation(api.encryption.propose_epoch, { epoch: fork.epoch }));
    const fresh = await makePeriod(bob, next, coupleId, period);
    await activate(bob, next, fresh);
    expect((await directory(bob)).epochs).toMatchObject([
      { ...period.epoch, ended_at: expect.any(String) }, { ...fresh.epoch, accepted_by: next.phone.device.id },
    ]);
    await denied(bob.as.mutation(api.stories.set_note, queued));
    await denied(alice.as.mutation(api.stories.set_note, await note(next, fresh, second)));
    const write = await note(next, fresh);
    expect(await next.as.mutation(api.stories.set_note, write)).toMatchObject({ text: write.p_text });
  });

  test("abandoning a lost vault cannot revive an old approval or an epoch awaiting acceptance", async () => {
    const { alice, bob, period, coupleId } = await paired({ accepted: false });
    await alice.as.mutation(api.encryption.propose_epoch, { epoch: period.epoch });
    const accept = await acceptance(period, bob.phone);
    const phone = await installation(alice.account);
    const r = await request(alice, phone, "personal");
    await alice.as.mutation(api.encryption.approve_device, await approval(r, alice.phone));
    const next = await makeVault(alice, alice.account);
    const abandon = await replacement(alice, next, "abandon");
    await denied(alice.as.mutation(api.encryption.replace_vault, {
      ...abandon, authorization: { kind: "abandon", previous_archive_id: newUuid() },
    }));
    await alice.as.mutation(api.encryption.replace_vault, abandon);
    await denied(readRequest(alice, r.id));
    await denied(alice.as.mutation(api.encryption.enroll_device, await claim(r, phone, alice.issuer)));
    await denied(bob.as.mutation(api.encryption.accept_epoch, accept));
    await denied(bob.as.mutation(api.stories.set_note, await note(bob, period)));
    await denied(alice.as.mutation(api.stories.set_note, { ...op(), p_text: "plaintext" }));
    const fresh = await makePeriod(next, bob, coupleId, period);
    await activate(next, bob, fresh);
    const write = await note(bob, fresh);
    expect(await bob.as.mutation(api.stories.set_note, write)).toMatchObject({ text: write.p_text });
  });
});

describe("relationship changes", () => {
  async function endedPair(ending: "leave" | "block") {
    const { t, alice, bob, coupleId, period } = await paired();
    const next = await makeVault(alice, alice.account);
    const pending = await request(alice, next.phone, "released");
    const approved = await request(alice, next.phone, "released");
    await bob.as.mutation(api.encryption.approve_device, await approval(approved, bob.phone));
    const replace = await replacement(alice, next, approved);
    const personal = await request(bob, await installation(bob.account), "personal");
    const committed = await note(alice, period);
    await alice.as.mutation(api.stories.set_note, committed);
    const queued = await note(bob, period);
    if (ending === "block") {
      await bob.as.mutation(api.reports.submit_leave_and_report, {
        ...op(), p_target_kind: "conduct", p_target_id: alice.userId, p_block_reported_user: true, p_reason: "privacy",
      });
    } else {
      expect(await bob.as.mutation(api.relationship.leave_relationship, op())).toBe(true);
    }
    for (const user of [alice, bob]) {
      const state = await directory(user);
      expect(state).not.toHaveProperty("partner");
      expect(state.epochs).toEqual([]);
      await denied(user.as.query(api.stories.get_stories, {}));
    }
    expect((await directory(bob)).requests).toMatchObject([personal]);
    await bob.as.mutation(api.encryption.approve_device, await approval(personal, bob.phone));
    await denied(request(alice, next.phone, "released"));
    await denied(bob.as.mutation(api.encryption.approve_device, await approval(pending, bob.phone)));
    await denied(readRequest(alice, approved.id));
    await denied(alice.as.mutation(api.encryption.replace_vault, replace));
    await denied(alice.as.mutation(api.stories.set_note, committed));
    await denied(bob.as.mutation(api.stories.set_note, queued));

    const invite = await alice.as.mutation(api.pairing.create_pairing_invite, op());
    const join = await bob.as.mutation(api.pairing.accept_pairing_invite, {
      ...op(), p_invite_code: invite.invite_code, p_restore: true,
    });
    return { t, alice, bob, coupleId, period, next, replace, committed, queued, invite, join };
  }

  test("a block prevents restoration and a new partner gets a separate history and approval role", async () => {
    const { t, alice, bob, coupleId, next, replace, committed, join } = await endedPair("block");
    expect(join).toMatchObject({ couple_id: null, refusal: expect.any(String) });
    const carol = await provision(t);
    const newId = await pair(alice, carol);
    expect(newId).not.toBe(coupleId);
    expect((await directory(carol)).epochs).toEqual([]);
    expect((await carol.as.query(api.stories.get_stories, {})).notes).toEqual([]);
    const current = await makePeriod(alice, carol, newId);
    await activate(alice, carol, current);
    const fresh = await request(alice, next.phone, "released");
    expect(fresh).toMatchObject({ approver_id: carol.userId, couple_id: newId, epoch_id: current.epoch.id });
    await denied(bob.as.mutation(api.encryption.approve_device, await approval(fresh, bob.phone)));
    await carol.as.mutation(api.encryption.approve_device, await approval(fresh, carol.phone));
    await denied(alice.as.mutation(api.stories.set_note, committed));
    await denied(alice.as.mutation(api.encryption.replace_vault, replace));
  });

  test("reuniting after a separation restores history but needs a new epoch for writes and recovery", async () => {
    const { alice, bob, coupleId, period, next, replace, committed, queued, invite, join } = await endedPair("leave");
    expect(join).toEqual({ couple_id: null, refusal: null });
    expect(await alice.as.mutation(api.pairing.answer_relationship_restore, {
      ...op(), p_invite_id: invite.invite_id, p_requester_user_id: bob.userId, p_restore: true,
    })).toEqual({ couple_id: coupleId, restored: true });
    expect((await directory(bob)).epochs).toMatchObject([{ ...period.epoch, ended_at: expect.any(String) }]);
    expect((await bob.as.query(api.stories.get_stories, {})).notes).toMatchObject([{ text: committed.p_text }]);
    await denied(bob.as.mutation(api.stories.set_note, queued));
    await denied(request(alice, next.phone, "released"));
    const current = await makePeriod(alice, bob, coupleId, period);
    await activate(alice, bob, current);
    const fresh = await note(bob, current);
    expect(await bob.as.mutation(api.stories.set_note, fresh)).toMatchObject({ text: fresh.p_text });
    expect(await request(alice, next.phone, "released")).toMatchObject({
      approver_id: bob.userId, couple_id: coupleId, epoch_id: current.epoch.id,
    });
    await denied(bob.as.mutation(api.stories.set_note, queued));
    await denied(alice.as.mutation(api.stories.set_note, committed));
    await denied(alice.as.mutation(api.encryption.replace_vault, replace));
  });
});
