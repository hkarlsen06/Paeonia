import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api } from "./_generated/api";
import { newUuid } from "./lib/ids";
import { endCouple, op, sealedCouple, setMediaEnv, uploadAsset, widgetPayloadArgs } from "./media.testing";
import { createSignedInUser } from "./test.setup";

beforeEach(() => { setMediaEnv(); vi.useFakeTimers(); vi.setSystemTime(new Date("2026-10-10T12:00:00.000Z")); });
afterEach(() => vi.useRealTimers());

async function fixture() {
  const couple = await sealedCouple();
  const { t } = couple;
  const [canvas] = await couple.first.as.mutation(api.widget.get_or_create_widget_canvas, {});
  const revisionId = newUuid();
  const upload = await uploadAsset(t, couple.first, {
    kind: "widget_drawing_revision", purpose: "widget_drawing_payload", mediaType: "drawing_payload",
    extension: "bin", mime: "application/octet-stream", parentId: revisionId,
    coupleId: couple.coupleId, canvasId: canvas.canvas_id,
  });
  const write = op();
  const payload = await widgetPayloadArgs(couple.first, upload, couple.coupleId);
  await couple.first.as.mutation(api.widget.submit_widget_drawing_revision, {
    ...write, p_canvas_id: canvas.canvas_id, p_parent_revision_id: null, ...payload,
    p_bounds: {
      ...payload.p_bounds,
      accessibilityText: await couple.first.seal("media_description", revisionId, write.p_client_operation_id, "The original sun", "g"),
    },
  });
  const target = { kind: "widget_drawing", revision_id: revisionId } as const;
  const revision = () => t.run(async ctx =>
    (await ctx.db.query("widget_drawing_revisions").withIndex("by_uuid", q => q.eq("id", revisionId)).unique())!);
  /** A correction sealed for this drawing, like the author's phone sends it. */
  const correction = async (text: string) => {
    const write = op();
    return { ...write, p_target: target, p_text: await couple.first.seal("media_description", revisionId, write.p_client_operation_id, text, "g") };
  };
  return { t, couple, target, revision, revisionId, correction };
}

describe("widget drawing description corrections", () => {
  test("only the entitled author can correct a live drawing, including replay", async () => {
    const { t, couple, revisionId, correction } = await fixture();
    const outsider = await createSignedInUser(t);
    const args = await correction("Corrected sun");
    for (const user of [couple.second, outsider]) {
      await expect(user.as.mutation(api.media.update_accessibility_text, args)).rejects.toThrow(/42501/);
    }
    await expect(t.mutation(api.media.update_accessibility_text, args)).rejects.toThrow(/42501/);
    await couple.first.as.mutation(api.media.update_accessibility_text, args);
    await t.run(async ctx => {
      const row = await ctx.db.query("widget_drawing_revisions").withIndex("by_uuid", q => q.eq("id", revisionId)).unique();
      if (!row) throw new Error("Missing test revision");
      await ctx.db.patch(row._id, { moderation_status: "hidden" });
    });
    await expect(couple.first.as.mutation(api.media.update_accessibility_text, args)).rejects.toThrow(/42501/);
  });

  test("corrections preserve strokes, attribution and time with a monotonic version", async () => {
    const { couple, revision, correction } = await fixture();
    const before = await revision();
    const earlier = await correction("Earlier");
    const newer = await correction("A circle above a line");
    const accepted = await couple.first.as.mutation(api.media.update_accessibility_text, newer);
    const replay = await couple.first.as.mutation(api.media.update_accessibility_text, earlier);
    expect(replay).toEqual(accepted);
    const after = await revision();
    expect(after.bounds).toEqual({ ...(before.bounds as object), accessibilityText: newer.p_text });
    for (const key of ["author_user_id", "payload_media_asset_id", "created_at", "stroke_count", "point_count"] as const) {
      expect(after[key]).toEqual(before[key]);
    }
    expect(Date.parse(after.updated_at)).toBeGreaterThan(Date.parse(before.updated_at));
    expect(accepted.revision_description_version).toBe(Date.parse(after.updated_at));
    const another = await couple.first.as.mutation(api.media.update_accessibility_text, await correction("A square"));
    expect(another.revision_description_version).toBeGreaterThan(accepted.revision_description_version!);
  });

  test("refuses a plaintext correction and access after leaving", async () => {
    const { t, couple, target, revision, correction } = await fixture();
    const before = await revision();
    for (const p_text of ["Plain correction", "p1.g.forged"]) {
      await expect(couple.first.as.mutation(api.media.update_accessibility_text, {
        ...op(), p_target: target, p_text,
      })).rejects.toThrow(/42501/);
    }
    expect(await revision()).toEqual(before);
    const args = await correction("An authored correction");
    await couple.first.as.mutation(api.media.update_accessibility_text, args);
    await endCouple(t, couple.coupleId, couple.first.userId);
    await expect(couple.first.as.mutation(api.media.update_accessibility_text, args)).rejects.toThrow(/42501/);
  });
});
