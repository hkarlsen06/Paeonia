import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api } from "./_generated/api";
import { cleanupCoupleContent } from "./lib/relationshipCleanup";
import { failure, op, photo, sealedCouple, setMediaEnv, uploadAsset } from "./media.testing";
import { deliverDuePushes } from "./push.testing";
import { addDevice, createCouple, createSignedInUser, type TestConvex, type TestUser } from "./test.setup";

type Couple = Awaited<ReturnType<typeof sealedCouple>>;

beforeEach(() => {
  setMediaEnv();
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-11-21T12:00:00.000Z"));
});
afterEach(() => {
  vi.useRealTimers();
});

/** Uploads a widget photo and puts it on the partner's widget, like the app. */
async function send(t: TestConvex, couple: Couple, user: Couple["first"] = couple.first) {
  const upload = await uploadAsset(t, user, photo(couple.coupleId, "widget_photo", "widget_photo"));
  const sent = await user.as.mutation(api.widgetPhotos.send_widget_photo, { p_media_asset_id: upload.assetId, ...op() });
  return { assetId: upload.assetId, sent };
}

const photosOf = (user: TestUser) => user.as.query(api.widgetPhotos.get_widget_photos, {});
const signedURL = (user: TestUser, assetId: string) =>
  user.as.mutation(api.media.get_media_signed_url, { p_media_asset_id: assetId });
const asset = (t: TestConvex, assetId: string) =>
  t.run((ctx) => ctx.db.query("media_assets").withIndex("by_uuid", (q) => q.eq("id", assetId)).unique());

describe("access", () => {
  test("someone outside the couple and a couple without a subscription are refused by every function", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const { assetId } = await send(t, couple);
    const stranger = await createSignedInUser(t);
    const lapsed = await createCouple(t, { entitled: false });

    for (const user of [stranger, lapsed.first]) {
      expect((await failure(photosOf(user))).code).toBe("42501");
      expect((await failure(user.as.mutation(api.widgetPhotos.send_widget_photo, { p_media_asset_id: assetId, ...op() }))).code).toBe("42501");
      expect((await failure(user.as.mutation(api.widgetPhotos.remove_widget_photo, { ...op() }))).code).toBe("42501");
      expect((await failure(signedURL(user, assetId))).code).toBe("42501");
    }
    expect((await photosOf(couple.second)).from_partner?.media_asset_id).toBe(assetId);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("only the couple reads the photo, and nobody can send the partner's or another couple's upload", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const other = await createCouple(t);
    const { assetId } = await send(t, couple);
    expect(await signedURL(couple.first, assetId)).toHaveLength(1);
    expect(await signedURL(couple.second, assetId)).toHaveLength(1);
    expect((await failure(signedURL(other.first, assetId))).code).toBe("42501");

    const sendAs = (user: TestUser) => user.as.mutation(api.widgetPhotos.send_widget_photo, { p_media_asset_id: assetId, ...op() });
    expect((await failure(sendAs(couple.second))).code).toBe("42501");
    expect((await failure(sendAs(other.first))).code).toBe("42501");
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("an upload for something else cannot go on the widget", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const upload = await uploadAsset(t, couple.first, photo(couple.coupleId, "letter", "letter_image"));
    const result = await failure(couple.first.as.mutation(api.widgetPhotos.send_widget_photo, { p_media_asset_id: upload.assetId, ...op() }));
    expect(result).toEqual({ code: "23514", message: "widget photo is not usable" });
  });
});

describe("send and remove", () => {
  test("a send shows on both phones, and a new one replaces it and queues the old file for deletion", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const first = await send(t, couple);
    const mine = await photosOf(couple.first);
    expect(mine.from_partner).toBeNull();
    expect(mine.from_me).toMatchObject({ media_asset_id: first.assetId, sender_name: null });
    expect((await photosOf(couple.second)).from_partner).toMatchObject({ id: mine.from_me!.id, sender_name: null });

    const second = await send(t, couple);
    const theirs = await photosOf(couple.second);
    expect(theirs.from_partner).toMatchObject({ id: mine.from_me!.id, media_asset_id: second.assetId });
    expect(await t.run((ctx) => ctx.db.query("widget_photos").collect())).toHaveLength(1);
    expect(await asset(t, first.assetId)).toMatchObject({ storage_delete_status: "pending" });
    expect((await failure(signedURL(couple.second, first.assetId))).code).toBe("42501");
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("each partner has their own photo", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const fromFirst = await send(t, couple, couple.first);
    const fromSecond = await send(t, couple, couple.second);
    const view = await photosOf(couple.first);
    expect(view.from_me?.media_asset_id).toBe(fromFirst.assetId);
    expect(view.from_partner?.media_asset_id).toBe(fromSecond.assetId);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("taking the photo off clears it for both and queues its file, and taking off nothing is fine", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const { assetId } = await send(t, couple);
    expect(await couple.first.as.mutation(api.widgetPhotos.remove_widget_photo, { ...op() })).toEqual({ removed: true });
    expect(await photosOf(couple.first)).toEqual({ from_partner: null, from_me: null });
    expect(await photosOf(couple.second)).toEqual({ from_partner: null, from_me: null });
    expect(await asset(t, assetId)).toMatchObject({ storage_delete_status: "pending" });
    expect(await couple.first.as.mutation(api.widgetPhotos.remove_widget_photo, { ...op() })).toEqual({ removed: false });
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("a phone updated while a photo alert waited no longer has the widget, but older phones still do", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const older = [];
    for (const app_version of ["1.0.0", "1.0.1", "1.0.2"]) {
      const device = await addDevice(t, couple.second.userId);
      await t.run((ctx) => ctx.db.patch(device._id, { app_version }));
      older.push(device.id);
    }
    const updated = await addDevice(t, couple.second.userId);
    await send(t, couple);
    await t.run((ctx) => ctx.db.patch(updated._id, { app_version: "1.1" }));
    const alerts = (await deliverDuePushes(t)).filter((push) => push.apns_push_type === "alert");
    expect(alerts.map((push) => push.target_device_id).sort()).toEqual(older.sort());
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("a send pushes the partner's widget and app, and alerts only when their Drawings setting is on", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    await addDevice(t, couple.second.userId);
    await couple.second.as.mutation(api.widget.register_widget_push_device, {
      p_widget_kind: "PaeoniaWidget",
      p_widget_push_token: "e".repeat(64),
      p_apns_environment: "sandbox",
    });
    await send(t, couple);
    const outbox = await t.run((ctx) => ctx.db.query("notification_outbox").collect());
    expect(outbox.map((row) => [row.kind, row.apns_push_type, row.recipient_user_id, row.title ?? null])).toEqual([
      ["widget_photo_updated", "background", couple.second.userId, null],
      ["widget_photo_updated", "alert", couple.second.userId, null],
    ]);
    expect(outbox[1].payload).toEqual({
      type: "widget_photo_updated",
      couple_id: couple.coupleId,
      actor_user_id: couple.first.userId,
      route: "widget_photo",
      deeplink: "paeonia://widget/photo",
    });
    const pushes = await t.run((ctx) => ctx.db.query("widget_push_outbox").collect());
    expect(pushes).toMatchObject([{ recipient_user_id: couple.second.userId, payload: { type: "widget_photo_updated" } }]);

    await t.run(async (ctx) => {
      const preference = await ctx.db.query("notification_preferences").withIndex("by_user_id", (q) => q.eq("user_id", couple.second.userId)).unique();
      await ctx.db.patch(preference!._id, { widget_updates_enabled: false });
    });
    await send(t, couple);
    const after = await t.run((ctx) => ctx.db.query("notification_outbox").collect());
    expect(after.filter((row) => row.apns_push_type === "alert")).toHaveLength(1);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });
});

describe("cleanup", () => {
  test("the couple cleanup deletes the photos and queues their files", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const { assetId } = await send(t, couple);
    await t.run(async (ctx) => {
      const row = await ctx.db.query("couples").withIndex("by_uuid", (q) => q.eq("id", couple.coupleId)).unique();
      await ctx.db.patch(row!._id, { status: "ended", ended_at: new Date().toISOString() });
      await cleanupCoupleContent(ctx, (await ctx.db.get(row!._id))!, new Date().toISOString());
    });
    expect(await t.run((ctx) => ctx.db.query("widget_photos").collect())).toEqual([]);
    expect(await asset(t, assetId)).toMatchObject({ storage_delete_status: "pending" });
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });
});
