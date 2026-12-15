import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api, internal } from "./_generated/api";
import { encryptedPair } from "./encryption.testHelpers";
import { prepareMigration } from "./legacyMedia.testing";
import { sha256Hex } from "./lib/crypto";
import { PART_MAX_FILES } from "./lib/dataExportPlan";
import { getByUuid } from "./lib/db";
import { encryptionAccount } from "./lib/encryption";
import { newUuid } from "./lib/ids";
import { validEncryptedMediaLength } from "./lib/mediaEncryption";
import { nowIso } from "./lib/time";
import { sweepOrphanStorage } from "./media";
import { endCouple, op, setMediaEnv, storeBlob, uploadAsset } from "./media.testing";
import { protectedUpload } from "./mediaEncryption.testing";
import { createSignedInUser, newTest, type TestUser } from "./test.setup";

beforeEach(() => {
  setMediaEnv();
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-12-13T12:00:00Z"));
});
afterEach(() => vi.useRealTimers());

function link(user: TestUser, assetId: string) {
  return user.as.mutation(api.media.get_media_signed_url, { p_media_asset_id: assetId });
}

function path(url: string) {
  const parsed = new URL(url);
  return parsed.pathname + parsed.search;
}

describe("encrypted story media", () => {
  test("rotating the reader's archive retires only that reader's outstanding file links", async () => {
    const pair = await encryptedPair();
    const { t, alice, bob } = pair;
    const up = await protectedUpload(pair, {});
    await up.finish();
    await alice.as.mutation(api.stories.post_story, { ...op(), p_media_asset_id: up.assetId, p_story_id: up.parentId });
    const [owner] = await link(alice, up.assetId);
    const [partner] = await link(bob, up.assetId);
    const fetch = (url: string) => t.fetch(path(url)).then(response => response.status);
    expect(await fetch(partner.signed_url)).toBe(200);
    await t.run(async ctx => {
      const current = (await encryptionAccount(ctx, bob.userId))!;
      await ctx.db.patch(current._id, { archive_id: newUuid(), generation: current.generation + 1 });
    });
    expect(await fetch(partner.signed_url)).toBe(404);
    expect(await fetch(owner.signed_url)).toBe(200);
    await expect(link(bob, up.assetId)).rejects.toThrow(/42501/);
  });

  test("publishes only ciphertext, charges stored bytes once and invalidates a link after deletion", async () => {
    const pair = await encryptedPair();
    const { t, alice, bob } = pair;
    const marker = `private-${newUuid()}`;
    const description = `alternative-${newUuid()}`;
    const up = await protectedUpload(pair, { marker, description });
    await expect(link(bob, up.assetId)).rejects.toThrow(/42501/);
    const first = await up.finish();
    expect(await up.finish()).toEqual(first);
    const [replayed] = await alice.as.mutation(api.media.create_pending_media_upload, up.reserve);
    expect(replayed.upload_status).toBe("finalized");
    expect(replayed.upload_url).toBeUndefined();
    await expect(link(bob, up.assetId)).rejects.toThrow(/42501/);
    const post = op();
    const args = {
      ...post, p_media_asset_id: up.assetId, p_story_id: up.parentId,
      p_caption: await alice.seal("story_caption", up.parentId, post.p_client_operation_id, marker),
    };
    await alice.as.mutation(api.stories.post_story, args);
    const feed = await bob.as.query(api.stories.get_stories, {});
    expect(feed.stories[0]).toMatchObject({
      id: up.parentId, media_asset_id: up.assetId, caption: args.p_caption, accessibility_text: up.reserve.p_accessibility_text,
    });
    const outsider = await createSignedInUser(t);
    await expect(link(outsider, up.assetId)).rejects.toThrow(/42501/);
    const [grant] = await link(bob, up.assetId);
    expect(grant.media).toEqual({
      id: up.assetId, owner_user_id: alice.userId, reserved_parent_id: up.parentId,
      reserved_by_client_operation_id: up.reserveId, upload_purpose: "story_photo", media_type: "image",
      byte_size: up.bytes.length, sha256: up.sha, encrypted_descriptor: up.descriptor,
    });
    const visible = await t.run(async (ctx) => ({
      media: await getByUuid(ctx, "media_assets", up.assetId),
      story: await getByUuid(ctx, "stories", up.parentId),
      usage: await ctx.db.query("media_storage_usage").collect(),
      operations: await ctx.db.query("client_operations").collect(),
      notifications: await ctx.db.query("notification_outbox").collect(),
    }));
    expect(visible.usage).toHaveLength(1);
    expect(visible.usage[0].byte_size).toBe(up.bytes.length);
    expect(visible.media).toMatchObject({
      encrypted_descriptor: up.descriptor, mime_type: "application/octet-stream", sha256: up.sha,
    });
    expect(visible.media?.width).toBeUndefined();
    expect(visible.media?.height).toBeUndefined();
    expect(visible.media?.duration_ms).toBeUndefined();
    expect(visible.media?.storage_path).toMatch(/\.bin$/);
    for (const canary of [marker, description, "image/jpeg"]) {
      expect(JSON.stringify([visible, up.reserve, up.finalize, args, feed, grant])).not.toContain(canary);
    }
    expect(JSON.stringify(visible.operations)).not.toContain(up.descriptor);
    const response = await t.fetch(path(grant.signed_url));
    expect(response.status).toBe(200);
    expect(response.headers.get("Cache-Control")).toContain("no-store");
    expect(response.headers.get("Content-Type")).toBe("application/octet-stream");
    expect(new Uint8Array(await response.arrayBuffer())).toEqual(up.bytes);
    const range = { headers: { Range: "bytes=2-5" } };
    const partial = await t.fetch(path(grant.signed_url), range);
    expect(partial.status).toBe(206);
    expect(partial.headers.get("Cache-Control")).toBe("private, no-store");
    expect(partial.headers.get("Content-Type")).toBe("application/octet-stream");
    expect(new Uint8Array(await partial.arrayBuffer())).toEqual(up.bytes.slice(2, 6));
    const invalid = await t.fetch(path(grant.signed_url), { headers: { Range: "bytes=999999999-" } });
    expect(invalid.status).toBe(416);
    expect(invalid.headers.get("Cache-Control")).toBe("private, no-store");
    expect((await t.fetch(path(grant.signed_url).replace("reader=partner", "reader=owner"))).status).toBe(403);
    await alice.as.mutation(api.stories.delete_story, { ...op(), p_story_id: up.parentId });
    await expect(link(bob, up.assetId)).rejects.toThrow(/42501/);
    expect((await t.fetch(path(grant.signed_url))).status).toBe(404);
    expect((await t.fetch(path(grant.signed_url), range)).status).toBe(404);
  });

  test("refuses plaintext, substituted scope, metadata, signatures, unsupported storage and ciphertext mismatch", async () => {
    const pair = await encryptedPair();
    const { t, alice, bob } = pair;
    const up = await protectedUpload(pair);
    for (const changed of [
      { p_media_asset_id: newUuid() }, { p_reserved_parent_id: newUuid() }, { p_client_operation_id: newUuid() },
      { p_media_type: "video" }, { p_upload_purpose: "thread_media" }, { p_file_extension: "jpg" },
      { p_encrypted_reservation: undefined }, { p_support_disclosure: true }, { p_accessibility_text: "plaintext" },
      { p_path_context: { extension: "photo.jpg" } },
    ]) {
      await expect(alice.as.mutation(api.media.create_pending_media_upload, { ...up.reserve, ...changed }))
        .rejects.toThrow(/42501/);
    }
    const unrelatedFile = await storeBlob(t, crypto.getRandomValues(new Uint8Array(up.bytes.length)), "application/octet-stream");
    const invalidMime = await storeBlob(t, up.bytes, "image/jpeg");
    for (const changed of [
      { p_encrypted_descriptor: undefined }, { p_encrypted_descriptor: up.descriptor.slice(0, -2) + "AB" },
      { p_encrypted_descriptor: await bob.seal("media_story_photo", up.object, up.revision, "other") },
      { p_encrypted_descriptor: await alice.seal("media_story_photo", up.object, up.revision, "gated", "g") },
      { p_encrypted_descriptor: await alice.seal("media_story_photo", up.object, up.revision, "x".repeat(1_025)) },
      { p_encrypted_descriptor: await alice.seal("media_memory_photo", up.object, up.revision, "wrong") },
      { p_storage_id: unrelatedFile }, { p_storage_id: invalidMime }, { p_sha256_hex: "0".repeat(64) },
      { p_width: 1 }, { p_height: 1 }, { p_duration_ms: 1 }, { p_mime_type: "image/jpeg" }, { p_byte_size: 1 },
      { p_byte_size: up.bytes.length - 1 }, { p_reserved_by_client_operation_id: newUuid() },
      { p_support_disclosure: true },
    ]) {
      await expect(alice.as.mutation(api.media.finalize_media_upload, { ...up.finalize, ...changed })).rejects.toThrow();
    }
    expect(await t.run((ctx) => ctx.db.query("media_storage_usage").collect())).toEqual([]);
    await up.finish();
    const changed = await alice.seal("media_story_photo", up.object, up.revision, "different");
    await expect(alice.as.mutation(api.media.finalize_media_upload, {
      ...up.finalize, p_encrypted_descriptor: changed,
    })).rejects.toThrow(/23505/);
    await expect(alice.as.mutation(api.media.finalize_media_upload, {
      ...up.finalize, ...op(), p_encrypted_descriptor: changed,
    })).rejects.toThrow(/23505/);
  });

  test("verifies descriptions including replays and blocks stale device signatures", async () => {
    const pair = await encryptedPair();
    const { t, alice, bob } = pair;
    const up = await protectedUpload(pair);
    await up.finish();
    await alice.as.mutation(api.stories.post_story, { ...op(), p_media_asset_id: up.assetId, p_story_id: up.parentId });
    const operation = op();
    const edit = {
      ...operation, p_target: { kind: "story" as const, story_id: up.parentId },
      p_text: await alice.seal("media_description", up.parentId, operation.p_client_operation_id, "new description", "g"),
    };
    await expect(alice.as.mutation(api.media.update_accessibility_text, { ...edit, p_text: "not sealed" }))
      .rejects.toThrow(/42501/);
    await expect(bob.as.mutation(api.media.update_accessibility_text, edit)).rejects.toThrow(/42501/);
    await expect(alice.as.mutation(api.media.update_accessibility_text, { ...edit, ...op() })).rejects.toThrow(/42501/);
    expect(await alice.as.mutation(api.media.update_accessibility_text, edit)).toMatchObject({ accessibility_text: edit.p_text });
    await t.run(async (ctx) => {
      const device = await getByUuid(ctx, "encryption_devices", alice.deviceId);
      await ctx.db.patch(device!._id, { revoked_at: nowIso() });
    });
    await expect(alice.as.mutation(api.media.update_accessibility_text, edit)).rejects.toThrow(/42501/);
    await expect(alice.as.mutation(api.media.create_pending_media_upload, up.reserve)).rejects.toThrow(/42501/);
    await expect(up.finish()).rejects.toThrow(/42501/);
  });
});

test("withholds letter descriptors until open and revokes previously issued storage links", async () => {
  const pair = await encryptedPair();
  const { t, alice, bob, coupleId } = pair;
  const up = await protectedUpload(pair, { kind: "letter", purpose: "letter_image", audience: "g" });
  await up.finish();
  const letter = await t.run((ctx) => ctx.db.insert("letters", {
    id: up.parentId, couple_id: coupleId, author_user_id: alice.userId, recipient_user_id: bob.userId,
    media_asset_id: up.assetId, state: "sealed", delivery_kind: "at", moderation_status: "visible",
    created_at: nowIso(), waits_since: nowIso(),
  }));
  expect((await link(alice, up.assetId))[0].media?.encrypted_descriptor).toBe(up.descriptor);
  await expect(link(bob, up.assetId)).rejects.toThrow(/42501/);
  await t.run((ctx) => ctx.db.patch(letter, { state: "delivered", delivered_at: nowIso() }));
  await expect(link(bob, up.assetId)).rejects.toThrow(/42501/);
  await t.run((ctx) => ctx.db.patch(letter, { state: "opened", opened_at: nowIso() }));
  const [allowed] = await link(bob, up.assetId);
  expect(allowed.media?.encrypted_descriptor).toBe(up.descriptor);
  expect((await t.fetch(path(allowed.signed_url))).status).toBe(200);
  await endCouple(t, coupleId, alice.userId);
  await expect(link(bob, up.assetId)).rejects.toThrow(/42501/);
  expect((await t.fetch(path(allowed.signed_url))).status).toBe(404);
});

test("the view-once grant never reaches the sender or a feed and expires on the recipient's open", async () => {
  const pair = await encryptedPair();
  const { t, alice, bob, coupleId } = pair;
  const up = await protectedUpload(pair, {
    kind: "thread_message_media", purpose: "thread_media", audience: "g", description: "view-once-canary",
  });
  await up.finish();
  await expect(link(bob, up.assetId)).rejects.toThrow();
  const operation = op();
  const binding = await sha256Hex([`couple:${coupleId}`, up.parentId, await sha256Hex("|" + up.assetId + "|1"), "-"].join("|"));
  const [message] = await alice.as.mutation(api.threads.create_couple_thread_with_message, {
    ...operation, p_couple_id: coupleId, p_media_asset_ids: [up.assetId], p_body: null, p_view_once: true,
    p_message_auth: await alice.seal("thread_send", binding, operation.p_client_operation_id, "1"),
  });
  await expect(link(alice, up.assetId)).rejects.toThrow();
  const [allowed] = await link(bob, up.assetId);
  const before = await bob.as.query(api.threads.get_thread_messages, { p_thread_id: message.thread_id, p_limit: 10 });
  expect(JSON.stringify(before)).not.toContain(up.descriptor);
  expect(JSON.stringify(before)).not.toContain(up.reserve.p_accessibility_text);
  expect(allowed.media?.encrypted_descriptor).toBe(up.descriptor);
  expect((await t.fetch(path(allowed.signed_url))).status).toBe(200);
  await bob.as.mutation(api.threads.act_on_view_once_message, {
    ...op(), p_message_id: message.message_id, p_action: "open",
  });
  await expect(link(bob, up.assetId)).rejects.toThrow();
  await expect(link(alice, up.assetId)).rejects.toThrow();
  expect((await t.fetch(path(allowed.signed_url))).status).toBe(404);
});

async function pendingScreenshot() {
  const { t, alice, bob } = await encryptedPair();
  const reservation = {
    ...op(), p_reserved_parent_kind: "problem_report", p_reserved_parent_id: newUuid(),
    p_media_type: "image", p_upload_purpose: "problem_report_screenshot", p_file_extension: "jpg",
  };
  await expect(alice.as.mutation(api.media.create_pending_media_upload, reservation)).rejects.toThrow();
  const [reserved] = await alice.as.mutation(api.media.create_pending_media_upload, {
    ...reservation, p_support_disclosure: true,
  });
  const bytes = new TextEncoder().encode("selected synthetic screenshot");
  const finish = {
    ...reservation, ...op(), p_media_asset_id: reserved.media_asset_id, p_width: 100, p_height: 100,
    p_reserved_by_client_operation_id: reservation.p_client_operation_id,
    p_storage_id: await storeBlob(t, bytes, "image/jpeg"), p_bucket: reserved.bucket, p_storage_path: reserved.storage_path,
    p_byte_size: bytes.length, p_sha256_hex: await sha256Hex(bytes), p_mime_type: "image/jpeg",
  };
  const { p_file_extension: _extension, ...request } = finish;
  return { t, alice, bob, reserved, request };
}

test("the orphan sweep removes a disclosed screenshot interrupted by an account switch", async () => {
  const { t, bob, reserved, request } = await pendingScreenshot();
  await expect(bob.as.mutation(api.media.finalize_media_upload, {
    ...request, p_support_disclosure: true,
  })).rejects.toThrow(/42501/);
  const exists = () => t.run(async ctx => (await ctx.db.system.get(request.p_storage_id as never)) !== null);
  vi.setSystemTime(new Date("2026-12-13T14:30:00Z"));
  await t.mutation(internal.media.cleanup_media_storage, {});
  expect((await t.run(ctx => getByUuid(ctx, "media_assets", reserved.media_asset_id)))?.upload_status).toBe("expired");
  await t.mutation(internal.media.sweep_orphan_storage, {});
  expect(await exists()).toBe(true);
  vi.setSystemTime(new Date("2026-12-13T20:30:00Z"));
  await t.mutation(internal.media.sweep_orphan_storage, {});
  expect(await exists()).toBe(false);
});

test.each([true, false])("a missed sweep still catches only the abandoned screenshot (first scan %s)", async first => {
  const { t, alice, request } = await pendingScreenshot();
  if (!first) await t.mutation(internal.media.sweep_orphan_storage, {});
  // The first copy is linked. Its interrupted neighbor is a second POST with the same bytes.
  await alice.as.mutation(api.media.finalize_media_upload, { ...request, p_support_disclosure: true });
  const abandoned = await storeBlob(t, new TextEncoder().encode("selected synthetic screenshot"), "image/jpeg");
  vi.setSystemTime(new Date("2026-12-16T12:00:00Z"));
  const checkpoint = () => t.run(async ctx => (await ctx.db.query("media_sweep_progress").unique())?.scan_from);
  const initial = await checkpoint();
  await t.mutation(internal.media.sweep_orphan_storage, { limit: 1 });
  expect(await checkpoint()).toEqual(initial);
  await t.finishAllScheduledFunctions(vi.runAllTimers);
  expect(await checkpoint()).toBe(Date.parse("2026-12-16T09:00:00Z"));
  expect(await t.run(ctx => ctx.db.system.get(abandoned as never))).toBeNull();
  expect(await t.run(ctx => ctx.db.system.get(request.p_storage_id as never))).not.toBeNull();
});

test("the first scan removes an old unclaimed upload and leaves both sides of a staged import intact", async () => {
  const { t, stage, ticket, stored, storageId } = await prepareMigration();
  await stage();
  const abandoned = await storeBlob(t, new TextEncoder().encode("interrupted before upgrade"), "image/jpeg");
  // The ticket expiry job was delayed along with the sweep.
  vi.setSystemTime(new Date("2026-12-16T12:00:00Z"));
  await t.mutation(internal.media.sweep_orphan_storage, {});
  expect(await t.run(ctx => ctx.db.system.get(abandoned as never))).toBeNull();
  expect(await t.run(ctx => ctx.db.system.get(stored))).not.toBeNull();
  expect(await t.run(ctx => ctx.db.system.get(storageId))).not.toBeNull();
  await t.mutation(internal.legacyMedia.expire, { ticket });
  expect(await t.run(ctx => ctx.db.system.get(storageId))).toBeNull();
  expect(await t.run(ctx => ctx.db.system.get(stored))).not.toBeNull();
});

test("finishing a pre-upgrade 24-hour page cannot mark earlier uploads as checked", async () => {
  const t = newTest();
  const upload = () => t.run(ctx => ctx.storage.store(new Blob(["same bytes"])));
  const old = await upload();
  vi.setSystemTime(new Date("2026-12-16T12:00:00Z"));
  await upload();
  await upload();
  vi.setSystemTime(new Date("2026-12-16T18:00:00Z"));
  const windowEnd = Date.parse("2026-12-16T15:00:00Z");
  const page = await t.run(ctx => sweepOrphanStorage(ctx, windowEnd, 1, null));
  expect(page.removed).toBe(1);
  expect(await t.mutation(internal.media.sweep_orphan_blobs, {
    window_end: windowEnd, limit: 1, cursor: page.continueCursor!,
  })).toBe(1);
  expect(await t.run(ctx => ctx.db.system.get(old))).not.toBeNull();
  await t.mutation(internal.media.sweep_orphan_storage, {});
  expect(await t.run(ctx => ctx.db.system.get(old))).toBeNull();
});

test("a lost blob page is retried across missed windows without skipping uploads made during recovery", async () => {
  const { t, alice, request } = await pendingScreenshot();
  await alice.as.mutation(api.media.finalize_media_upload, { ...request, p_support_disclosure: true });
  const sweep = () => t.mutation(internal.media.sweep_orphan_storage, { limit: 1 });
  const upload = () => storeBlob(t, new TextEncoder().encode("selected synthetic screenshot"), "image/jpeg");
  const files = () => t.run(async ctx => (await ctx.db.system.query("_storage").collect()).map(file => file._id));
  const checkpoint = () => t.run(async ctx => (await ctx.db.query("media_sweep_progress").unique())?.scan_from);
  await sweep();
  const completed = await checkpoint();
  const missed = await upload();
  vi.setSystemTime(new Date("2026-12-15T12:00:00Z"));
  await sweep();
  // The linked file occupied the first page. Lose only the next blob job.
  await t.run(async ctx => {
    const chain = await ctx.db.query("job_chains").withIndex("by_name", q => q.eq("name", "orphan_blob_sweep")).unique();
    await ctx.scheduler.cancel(chain!.job_id);
  });
  expect(await checkpoint()).toBe(completed);
  const between = await upload();
  vi.setSystemTime(new Date("2026-12-17T12:00:00Z"));
  await sweep();
  expect(await files()).toEqual([request.p_storage_id, missed, between]);
  const later = await upload();
  // The restarted chain finishes two days late. Its original end must stay fixed.
  vi.setSystemTime(new Date("2026-12-19T12:00:00Z"));
  await t.finishAllScheduledFunctions(vi.runAllTimers);
  expect(await checkpoint()).toBe(Date.parse("2026-12-17T09:00:00Z"));
  expect(await files()).toEqual([request.p_storage_id, later]);
  await sweep();
  await t.finishAllScheduledFunctions(vi.runAllTimers);
  expect(await files()).toEqual([request.p_storage_id]);
});

test("a backlog of due assets and interrupted uploads drains within the same sweep", async () => {
  const t = newTest({ enforceLimits: true });
  const user = await createSignedInUser(t);
  const photo = await uploadAsset(t, user, {
    kind: "profile_photo", purpose: "profile_photo", parentId: user.userId,
    mediaType: "image", extension: "jpg", mime: "image/jpeg",
  });
  const { _id, _creationTime, ...asset } = (await t.run(ctx => getByUuid(ctx, "media_assets", photo.assetId)))!;
  // The same bytes may have succeeded once and been retried without finalizing.
  for (let i = 0; i < 320; i++) {
    await t.run(async ctx => {
      const storage_id = await ctx.storage.store(new Blob([photo.bytes as BlobPart]));
      if (i >= 200) return;
      const id = newUuid();
      await ctx.db.insert("media_assets", {
        ...asset, id, storage_id, storage_path: `${user.userId}/${id}.jpg`, reserved_by_client_operation_id: newUuid(),
      });
    });
  }
  vi.setSystemTime(new Date("2026-12-14T14:00:00Z"));
  await t.mutation(internal.media.sweep_orphan_storage, {});
  await t.finishAllScheduledFunctions(vi.runAllTimers);
  const assets = await t.run(ctx => ctx.db.query("media_assets").collect());
  expect(assets.filter(row => row.storage_delete_status === "pending")).toHaveLength(201);
  const remaining = await t.run(ctx => ctx.db.system.query("_storage").collect());
  expect(new Set(remaining.map(row => row._id))).toEqual(new Set(assets.map(row => row.storage_id)));
});

test("a pre-upgrade continuation reaches an interrupted upload behind many full export parts", async () => {
  const t = newTest({ enforceLimits: true });
  await t.run(ctx => ctx.storage.store(new Blob(["first"])));
  const asset_ids = Array.from({ length: PART_MAX_FILES }, () => newUuid());
  for (let i = 0; i < 160; i++) {
    await t.run(async ctx => {
      const storage_id = await ctx.storage.store(new Blob(["archive"]));
      await ctx.db.insert("data_export_parts", {
        id: newUuid(), export_id: newUuid(), part_number: 1, file_name: "data.zip",
        asset_ids, storage_id, created_at: nowIso(),
      });
    });
  }
  const last = await t.run(ctx => ctx.storage.store(new Blob(["last"])));
  vi.setSystemTime(new Date("2026-12-13T18:00:00Z"));
  const window_end = Date.parse("2026-12-13T15:00:00Z");
  const page = await t.run(ctx => sweepOrphanStorage(ctx, window_end, 1, null));
  await t.mutation(internal.media.sweep_orphan_blobs, {
    window_end, limit: 500, cursor: page.continueCursor!,
  });
  await t.finishAllScheduledFunctions(vi.runAllTimers);
  expect(await t.run(ctx => ctx.db.system.get(last))).toBeNull();
  expect(await t.run(ctx => ctx.db.system.query("_storage").collect())).toHaveLength(160);
  expect(await t.run(ctx => ctx.db.query("media_sweep_progress").unique())).toBeNull();
});

test("an explicit screenshot disclosure is a separate owner-only upload, never couple media", async () => {
  const { alice, bob, reserved, request } = await pendingScreenshot();
  await expect(alice.as.mutation(api.media.finalize_media_upload, request)).rejects.toThrow();
  await alice.as.mutation(api.media.finalize_media_upload, { ...request, p_support_disclosure: true });
  for (const user of [alice, bob]) await expect(link(user, reserved.media_asset_id)).rejects.toThrow();
});

test("bounds ciphertext without reducing the maximum photo and video sizes or allowing empty final chunks", () => {
  // Independent boundary lengths from the Tink RAW interop vectors used by EncryptedMediaStreamTests.
  for (const [length, size] of [
    [1, 57], [1_048_520, 1_048_576], [1_048_521, 1_048_593], [2_097_080, 2_097_152],
    [2_097_081, 2_097_169], [10_485_760, 10_485_976], [83_886_080, 83_887_416],
  ]) {
    expect(validEncryptedMediaLength(size, length)).toBe(true);
    expect(validEncryptedMediaLength(size, length - 1)).toBe(false);
  }
  for (const size of [0, 56, 82.5, Infinity, NaN, 1_048_577, 1_048_592, 2_097_168]) {
    expect(validEncryptedMediaLength(size, 83_886_080)).toBe(false);
  }
});
