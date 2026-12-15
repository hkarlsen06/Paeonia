import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api } from "./_generated/api";
import type { Id } from "./_generated/dataModel";
import { encrypt, freshKey, wrappingKey } from "./encryption.testHelpers";
import { activate, makePeriod, makeVault, pair, paired, provision, replacement } from "./encryptionTrust.testing";
import { sha256Hex } from "./lib/crypto";
import { getByUuid } from "./lib/db";
import { newUuid } from "./lib/ids";
import { reopenCouple } from "./lib/relationshipRestore";
import { op, storeBlob } from "./media.testing";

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

type Pair = Awaited<ReturnType<typeof paired>>;
const rejected = (call: Promise<unknown>) => expect(call).rejects.toThrow(/42501/);
const reserve = api.media.create_pending_media_upload;
const finalize = api.media.finalize_media_upload;
const mime = "application/octet-stream";
const file = () => ({ id: newUuid(), parent: newUuid(), reserve: op(), finalize: op() });
type File = ReturnType<typeof file>;

// Sign the same independent reservation, authorization and file identities as the app.
async function sign({ alice, period, coupleId }: Pair, kind: string, object: string, revision: string) {
  const header = ["p1", "s", alice.userId, coupleId, period.epoch.id, alice.phone.device.id,
    alice.account.archive_id, kind, object, revision].join(".");
  const key = await freshKey();
  const raw = new Uint8Array(await crypto.subtle.exportKey("raw", key));
  const owner = await encrypt(alice.archiveKey, raw, header + ".owner");
  const shared = await encrypt(await wrappingKey(period.sharedKey, header), raw, header + ".shared");
  const body = await encrypt(key, new Uint8Array([1]), header + ".body");
  const text = [header, owner, shared, body].join(".");
  return text + "." + await alice.phone.sign(text);
}

async function intent(p: Pair, f: File, previous?: string) {
  const object = [f.id, f.parent, "image"].join(":");
  const id = f.reserve.p_client_operation_id;
  return {
    ...f.reserve, p_media_asset_id: f.id, p_couple_id: p.coupleId,
    p_reserved_parent_kind: "story", p_reserved_parent_id: f.parent, p_upload_purpose: "story_photo",
    p_media_type: "image", p_file_extension: "bin",
    p_encrypted_reservation: await sign(p, "media_reserve_story_photo", object, id),
    p_encrypted_rotation: previous ? await sign(p, "media_rotate_story_photo", object, id + ":" + previous) : undefined,
  };
}

async function upload(p: Pair, f: File) {
  const bytes = crypto.getRandomValues(new Uint8Array(512));
  const id = f.reserve.p_client_operation_id;
  const sha = await sha256Hex(bytes);
  return {
    ...f.finalize, p_media_asset_id: f.id, p_reserved_by_client_operation_id: id,
    p_bucket: "couple-media", p_storage_path: p.coupleId + "/image/" + f.id + ".bin",
    p_storage_id: await storeBlob(p.t, bytes, mime),
    p_reserved_parent_kind: "story", p_reserved_parent_id: f.parent, p_upload_purpose: "story_photo",
    p_media_type: "image", p_mime_type: mime, p_byte_size: bytes.length, p_sha256_hex: sha,
    p_encrypted_descriptor: await sign(p, "media_story_photo", [f.id, f.parent, "image"].join(":"),
      [id, bytes.length, sha].join(":")),
  };
}

async function rotate(p: Pair, who: "alice" | "bob"): Promise<Pair> {
  const previous = p[who];
  const next = await makeVault(previous, previous.account);
  await previous.as.mutation(api.encryption.replace_vault, await replacement(previous, next, "rotate"));
  const peer = who === "alice" ? p.bob : p.alice;
  const period = await makePeriod(peer, next, p.coupleId, p.period);
  await activate(peer, next, period);
  return { ...p, [who]: next, period };
}

const post = (p: Pair, f: File) => p.alice.as.mutation(api.stories.post_story,
  { ...op(), p_media_asset_id: f.id, p_story_id: f.parent });

describe("authorized media retries across key rotation", () => {
  test("a locally staged intent that never reached the server creates one original reservation", async () => {
    const old = await paired();
    const f = file();
    const stale = await intent(old, f);
    const next = await rotate(old, "bob");
    const actor = next.alice.as;
    await rejected(actor.mutation(reserve, stale));
    const fresh = await intent(next, f, old.period.epoch.id);
    await actor.mutation(reserve, fresh);
    await actor.mutation(reserve, { ...fresh, p_encrypted_rotation: undefined });
    const done = await upload(next, f);
    await actor.mutation(finalize, done);
    await actor.mutation(finalize, done);
    const ledger = await next.t.run(async ctx => (await ctx.db.query("client_operations").collect())
      .filter(row => row.idempotency_scope === "media_assets").map(row => row.client_operation_id));
    expect(ledger).toEqual([f.reserve.p_client_operation_id, f.finalize.p_client_operation_id]);
  });

  test.each(["alice", "bob"] as const)("after %s rotates the original file id survives every uncommitted step", async who => {
    const old = await paired();
    const { t } = old;
    const stages = [file(), file(), file()];
    const initial = await Promise.all(stages.map(f => intent(old, f)));
    for (const args of initial) await old.alice.as.mutation(reserve, args);
    const inFlight = await upload(old, stages[1]);
    const done = await upload(old, stages[2]);
    await old.alice.as.mutation(finalize, done);
    const receipts = await t.run(ctx => ctx.db.query("client_operations").collect());
    const fresh = await rotate(old, who);
    const actor = fresh.alice.as;
    await rejected(actor.mutation(reserve, initial[0]));
    await rejected(actor.mutation(finalize, inFlight));
    await rejected(actor.mutation(finalize, done));
    await rejected(post(fresh, stages[2]));
    for (const f of stages) {
      const renewed = await intent(fresh, f, old.period.epoch.id);
      const ordinary = { ...renewed, p_encrypted_rotation: undefined };
      await expect(actor.mutation(reserve, ordinary)).rejects.toThrow("media upload requires rotation from");
      const [row] = await actor.mutation(reserve, renewed);
      expect(row).toMatchObject({ upload_status: "pending", media_asset_id: f.id });
      expect((await actor.mutation(reserve, ordinary))[0].upload_status).toBe("pending");
      const bytes = await upload(fresh, f);
      expect(bytes.p_sha256_hex).not.toEqual(done.p_sha256_hex);
      const committed = await actor.mutation(finalize, bytes);
      expect(await actor.mutation(finalize, bytes)).toEqual(committed);
      expect((await actor.mutation(reserve, ordinary))[0].upload_status).toBe("finalized");
      await post(fresh, f);
    }
    const result = await t.run(async ctx => ({
      removed: await ctx.db.system.get(done.p_storage_id as Id<"_storage">),
      assets: await ctx.db.query("media_assets").collect(),
      stories: await ctx.db.query("stories").collect(),
      usage: await ctx.db.query("media_storage_usage").unique(),
      ledger: await ctx.db.query("client_operations").collect(),
    }));
    expect(result.removed).toBeNull();
    expect(result.usage?.byte_size).toBe(512 * stages.length);
    expect(result.stories).toHaveLength(stages.length);
    expect(result.assets).toHaveLength(stages.length);
    expect(result.ledger).toEqual(expect.arrayContaining(receipts));
    for (const asset of result.assets) {
      expect(asset.reservation_epoch_id).toBe(fresh.period.epoch.id);
      expect(asset.reservation_device_id).toBe(fresh.alice.phone.device.id);
      expect(asset.reservation_previous_epoch_id).toBe(old.period.epoch.id);
    }
    await rejected(actor.mutation(finalize, done));
    await rejected(actor.mutation(finalize, inFlight));
  });

  test.each(["visible", "archived"])("a %s attachment is immutable even for an authorized replacement phone", async state => {
    const old = await paired();
    const f = file();
    await old.alice.as.mutation(reserve, await intent(old, f));
    const done = await upload(old, f);
    await old.alice.as.mutation(finalize, done);
    await post(old, f);
    if (state === "archived") {
      // A restored snapshot can have the historical link before its
      // orphan marker is rebuilt. It is still a committed attachment.
      await old.t.run(async ctx => {
        const row = await getByUuid(ctx, "stories", f.parent);
        await ctx.db.patch(row!._id, { deleted_at: new Date().toISOString() });
      });
    }
    const snapshot = () => old.t.run(async ctx => ({
      asset: await getByUuid(ctx, "media_assets", f.id), story: await getByUuid(ctx, "stories", f.parent),
      usage: await ctx.db.query("media_storage_usage").unique(),
      blob: await ctx.db.system.get(done.p_storage_id as Id<"_storage">),
    }));
    const before = await snapshot();
    const current = await rotate(old, "alice");
    await rejected(current.alice.as.mutation(reserve, await intent(current, f, old.period.epoch.id)));
    await rejected(current.alice.as.mutation(finalize, await upload(current, f)));
    expect(await snapshot()).toEqual(before);
  });

  test("the current proof binds this reservation and the old epoch, device and operation are checked", async () => {
    const old = await paired();
    const f = file();
    await old.alice.as.mutation(reserve, await intent(old, f));
    const current = await rotate(old, "alice");
    const previous = old.period.epoch.id;
    const args = await intent(current, f, previous);
    const wrong = await intent(current, file(), previous);
    const staleSigner = await intent({ ...current, alice: old.alice }, f, previous);
    const actor = current.alice.as;
    for (const patch of [
      { p_encrypted_rotation: wrong.p_encrypted_rotation },
      { p_encrypted_rotation: staleSigner.p_encrypted_rotation },
      { p_client_id: newUuid() }, { p_client_sequence: 4984 }, { p_client_operation_id: newUuid() },
      { p_upload_purpose: "thread_media" }, { p_media_asset_id: newUuid() }, { p_reserved_parent_id: newUuid() },
    ]) await rejected(actor.mutation(reserve, { ...args, ...patch }));
    await rejected(actor.mutation(reserve, await intent(current, f, newUuid())));
    await rejected(actor.mutation(reserve, staleSigner));
    await rejected(current.bob.as.mutation(reserve, args));
    await actor.mutation(reserve, args);
    const next = await rotate(current, "bob");
    await next.alice.as.mutation(reserve, await intent(next, f, current.period.epoch.id));
    await next.alice.as.mutation(finalize, await upload(next, f));
    await post(next, f);
  });

  test("a lost or unrelated historical reservation receipt cannot authorize replacement", async () => {
    const old = await paired();
    const f = file();
    await old.alice.as.mutation(reserve, await intent(old, f));
    await old.alice.as.mutation(finalize, await upload(old, f));
    const next = await rotate(old, "bob");
    const args = await intent(next, f, old.period.epoch.id);
    const original = await old.t.run(ctx => getByUuid(ctx, "media_assets", f.id));
    const row = await old.t.run(ctx => ctx.db.query("client_operations")
      .withIndex("by_user_id_client_operation_id", q => q.eq("user_id", old.alice.userId)
        .eq("client_operation_id", f.reserve.p_client_operation_id)).unique());
    await old.t.run(ctx => ctx.db.patch(row!._id, { stored_response: { media_asset_id: newUuid() } }));
    await rejected(next.alice.as.mutation(reserve, args));
    await old.t.run(ctx => ctx.db.delete(row!._id));
    await rejected(next.alice.as.mutation(reserve, args));
    expect(await old.t.run(ctx => getByUuid(ctx, "media_assets", f.id))).toEqual(original);
  });

  test.each(["reunion", "new partner"])("even a current signing key cannot reattach after a %s", async scenario => {
    const old = await paired();
    const f = file();
    await old.alice.as.mutation(reserve, await intent(old, f));
    await old.alice.as.mutation(finalize, await upload(old, f));
    const { alice, t } = old;
    await alice.as.mutation(api.relationship.leave_relationship, op());
    if (scenario === "reunion") {
      await t.run(async ctx => reopenCouple(ctx, (await getByUuid(ctx, "couples", old.coupleId))!, alice.userId));
    }
    const bob = scenario === "reunion" ? old.bob : await provision(t);
    const coupleId = scenario === "reunion" ? old.coupleId : await pair(alice, bob);
    const period = await makePeriod(alice, bob, coupleId, scenario === "reunion" ? old.period : undefined);
    await activate(alice, bob, period);
    const fresh = { ...old, bob, coupleId, period };
    await rejected(alice.as.mutation(reserve, await intent(fresh, f, old.period.epoch.id)));
    await rejected(alice.as.mutation(reserve, await intent(fresh, f)));
    await rejected(post(fresh, f));
    const row = await t.run(ctx => getByUuid(ctx, "media_assets", f.id));
    expect(row?.reservation_epoch_id).toBe(old.period.epoch.id);
  });
});
