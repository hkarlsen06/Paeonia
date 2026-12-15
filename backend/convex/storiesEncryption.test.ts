import { afterEach, beforeEach, expect, test, vi } from "vitest";
import { api } from "./_generated/api";
import { encryptedPair } from "./encryption.testHelpers";
import { getByUuid } from "./lib/db";
import { newUuid } from "./lib/ids";
import { nowIso } from "./lib/time";
import { op, photo, setMediaEnv, uploadAsset } from "./media.testing";
import { protectedUpload } from "./mediaEncryption.testing";
import { createCouple, newTest, type TestConvex } from "./test.setup";

beforeEach(() => {
  setMediaEnv();
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-12-14T12:00:00Z"));
});
afterEach(() => vi.useRealTimers());

test("story descriptions stay in the reader's format on both sides of an upgrade", async () => {
  const pair = await encryptedPair();
  const { alice, bob } = pair;
  const upload = await protectedUpload(pair, { description: "First description" });
  await upload.finish();
  await alice.as.mutation(api.stories.post_story, {
    ...op(), p_story_id: upload.parentId, p_media_asset_id: upload.assetId,
  });
  const read = async () => (await bob.as.query(api.stories.get_stories, {})).stories[0].accessibility_text;
  expect(await read()).toBe(upload.reserve.p_accessibility_text);
  await pair.t.run(async ctx => {
    const file = (await getByUuid(ctx, "media_assets", upload.assetId))!;
    await ctx.db.patch(file._id, { accessibility_text: "legacy description" });
  });
  expect(await read()).toBeNull();

  const t = newTest();
  const { first, second, coupleId } = await createCouple(t);
  const storyId = newUuid();
  const old = await uploadAsset(t, first, { ...photo(coupleId, "story", "story_photo"), parentId: storyId });
  await first.as.mutation(api.stories.post_story, { ...op(), p_story_id: storyId, p_media_asset_id: old.assetId });
  await t.run(async ctx => {
    const file = (await getByUuid(ctx, "media_assets", old.assetId))!;
    await ctx.db.patch(file._id, { accessibility_text: upload.reserve.p_accessibility_text });
  });
  expect((await second.as.query(api.stories.get_stories, {})).stories[0].accessibility_text).toBeNull();
});

/** Stores rows the way an earlier server or a migration import could have left them. */
async function storeRows(
  t: TestConvex,
  coupleId: string,
  authorId: string,
  rows: { caption?: string; captionRevision?: string; note?: string; noteRevision?: string },
) {
  const storyId = newUuid();
  const now = nowIso();
  await t.run(async (ctx) => {
    await ctx.db.insert("stories", {
      id: storyId, couple_id: coupleId, author_user_id: authorId, media_asset_id: newUuid(),
      caption: rows.caption, caption_revision: rows.captionRevision, created_at: now, updated_at: now,
    });
    if (rows.note !== undefined) {
      await ctx.db.insert("couple_notes", {
        couple_id: coupleId, user_id: authorId, text: rows.note, text_revision: rows.noteRevision, created_at: now,
      });
    }
  });
  return storyId;
}

test("a legacy couple never stores a caption or note that looks sealed", async () => {
  const t = newTest();
  const couple = await createCouple(t);
  const { first: author, coupleId } = couple;
  const fake = `p1.s.${newUuid()}.x`;
  const post = async (caption: string) => {
    const storyId = newUuid();
    const up = await uploadAsset(t, author, { ...photo(coupleId, "story", "story_photo"), parentId: storyId });
    return author.as.mutation(api.stories.post_story, {
      ...op(), p_story_id: storyId, p_media_asset_id: up.assetId, p_caption: caption,
    });
  };
  await expect(post(fake)).rejects.toThrow(/42501/);
  await expect(post("  " + fake)).rejects.toThrow(/42501/);
  await expect(author.as.mutation(api.stories.set_note, { ...op(), p_text: fake })).rejects.toThrow(/42501/);
  await expect(author.as.mutation(api.stories.set_note, { ...op(), p_text: " " + fake })).rejects.toThrow(/42501/);
  expect(await t.run((ctx) => Promise.all([ctx.db.query("stories").collect(), ctx.db.query("couple_notes").collect()])))
    .toEqual([[], []]);

  expect(await post("  hello  ")).toMatchObject({ caption: "hello" });
  expect(await author.as.mutation(api.stories.set_note, { ...op(), p_text: "  hi  " })).toMatchObject({ text: "hi" });
});

test("a legacy reader never gets stored text that looks sealed", async () => {
  const t = newTest();
  const { first, second, coupleId } = await createCouple(t);
  const sealedLooking = `p1.s.${newUuid()}.canary`;
  const storyId = await storeRows(t, coupleId, first.userId, { caption: sealedLooking, note: sealedLooking });
  const page = await second.as.query(api.stories.get_stories, {});
  expect(page.stories).toEqual([expect.objectContaining({ id: storyId, caption: null })]);
  expect(page.stories[0]).not.toHaveProperty("caption_revision");
  expect(page.notes).toEqual([]);
  expect(JSON.stringify(page)).not.toContain("canary");
});

test("an enrolled reader gets no legacy plaintext and keeps the valid rows", async () => {
  const { t, alice, bob, coupleId } = await encryptedPair();
  const marker = `legacy-canary-${newUuid()}`;
  const revision = newUuid();
  // A plaintext caption, a plaintext caption claiming a revision, and a sealed one.
  const plain = await storeRows(t, coupleId, alice.userId, { caption: marker, note: marker });
  const claimed = await storeRows(t, coupleId, alice.userId, { caption: marker, captionRevision: revision });
  const sealedId = newUuid();
  const sealed = await alice.seal("story_caption", sealedId, revision, "fine");
  const now = nowIso();
  await t.run((ctx) => ctx.db.insert("stories", {
    id: sealedId, couple_id: coupleId, author_user_id: alice.userId, media_asset_id: newUuid(),
    caption: sealed, caption_revision: revision, created_at: now, updated_at: now,
  }));
  // Bob's note claims a revision but holds plaintext.
  await t.run((ctx) => ctx.db.insert("couple_notes", {
    couple_id: coupleId, user_id: bob.userId, text: marker, text_revision: revision, created_at: now,
  }));

  for (const reader of [alice, bob]) {
    const page = await reader.as.query(api.stories.get_stories, {});
    const byId = Object.fromEntries(page.stories.map((story) => [story.id, story]));
    expect(byId[plain]).toMatchObject({ caption: null });
    expect(byId[plain]).not.toHaveProperty("caption_revision");
    expect(byId[claimed]).toMatchObject({ caption: null });
    expect(byId[claimed]).not.toHaveProperty("caption_revision");
    expect(byId[sealedId]).toMatchObject({ caption: sealed, caption_revision: revision });
    expect(page.notes).toHaveLength(2);
    for (const note of page.notes) {
      expect(note.text).toBeNull();
      expect(note).not.toHaveProperty("text_revision");
    }
    expect(JSON.stringify(page)).not.toContain(marker);
  }
});
