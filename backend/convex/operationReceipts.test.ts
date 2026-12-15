import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api } from "./_generated/api";
import { encrypt, encryptedPair, freshKey, wrappingKey } from "./encryption.testHelpers";
import {
  acceptance, activate, makePeriod, makeVault, note, pair, paired, provision, replacement, signedItem,
} from "./encryptionTrust.testing";
import { sha256Hex } from "./lib/crypto";
import { getByUuid } from "./lib/db";
import { newUuid } from "./lib/ids";
import { reopenCouple } from "./lib/relationshipRestore";
import { nowIso } from "./lib/time";
import { failure, op } from "./media.testing";
import { protectedUpload } from "./mediaEncryption.testing";
import { addDevice, grantLifetime, newTest, type TestUser } from "./test.setup";

beforeEach(() => {
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2027-01-11T12:00:00Z"));
  vi.stubEnv("INVITE_CODE_PEPPER", "synthetic-rotation-fixture");
  vi.stubEnv("PAEONIA_MEDIA_URL_SECRET", "synthetic-media-fixture");
  vi.stubEnv("CONVEX_SITE_URL", "https://actions.example.test");
  vi.stubEnv("PAEONIA_LEGACY_UNENROLLED", undefined);
});
afterEach(() => {
  vi.useRealTimers();
  vi.unstubAllEnvs();
});

const read = (user: TestUser, args: Fields & { proof: string }) =>
  user.as.query(api.operationReceipts.was_committed, args).then(receipt => receipt.committed);
const refused = (call: Promise<unknown>) => expect(call).rejects.toThrow(/42501/);

function fields(write: ReturnType<typeof op>, operation_kind: string, couple_id: string | null) {
  return {
    client_operation_id: write.p_client_operation_id, client_id: write.p_client_id,
    client_sequence: write.p_client_sequence, operation_kind, couple_id,
  };
}
type Fields = ReturnType<typeof fields> & { previous_epoch_id?: string };
type Device = Awaited<ReturnType<typeof makeVault>>;
type Period = Awaited<ReturnType<typeof makePeriod>>;
type Member = Awaited<ReturnType<typeof encryptedPair>>["alice"];

function revision(user: TestUser, args: Fields) {
  return sha256Hex([
    "receipt1", user.userId, args.couple_id ?? "-", args.client_operation_id, args.client_id,
    args.client_sequence, args.operation_kind, ...(args.previous_epoch_id ? [args.previous_epoch_id] : []),
  ].join("\n"));
}

async function sign(member: Member, args: Fields, content = "") {
  const proof = await member.seal("operation_receipt", args.client_operation_id, await revision(member, args),
    content, args.couple_id ? "s" : "p");
  return { ...args, proof };
}

// Independent client writer for a fresh proof under the newly accepted keys.
async function authorize(user: Device, period: Period | null, args: Fields) {
  const header = [
    "p1", period ? "s" : "p", user.userId, period?.epoch.couple_id ?? "-", period?.epoch.id ?? "-",
    user.phone.device.id, user.account.archive_id, "operation_receipt", args.client_operation_id, await revision(user, args),
  ].join(".");
  const key = await freshKey();
  const raw = new Uint8Array(await crypto.subtle.exportKey("raw", key));
  const owner = await encrypt(user.archiveKey, raw, header + ".owner");
  const shared = period ? await encrypt(await wrappingKey(period.sharedKey, header), raw, header + ".shared") : "-";
  const body = await encrypt(key, new Uint8Array(0), header + ".body");
  const wire = [header, owner, shared, body].join(".");
  return { ...args, proof: wire + "." + await user.phone.sign(wire) };
}

describe("operation acknowledgments", () => {
  test("the original callee can confirm a lost encrypted reply after an approved rotation", async () => {
    const { t, alice, bob, coupleId, period } = await paired();
    const phone = await addDevice(t, bob.userId);
    const callId = newUuid();
    await bob.as.mutation(api.calls.start_call, { p_call_id: callId, p_device_id: phone.id, p_video: false });
    const write = op();
    const id = write.p_client_operation_id;
    const body = await signedItem(alice, period, "thread_body", id, id, "synthetic reply", "s");
    const route = async (target: string) => {
      const digest = await sha256Hex(["call:" + target, id, await sha256Hex("||0"), await sha256Hex(body)].join("|"));
      return signedItem(alice, period, "thread_send", digest, id, "1", "s");
    };
    const reply = { p_call_id: callId, p_reply: body, p_message_auth: await route(callId) };
    await expect(alice.as.mutation(api.calls.decline_call, { ...reply, p_client_operation_id: id })).rejects.toThrow();
    const decline = () => alice.as.mutation(api.calls.decline_call, { ...write, ...reply });
    const sent = await decline();
    expect(sent?.reply_message_id).toBe(id);
    expect(await decline()).toEqual(sent);
    const another = newUuid();
    await bob.as.mutation(api.calls.start_call, { p_call_id: another, p_device_id: phone.id, p_video: false });
    await expect(alice.as.mutation(api.calls.decline_call, {
      ...write, ...reply, p_call_id: another, p_message_auth: await route(another),
    })).rejects.toThrow();
    expect((await t.run(ctx => getByUuid(ctx, "calls", another)))?.state).toBe("ringing");
    await alice.as.mutation(api.calls.decline_call, { p_call_id: another });
    const args = { ...fields(write, "decline_call_with_reply", coupleId), previous_epoch_id: period.epoch.id };
    const next = await makeVault(alice, alice.account);
    await alice.as.mutation(api.encryption.replace_vault, await replacement(alice, next, "rotate"));
    const fresh = await makePeriod(bob, next, coupleId, period);
    await activate(bob, next, fresh);
    await refused(decline());
    const receipt = await next.as.query(api.operationReceipts.was_committed, await authorize(next, fresh, args));
    expect(receipt).toEqual({
      committed: true, call_id: callId, thread_id: sent?.thread_id, message_id: id, media_asset_ids: [],
    });
    await refused(read(next, await authorize(next, fresh, { ...args, operation_kind: "send_thread_message" })));
    const pushes = await t.run(ctx => ctx.db.query("notification_outbox").collect());
    expect(pushes.filter(row => row.kind === "thread_message_sent")).toHaveLength(1);
  });

  test("replays and receipts withhold a decline reply once edited or taken back", async () => {
    const { alice, bob, coupleId } = await encryptedPair();
    const callId = newUuid();
    await bob.as.mutation(api.calls.start_call, { p_call_id: callId, p_device_id: bob.deviceId, p_video: false });
    const write = op();
    const id = write.p_client_operation_id;
    const body = await alice.seal("thread_body", id, id, "synthetic reply");
    const digest = await sha256Hex(["call:" + callId, id, await sha256Hex("||0"), await sha256Hex(body)].join("|"));
    const auth = await alice.seal("thread_send", digest, id, "1");
    const decline = () => alice.as.mutation(api.calls.decline_call, {
      ...write, p_call_id: callId, p_reply: body, p_message_auth: auth,
    });
    const sent = await decline();
    const args = await sign(alice, fields(write, "decline_call_with_reply", coupleId));
    const revision = newUuid();
    const edit = await alice.seal("thread_body", id, revision, "later version");
    const object = [id, id, await sha256Hex(edit)].join(":");
    await alice.as.mutation(api.threads.edit_thread_message, {
      p_message_id: id, p_body: edit, p_body_revision: revision, p_expected_revision: id,
      p_message_auth: await alice.seal("thread_edit", object, revision, "1"),
    });
    const withheld = async () => {
      expect(await alice.as.query(api.operationReceipts.was_committed, args))
        .toEqual({ committed: true, call_id: callId, unavailable: true });
      expect(await decline()).toEqual({ reply_message_id: null, thread_id: sent?.thread_id, unavailable: true });
    };
    await withheld();
    await alice.as.mutation(api.threads.delete_thread_message, { ...op(), p_message_id: id });
    await withheld();
  });

  test("a decline during a lapse records the refusal without ever replaying the reply", async () => {
    const { t, alice, bob, coupleId } = await encryptedPair();
    const callId = newUuid();
    await bob.as.mutation(api.calls.start_call, { p_call_id: callId, p_device_id: bob.deviceId, p_video: false });
    const write = op();
    const id = write.p_client_operation_id;
    const body = await alice.seal("thread_body", id, id, "synthetic reply");
    const digest = await sha256Hex(["call:" + callId, id, await sha256Hex("||0"), await sha256Hex(body)].join("|"));
    const auth = await alice.seal("thread_send", digest, id, "1");
    const decline = () => alice.as.mutation(api.calls.decline_call, {
      ...write, p_call_id: callId, p_reply: body, p_message_auth: auth,
    });
    await t.run(async ctx => {
      for (const grant of await ctx.db.query("entitlement_grants").collect()) await ctx.db.delete(grant._id);
    });
    const response = await decline();
    expect(response?.reply_message_id).toBeNull();
    expect(await t.run(ctx => getByUuid(ctx, "calls", callId))).toBeNull();
    const args = await sign(alice, fields(write, "decline_call_with_reply", coupleId));
    await refused(read(alice, args));
    await grantLifetime(t, alice.userId);
    expect(await alice.as.query(api.operationReceipts.was_committed, args)).toEqual({
      committed: true, call_id: callId, thread_id: response?.thread_id,
    });
    expect(await decline()).toEqual(response);
    expect(await t.run(ctx => getByUuid(ctx, "thread_messages", id))).toBeNull();
  });

  test("an applied chat can settle its local pending bubble without replaying saved text", async () => {
    const { alice, coupleId, t } = await encryptedPair();
    const operation = op();
    const id = operation.p_client_operation_id;
    const body = await alice.seal("thread_body", id, id, "synthetic chat for receipt");
    const digest = await sha256Hex([`couple:${coupleId}`, id, await sha256Hex("||0"), await sha256Hex(body)].join("|"));
    const proof = await alice.seal("thread_send", digest, id, "1");
    const [message] = await alice.as.mutation(api.threads.create_couple_thread_with_message, {
      ...operation, p_couple_id: coupleId, p_body: body, p_message_auth: proof,
    });
    const args = await sign(alice, fields(operation, "create_couple_thread_with_message", coupleId));
    const resolve = () => alice.as.query(api.operationReceipts.was_committed, args);
    expect(await resolve()).toEqual({ committed: true, ...message, media_asset_ids: [] });
    await t.run(async ctx => {
      const row = await getByUuid(ctx, "thread_messages", message.message_id);
      await ctx.db.patch(row!._id, { deleted_at: nowIso() });
    });
    expect(await resolve()).toEqual({ committed: true, unavailable: true });
  });

  test("an approved replacement confirms a lost response after rotation without replaying the old ciphertext", async () => {
    const { t, alice, bob, coupleId, period } = await paired();
    const saved = await note(alice, period);
    const queued = await note(alice, period);
    await alice.as.mutation(api.stories.set_note, saved);
    const before = await t.run(ctx => ctx.db.query("client_operations").collect());
    const args = fields(saved, "set_note", coupleId);
    const previous = await authorize(alice, period, args);
    expect(await read(alice, previous)).toBe(true);
    const sameEpoch = { previous_epoch_id: period.epoch.id };
    expect(await read(alice, await authorize(alice, period, { ...args, ...sameEpoch }))).toBe(true);
    const unsent = { ...fields(queued, "set_note", coupleId), ...sameEpoch };
    expect(await read(alice, await authorize(alice, period, unsent))).toBe(false);
    const next = await makeVault(alice, alice.account);
    await alice.as.mutation(api.encryption.replace_vault, await replacement(alice, next, "rotate"));
    await refused(read(alice, previous));
    const fresh = await makePeriod(bob, next, coupleId, period);
    await bob.as.mutation(api.encryption.propose_epoch, { epoch: fresh.epoch });
    const approved = await authorize(next, fresh, args);
    await refused(read(next, approved));
    await next.as.mutation(api.encryption.accept_epoch, await acceptance(fresh, next.phone));
    expect(await read(next, approved)).toBe(true);
    const source = { previous_epoch_id: period.epoch.id };
    const issued = await authorize(next, fresh, { ...args, ...source });
    expect(await read(next, issued)).toBe(true);
    await refused(read(next, { ...issued, previous_epoch_id: newUuid() }));
    await refused(read(next, await authorize(next, fresh, { ...args, previous_epoch_id: newUuid() })));
    const missing = { ...fields(queued, "set_note", coupleId), ...source };
    expect(await read(next, await authorize(next, fresh, missing))).toBe(false);
    expect(await read(next, await authorize(next, fresh, fields(queued, "set_note", coupleId)))).toBe(false);
    await refused(read(next, previous));
    await refused(next.as.mutation(api.stories.set_note, saved));
    await refused(next.as.mutation(api.stories.set_note, queued));
    expect(await t.run(ctx => ctx.db.query("client_operations").collect())).toEqual(before);
    expect(await t.run(ctx => ctx.db.query("couple_notes").collect())).toMatchObject([{ text: saved.p_text }]);
  });

  test("a reserve or finalization cannot stand in for the final story post", async () => {
    const p = await encryptedPair();
    const { alice, coupleId } = p;
    const upload = await protectedUpload(p);
    await upload.finish();
    const post = op();
    const query = await sign(alice, fields(post, "post_story", coupleId));
    expect(await read(alice, query)).toBe(false);
    for (const staged of [upload.reserve, upload.finalize]) {
      await refused(read(alice, await sign(alice, fields(staged, "post_story", coupleId))));
    }
    await refused(read(alice, await sign(alice, fields(upload.reserve, "create_pending_media_upload", coupleId))));
    await refused(read(alice, await sign(alice, fields(upload.finalize, "finalize_media_upload", coupleId))));
    await alice.as.mutation(api.stories.post_story, {
      ...post, p_story_id: upload.parentId, p_media_asset_id: upload.assetId,
      p_caption: await alice.seal("story_caption", upload.parentId, post.p_client_operation_id, "synthetic text"),
    });
    expect(await read(alice, query)).toBe(true);
  });

  test("the server's committed action kind is distinct from a local queue alias", async () => {
    const { alice, coupleId } = await encryptedPair();
    await alice.as.mutation(api.games.set_game_settings, { p_play_style: "against", p_language: "en" });
    const { game } = await alice.as.mutation(api.piccante.ensure_piccante_game, {});
    const write = op();
    await alice.as.mutation(api.piccante.choose_piccante_size, {
      ...write, p_game_id: game!.id, p_expected_version: game!.version, p_size: 3,
    });
    expect(await read(alice, await sign(alice, fields(write, "piccante_size", coupleId)))).toBe(true);
    await refused(read(alice, await sign(alice, fields(write, "piccante_choose", coupleId))));
    const unsent = fields(op(), "submit_guess_my_spot_guess", coupleId);
    expect(await read(alice, await sign(alice, unsent))).toBe(false);
    await refused(read(alice, await sign(alice, { ...unsent, operation_kind: "guess_my_spot_guess" })));
  });

  test("the identity, route, operation, exact kind, installation and sequence are all authenticated", async () => {
    const { t, alice, bob, coupleId } = await encryptedPair();
    const write = op();
    await alice.as.mutation(api.stories.set_note, {
      ...write, p_text: await alice.seal("note", alice.userId, write.p_client_operation_id, "private"),
    });
    const args = fields(write, "set_note", coupleId);
    const query = await sign(alice, args);
    expect(await read(alice, query)).toBe(true);
    for (const patch of [
      { client_operation_id: newUuid() }, { client_id: newUuid() }, { client_sequence: args.client_sequence + 1 },
      { operation_kind: "post_story" }, { couple_id: null }, { couple_id: newUuid() },
    ]) await refused(read(alice, { ...query, ...patch }));
    for (const patch of [
      { client_id: newUuid() }, { client_sequence: args.client_sequence + 1 }, { client_sequence: 1.5 },
      { operation_kind: "post_story" }, { operation_kind: "unsupported" }, { couple_id: null }, { couple_id: newUuid() },
    ]) await refused(read(alice, await sign(alice, { ...args, ...patch })));
    await refused(read(alice, await sign(alice, args, "nonempty")));
    await refused(read(bob, query));
    await refused(read(alice, await sign(bob, args)));
    // A partner's own lookup sees only their own namespace.
    expect(await read(bob, await sign(bob, args))).toBe(false);
    const device = (await t.run(ctx => getByUuid(ctx, "encryption_devices", alice.deviceId)))!;
    await t.run(ctx => ctx.db.patch(device._id, { revoked_at: nowIso() }));
    await refused(read(alice, query));
  });

  test("a reunion cannot validate the old membership even with the same couple, users and membership rows", async () => {
    const { t, alice, bob, coupleId, period } = await paired();
    const write = await note(alice, period);
    await alice.as.mutation(api.stories.set_note, write);
    const args = fields(write, "set_note", coupleId);
    const previous = await authorize(alice, period, args);
    expect(await read(alice, previous)).toBe(true);
    await alice.as.mutation(api.relationship.leave_relationship, op());
    await refused(read(alice, previous));
    await t.run(async ctx => reopenCouple(ctx, (await getByUuid(ctx, "couples", coupleId))!, alice.userId));
    const restored = await makePeriod(alice, bob, coupleId, period);
    await activate(alice, bob, restored);
    const noReceipt = { ...fields(op(), "set_note", coupleId), previous_epoch_id: period.epoch.id };
    await refused(read(alice, await authorize(alice, restored, noReceipt)));
    await refused(read(alice, await authorize(alice, restored, args)));
    const fresh = await note(alice, restored);
    await alice.as.mutation(api.stories.set_note, fresh);
    expect(await read(alice, await authorize(alice, restored, fields(fresh, "set_note", coupleId)))).toBe(true);
  });

  test("a current signature in a different couple does not authorize the old operation", async () => {
    const { t, alice, coupleId, period } = await paired();
    const write = await note(alice, period);
    await alice.as.mutation(api.stories.set_note, write);
    await alice.as.mutation(api.relationship.leave_relationship, op());
    const partner = await provision(t);
    const replacementId = await pair(alice, partner);
    expect(replacementId).not.toBe(coupleId);
    const fresh = await makePeriod(alice, partner, replacementId);
    await activate(alice, partner, fresh);
    await refused(read(alice, await authorize(alice, fresh, fields(write, "set_note", replacementId))));
    await refused(read(alice, await authorize(alice, fresh, fields(write, "set_note", coupleId))));
    const current = await note(partner, fresh);
    await partner.as.mutation(api.stories.set_note, current);
    expect(await read(partner, await authorize(partner, fresh, fields(current, "set_note", replacementId)))).toBe(true);
  });

  test("an unpaired personal write survives device rotation, never a change in relationship", async () => {
    const t = newTest();
    const alice = await provision(t);
    const write = op();
    await alice.as.mutation(api.firstDay.set_first_day_started_on, { ...write, p_started_on: null });
    const args = fields(write, "set_first_day_started_on", null);
    const old = await authorize(alice, null, args);
    expect(await read(alice, old)).toBe(true);
    const next = await makeVault(alice, alice.account);
    await alice.as.mutation(api.encryption.replace_vault, await replacement(alice, next, "rotate"));
    const proof = await authorize(next, null, args);
    expect(await read(next, proof)).toBe(true);
    await refused(read(next, old));
    await grantLifetime(t, next.userId);
    await pair(next, await provision(t));
    await refused(read(next, proof));
    await next.as.mutation(api.relationship.leave_relationship, op());
    await refused(read(next, proof));
  });

  test("allow normal clock skew but never extend the receipt window past server expiry", async () => {
    const { t, alice } = await encryptedPair();
    const write = op();
    const post = { ...write, p_text: await alice.seal("note", alice.userId, write.p_client_operation_id, "private") };
    const at = (seconds: number) => ({ ...post, p_local_created_at: new Date(Date.now() + 1_000 * seconds).toISOString() });
    for (const seconds of [40 * 86_400, 12 * 3_600 + 1]) {
      expect(await failure(alice.as.mutation(api.stories.set_note, at(seconds)))).toMatchObject({ code: "55P03", message: "operation time is ahead" });
    }
    expect(await t.run(ctx => ctx.db.query("client_operations").collect())).toEqual([]);
    const saved = await alice.as.mutation(api.stories.set_note, at(600));
    expect(saved?.text).toBe(post.p_text);
    expect(await alice.as.mutation(api.stories.set_note, at(12 * 3_600))).toEqual(saved);
    const limit = op();
    expect((await alice.as.mutation(api.stories.set_note, {
      ...limit, p_local_created_at: at(12 * 3_600).p_local_created_at,
      p_text: await alice.seal("note", alice.userId, limit.p_client_operation_id, "still within margin"),
    }))?.text).toMatch(/^p1\./);
    const old = op();
    const first = { ...old, p_text: await alice.seal("note", alice.userId, old.p_client_operation_id, "offline") };
    expect((await alice.as.mutation(api.stories.set_note, {
      ...first, p_local_created_at: new Date(Date.now() - 40 * 86_400_000).toISOString(),
    }))?.text).toBe(first.p_text);
  });

  test("a clock error cannot stop someone from withdrawing location consent", async () => {
    const { alice, coupleId } = await encryptedPair();
    await expect(alice.as.mutation(api.location.update_location_sharing_preference, {
      ...op(), p_couple_id: coupleId, p_is_enabled: false,
      p_local_created_at: new Date(Date.now() + 40 * 86_400_000).toISOString(),
    })).resolves.toBeDefined();
  });

  test("prior-format rows and retired or incomplete receipts never become authority", async () => {
    const { t, alice, coupleId } = await encryptedPair();
    const write = op();
    const post = { ...write, p_text: await alice.seal("note", alice.userId, write.p_client_operation_id, "private") };
    const original = await alice.as.mutation(api.stories.set_note, post);
    const query = await sign(alice, fields(write, "set_note", coupleId));
    const row = (await t.run(ctx => ctx.db.query("client_operations").unique()))!;
    const cannotConfirm = async () => {
      expect(await failure(read(alice, query))).toEqual({ code: "42501", message: "operation receipt unavailable" });
      const forged = await sign(alice, { ...query, client_sequence: query.client_sequence + 1 });
      expect((await failure(read(alice, forged))).message).not.toBe("operation receipt unavailable");
    };
    const oldHash = row.response_hash!.split(":").at(-1)!;
    await t.run(ctx => ctx.db.patch(row._id, { response_hash: oldHash }));
    await cannotConfirm();
    await expect(alice.as.mutation(api.stories.set_note, post)).resolves.toEqual(original);
    await t.run(ctx => ctx.db.patch(row._id, { response_hash: row.response_hash, status: "started" }));
    await cannotConfirm();
    await t.run(ctx => ctx.db.patch(row._id, { status: "succeeded", request_hash: "retired" }));
    await cannotConfirm();
  });
});
