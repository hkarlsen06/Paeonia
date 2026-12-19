import { afterEach, beforeEach, expect, test, vi } from "vitest";
import { api } from "./_generated/api";
import { encryptedPair } from "./encryption.testHelpers";
import { getByUuid } from "./lib/db";
import { materializeFirstDayDrafts } from "./lib/firstDay";
import { newUuid } from "./lib/ids";
import { nowIso } from "./lib/time";
import { op, setMediaEnv } from "./media.testing";
import { mediaNotSharedYet } from "./lib/mediaEncryption";
import { protectedUpload, type ProtectedPair } from "./mediaEncryption.testing";
import { addDevice, type TestUser } from "./test.setup";

beforeEach(() => {
  setMediaEnv();
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-12-13T12:00:00Z"));
});
afterEach(() => vi.useRealTimers());

function link(user: TestUser, asset: string) {
  return user.as.mutation(api.media.get_media_signed_url, { p_media_asset_id: asset });
}

function scope({ bob, coupleId, epoch }: ProtectedPair) {
  return { p_couple_id: coupleId, p_partner_id: bob.userId, p_epoch_id: epoch };
}

type Media = Awaited<ReturnType<typeof protectedUpload>>;

async function drawing(pair: ProtectedPair, canvas?: string) {
  const { alice } = pair;
  const up = await protectedUpload(pair, {
    kind: "widget_drawing_revision", purpose: "widget_drawing_payload", type: "drawing_payload",
    audience: canvas ? "s" : "p", pathContext: canvas ? { canvas_id: canvas } : { first_day_draft: true },
  });
  await up.finish();
  const operation = op();
  const args = {
    ...operation, p_payload_media_asset_id: up.assetId, p_payload_bytes: up.bytes.length,
    p_uncompressed_bytes: up.bytes.length, p_compression: "none",
    p_bounds: await bounds(alice, up, operation.p_client_operation_id, !canvas),
    p_sha256_hex: up.sha, p_client_decode_validated_at: nowIso(),
    p_client_renderer_version: "1", p_client_validation_version: "1",
  };
  return { up, args };
}

async function bounds(member: ProtectedPair["alice"], up: Media, operation: string, personal: boolean) {
  return {
    sealed: await member.seal(personal ? "widget_draft_bounds" : "widget_bounds", up.assetId, up.assetId,
      '{"canvasSide":1234,"strokeCount":2345,"pointCount":3456}', personal ? "p" : "s"),
    accessibilityText: await member.seal(
      "media_description", up.parentId, operation, "private drawing alternative", personal ? "p" : "g",
    ),
  };
}

async function grant(pair: ProtectedPair, up: Media, purpose: string) {
  return {
    ...scope(pair), p_media_asset_id: up.assetId,
    p_shared_descriptor: await pair.alice.seal(`media_share_${purpose}`, up.object, `${up.revision}:${pair.epoch}`, "key"),
  };
}

test("widget drawing geometry, counts and the mutable description stay inside their signed envelopes", async () => {
  const pair = await encryptedPair();
  const { t, alice, bob } = pair;
  const [canvas] = await alice.as.mutation(api.widget.get_or_create_widget_canvas, {});
  const { up, args } = await drawing(pair, canvas.canvas_id);
  const submit = (extra: Record<string, unknown> = {}) => alice.as.mutation(api.widget.submit_widget_drawing_revision, {
    ...args, p_canvas_id: canvas.canvas_id, p_parent_revision_id: null, ...extra,
  });
  for (const extra of [
    { p_bounds: { canvasSide: 1234 } }, { p_bounds: { ...args.p_bounds, x: 100 } },
    { p_bounds: { ...args.p_bounds, accessibilityText: "plaintext" } },
    { p_bounds: await bounds(bob, up, args.p_client_operation_id, false) },
    { p_bounds: await bounds(alice, up, newUuid(), false) },
    { p_bounds: await bounds(alice, up, args.p_client_operation_id, true) },
    { p_stroke_count: 1 }, { p_point_count: 42 }, { p_sha256_hex: "0".repeat(64) },
    { p_payload_bytes: up.bytes.length - 56 }, { p_client_renderer_version: "secret" },
  ]) await expect(submit(extra)).rejects.toThrow();
  const saved = await submit();
  expect(await submit()).toEqual(saved);
  const [view] = await bob.as.query(api.widget.get_widget_canvas, {});
  expect(view).toMatchObject({
    payload_media_asset_id: up.assetId, bounds: args.p_bounds, stroke_count: null, point_count: null,
    payload_sha256_hex: up.sha, payload_bytes: up.bytes.length,
  });
  const [history] = await bob.as.query(api.widget.get_widget_drawing_revisions, { p_canvas_id: canvas.canvas_id });
  const [file] = await link(bob, up.assetId);
  expect(file.media?.encrypted_descriptor).toBe(up.descriptor);
  const stored = await t.run(async (ctx) => [
    await ctx.db.query("widget_drawing_revisions").collect(),
    await ctx.db.query("notification_outbox").collect(),
    await ctx.db.query("client_operations").collect(),
  ]);
  for (const marker of ["private drawing alternative", "canvasSide", "strokeCount", "pointCount"]) {
    expect(JSON.stringify([view, history, file, stored])).not.toContain(marker);
  }
});

test("a first-day automatic retry cannot replace a drawing changed after its read", async () => {
  const pair = await encryptedPair();
  const { t, alice, coupleId } = pair;
  await t.run(async ctx => {
    const couple = (await getByUuid(ctx, "couples", coupleId))!;
    await ctx.db.patch(couple._id, { status: "ended" });
  });
  const first = await drawing(pair);
  const second = await drawing(pair);
  const retry = (expected: string | null) => alice.as.mutation(api.firstDay.save_first_day_drawing, {
    ...second.args, p_expected_revision: expected,
  });
  await alice.as.mutation(api.firstDay.save_first_day_drawing, first.args);
  await expect(retry(null)).rejects.toThrow("first drawing changed");
  await expect(retry(newUuid())).rejects.toThrow("first drawing changed");
  const draft = await alice.as.query(api.firstDay.get_first_day_draft, { p_drawing_only: true });
  expect(draft?.drawing?.revision_id).toBe(first.up.parentId);
  const committed = await retry(first.up.parentId);
  expect(committed.revision_id).toBe(second.up.parentId);
  // A lost response must still resolve the exact operation without a second replacement.
  expect(await retry(first.up.parentId)).toEqual(committed);
});

test("an offline inviter's first drawing waits for the verified, correctly scoped owner grant", async () => {
  const pair = await encryptedPair();
  const { t, alice, bob, coupleId } = pair;
  const ids = await t.run(async (ctx) => {
    const couple = (await getByUuid(ctx, "couples", coupleId))!;
    const epoch = (await ctx.db.query("encryption_epochs").unique())!;
    await ctx.db.patch(couple._id, { status: "ended" });
    await ctx.db.patch(epoch._id, { accepted_by: undefined, acceptance: undefined });
    return { couple: couple._id, epoch: epoch._id };
  });
  await addDevice(t, bob.userId, { token: "bob-receiver" });
  const refreshes = () => t.run(async (ctx) =>
    (await ctx.db.query("notification_outbox").collect()).filter((row) =>
      row.recipient_user_id === bob.userId && row.kind === "widget_updated"));
  const abandoned = await drawing(pair);
  const { up, args } = await drawing(pair);
  await expect(alice.as.mutation(api.firstDay.save_first_day_drawing, {
    ...args, p_bounds: { ...args.p_bounds, accessibilityText: "clear" },
  })).rejects.toThrow();
  await alice.as.mutation(api.firstDay.save_first_day_drawing, args);
  expect((await link(alice, up.assetId))[0].media?.encrypted_descriptor).toBe(up.descriptor);
  await expect(link(bob, up.assetId)).rejects.toThrow();
  const get = () => alice.as.query(api.media.list_pre_pair_media, scope(pair));
  const share = {
    ...await grant(pair, up, "widget_drawing_payload"),
    p_bounds: await bounds(alice, up, up.assetId, false),
  };
  const publish = (extra: Record<string, unknown> = {}) =>
    alice.as.mutation(api.media.share_pre_pair_media, { ...share, ...extra });
  await t.run(async (ctx) => {
    await ctx.db.patch(ids.couple, { status: "active" });
    await materializeFirstDayDrafts(ctx, { coupleId, creatorUserId: alice.userId, partnerUserId: bob.userId });
  });
  expect(await refreshes()).toHaveLength(0);
  await expect(get()).rejects.toThrow();
  await expect(publish()).rejects.toThrow();
  await t.run((ctx) => ctx.db.patch(ids.epoch, { accepted_by: bob.deviceId, acceptance: "fixture" }));
  expect((await get()).items).toMatchObject([{ media: { id: up.assetId }, bounds: args.p_bounds }]);
  expect((await bob.as.query(api.media.list_pre_pair_media, {
    ...scope(pair), p_partner_id: alice.userId,
  })).items).toEqual([]);
  await expect(link(bob, up.assetId)).rejects.toThrow();
  const [hidden] = await bob.as.query(api.widget.get_widget_canvas, {});
  expect(hidden.payload_media_asset_id).toBeNull();
  expect(hidden.bounds).toBeNull();
  // Bob's first day waits for the gift rather than skipping it.
  const gift = async (viewer: typeof bob) =>
    (await viewer.as.query(api.widget.get_widget_drawing_revisions, { p_canvas_id: hidden.canvas_id }))
      .find((row) => row.revision_id === up.parentId);
  expect(await gift(bob)).toMatchObject({ payload_media_asset_id: null, payload_awaiting_share: true });
  expect(await gift(alice)).toMatchObject({ payload_media_asset_id: up.assetId, payload_awaiting_share: false });
  for (const extra of [
    { p_partner_id: newUuid() }, { p_epoch_id: newUuid() }, { p_couple_id: newUuid() },
    { p_bounds: args.p_bounds }, { p_bounds: undefined }, { p_bounds: { sealed: share.p_bounds.sealed } },
    { p_shared_descriptor: up.descriptor }, { p_media_asset_id: abandoned.up.assetId },
    { p_bounds: await bounds(bob, up, up.assetId, false) },
  ]) await expect(publish(extra)).rejects.toThrow();
  await publish();
  await publish();
  expect((await refreshes()).map((row) => row.apns_push_type)).toEqual(["background"]);
  expect((await get()).items).toEqual([]);
  const [shown] = await bob.as.query(api.widget.get_widget_canvas, {});
  expect(shown.bounds).toEqual(share.p_bounds);
  expect(await gift(bob)).toMatchObject({ payload_media_asset_id: up.assetId, payload_awaiting_share: false });
  const [file] = await link(bob, up.assetId);
  expect(file.media?.encrypted_descriptor).toBe(share.p_shared_descriptor);
  expect((await link(alice, up.assetId))[0].media?.encrypted_descriptor).toBe(up.descriptor);
  expect(JSON.stringify([file, shown])).not.toContain(args.p_bounds.sealed);
});

test("only the selected personal profile photo can be released to a verified partner", async () => {
  const pair = await encryptedPair();
  const { alice, bob, t } = pair;
  const up = await protectedUpload(pair, {
    purpose: "profile_photo", kind: "profile_photo", audience: "p", parentId: alice.userId,
  });
  await up.finish();
  const get = () => alice.as.query(api.media.list_pre_pair_media, scope(pair));
  const args = await grant(pair, up, "profile_photo");
  const publish = () => alice.as.mutation(api.media.share_pre_pair_media, args);
  const select = async (id: string | null) => {
    const revision = newUuid();
    return alice.as.mutation(api.identity.update_own_profile, {
      p_display_name: await alice.seal("profile_name", alice.userId, revision, "Alice", "p"),
      p_name_revision: revision, p_profile_photo_asset_id: id,
    });
  };
  expect((await get()).items).toEqual([]);
  await expect(publish()).rejects.toThrow();
  await select(up.assetId);
  expect((await get()).items).toMatchObject([{ media: { id: up.assetId } }]);
  // Until Alice's phone wraps it, Bob's phone hears to ask again rather than a refusal.
  await expect(link(bob, up.assetId)).rejects.toMatchObject({ data: mediaNotSharedYet });
  await expect(bob.as.mutation(api.media.share_pre_pair_media, { ...args, p_partner_id: alice.userId })).rejects.toThrow();
  await publish();
  expect((await get()).items).toEqual([]);
  const [file] = await link(bob, up.assetId);
  expect(file.media?.encrypted_descriptor).toBe(args.p_shared_descriptor);
  const url = new URL(file.signed_url);
  expect((await t.fetch(url.pathname + url.search)).status).toBe(200);
  await select(null);
  await expect(link(bob, up.assetId)).rejects.toThrow();
  await expect(publish()).rejects.toThrow();
  expect((await t.fetch(url.pathname + url.search)).status).toBe(404);
});

test("a profile photo wrapped for an earlier couple waits for this couple's wrapping", async () => {
  const pair = await encryptedPair();
  const { alice, bob, t } = pair;
  const up = await protectedUpload(pair, {
    purpose: "profile_photo", kind: "profile_photo", audience: "p", parentId: alice.userId,
  });
  await up.finish();
  const revision = newUuid();
  await alice.as.mutation(api.identity.update_own_profile, {
    p_display_name: await alice.seal("profile_name", alice.userId, revision, "Alice", "p"),
    p_name_revision: revision, p_profile_photo_asset_id: up.assetId,
  });
  const args = await grant(pair, up, "profile_photo");
  // Alice wrapped the photo in a couple she has since left, then paired with Bob.
  const earlier = args.p_shared_descriptor.split(".");
  earlier[3] = newUuid();
  await t.run(async (ctx) => {
    const asset = await getByUuid(ctx, "media_assets", up.assetId);
    await ctx.db.patch(asset!._id, { shared_encrypted_descriptor: earlier.join(".") });
  });

  await expect(link(bob, up.assetId)).rejects.toMatchObject({ data: mediaNotSharedYet });
  expect((await alice.as.query(api.media.list_pre_pair_media, scope(pair))).items)
    .toMatchObject([{ media: { id: up.assetId } }]);
  await alice.as.mutation(api.media.share_pre_pair_media, args);
  expect((await link(bob, up.assetId))[0].media?.encrypted_descriptor).toBe(args.p_shared_descriptor);
});

test("a widget photo projects only an authenticated descriptor to restore its dimensions", async () => {
  const pair = await encryptedPair();
  const { t, alice, bob } = pair;
  const up = await protectedUpload(pair, { purpose: "widget_photo", kind: "widget_photo" });
  await up.finish();
  await alice.as.mutation(api.widgetPhotos.send_widget_photo, { ...op(), p_media_asset_id: up.assetId });
  const shown = await bob.as.query(api.widgetPhotos.get_widget_photos, {});
  expect(shown.from_partner).toMatchObject({
    sender_user_id: alice.userId, media_asset_id: up.assetId, encrypted_media: { encrypted_descriptor: up.descriptor },
  });
  const stored = await t.run((ctx) => ctx.db.query("widget_photos").unique());
  for (const value of [shown.from_partner, stored]) {
    expect(value).not.toHaveProperty("width");
    expect(value).not.toHaveProperty("height");
  }
});
