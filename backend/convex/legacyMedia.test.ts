import { expect, test } from "vitest";
import { api, internal } from "./_generated/api";
import { sha256Hex } from "./lib/crypto";
import { getByUuid } from "./lib/db";
import { sealedHeader } from "./lib/encryption";
import { materializeFirstDayDrafts } from "./lib/firstDay";
import { newUuid } from "./lib/ids";
import { nowIso } from "./lib/time";
import { mediaFixture, prepareMigration } from "./legacyMedia.testing";

test("a signed owner import checks both GETs and swaps only after verification", async () => {
  const f = await prepareMigration();
  const before = await f.asset();
  expect((await f.download(f.ticket, "check", f.digest)).status).toBe(403);
  expect((await f.download(f.ticket, "source", f.msg.version, f.bob)).status).toBe(403);
  expect((await f.download(f.ticket, "source", f.digest)).status).toBe(403);
  await f.stage();
  await f.stage();
  const replay = await f.reserve();
  expect(replay.ticket).toBe(f.ticket);
  expect(replay.upload_url).toBeUndefined();
  expect(replay.staged?.encrypted_descriptor).toBe(f.envelopes.encrypted_descriptor);
  await expect(f.commit(newUuid())).rejects.toThrow(/42501/);
  expect(await f.asset()).toEqual(before);
  const nonce = await f.readback();
  expect(await f.asset()).toEqual(before);
  await f.commit(nonce);
  await f.commit(nonce);
  await expect(f.commit(newUuid())).rejects.toThrow(/42501/);
  const after = await f.asset();
  expect(after).toMatchObject({
    _id: f.row, id: f.id, storage_id: f.storageId, mime_type: "application/octet-stream",
    byte_size: f.encrypted.length, sha256: f.digest, created_at: f.date, updated_at: f.date,
    reserved_parent_id: f.parent, reserved_by_client_operation_id: f.operation,
  });
  expect(sealedHeader(after!.encrypted_descriptor!).imported).toBe(true);
  expect(after!.width).toBeUndefined();
  expect(after!.height).toBeUndefined();
  expect(after!.storage_path.endsWith(".bin")).toBe(true);
  expect(JSON.stringify(after)).not.toContain(f.description);
  expect(JSON.stringify(after)).not.toContain(f.sha);
  expect(await f.list()).toEqual({ items: [], cursor: null, unsupported: 0 });
  expect((await f.download(f.ticket, "source", f.msg.version)).status).toBe(403);
  const [signed] = await f.bob.as.mutation(api.media.get_media_signed_url, { p_media_asset_id: f.id });
  expect(signed.media?.encrypted_descriptor).toBe(f.envelopes.encrypted_descriptor);
  await f.t.run(async ctx => {
    expect(await ctx.db.system.get(f.stored)).toBeNull();
    expect(await ctx.db.system.get(f.storageId)).not.toBeNull();
    expect(await ctx.db.query("legacy_media_uploads").collect()).toHaveLength(0);
    expect((await ctx.db.query("media_storage_usage").unique())?.byte_size).toBe(f.encrypted.length);
    expect((await getByUuid(ctx, "stories", f.parent))?.media_asset_id).toBe(f.id);
  });
});

test("discovery requires consent, a current owner and a signature specific to the page", async () => {
  const f = await mediaFixture();
  await expect(f.list()).rejects.toThrow(/42501/);
  await f.begin();
  await expect(f.alice.as.query(api.legacyMedia.discover, { proof: await f.proof("begin") })).rejects.toThrow(/42501/);
  await expect(f.bob.as.query(api.legacyMedia.discover, { proof: await f.proof("begin") })).rejects.toThrow(/42501/);
  const { items } = await f.list();
  expect(items).toHaveLength(1);
  await f.t.run(ctx => ctx.db.patch(f.row, { owner_user_id: f.bob.userId }));
  expect((await f.list()).items).toHaveLength(0);
  await f.t.run(ctx => ctx.db.patch(f.row, { owner_user_id: f.alice.userId, moderation_status: "removed" }));
  expect((await f.list()).items).toHaveLength(0);
  await f.t.run(ctx => ctx.db.patch(f.row, { moderation_status: "visible", deleted_at: nowIso() }));
  expect((await f.list()).items).toHaveLength(0);
});

test("normal writes, changed object, partner signatures and unsealed alternatives cannot replace import envelopes", async () => {
  const f = await prepareMigration();
  const kind = "media_story_photo";
  for (const descriptor of [
    await f.alice.seal(kind, f.object, f.revision, "original", "s"),
    await f.alice.seal(kind, newUuid(), f.revision, "wrong object", "s", true),
    await f.alice.seal(kind, f.object, newUuid(), "wrong operation", "s", true),
    await f.bob.seal(kind, f.object, f.revision, "wrong author", "s", true),
  ]) await expect(f.stage({ encrypted_descriptor: descriptor })).rejects.toThrow(/42501/);
  await expect(f.stage({ accessibility_text: f.description })).rejects.toThrow(/42501/);
  await expect(f.stage({ accessibility_text: undefined })).rejects.toThrow(/42501/);
  await expect(f.stage({ storage_id: f.stored })).rejects.toThrow(/42501/);
  expect((await f.asset())?.storage_id).toBe(f.stored);
});

test("editing the original, revocation and expiry deny check or swap, preserving the original", async () => {
  const f = await prepareMigration();
  await f.stage();
  const nonce = await f.readback();
  await f.t.run(ctx => ctx.db.patch(f.row, { accessibility_text: "new description" }));
  await expect(f.commit(nonce)).rejects.toThrow(/42501/);
  await f.t.run(async ctx => {
    await ctx.db.patch(f.row, { accessibility_text: f.description });
    const device = (await getByUuid(ctx, "encryption_devices", f.alice.deviceId))!;
    await ctx.db.patch(device._id, { revoked_at: nowIso() });
  });
  expect((await f.download(f.ticket, "check", f.digest)).status).toBe(403);
  await expect(f.commit(nonce)).rejects.toThrow(/42501/);
  await f.t.run(async ctx => {
    const ticket = (await getByUuid(ctx, "legacy_media_uploads", f.ticket))!;
    await ctx.db.patch(ticket._id, { expires_at: Date.now() - 1 });
  });
  await f.t.mutation(internal.legacyMedia.expire, { ticket: f.ticket });
  await f.t.run(async ctx => {
    expect(await ctx.db.system.get(f.stored)).not.toBeNull();
    expect(await ctx.db.system.get(f.storageId)).toBeNull();
    expect(await ctx.db.get(f.row)).toMatchObject({ sha256: f.sha, storage_id: f.stored });
  });
});

test("a surviving reference keeps the old object while migration preserves the signed partner profile grant", async () => {
  const f = await prepareMigration("profile");
  const old = await f.asset();
  await f.t.run(async ctx => {
    const { _id, _creationTime, ...fields } = old!;
    await ctx.db.insert("media_assets", { ...fields, id: newUuid(), storage_path: newUuid() + ".jpg" });
  });
  await expect(f.stage({ shared_encrypted_descriptor: undefined })).rejects.toThrow(/42501/);
  await f.stage();
  await f.commit(await f.readback());
  expect(await f.t.run(ctx => ctx.db.system.get(f.stored))).not.toBeNull();
  const [signed] = await f.bob.as.mutation(api.media.get_media_signed_url, { p_media_asset_id: f.id });
  expect(signed.media?.encrypted_descriptor).toBe(f.envelopes.shared_encrypted_descriptor);
});

test("widget bounds, count and size switch together while preserving revision identity", async () => {
  const f = await prepareMigration("widget");
  expect(f.msg.source.geometry).toMatchObject({ canvasSide: 360, strokeCount: 5, pointCount: 180 });
  await expect(f.stage({ sealed_bounds: undefined })).rejects.toThrow(/42501/);
  await f.stage();
  await f.commit(await f.readback());
  const drawing = await f.t.run(ctx => getByUuid(ctx, "widget_drawing_revisions", f.parent));
  expect(drawing).toMatchObject({
    id: f.parent, payload_media_asset_id: f.id, payload_bytes: f.encrypted.length, uncompressed_bytes: f.encrypted.length,
    bounds: { sealed: f.envelopes.sealed_bounds, accessibilityText: f.envelopes.accessibility_text },
    updated_at: f.date, created_at: f.date,
  });
  expect(drawing?.stroke_count).toBeUndefined();
  expect(drawing?.point_count).toBeUndefined();
  expect(JSON.stringify(drawing)).not.toContain(f.description);
});

test("view-once media stays excluded, including an item previously kept", async () => {
  const f = await mediaFixture("viewOnce");
  await f.begin();
  expect((await f.list()).items).toEqual([]);
  await f.t.run(async ctx => {
    const message = (await getByUuid(ctx, "thread_messages", f.parent))!;
    await ctx.db.patch(message._id, {
      view_once: undefined, view_once_expires_at: undefined, saved_by_user_id: f.bob.userId,
    });
  });
  expect((await f.list()).items).toEqual([]);
  expect((await f.asset())?.storage_id).toBe(f.stored);
});

test("the partner cannot reuse an owner's reserve, stage or commit proof", async () => {
  const f = await prepareMigration();
  const reserve = `media-reserve:${f.id}:${f.msg.version}`;
  await expect(f.bob.as.mutation(api.legacyMedia.reserve, {
    asset_id: f.id, version: f.msg.version, proof: await f.proof(reserve),
  })).rejects.toThrow(/42501/);
  const original = await f.download(f.ticket, "source", f.msg.version);
  const stage = await sha256Hex([
    original.headers.get("X-Paeonia-Challenge"), f.storageId, f.encrypted.length, f.digest,
    f.envelopes.encrypted_descriptor, "", f.envelopes.accessibility_text, "",
  ].join("\n"));
  await expect(f.bob.as.mutation(api.legacyMedia.stage, {
    ...f.envelopes, proof: await f.proof(`media-stage:${f.ticket}:${stage}`),
  })).rejects.toThrow(/42501/);
  await f.stage();
  const challenge = await f.readback();
  const receipt = await sha256Hex([f.id, challenge, f.digest].join("\n"));
  await expect(f.bob.as.mutation(api.legacyMedia.commit, {
    challenge, asset_id: f.id, ticket: f.ticket, sha256: f.digest,
    proof: await f.proof(`media-commit:${f.ticket}:${receipt}`),
  })).rejects.toThrow(/42501/);
  expect((await f.asset())?.storage_id).toBe(f.stored);
});

test("a previously shared first-day gift remains visible on the partner canvas after migration", async () => {
  const f = await prepareMigration("gift");
  expect(f.msg.source.personal).toBe(false);
  await f.stage();
  await f.commit(await f.readback());
  expect((await f.asset())?.storage_path.startsWith(f.coupleId + "/")).toBe(true);
  const [canvas] = await f.bob.as.query(api.widget.get_widget_canvas, {});
  expect(canvas.payload_media_asset_id).toBe(f.id);
  expect(canvas.bounds).toMatchObject({ sealed: f.envelopes.sealed_bounds });
});

test("an unpaired draft keeps personal bindings until the approved partner grant", async () => {
  const f = await prepareMigration("draft");
  expect(f.msg.source.personal).toBe(true);
  await f.stage();
  await f.commit(await f.readback());
  const asset = await f.asset();
  expect(asset?.storage_path).toBe(`drafts/${f.alice.userId}/revisions/${f.parent}/drawing.bin`);
  expect(sealedHeader(asset!.encrypted_descriptor!).audience).toBe("p");
  expect(asset?.shared_encrypted_descriptor).toBeUndefined();
  await f.t.run(async ctx => {
    const draft = await ctx.db.query("first_day_drafts").unique();
    expect(draft?.drawing).toMatchObject({
      media_asset_id: f.id, revision_id: f.parent, sha256: f.digest, payload_bytes: f.encrypted.length,
      bounds: { sealed: f.envelopes.sealed_bounds, accessibilityText: f.envelopes.accessibility_text },
    });
    expect(JSON.stringify(draft)).not.toContain(f.description);
    expect(JSON.stringify(draft)).not.toContain(f.sha);
    const couple = (await getByUuid(ctx, "couples", f.coupleId))!;
    await ctx.db.patch(couple._id, { status: "active" });
    await materializeFirstDayDrafts(ctx, {
      coupleId: f.coupleId, creatorUserId: f.alice.userId, partnerUserId: f.bob.userId,
    });
  });
  const scope = { p_couple_id: f.coupleId, p_partner_id: f.bob.userId, p_epoch_id: f.epoch };
  const items = await f.alice.as.query(api.media.list_pre_pair_media, scope);
  expect(items.items).toMatchObject([{ media: { id: f.id } }]);
  const signed = () => f.bob.as.mutation(api.media.get_media_signed_url, { p_media_asset_id: f.id });
  await expect(signed()).rejects.toThrow();
  const shared = await f.alice.seal("media_share_widget_drawing_payload", f.object, `${f.revision}:${f.epoch}`, "key");
  await f.alice.as.mutation(api.media.share_pre_pair_media, {
    ...scope, p_media_asset_id: f.id, p_shared_descriptor: shared,
    p_bounds: {
      sealed: await f.alice.seal("widget_bounds", f.id, f.id, "geometry"),
      accessibilityText: await f.alice.seal("media_description", f.parent, f.id, f.description, "g"),
    },
  });
  expect((await signed())[0].media?.encrypted_descriptor).toBe(shared);
  expect((await f.asset())?.storage_id).toBe(f.storageId);
});

test("media held for a report is unavailable for import, even after the first GET", async () => {
  const f = await prepareMigration();
  await f.t.run(async ctx => {
    const asset = (await ctx.db.get(f.row))!;
    await ctx.db.insert("report_snapshot_assets", {
      id: newUuid(), report_id: newUuid(), source_media_asset_id: f.id, source_bucket: "couple-media",
      source_storage_path: asset.storage_path, bucket: "report-snapshots", storage_path: newUuid(), media_type: "image",
      copy_status: "pending_copy", storage_delete_status: "none", storage_delete_attempts: 0,
      created_at: f.date, updated_at: f.date,
    });
  });
  expect((await f.list()).items).toHaveLength(0);
  expect((await f.download(f.ticket, "source", f.msg.version)).status).toBe(403);
  await expect(f.stage()).rejects.toThrow(/42501/);
  expect((await f.asset())?.storage_id).toBe(f.stored);
});

test("unsupported metadata counts without exposure, changed list scope denies the old ticket", async () => {
  const f = await mediaFixture();
  await f.begin();
  const old = await f.reserve();
  await f.t.run(ctx => ctx.db.patch(f.row, { sha256: "0".repeat(64) }));
  expect(await f.list()).toEqual({ items: [], cursor: null, unsupported: 1 });
  expect((await f.download(old.ticket, "source", old.version)).status).toBe(403);
  await f.t.run(async ctx => {
    await ctx.db.patch(f.row, { sha256: f.sha });
    const couple = (await getByUuid(ctx, "couples", f.coupleId))!;
    await ctx.db.patch(couple._id, { status: "ended" });
  });
  await expect(f.list()).rejects.toThrow(/42501/);
  expect((await f.download(old.ticket, "source", old.version)).status).toBe(403);
  expect((await f.asset())?.storage_id).toBe(f.stored);
});

test("visible chat media uses gated file delivery and an alternative bound to the asset", async () => {
  const f = await prepareMigration("chat");
  await expect(f.stage({
    encrypted_descriptor: await f.alice.seal("media_thread_media", f.object, f.revision, "shared", "s", true),
  })).rejects.toThrow(/42501/);
  await expect(f.stage({
    accessibility_text: await f.alice.seal("media_description", f.parent, f.ticket, f.description, "g", true),
  })).rejects.toThrow(/42501/);
  await f.stage();
  await f.commit(await f.readback());
  const link = () => f.bob.as.mutation(api.media.get_media_signed_url, { p_media_asset_id: f.id });
  const [partner] = await link();
  expect(sealedHeader(partner.media!.encrypted_descriptor).audience).toBe("g");
  expect(sealedHeader((await f.asset())!.accessibility_text!).object).toBe(f.id);
  await f.t.run(async ctx => {
    const message = (await getByUuid(ctx, "thread_messages", f.parent))!;
    await ctx.db.patch(message._id, { deleted_at: nowIso() });
  });
  await expect(link()).rejects.toThrow(/42501/);
});

test("widget photo dimensions are removed from both rows and the partner gets the protected file", async () => {
  const f = await prepareMigration("widgetPhoto");
  await f.stage();
  await f.commit(await f.readback());
  const widget = await f.t.run(ctx => ctx.db.query("widget_photos").unique());
  expect(widget).toMatchObject({ media_asset_id: f.id, sent_at: f.date, updated_at: f.date });
  for (const row of [widget, await f.asset()]) {
    expect(row?.width).toBeUndefined();
    expect(row?.height).toBeUndefined();
  }
  const result = await f.bob.as.query(api.widgetPhotos.get_widget_photos, {});
  expect(result.from_partner).toMatchObject({
    id: widget?.id, sender_user_id: f.alice.userId, media_asset_id: f.id,
    encrypted_media: { encrypted_descriptor: f.envelopes.encrypted_descriptor },
  });
});
