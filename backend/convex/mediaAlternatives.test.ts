import type { FunctionArgs } from "convex/server";
import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api } from "./_generated/api";
import { newUuid } from "./lib/ids";
import { endCouple, op, photo, sealedCouple, setMediaEnv, uploadAsset, video } from "./media.testing";
import { createSignedInUser, type TestConvex } from "./test.setup";

type Target = FunctionArgs<typeof api.media.update_accessibility_text>["p_target"];
type Couple = Awaited<ReturnType<typeof sealedCouple>>;
const NOW = "2026-10-10T12:00:00.000Z";
beforeEach(() => { setMediaEnv(); vi.useFakeTimers(); vi.setSystemTime(new Date(NOW)); });
afterEach(() => vi.useRealTimers());

const objectOf = (target: Target) => target.kind === "chat" ? target.media_asset_id
  : target.kind === "daily" ? target.answer_id : target.kind === "story" ? target.story_id : "";

/** A correction sealed for its target, as the author's phone sends it. */
async function correction(couple: Couple, target: Target, text: string, user = couple.first) {
  const write = op();
  return { ...write, p_target: target, p_text: await user.seal("media_description", objectOf(target), write.p_client_operation_id, text, "g") };
}

const stamps = (couple: Couple) => ({ created_at: NOW, updated_at: NOW, moderation_status: "visible" as const, coupleId: couple.coupleId });

async function setup(kind: Target["kind"]) {
  const couple = await sealedCouple();
  const { t } = couple;
  const fixture = kind === "chat" ? await chat(t, couple) : kind === "story" ? await story(t, couple) : await daily(t, couple);
  return { t, couple, ...fixture };
}

async function chat(t: TestConvex, couple: Couple, media = photo) {
  const { created_at, updated_at, moderation_status } = stamps(couple);
  const messageId = newUuid();
  const threadId = newUuid();
  const upload = await uploadAsset(t, couple.first, { ...media(couple.coupleId, "thread_message_media", "thread_media"), parentId: messageId });
  await t.run(async ctx => {
    await ctx.db.insert("conversation_threads", {
      id: threadId, couple_id: couple.coupleId, created_by_user_id: couple.first.userId, kind: "couple", created_at, updated_at, moderation_status,
    });
    await ctx.db.insert("thread_messages", {
      id: messageId, couple_id: couple.coupleId, thread_id: threadId, sender_user_id: couple.first.userId, created_at, updated_at, moderation_status,
    });
    await ctx.db.insert("thread_message_media", { message_id: messageId, media_asset_id: upload.assetId, sort_order: 1 });
  });
  const target: Target = { kind: "chat", message_id: messageId, media_asset_id: upload.assetId };
  const stored = () => t.run(async ctx => (await ctx.db.query("media_assets").withIndex("by_uuid", q => q.eq("id", upload.assetId)).unique())?.accessibility_text);
  const remove = () => t.run(async ctx => {
    const message = await ctx.db.query("thread_messages").withIndex("by_uuid", q => q.eq("id", messageId)).unique();
    await ctx.db.patch(message!._id, { deleted_at: NOW });
  });
  return { target, stored, remove, assetId: upload.assetId };
}

async function story(t: TestConvex, couple: Couple, media = photo) {
  const { created_at, updated_at } = stamps(couple);
  const storyId = newUuid();
  const upload = await uploadAsset(t, couple.first, { ...media(couple.coupleId, "story", "story_photo"), parentId: storyId });
  await t.run(ctx => ctx.db.insert("stories", {
    id: storyId, author_user_id: couple.first.userId, media_asset_id: upload.assetId, couple_id: couple.coupleId, created_at, updated_at,
  }));
  const target: Target = { kind: "story", story_id: storyId };
  const stored = () => t.run(async ctx => (await ctx.db.query("media_assets").withIndex("by_uuid", q => q.eq("id", upload.assetId)).unique())?.accessibility_text);
  const remove = () => t.run(async ctx => {
    const row = await ctx.db.query("stories").withIndex("by_uuid", q => q.eq("id", storyId)).unique();
    await ctx.db.patch(row!._id, { deleted_at: NOW });
  });
  return { target, stored, remove, assetId: upload.assetId };
}

async function daily(t: TestConvex, couple: Couple) {
  const { created_at, updated_at, moderation_status } = stamps(couple);
  const answerId = newUuid();
  const instanceId = newUuid();
  const upload = await uploadAsset(t, couple.first, {
    kind: "daily_answer_media", purpose: "voice_note", mediaType: "voice", extension: "bin", mime: "x",
    coupleId: couple.coupleId, parentId: answerId,
  });
  await t.run(async ctx => {
    await ctx.db.insert("daily_question_instances", {
      id: instanceId, couple_id: couple.coupleId, question_id: newUuid(), question_version_id: newUuid(), status: "active", created_at,
    });
    await ctx.db.insert("daily_question_answers", {
      id: answerId, instance_id: instanceId, user_id: couple.first.userId, created_at, updated_at, moderation_status,
      media_accessibility_text: "original envelope",
    });
    await ctx.db.insert("daily_answer_media", { answer_id: answerId, media_asset_id: upload.assetId, sort_order: 1 });
  });
  const target: Target = { kind: "daily", answer_id: answerId };
  const answer = () => t.run(async ctx => (await ctx.db.query("daily_question_answers").withIndex("by_uuid", q => q.eq("id", answerId)).unique())!);
  const stored = async () => (await answer()).media_accessibility_text;
  const remove = () => t.run(async ctx => {
    const row = await ctx.db.query("daily_question_answers").withIndex("by_uuid", q => q.eq("id", answerId)).unique();
    await ctx.db.patch(row!._id, { deleted_at: NOW });
  });
  return { target, stored, remove, assetId: upload.assetId, answer };
}

describe("correcting authored media alternatives", () => {
  test.each(["chat", "story", "daily"] as const)("%s refuses partner, outsider and unauthenticated writes", async kind => {
    const { t, couple, target, stored } = await setup(kind);
    const outsider = await createSignedInUser(t);
    const before = await stored();
    const args = await correction(couple, target, "private correction");
    for (const user of [couple.second, outsider]) {
      await expect(user.as.mutation(api.media.update_accessibility_text, args)).rejects.toThrow(/42501/);
    }
    await expect(t.mutation(api.media.update_accessibility_text, args)).rejects.toThrow(/42501/);
    expect(await stored()).toBe(before);
  });

  test.each(["chat", "story", "daily"] as const)("%s checks live reference and access even on replay", async kind => {
    const { t, couple, target, remove } = await setup(kind);
    const args = await correction(couple, target, "Corrected text");
    await couple.first.as.mutation(api.media.update_accessibility_text, args);
    await remove();
    await expect(couple.first.as.mutation(api.media.update_accessibility_text, args)).rejects.toThrow(/42501/);
    await endCouple(t, couple.coupleId, couple.first.userId);
    await expect(couple.first.as.mutation(api.media.update_accessibility_text, { ...args, ...op() })).rejects.toThrow(/42501/);
  });

  test.each(["chat", "story", "daily"] as const)("%s refuses a replay after the owner leaves", async kind => {
    const { t, couple, target } = await setup(kind);
    const args = await correction(couple, target, "Corrected text");
    await couple.first.as.mutation(api.media.update_accessibility_text, args);
    await endCouple(t, couple.coupleId, couple.first.userId);
    await expect(couple.first.as.mutation(api.media.update_accessibility_text, args)).rejects.toThrow(/42501/);
  });

  test.each(["chat", "story"] as const)("%s corrects and prevents a late retry from replacing newer text", async kind => {
    const { couple, target, stored } = await setup(kind);
    const earlier = await correction(couple, target, "Earlier");
    const newer = await correction(couple, target, "Corrected description");
    await couple.first.as.mutation(api.media.update_accessibility_text, newer);
    await expect(couple.first.as.mutation(api.media.update_accessibility_text, earlier))
      .resolves.toEqual({ accessibility_text: newer.p_text });
    expect(await stored()).toBe(newer.p_text);
  });

  test.each(["chat", "story", "daily"] as const)("%s refuses a plaintext or foreign correction and stores nothing", async kind => {
    const { couple, target, stored } = await setup(kind);
    const before = await stored();
    const sealed = await correction(couple, target, "Sealed");
    const other = await correction(couple, { kind: "story", story_id: newUuid() }, "Sealed for another object");
    for (const p_text of ["Plain correction", "p1.g.forged", other.p_text, ...(await Promise.all([
      couple.first.seal("media_description", objectOf(target), newUuid(), "Wrong revision", "g"),
      couple.second.seal("media_description", objectOf(target), sealed.p_client_operation_id, "Partner's", "g"),
    ]))]) {
      await expect(couple.first.as.mutation(api.media.update_accessibility_text, { ...sealed, p_text }))
        .rejects.toThrow(/42501/);
    }
    expect(await stored()).toBe(before);
  });

  test.each(["chat", "story"] as const)("a %s video takes a description", async kind => {
    const couple = await sealedCouple();
    const { target, stored } = kind === "chat" ? await chat(couple.t, couple, video) : await story(couple.t, couple, video);
    const args = await correction(couple, target, "Waves at dusk");
    await expect(couple.first.as.mutation(api.media.update_accessibility_text, args))
      .resolves.toEqual({ accessibility_text: args.p_text });
    expect(await stored()).toBe(args.p_text);
  });

  test("a daily correction changes only the answer's description", async () => {
    const couple = await sealedCouple();
    const { target, assetId, answer } = await daily(couple.t, couple);
    const before = await answer();
    const args = await correction(couple, target, "Corrected private transcript. A bird sings.");
    await couple.first.as.mutation(api.media.update_accessibility_text, args);
    vi.setSystemTime(new Date("2026-10-11T12:00:00.000Z"));
    const later = await correction(couple, target, "Corrected after reveal");
    await couple.first.as.mutation(api.media.update_accessibility_text, later);
    const after = await answer();
    expect(after.media_accessibility_text).toBe(later.p_text);
    const { media_accessibility_text: _before, updated_at: _updatedBefore, _creationTime: _c1, ...kept } = before;
    const { media_accessibility_text: _after, updated_at: _updatedAfter, _creationTime: _c2, ...changed } = after;
    expect(changed).toEqual(kept);
    const link = await couple.t.run(ctx => ctx.db.query("daily_answer_media").withIndex("by_answer_id_sort_order", q => q.eq("answer_id", before.id)).collect());
    expect(link.map(row => row.media_asset_id)).toEqual([assetId]);
  });

  test("refuses deleted media without changing the stored text", async () => {
    const { t, couple, target, assetId, stored } = await setup("story");
    const before = await stored();
    await t.run(async ctx => {
      const asset = await ctx.db.query("media_assets").withIndex("by_uuid", q => q.eq("id", assetId)).unique();
      await ctx.db.patch(asset!._id, { deleted_at: NOW });
    });
    await expect(couple.first.as.mutation(api.media.update_accessibility_text, await correction(couple, target, "Do not restore deleted media")))
      .rejects.toThrow(/42501/);
    expect(await stored()).toBe(before);
  });
});
