import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api } from "./_generated/api";
import { currentQuestionFor, seedCatalog, textQuestions } from "./daily.setup";
import { enrollPair } from "./encryption.testHelpers";
import { hmacSha256Hex } from "./lib/crypto";
import { newUuid } from "./lib/ids";
import type { CountdownRepeat } from "./lib/validators";
import { endCouple, failure, op, sealedCouple, setMediaEnv, uploadAsset, sealedFix, sealedSharingChoice, widgetPayloadArgs, type SealingUser } from "./media.testing";
import { addDevice, createCouple, createSignedInUser, newTest, setLocationSharing, transactionClock, transactionIso, type TestConvex, type TestCouple, type TestUser } from "./test.setup";

beforeEach(() => {
  setMediaEnv();
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-10-10T12:00:00.000Z"));
});
afterEach(() => {
  vi.useRealTimers();
});

const tick = (seconds = 60) => vi.setSystemTime(new Date(Date.now() + seconds * 1000));
const canvasOf = async (user: TestUser) => (await user.as.mutation(api.widget.get_or_create_widget_canvas, {}))[0];

type Submitted = { canvas_id: string; revision_id: string; active_revision_id: string; payload_media_asset_id: string; created_at: string; updated_at: string };
type SealedCouple = Awaited<ReturnType<typeof sealedCouple>>;
type Base = Record<string, unknown> & { p_bounds: Record<string, unknown> };
/** Overrides are either fields to replace or a function of the sealed arguments, for fields that build on them. */
type Overrides = Record<string, unknown> | ((base: Base) => Record<string, unknown>);

/** Uploads a sealed drawing payload and describes it the way the phone does. */
async function prepared(t: TestConvex, user: SealingUser, couple: SealedCouple, canvasId: string, parent: string | null = null, options: { revisionId?: string; write?: ReturnType<typeof op>; bounds?: Record<string, unknown> } = {}) {
  const revisionId = options.revisionId ?? newUuid();
  const up = await uploadAsset(t, user, {
    kind: "widget_drawing_revision",
    purpose: "widget_drawing_payload",
    mediaType: "drawing_payload",
    extension: "bin",
    mime: "application/octet-stream",
    parentId: revisionId,
    coupleId: couple.coupleId,
    canvasId,
  });
  const payload = await widgetPayloadArgs(user, up, couple.coupleId);
  const args = {
    p_canvas_id: canvasId,
    p_parent_revision_id: parent,
    ...payload,
    p_bounds: { ...payload.p_bounds, ...options.bounds },
    p_uncompressed_bytes: up.bytes.length,
    p_compression: "none",
  };
  const write = options.write;
  const submit = (overrides: Overrides = {}) =>
    user.as.mutation(api.widget.submit_widget_drawing_revision, {
      ...(write ?? op()), ...args, ...(typeof overrides === "function" ? overrides(args as Base) : overrides),
    });
  return { up, revisionId, args, submit };
}

/** Uploads a drawing payload and submits it as the next revision. */
async function submitDrawing(
  t: TestConvex,
  user: SealingUser,
  couple: SealedCouple,
  canvasId: string,
  parent: string | null,
  overrides: Overrides = {},
  options: { revisionId?: string; write?: ReturnType<typeof op>; bounds?: Record<string, unknown> } = {},
): Promise<{ row: Submitted; revisionId: string; assetId: string }> {
  const drawing = await prepared(t, user, couple, canvasId, parent, options);
  const [row] = await drawing.submit(overrides);
  return { row, revisionId: drawing.revisionId, assetId: drawing.up.assetId };
}

describe("get_or_create_widget_canvas", () => {
  test("creates one canvas per couple and returns it every time", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    const first = await couple.first.as.mutation(api.widget.get_or_create_widget_canvas, {});
    const timestamp = await transactionClock(t);
    expect(first).toEqual([
      {
        canvas_id: expect.any(String),
        couple_id: couple.coupleId,
        active_revision_id: null,
        created_at: timestamp("2026-10-10T12:00:00.000Z"),
        updated_at: timestamp("2026-10-10T12:00:00.000Z"),
      },
    ]);
    expect(await couple.second.as.mutation(api.widget.get_or_create_widget_canvas, { p_couple_id: couple.coupleId.toUpperCase() })).toEqual(first);
    expect(await couple.first.as.mutation(api.widget.get_or_create_widget_canvas, { p_couple_id: null })).toEqual(first);
    expect(await t.run((ctx) => ctx.db.query("widget_canvases").collect())).toHaveLength(1);
  });

  test("refuses strangers, former partners, and unentitled couples", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    const stranger = await createSignedInUser(t);
    const unentitled = await createCouple(t, { entitled: false });
    const denied = { code: "42501", message: "active entitled couple access is required" };
    expect(await failure(stranger.as.mutation(api.widget.get_or_create_widget_canvas, {}))).toEqual(denied);
    expect(await failure(stranger.as.mutation(api.widget.get_or_create_widget_canvas, { p_couple_id: couple.coupleId }))).toEqual(denied);
    expect(await failure(unentitled.first.as.mutation(api.widget.get_or_create_widget_canvas, {}))).toEqual(denied);
    expect(await failure(unentitled.first.as.query(api.widget.get_widget_canvas, {}))).toEqual(denied);
    await endCouple(t, couple.coupleId, couple.first.userId);
    expect(await failure(couple.second.as.mutation(api.widget.get_or_create_widget_canvas, {}))).toEqual(denied);
    expect(await failure(couple.first.as.mutation(api.widget.get_or_create_widget_canvas, { p_couple_id: couple.coupleId }))).toEqual(denied);
    expect(await t.run((ctx) => ctx.db.query("widget_canvases").collect())).toHaveLength(0);
  });
});

describe("submit_widget_drawing_revision", () => {
  test("keeps authored descriptions in visible canvas and history and refuses outsiders", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const canvas = await canvasOf(couple.first);
    const revisionId = newUuid();
    const write = op();
    const accessibilityText = await couple.first.seal("media_description", revisionId, write.p_client_operation_id, "Two circles holding hands", "g");
    await submitDrawing(t, couple.first, couple, canvas.canvas_id, null, {}, { revisionId, write, bounds: { accessibilityText } });
    const stored = await t.run((ctx) => ctx.db.query("widget_drawing_revisions").first());
    expect(stored?.bounds).toEqual({ sealed: expect.any(String), accessibilityText });
    const [shown] = await couple.second.as.query(api.widget.get_widget_canvas, {});
    expect(shown.bounds).toEqual(stored?.bounds);
    const history = await couple.second.as.query(api.widget.get_widget_drawing_revisions, { p_canvas_id: canvas.canvas_id });
    expect(history[0].bounds).toEqual(stored?.bounds);
    const stranger = await createSignedInUser(t);
    expect((await failure(stranger.as.query(api.widget.get_widget_drawing_revisions, { p_canvas_id: canvas.canvas_id }))).code).toBe("42501");
    expect((await failure(stranger.as.query(api.widget.get_widget_canvas, { p_couple_id: couple.coupleId }))).code).toBe("42501");
  });

  test("refuses a plaintext, foreign or oversized description, and a stroke or point count", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const canvas = await canvasOf(couple.first);
    const drawing = await prepared(t, couple.first, couple, canvas.canvas_id);
    const withText = (accessibilityText: unknown) => (base: Base) => ({ p_bounds: { ...base.p_bounds, accessibilityText } });
    const sealedFor = (object: string, revision: string, text: string) => couple.first.seal("media_description", object, revision, text, "g");
    const refused = { code: "42501", message: "verified encryption required" };
    for (const overrides of [
      withText("Two circles holding hands"),
      withText(12),
      withText(await sealedFor(drawing.revisionId, newUuid(), "Not this write")),
      withText(await sealedFor(newUuid(), newUuid(), "Not this drawing")),
      { p_bounds: { x: 0, y: 0, width: 10, height: 10 } },
      { p_bounds: { ...drawing.args.p_bounds, canvasSide: 300 } },
      { p_stroke_count: 3 },
      { p_point_count: 40 },
      { p_compression: "gzip", p_uncompressed_bytes: drawing.up.bytes.length + 1 },
    ] as Overrides[]) {
      expect(await failure(drawing.submit(overrides))).toEqual(refused);
    }
    expect(await t.run((ctx) => ctx.db.query("widget_drawing_revisions").collect())).toHaveLength(0);
  });

  test("saves the revision and makes it the canvas's active revision", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const canvas = await canvasOf(couple.first);
    tick();
    const { row, revisionId, assetId } = await submitDrawing(t, couple.first, couple, canvas.canvas_id, null);
    const timestamp = await transactionClock(t);
    expect(row).toEqual({
      canvas_id: canvas.canvas_id,
      revision_id: revisionId,
      active_revision_id: revisionId,
      payload_media_asset_id: assetId,
      created_at: timestamp(new Date().toISOString()),
      updated_at: timestamp(new Date().toISOString()),
    });
    const revision = await t.run((ctx) => ctx.db.query("widget_drawing_revisions").first());
    expect(revision).toMatchObject({
      id: revisionId,
      author_user_id: couple.first.userId,
      compression: "none",
      bounds: { sealed: expect.any(String) },
      client_renderer_version: "1",
      moderation_status: "visible",
    });
    expect(revision?.parent_revision_id).toBeUndefined();
    expect((await canvasOf(couple.second)).active_revision_id).toBe(revisionId);
  });

  test("a stale parent is a conflict, and the next revision chains to the latest", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const canvas = await canvasOf(couple.first);
    const first = await submitDrawing(t, couple.first, couple, canvas.canvas_id, null);
    const stale = await prepared(t, couple.second, couple, canvas.canvas_id, null);
    expect(await failure(stale.submit())).toEqual({ code: "40001", message: "widget drawing parent revision conflict" });
    expect(await failure(stale.submit({ p_parent_revision_id: newUuid() }))).toEqual({
      code: "40001",
      message: "widget drawing parent revision conflict",
    });
    expect(await t.run((ctx) => ctx.db.query("widget_drawing_revisions").collect())).toHaveLength(1);

    tick();
    const [row] = await stale.submit({ p_parent_revision_id: first.revisionId.toUpperCase() });
    expect(row.active_revision_id).toBe(stale.revisionId);
    const revision = await t.run((ctx) => ctx.db.query("widget_drawing_revisions").withIndex("by_uuid", (q) => q.eq("id", stale.revisionId)).unique());
    expect(revision?.parent_revision_id).toBe(first.revisionId);
  });

  test("a replay returns the first answer and the same drawing is not saved twice", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const canvas = await canvasOf(couple.first);
    const drawing = await prepared(t, couple.first, couple, canvas.canvas_id);
    const args = { ...op() };
    const [first] = await drawing.submit(args);
    expect(await drawing.submit(args)).toEqual([first]);
    expect(await t.run((ctx) => ctx.db.query("widget_drawing_revisions").collect())).toHaveLength(1);

    const second = await prepared(t, couple.first, couple, canvas.canvas_id, first.revision_id);
    await second.submit();
    expect(await failure(second.submit({ p_parent_revision_id: first.revision_id }))).toEqual({
      code: "40001",
      message: "widget drawing parent revision conflict",
    });
    expect(await failure(drawing.submit({ p_parent_revision_id: null }))).toEqual({
      code: "40001",
      message: "widget drawing parent revision conflict",
    });
  });

  test("records activity and queues the widget push, the silent refresh, and the alert", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    await addDevice(t, couple.second.userId, { locale: "nb-NO", token: "p" });
    await addDevice(t, couple.first.userId, { token: "a" });
    await couple.second.as.mutation(api.widget.register_widget_push_device, {
      p_widget_kind: "PaeoniaWidget",
      p_widget_push_token: "e".repeat(64),
      p_apns_environment: "sandbox",
    });
    await couple.first.as.mutation(api.widget.register_widget_push_device, {
      p_widget_kind: "PaeoniaWidget",
      p_widget_push_token: "f".repeat(64),
      p_apns_environment: "sandbox",
    });
    const canvas = await canvasOf(couple.first);
    const { revisionId } = await submitDrawing(t, couple.first, couple, canvas.canvas_id, null);

    const events = await t.run((ctx) => ctx.db.query("couple_activity_events").collect());
    expect(events).toMatchObject([{ activity_kind: "widget_drawing_saved", user_id: couple.first.userId }]);

    const payload = {
      type: "widget_updated",
      couple_id: couple.coupleId,
      canvas_id: canvas.canvas_id,
      revision_id: revisionId,
      actor_user_id: couple.first.userId,
      route: "widget",
      deeplink: "paeonia://widget/drawing",
    };
    const outbox = await t.run((ctx) => ctx.db.query("notification_outbox").collect());
    expect(outbox.map((row) => [row.apns_push_type, row.recipient_user_id, row.title ?? null])).toEqual([
      ["background", couple.second.userId, null],
      // Names are sealed, so the alert cannot carry one.
      ["alert", couple.second.userId, null],
    ]);
    expect(outbox[0].payload).toEqual(payload);
    expect(outbox[0].apns_collapse_id).toBe(`widget:${couple.coupleId}`);

    const pushes = (await t.run((ctx) => ctx.db.query("widget_push_outbox").collect())).filter((row) => row.payload.type === "widget_updated");
    expect(pushes).toHaveLength(1);
    // The push is only a wake-up: the widget fetches its state itself.
    expect(pushes[0]).toMatchObject({ recipient_user_id: couple.second.userId, payload: { type: "widget_updated" } });
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("the alert respects the partner's widget toggle but the silent refresh does not", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    await addDevice(t, couple.second.userId);
    await t.run(async (ctx) => {
      const preference = await ctx.db.query("notification_preferences").withIndex("by_user_id", (q) => q.eq("user_id", couple.second.userId)).unique();
      await ctx.db.patch(preference!._id, { widget_updates_enabled: false });
    });
    const canvas = await canvasOf(couple.first);
    await submitDrawing(t, couple.first, couple, canvas.canvas_id, null);
    const outbox = await t.run((ctx) => ctx.db.query("notification_outbox").collect());
    expect(outbox.map((row) => row.apns_push_type)).toEqual(["background"]);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test.each([
    ["an unknown compression", { p_compression: "zip" }, "23514", "widget drawing compression is not supported"],
    ["zero bytes", { p_payload_bytes: 0 }, "23514", "widget drawing payload bytes are out of range"],
    ["a payload over 2 MiB", { p_payload_bytes: 2_097_153 }, "23514", "widget drawing payload bytes are out of range"],
    ["an uncompressed size over 2 MiB", { p_uncompressed_bytes: 2_097_153 }, "23514", "widget drawing uncompressed bytes are out of range"],
    ["uncompressed bytes that differ without compression", { p_uncompressed_bytes: 99 }, "23514", "widget drawing compression metadata is invalid"],
    ["gzip that grows smaller", (base: Base) => ({ p_compression: "gzip", p_uncompressed_bytes: (base.p_payload_bytes as number) - 1 }), "23514", "widget drawing compression metadata is invalid"],
    ["too many strokes", { p_stroke_count: 5001 }, "23514", "widget drawing stroke count is out of range"],
    ["too many points", { p_point_count: 200_001 }, "23514", "widget drawing point count is out of range"],
    ["bounds that are not an object", { p_bounds: [1] }, "42501", "verified encryption required"],
    ["bounds with no sealed geometry", { p_bounds: { x: 0, y: 0 } }, "42501", "verified encryption required"],
    ["a canvas too large to draw", (base: Base) => ({ p_bounds: { ...base.p_bounds, canvasSide: 100_000 } }), "23514", "widget drawing canvas size is invalid"],
    ["a canvas size that is not a number", (base: Base) => ({ p_bounds: { ...base.p_bounds, canvasSide: "300" } }), "23514", "widget drawing canvas size is invalid"],
    ["a short checksum", { p_sha256_hex: "abc" }, "22023", "widget drawing sha256 must be a 64 character hex string"],
    ["a blank renderer version", { p_client_renderer_version: "  " }, "23514", "widget drawing client validation metadata is invalid"],
    ["a long validation version", { p_client_validation_version: "v".repeat(81) }, "23514", "widget drawing client validation metadata is invalid"],
    ["a validation time in the future", { p_client_decode_validated_at: "2026-10-10T12:06:00.000Z" }, "23514", "widget drawing client decode validation timestamp is invalid"],
  ])("rejects %s", async (_name, overrides, code, message) => {
    const couple = await sealedCouple();
    const { t } = couple;
    const canvas = await canvasOf(couple.first);
    const drawing = await prepared(t, couple.first, couple, canvas.canvas_id);
    expect(await failure(drawing.submit(overrides))).toEqual({ code, message });
    expect(await t.run((ctx) => ctx.db.query("widget_drawing_revisions").collect())).toHaveLength(0);
  });

  test("rejects payloads the caller does not own or that do not match", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const canvas = await canvasOf(couple.first);
    const mine = await prepared(t, couple.first, couple, canvas.canvas_id);
    const refused = { code: "42501", message: "verified encryption required" };

    expect(await failure(mine.submit({ p_payload_media_asset_id: newUuid() }))).toEqual(refused);
    expect(await failure(mine.submit({ p_sha256_hex: "1".repeat(64) }))).toEqual(refused);
    expect(await failure(mine.submit({ p_payload_bytes: mine.up.bytes.length + 1, p_uncompressed_bytes: mine.up.bytes.length + 1 }))).toEqual(refused);
    const theirs = await prepared(t, couple.second, couple, canvas.canvas_id);
    expect(await failure(mine.submit({ p_payload_media_asset_id: theirs.up.assetId, p_sha256_hex: theirs.up.sha256 }))).toEqual(refused);

    await mine.submit();
    const again = await failure(mine.submit({ p_parent_revision_id: mine.revisionId }));
    expect(again.code).toBe("23505");
    expect(again.message).toBe("widget drawing payload asset was already saved");
  });

  test("refuses strangers, former partners, and unentitled couples", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const canvas = await canvasOf(couple.first);
    const drawing = await prepared(t, couple.first, couple, canvas.canvas_id);
    const stranger = await createSignedInUser(t);
    const denied = { code: "42501", message: "active entitled widget canvas access is required" };
    // A stranger cannot present the author's upload, so the write is refused before the canvas is looked at.
    expect(await failure(stranger.as.mutation(api.widget.submit_widget_drawing_revision, { ...op(), ...drawing.args }))).toEqual({
      code: "42501",
      message: "verified encryption required",
    });
    expect(await failure(drawing.submit({ p_canvas_id: newUuid() }))).toEqual(denied);

    await t.run(async (ctx) => {
      for (const grant of await ctx.db.query("entitlement_grants").collect()) await ctx.db.delete(grant._id);
    });
    expect(await failure(drawing.submit())).toEqual(denied);
    await t.run(async (ctx) => {
      const now = new Date().toISOString();
      await ctx.db.insert("entitlement_grants", {
        id: newUuid(), user_id: couple.first.userId, grant_kind: "lifetime", status: "active", scope: "user", reason: "test", granted_by: "test", granted_at: now, created_at: now, updated_at: now,
      });
    });
    await endCouple(t, couple.coupleId, couple.first.userId);
    // The couple's keys are gone with the couple, so the upload no longer proves anything.
    expect(await failure(drawing.submit())).toEqual({ code: "42501", message: "verified encryption required" });
    expect(await t.run((ctx) => ctx.db.query("widget_drawing_revisions").collect())).toHaveLength(0);
  });
});

describe("reads", () => {
  test("get_widget_canvas is empty-valued before the first drawing", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    expect(await couple.first.as.query(api.widget.get_widget_canvas, {})).toEqual([]);
    const canvas = await canvasOf(couple.first);
    const [row] = await couple.first.as.query(api.widget.get_widget_canvas, { p_couple_id: couple.coupleId });
    const timestamp = await transactionClock(t);
    expect(row).toMatchObject({
      canvas_id: canvas.canvas_id,
      couple_id: couple.coupleId,
      active_revision_id: null,
      active_revision_moderation_status: null,
      active_revision_deleted_at: null,
      active_revision_author_user_id: null,
      payload_media_asset_id: null,
      payload_bucket: null,
      payload_sha256_hex: null,
      payload_bytes: null,
      bounds: null,
      revision_created_at: null,
      canvas_created_at: timestamp("2026-10-10T12:00:00.000Z"),
      canvas_updated_at: timestamp("2026-10-10T12:00:00.000Z"),
      sync_updated_at: timestamp("2026-10-10T12:00:00.000Z"),
    });
  });

  test("get_widget_canvas returns the active payload, and hides it when the revision is hidden", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const canvas = await canvasOf(couple.first);
    tick();
    const { revisionId, assetId } = await submitDrawing(t, couple.first, couple, canvas.canvas_id, null);
    const asset = await t.run((ctx) => ctx.db.query("media_assets").first());
    const [row] = await couple.second.as.query(api.widget.get_widget_canvas, {});
    const timestamp = await transactionClock(t);
    expect(row).toEqual({
      canvas_id: canvas.canvas_id,
      couple_id: couple.coupleId,
      active_revision_id: revisionId,
      active_revision_moderation_status: "visible",
      active_revision_deleted_at: null,
      active_revision_author_user_id: couple.first.userId,
      active_revision_author_name: null,
      payload_media_asset_id: assetId,
      payload_bucket: "widget-drawings",
      payload_storage_path: asset?.storage_path,
      payload_sha256_hex: asset?.sha256,
      payload_bytes: asset?.byte_size,
      uncompressed_bytes: asset?.byte_size,
      compression: "none",
      stroke_count: null,
      point_count: null,
      bounds: { sealed: expect.any(String) },
      format: "pkdrawing",
      format_version: 1,
      renderer_version: 1,
      client_decode_validated_at: expect.any(String),
      client_renderer_version: "1",
      client_validation_version: "1",
      revision_created_at: expect.any(String),
      revision_description_version: Date.parse(row.revision_created_at!),
      canvas_created_at: timestamp("2026-10-10T12:00:00.000Z"),
      canvas_updated_at: expect.any(String),
      sync_updated_at: expect.any(String),
    });

    await t.run(async (ctx) => {
      const revision = await ctx.db.query("widget_drawing_revisions").first();
      await ctx.db.patch(revision!._id, { moderation_status: "hidden" });
    });
    const [hidden] = await couple.second.as.query(api.widget.get_widget_canvas, {});
    expect(hidden).toMatchObject({
      active_revision_id: revisionId,
      active_revision_moderation_status: "hidden",
      active_revision_author_user_id: null,
      payload_media_asset_id: null,
      payload_storage_path: null,
      bounds: null,
    });
  });

  test("get_widget_drawing_revisions pages the history newest first", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const canvas = await canvasOf(couple.first);
    const ids: string[] = [];
    let parent: string | null = null;
    for (let i = 0; i < 3; i += 1) {
      tick();
      const drawing: { row: Submitted; revisionId: string } = await submitDrawing(t, i % 2 ? couple.second : couple.first, couple, canvas.canvas_id, parent);
      parent = drawing.revisionId;
      ids.push(drawing.revisionId);
    }
    const read = (args: Record<string, unknown>) =>
      couple.first.as.query(api.widget.get_widget_drawing_revisions, { p_canvas_id: canvas.canvas_id, ...args });

    const history = await read({});
    expect(history.map((row: { revision_id: string }) => row.revision_id)).toEqual([...ids].reverse());
    expect(history[0]).toMatchObject({
      canvas_id: canvas.canvas_id,
      author_user_id: couple.first.userId,
      parent_revision_id: ids[1],
      moderation_status: "visible",
      deleted_at: null,
      payload_bucket: "widget-drawings",
      compression: "none",
    });
    expect(history[2].parent_revision_id).toBeNull();

    const page = await read({ p_limit: 1 });
    const older = await read({ p_limit: 5, p_created_before: page[0].created_at, p_created_before_revision_id: page[0].revision_id });
    expect(older.map((row: { revision_id: string }) => row.revision_id)).toEqual([ids[1], ids[0]]);

  });

  test("validates the read arguments", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    const canvas = await canvasOf(couple.first);
    const read = (args: Record<string, unknown>) =>
      failure(couple.first.as.query(api.widget.get_widget_drawing_revisions, { p_canvas_id: canvas.canvas_id, ...args }));
    const id = newUuid();
    expect(await read({ p_limit: 0 })).toEqual({ code: "23514", message: "widget drawing revision read limit is out of range" });
    expect(await read({ p_limit: 201 })).toEqual({ code: "23514", message: "widget drawing revision read limit is out of range" });
    expect(await read({ p_limit: null })).toEqual({ code: "23514", message: "widget drawing revision read limit is out of range" });
    expect(await read({ p_created_before_revision_id: id })).toEqual({
      code: "23514",
      message: "widget drawing history cursor requires timestamp and revision id",
    });
  });

  test("refuses strangers, former partners, and unentitled couples", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    const canvas = await canvasOf(couple.first);
    const stranger = await createSignedInUser(t);
    const denied = { code: "42501", message: "active entitled widget canvas access is required" };
    const read = (user: TestUser) => user.as.query(api.widget.get_widget_drawing_revisions, { p_canvas_id: canvas.canvas_id });
    expect(await failure(read(stranger))).toEqual(denied);
    expect(await read(couple.second)).toEqual([]);
    await endCouple(t, couple.coupleId, couple.first.userId);
    expect(await failure(read(couple.first))).toEqual(denied);
    expect(await failure(read(couple.second))).toEqual(denied);
    expect(await failure(stranger.as.query(api.widget.get_widget_canvas, { p_couple_id: couple.coupleId }))).toEqual({
      code: "42501",
      message: "active entitled couple access is required",
    });
  });
});

describe("create_widget_live_ticket", () => {
  afterEach(() => {
    delete process.env.PAEONIA_LIVE_RELAY_URL;
    delete process.env.PAEONIA_LIVE_RELAY_SECRET;
  });

  test("is null until the relay is configured", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    expect(await couple.first.as.mutation(api.widget.create_widget_live_ticket, {})).toBeNull();
  });

  test("signs the couple and user into a one-minute ticket", async () => {
    process.env.PAEONIA_LIVE_RELAY_URL = "wss://relay.example.test/canvas";
    process.env.PAEONIA_LIVE_RELAY_SECRET = "test-relay-secret";
    const couple = await sealedCouple();
    const { t } = couple;
    const result = await couple.second.as.mutation(api.widget.create_widget_live_ticket, { p_couple_id: couple.coupleId.toUpperCase() });
    const timestamp = await transactionClock(t);
    expect(result).toEqual({ url: "wss://relay.example.test/canvas", ticket: expect.any(String), expires_at: timestamp("2026-10-10T12:01:00.000Z") });
    const [payload, signature] = result!.ticket.split(".");
    expect(signature).toBe(await hmacSha256Hex("test-relay-secret", payload));
    const claims = JSON.parse(atob(payload.replace(/-/g, "+").replace(/_/g, "/")));
    expect(claims).toEqual({ c: couple.coupleId, u: couple.second.userId, e: Date.parse(timestamp("2026-10-10T12:01:00.000Z")), ep: couple.epoch, n: expect.any(String) });
    // The relay opens one socket per ticket, so a second ticket for the same room is another ticket.
    const again = await couple.second.as.mutation(api.widget.create_widget_live_ticket, { p_couple_id: couple.coupleId });
    expect(again!.ticket).not.toBe(result!.ticket);
  });

  test("is refused to a couple without an accepted key epoch, so nobody gets a plaintext room", async () => {
    process.env.PAEONIA_LIVE_RELAY_URL = "wss://relay.example.test/canvas";
    process.env.PAEONIA_LIVE_RELAY_SECRET = "test-relay-secret";
    const t = newTest();
    const couple = await createCouple(t);
    expect(await failure(couple.first.as.mutation(api.widget.create_widget_live_ticket, {}))).toEqual({
      code: "42501",
      message: "verified encryption required",
    });
  });

  test("refuses strangers, former partners, and unentitled couples", async () => {
    process.env.PAEONIA_LIVE_RELAY_URL = "wss://relay.example.test/canvas";
    process.env.PAEONIA_LIVE_RELAY_SECRET = "test-relay-secret";
    const t = newTest();
    const couple = await createCouple(t);
    const stranger = await createSignedInUser(t);
    const unentitled = await createCouple(t, { entitled: false });
    const denied = { code: "42501", message: "active entitled couple access is required" };
    expect(await failure(stranger.as.mutation(api.widget.create_widget_live_ticket, { p_couple_id: couple.coupleId }))).toEqual(denied);
    expect(await failure(unentitled.first.as.mutation(api.widget.create_widget_live_ticket, {}))).toEqual(denied);
    await endCouple(t, couple.coupleId, couple.first.userId);
    expect(await failure(couple.second.as.mutation(api.widget.create_widget_live_ticket, { p_couple_id: couple.coupleId }))).toEqual(denied);
  });
});

describe("register_widget_push_device", () => {
  const register = (user: TestUser, overrides: Record<string, unknown> = {}) =>
    user.as.mutation(api.widget.register_widget_push_device, {
      p_widget_kind: "PaeoniaWidget",
      p_widget_push_token: "c".repeat(64),
      p_apns_environment: "sandbox",
      ...overrides,
    });
  const devices = (t: TestConvex) => t.run((ctx) => ctx.db.query("widget_push_devices").collect());

  test("registers a device and returns its id", async () => {
    const t = newTest();
    const user = await createSignedInUser(t);
    const id = await register(user, { p_locale: " nb-NO ", p_time_zone_id: "Europe/Oslo", p_app_version: "1.2", p_widget_kind: " PaeoniaWidget " });
    const [device] = await devices(t);
    expect(device).toMatchObject({
      id,
      user_id: user.userId,
      widget_kind: "PaeoniaWidget",
      apns_environment: "sandbox",
      locale: "nb-NO",
      time_zone_id: "Europe/Oslo",
      app_version: "1.2",
      revision: 1,
    });
    expect(device.widget_push_token_hash).toMatch(/^[0-9a-f]{64}$/);
  });

  test("registering the same token again updates the device", async () => {
    const t = newTest();
    const user = await createSignedInUser(t);
    const id = await register(user, { p_locale: "en" });
    await t.run(async (ctx) => {
      const device = await ctx.db.query("widget_push_devices").first();
      await ctx.db.patch(device!._id, { disabled_at: new Date().toISOString() });
    });
    tick();
    expect(await register(user, { p_locale: "nb", p_app_version: "2.0" })).toBe(id);
    const all = await devices(t);
    expect(all).toHaveLength(1);
    expect(all[0]).toMatchObject({ locale: "nb", app_version: "2.0", revision: 2, last_seen_at: new Date().toISOString() });
    expect(all[0].disabled_at).toBeUndefined();
  });

  test("a token moves to the newest account and the old account's device is disabled", async () => {
    const t = newTest();
    const first = await createSignedInUser(t);
    const second = await createSignedInUser(t);
    const firstId = await register(first);
    tick();
    const secondId = await register(second);
    expect(secondId).not.toBe(firstId);
    const all = await devices(t);
    expect(all.find((device) => device.id === firstId)?.disabled_at).toBe(new Date().toISOString());
    expect(all.find((device) => device.id === secondId)?.disabled_at).toBeUndefined();
    tick();
    expect(await register(first)).toBe(firstId);
    expect((await devices(t)).find((device) => device.id === secondId)?.disabled_at).toBeDefined();
  });

  test("keeps the five widget devices seen most recently on, also when an old one comes back", async () => {
    const t = newTest();
    const user = await createSignedInUser(t);
    const ids: string[] = [];
    for (let i = 1; i <= 6; i += 1) {
      tick();
      ids.push(await register(user, { p_widget_push_token: `${i}`.repeat(64) }));
    }
    const active = async () =>
      (await devices(t)).filter((device) => device.disabled_at === undefined).map((device) => device.id).sort();
    expect(await active()).toEqual(ids.slice(1).sort());
    tick();
    await register(user, { p_widget_push_token: "1".repeat(64) });
    expect(await active()).toEqual([ids[0], ...ids.slice(2)].sort());
  });

  test.each([
    ["a blank kind", { p_widget_kind: "  " }, "invalid widget kind"],
    ["a long kind", { p_widget_kind: "k".repeat(129) }, "invalid widget kind"],
    ["a short token", { p_widget_push_token: "short" }, "invalid widget push token"],
    ["a token that is not hex", { p_widget_push_token: "../../4/broadcasts/apps/no.paeonia.app?x=1" }, "invalid widget push token"],
    ["an unknown environment", { p_apns_environment: "staging" }, "unsupported APNs environment"],
  ])("rejects %s", async (_name, overrides, message) => {
    const t = newTest();
    const user = await createSignedInUser(t);
    expect(await failure(register(user, overrides))).toEqual({ code: "23514", message });
    expect(await devices(t)).toHaveLength(0);
  });

  test("refuses a user whose account is being deleted", async () => {
    const t = newTest();
    const user = await createSignedInUser(t);
    await t.run(async (ctx) => {
      const now = new Date().toISOString();
      await ctx.db.insert("account_deletion_jobs", {
        id: newUuid(),
        request_id: newUuid(),
        user_id: user.userId,
        auth_provider: "apple",
        status: "ready_for_auth_delete",
        provider_revocation_status: "not_required",
        created_at: now,
        updated_at: now,
      });
    });
    expect(await failure(register(user))).toEqual({ code: "42501", message: "account deletion is in progress" });
    expect(await devices(t)).toHaveLength(0);
  });
});

describe("get_lock_screen_state", () => {
  /** The streak fields of a couple that is not together. */
  const restless = { rest_starts_at: null, rest_ends_at: null };

  const stateOf = (user: TestUser) => user.as.query(api.widget.get_lock_screen_state, { p_now: new Date().toISOString() });
  const countdown = (user: TestUser, id: string, title: string, date: string) =>
    user.as.mutation(api.countdowns.save_countdown, { p_countdown_id: id, p_title: title, p_target_date: date, p_repeats: null, ...op() });

  test("is null without a couple and without an entitled couple", async () => {
    const t = newTest();
    expect(await stateOf(await createSignedInUser(t))).toBeNull();
    const unpaid = await createCouple(t, { entitled: false });
    expect(await stateOf(unpaid.first)).toBeNull();
    expect(await stateOf(unpaid.second)).toBeNull();
  });

  test("returns an empty couple's state with nulls and zeros", async () => {
    const t = newTest();
    const couple = await createCouple(t, { timeZones: ["America/New_York", "Europe/Oslo"] });
    expect(await stateOf(couple.first)).toEqual({
      generated_at: "2026-10-10T12:00:00.000Z",
      couple_id: couple.coupleId,
      partner: null,
      started_on: null,
      dates: { countdowns: [], birthdays: [], visits: [] },
      distance: null,
      battery: null,
      weather: null,
      // The westmost partner sets the couple day: New York is still on 2026-10-10 until 04:00 UTC the next day.
      couple_day: { local_date: "2026-10-10", starts_at: "2026-10-10T04:00:00.000Z", ends_at: "2026-10-11T04:00:00.000Z" },
      streak: {
        current_count: 0,
        me_active_today: false,
        partner_active_today: false,
        rest_starts_at: null,
        rest_ends_at: null,
      },
      daily_question: null,
      games: { my_turn_count: 0, first_my_turn_kind: null },
    });
    expect((await stateOf(couple.second))!.partner).toBeNull();
  });

  test("carries no dates: not the start date, countdowns, birthdays or visits", async () => {
    const couple = await sealedCouple();
    const { t } = couple;
    const sealedCountdown = async (user: SealingUser, id: string, title: string, date: string, repeats: CountdownRepeat | null = null) => {
      const write = op();
      await user.as.mutation(api.countdowns.save_countdown, {
        p_countdown_id: id, p_title: await user.seal("countdown_title", id, write.p_client_operation_id, title),
        p_target_date: date, p_repeats: repeats, ...write,
      });
    };
    await couple.first.as.mutation(api.relationship.set_couple_started_on, { p_started_on: "2025-01-02", ...op() });
    await sealedCountdown(couple.first, newUuid(), "Soon", "2026-10-10");
    await sealedCountdown(couple.second, newUuid(), "We met", "2023-06-12", "yearly");
    await couple.first.as.mutation(api.countdowns.set_birthday, { p_user_id: couple.first.userId, p_birthday: "2000-03-14", ...op() });
    await couple.first.as.mutation(api.visits.save_visit, { p_visit_id: newUuid(), p_start_date: "2026-10-09", p_end_date: "2026-10-12", p_place: null, ...op() });

    for (const user of [couple.first, couple.second]) {
      const state = (await stateOf(user))!;
      expect(state.started_on).toBeNull();
      expect(state.dates).toEqual({ countdowns: [], birthdays: [], visits: [] });
      expect(JSON.stringify(state)).not.toMatch(/Soon|We met|2000-03-14|2025-01-02/);
    }
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("has no distance, even when both partners share and both have a stored fix", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    for (const user of [couple.first, couple.second]) {
      await setLocationSharing(t, couple.coupleId, user.userId, "on");
      await t.run((ctx) =>
        ctx.db.insert("latest_partner_locations", {
          couple_id: couple.coupleId,
          user_id: user.userId,
          sealed_fix: "fixture",
          captured_at: "2026-10-10T11:00:00.000Z",
          received_at: "2026-10-10T11:00:00.000Z",
          updated_at: "2026-10-10T11:00:00.000Z",
          source: "foreground_open",
          client_operation_id: newUuid(),
          client_id: newUuid(),
          client_sequence: 1,
        }),
      );
    }
    for (const user of [couple.first, couple.second]) {
      const state = (await stateOf(user))!;
      expect(state.distance).toBeNull();
      expect(JSON.stringify(state)).not.toMatch(/latitude|longitude|fixture/);
    }
  });

  test("tracks the daily question and the streak halves for each partner", async () => {
    const t = newTest();
    await seedCatalog(t, textQuestions(12));
    const couple = await enrollPair(t, await createCouple(t));
    const first = couple.alice;
    const second = couple.bob;
    expect((await stateOf(first))!.daily_question).toBeNull();
    await first.as.mutation(api.daily.start_daily_challenge_snapshot, op());
    expect((await stateOf(first))!.daily_question).toEqual({ me_answered: false, partner_answered: false });

    const answer = async (user: SealingUser) => {
      const instance = await currentQuestionFor(t, user.userId);
      const write = op();
      const id = newUuid();
      await user.as.mutation(api.daily.submit_daily_answer, {
        ...write,
        p_instance_id: instance.id,
        p_payload: { answer_id: id, text: await user.seal("daily_text", `${id}:${instance.id}`, write.p_client_operation_id, "secret", "g") },
      });
    };
    await answer(first);
    expect((await stateOf(first))!.daily_question).toEqual({ me_answered: true, partner_answered: false });
    expect((await stateOf(second))!.daily_question).toEqual({ me_answered: false, partner_answered: true });
    expect((await stateOf(first))!.streak).toEqual({ ...restless, current_count: 0, me_active_today: true, partner_active_today: false });
    expect((await stateOf(second))!.streak).toEqual({ ...restless, current_count: 0, me_active_today: false, partner_active_today: true });

    await answer(second);
    expect((await stateOf(first))!.daily_question).toEqual({ me_answered: true, partner_answered: true });
    expect((await stateOf(first))!.streak).toEqual({ ...restless, current_count: 1, me_active_today: true, partner_active_today: true });
    expect(JSON.stringify(await stateOf(first))).not.toMatch(/secret|prompt/);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("counts the games where it is the caller's turn and names the most recently updated one", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    const { first, second } = couple;
    await first.as.mutation(api.games.set_game_settings, { p_play_style: "together", p_language: "en" });
    const board = await first.as.mutation(api.boardGames.ensure_board_game, { p_kind: "connect_four" });
    tick();
    await second.as.mutation(api.drawAndGuess.ensure_draw_and_guess_game, {});
    expect((await stateOf(first))!.games).toEqual({ my_turn_count: 1, first_my_turn_kind: "connect_four" });
    expect((await stateOf(second))!.games).toEqual({ my_turn_count: 1, first_my_turn_kind: "draw_and_guess" });

    tick();
    await first.as.mutation(api.boardGames.make_move, { ...op(), p_game_id: board.id, p_expected_version: board.version, p_move: 3 });
    expect((await stateOf(first))!.games).toEqual({ my_turn_count: 0, first_my_turn_kind: null });
    expect((await stateOf(second))!.games).toEqual({ my_turn_count: 2, first_my_turn_kind: "connect_four" });
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });
});

describe("Lock Screen pushes to the partner", () => {
  async function pairWithWidgets() {
    const couple = await sealedCouple();
    for (const [user, token] of [[couple.first, "a"], [couple.second, "b"]] as const) {
      await user.as.mutation(api.widget.register_widget_push_device, {
        p_widget_kind: "PaeoniaWidget",
        p_widget_push_token: token.repeat(64),
        p_apns_environment: "sandbox",
      });
    }
    return couple;
  }
  const lockScreenPushes = async (t: TestConvex) =>
    (await t.run((ctx) => ctx.db.query("widget_push_outbox").collect())).filter((row) => row.payload.type === "lock_screen_updated");
  const save = async (user: SealingUser, id: string, title = "Trip") => {
    const write = op();
    return user.as.mutation(api.countdowns.save_countdown, {
      p_countdown_id: id, p_title: await user.seal("countdown_title", id, write.p_client_operation_id, title),
      p_target_date: "2026-12-24", p_repeats: null, ...write,
    });
  };

  test("leaving the relationship pushes the partner at once, so their widgets clear", async () => {
    const { t, first, second } = await pairWithWidgets();
    await first.as.mutation(api.relationship.leave_relationship, op());
    const pushes = await lockScreenPushes(t);
    expect(pushes.map((row) => row.recipient_user_id)).toEqual([second.userId]);
    const timestamp = await transactionClock(t);
    expect(pushes[0].scheduled_for).toBe(timestamp("2026-10-10T12:00:00.000Z"));
    expect(await second.as.query(api.widget.get_lock_screen_state, { p_now: new Date().toISOString() })).toBeNull();
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("a countdown change queues one delayed push for the partner and none for the author", async () => {
    const { t, coupleId, first, second } = await pairWithWidgets();
    const id = newUuid();
    await save(first, id);
    const [push, ...rest] = await lockScreenPushes(t);
    expect(rest).toEqual([]);
    const timestamp = await transactionClock(t);
    expect(push).toMatchObject({
      recipient_user_id: second.userId,
      payload: { type: "lock_screen_updated" },
      scheduled_for: timestamp("2026-10-10T12:00:20.000Z"),
    });

    // An edit and a delete inside the delay join the same push.
    await save(first, id, "Trip to Bergen");
    await first.as.mutation(api.countdowns.delete_countdown, { p_countdown_id: id, ...op() });
    expect(await lockScreenPushes(t)).toHaveLength(1);

    // Once that push is sent, the next change queues a new one.
    await t.run((ctx) => ctx.db.patch(push._id, { sent_at: "2026-10-10T12:00:21.000Z" }));
    await save(first, newUuid());
    expect(await lockScreenPushes(t)).toHaveLength(2);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("a change by the other partner pushes to the first partner", async () => {
    const { t, first, second } = await pairWithWidgets();
    await save(second, newUuid());
    expect((await lockScreenPushes(t)).map((row) => row.recipient_user_id)).toEqual([first.userId]);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("a game move queues a push for the partner, and a burst of moves is one push", async () => {
    const { t, first, second } = await pairWithWidgets();
    await first.as.mutation(api.games.set_game_settings, { p_play_style: "together", p_language: "en" });
    const board = await first.as.mutation(api.boardGames.ensure_board_game, { p_kind: "connect_four" });
    expect(await lockScreenPushes(t)).toEqual([]);
    const moved = await first.as.mutation(api.boardGames.make_move, { ...op(), p_game_id: board.id, p_expected_version: board.version, p_move: 3 });
    await second.as.mutation(api.boardGames.make_move, { ...op(), p_game_id: board.id, p_expected_version: moved.version, p_move: 4 });
    const pushes = await lockScreenPushes(t);
    expect(pushes.map((row) => row.recipient_user_id).sort()).toEqual([first.userId, second.userId].sort());
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("only the first event of a day from one person counts, unless it is an answer or a game turn", async () => {
    const { t, coupleId, first, second } = await pairWithWidgets();
    const record = (user: TestUser, kind: string, key: string) =>
      user.as.run(async (ctx) => {
        const { applyCoupleActivity } = await import("./lib/streaks");
        const { getOrCreateCoupleDayAt } = await import("./lib/coupleDays");
        await applyCoupleActivity(ctx, {
          couple_id: coupleId,
          user_id: user.userId,
          couple_day_id: await getOrCreateCoupleDayAt(ctx, coupleId, new Date().toISOString()),
          activity_kind: kind,
          dedupe_key: key,
        });
      });
    const sendPush = async () => {
      for (const row of await lockScreenPushes(t)) await t.run((ctx) => ctx.db.patch(row._id, { sent_at: "2026-10-10T12:01:00.000Z" }));
    };
    await record(first, "thread_message_sent", "m1");
    expect(await lockScreenPushes(t)).toHaveLength(1);
    await sendPush();
    await record(first, "thread_message_sent", "m2");
    expect(await lockScreenPushes(t)).toHaveLength(1);
    await record(first, "game_turn_completed", "g1");
    expect(await lockScreenPushes(t)).toHaveLength(2);
    expect((await lockScreenPushes(t)).every((row) => row.recipient_user_id === second.userId)).toBe(true);
    // Later turns in a live game wait two minutes in their own lane and join that push.
    const gamePush = (await lockScreenPushes(t)).find((row) => row.dedupe_key === `lockscreen:${second.userId}:games`);
    const timestamp = await transactionClock(t);
    expect(gamePush?.scheduled_for).toBe(timestamp("2026-10-10T12:02:00.000Z"));
    await record(first, "game_turn_completed", "g2");
    await record(first, "game_turn_completed", "g3");
    expect(await lockScreenPushes(t)).toHaveLength(2);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("changing the start date queues a push for the partner", async () => {
    const { t, first, second } = await pairWithWidgets();
    await first.as.mutation(api.relationship.set_couple_started_on, { p_started_on: "2025-01-02", ...op() });
    expect((await lockScreenPushes(t)).map((row) => row.recipient_user_id)).toEqual([second.userId]);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("location updates queue no Lock Screen push, and a countdown still gets its quick one", async () => {
    const couple = await pairWithWidgets();
    const { t, coupleId, first, second } = couple;
    for (const user of [first, second]) await sealedSharingChoice(couple, user);
    // Turning sharing on is a quick refresh for the partner, one each.
    const timestamp = await transactionClock(t);
    expect((await lockScreenPushes(t)).map((row) => row.scheduled_for)).toEqual([timestamp("2026-10-10T12:00:20.000Z"), timestamp("2026-10-10T12:00:20.000Z")]);
    for (const row of await lockScreenPushes(t)) await t.run((ctx) => ctx.db.patch(row._id, { sent_at: "2026-10-10T12:00:21.000Z" }));

    const update = async (user: SealingUser, capturedAt: string) =>
      user.as.mutation(api.location.update_latest_partner_location, await sealedFix(coupleId, user, capturedAt));
    await update(first, "2026-10-10T11:59:00.000Z");
    await update(first, "2026-10-10T11:59:30.000Z");
    // The Lock Screen shows no distance, so a position gives it nothing to refresh.
    expect((await lockScreenPushes(t)).filter((row) => row.sent_at === undefined)).toEqual([]);

    await save(first, newUuid());
    expect((await lockScreenPushes(t)).filter((row) => row.sent_at === undefined)).toHaveLength(1);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });
});
