import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api, internal } from "./_generated/api";
import { enrollPair, unsealed } from "./encryption.testHelpers";
import { newUuid } from "./lib/ids";
import { cleanupCoupleContent, purgeCoupleContent } from "./lib/relationshipCleanup";
import { failure, op, photo, sealedReservation, setMediaEnv, uploadAsset, video } from "./media.testing";
import { addDevice, createCouple, createSignedInUser, endSubscriptions, newTest, transactionClock, type TestConvex, type TestUser } from "./test.setup";

const NOW = "2026-10-10T12:00:00.000Z";

beforeEach(() => {
  setMediaEnv();
  vi.useFakeTimers();
  vi.setSystemTime(new Date(NOW));
});
afterEach(() => {
  vi.useRealTimers();
});

/** A couple whose members seal like the app: captions, notes and photos are refused otherwise. */
async function newCouple(t: TestConvex, options?: Parameters<typeof createCouple>[1]) {
  const couple = await createCouple(t, options);
  const pair = await enrollPair(t, couple);
  return { ...couple, first: pair.alice, second: pair.bob };
}
type Couple = Awaited<ReturnType<typeof newCouple>>;
type Member = Couple["first"];

const sealedOnce = new Map<string, Promise<string>>();
/** The same envelope for the same write, so a retry sends what the first call did. */
function sealOnce(user: Member, kind: string, object: string, operation: ReturnType<typeof op>, text: string) {
  const key = [user.userId, kind, object, operation.p_client_operation_id, text].join("|");
  if (!sealedOnce.has(key)) sealedOnce.set(key, user.seal(kind, object, operation.p_client_operation_id, text));
  return sealedOnce.get(key)!;
}

/** A story as a partner reads it, with the caption and description unsealed and the caption's revision left out. */
function shown<T extends { caption: string | null; caption_revision?: string; accessibility_text: string | null }>(row: T) {
  const { caption_revision: _revision, ...rest } = row;
  return {
    ...rest,
    caption: rest.caption === null ? null : unsealed(rest.caption),
    accessibility_text: rest.accessibility_text === null ? null : unsealed(rest.accessibility_text),
  };
}

const tick = (seconds = 60) => vi.setSystemTime(new Date(Date.now() + seconds * 1000));

/** Uploads a story photo reserved for `storyId`, the way the app does before it posts. */
const storyPhoto = (t: TestConvex, user: TestUser, coupleId: string, storyId: string, accessibilityText?: string) =>
  uploadAsset(t, user, { ...photo(coupleId, "story", "story_photo"), parentId: storyId, accessibilityText });

async function post(
  t: TestConvex,
  couple: Couple,
  overrides: {
    user?: Member; storyId?: string; caption?: string | null; operation?: ReturnType<typeof op>; description?: string;
  } = {},
) {
  const user = overrides.user ?? couple.first;
  const storyId = overrides.storyId ?? newUuid();
  const up = await storyPhoto(t, user, couple.coupleId, storyId, overrides.description);
  /** Posts with the caption sealed for this story and operation. Pass a fresh `operation` for a new write. */
  const run = async (assetId = up.assetId, caption = overrides.caption, operation = overrides.operation ?? op()) =>
    user.as.mutation(api.stories.post_story, {
      p_story_id: storyId,
      p_media_asset_id: assetId,
      ...(caption === undefined ? {} : {
        p_caption: caption === null ? null : await sealOnce(user, "story_caption", storyId, operation, caption),
      }),
      ...operation,
    });
  return { storyId, up, run };
}

type StoryPage = Awaited<ReturnType<typeof readStoryPage>>;
const readStoryPage = (user: TestUser, after?: { updated_at: string; id: string }) =>
  user.as.query(api.stories.get_stories, after ? { p_updated_after: after.updated_at, p_cursor_story_id: after.id } : {});

/** Every page from `after` on, as the app reads them: it asks again from the last story while a page has any. */
async function storyPages(user: TestUser, after?: { updated_at: string; id: string }) {
  const pages: StoryPage[] = [];
  for (;;) {
    const page = await readStoryPage(user, after);
    pages.push(page);
    const last = page.stories.at(-1);
    if (!last) return pages;
    after = last;
  }
}

/** What a phone that followed `get_stories` from the start shows: the stories not deleted, newest first. */
async function getStories(user: TestUser) {
  const pages = await storyPages(user);
  const held = new Map<string, StoryPage["stories"][number]>();
  for (const story of pages.flatMap((page) => page.stories)) held.set(story.id, story);
  const last = pages.at(-1)!;
  return {
    couple_id: last.couple_id,
    notes: last.notes,
    stories: [...held.values()]
      .filter((story) => story.deleted_at === null)
      .sort((a, b) => (a.created_at < b.created_at ? 1 : -1)),
  };
}
const markSeen = (user: TestUser, id: string) => user.as.mutation(api.stories.mark_story_seen, { p_story_id: id });
const remove = (user: TestUser, id: string) => user.as.mutation(api.stories.delete_story, { p_story_id: id, ...op() });
const outbox = (t: TestConvex) => t.run((ctx) => ctx.db.query("notification_outbox").collect());
const storyRows = (t: TestConvex) => t.run((ctx) => ctx.db.query("stories").collect());
const assetRow = (t: TestConvex, id: string) =>
  t.run((ctx) => ctx.db.query("media_assets").withIndex("by_uuid", (q) => q.eq("id", id)).unique());

describe("post_story and get_stories", () => {
  test("round trip: both partners see the story, newest first", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const older = await post(t, couple, { caption: "Thinking of you" });
    const olderRow = await older.run();
    const timestamp = await transactionClock(t);
    expect(shown(olderRow!)).toEqual({
      id: older.storyId,
      author_user_id: couple.first.userId,
      media_asset_id: older.up.assetId,
      caption: "Thinking of you",
      encrypted_media: expect.objectContaining({ id: older.up.assetId }),
      media_type: "image",
      mime_type: "application/octet-stream",
      width: null,
      height: null,
      duration_ms: null,
      accessibility_text: null,
      created_at: timestamp(NOW),
      updated_at: timestamp(NOW),
      seen_at: null,
      deleted_at: null,
    });
    expect(olderRow!.caption_revision).toMatch(/^[0-9a-f-]{36}$/);

    tick();
    const newer = await post(t, couple, { user: couple.second });
    const newerRow = await newer.run();
    expect(newerRow?.caption).toBeNull();

    for (const user of [couple.first, couple.second]) {
      const seen = await getStories(user);
      expect(seen.couple_id).toBe(couple.coupleId);
      expect(seen.stories.map((story) => story.id)).toEqual([newer.storyId, older.storyId]);
    }
  });

  test("accepts uppercase ids and stores them lowercase", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const story = await post(t, couple);
    const row = await couple.first.as.mutation(api.stories.post_story, {
      p_story_id: story.storyId.toUpperCase(),
      p_media_asset_id: story.up.assetId.toUpperCase(),
      ...op(),
    });
    expect(row?.id).toBe(story.storyId);
  });

  test("keeps the caption as it was sealed, treats null as none, and refuses a caption not sealed for this story", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    expect(shown((await (await post(t, couple, { caption: "  hi  " })).run())!).caption).toBe("  hi  ");
    expect((await (await post(t, couple, { caption: null })).run())?.caption).toBeNull();
    const edge = "😀".repeat(200);
    expect(shown((await (await post(t, couple, { caption: edge })).run())!).caption).toBe(edge);
    expect(await storyRows(t)).toHaveLength(3);

    const storyId = newUuid();
    const up = await storyPhoto(t, couple.first, couple.coupleId, storyId);
    const operation = op();
    const attempt = (caption: string) => failure(couple.first.as.mutation(api.stories.post_story, {
      p_story_id: storyId, p_media_asset_id: up.assetId, p_caption: caption, ...operation,
    }));
    // Plain text, a caption sealed for another story, another operation, or as another kind.
    expect((await attempt("hello")).code).toBe("42501");
    expect((await attempt(await couple.first.seal("story_caption", newUuid(), operation.p_client_operation_id, "x"))).code).toBe("42501");
    expect((await attempt(await couple.first.seal("story_caption", storyId, newUuid(), "x"))).code).toBe("42501");
    expect((await attempt(await couple.first.seal("note", storyId, operation.p_client_operation_id, "x"))).code).toBe("42501");
    expect(await storyRows(t)).toHaveLength(3);
  });

  test("a replay of the same operation returns the same row, also after the partner saw it", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const operation = op();
    const story = await post(t, couple, { caption: "Hello", operation });
    const first = await story.run();
    const timestamp = await transactionClock(t);
    await markSeen(couple.second, story.storyId);
    tick();
    const again = await story.run(story.up.assetId, "Hello", operation);
    expect(again).toEqual({ ...first, seen_at: timestamp(NOW), updated_at: timestamp(NOW) });
    expect(shown(again!).caption).toBe("Hello");
    expect(await storyRows(t)).toHaveLength(1);
  });

  test("a new operation for a story the author already posted returns it and queues no second push", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    await addDevice(t, couple.second.userId);
    const story = await post(t, couple);
    const first = await story.run();
    const again = await story.run();
    expect(again).toEqual(first);
    expect(await storyRows(t)).toHaveLength(1);
    expect(await outbox(t)).toHaveLength(1);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("refuses a story id that already belongs to another couple or another author", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const other = await newCouple(t);
    const story = await post(t, couple);
    await story.run();

    const intruder = await post(t, other, { storyId: story.storyId });
    expect((await failure(intruder.run())).code).toBe("42501");

    const partner = await post(t, couple, { user: couple.second, storyId: story.storyId });
    expect((await failure(partner.run())).code).toBe("42501");
    expect((await storyRows(t))[0].author_user_id).toBe(couple.first.userId);
  });

  test("refuses media that does not fit the contract", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const storyId = newUuid();
    const own = await storyPhoto(t, couple.first, couple.coupleId, storyId);
    const send = (user: TestUser, assetId: string, id = storyId) =>
      failure(user.as.mutation(api.stories.post_story, { p_story_id: id, p_media_asset_id: assetId, ...op() }));

    // The partner owns the story photo, not the caller.
    expect((await send(couple.second, own.assetId)).code).toBe("42501");
    // An asset that does not exist.
    expect((await send(couple.first, newUuid())).code).toBe("42501");
    // A photo reserved for another story id.
    expect((await send(couple.first, own.assetId, newUuid())).code).toBe("23514");
    // A memory photo has the wrong purpose.
    const memoryPhoto = await uploadAsset(t, couple.first, { ...photo(couple.coupleId), parentId: storyId });
    expect((await send(couple.first, memoryPhoto.assetId)).code).toBe("23514");
    // A photo from another couple.
    const other = await newCouple(t);
    const foreign = await storyPhoto(t, other.first, other.coupleId, storyId);
    expect((await send(couple.first, foreign.assetId)).code).toBe("42501");
    // A pending upload.
    const [pending] = await couple.first.as.mutation(api.media.create_pending_media_upload, await sealedReservation(
      couple.first, couple.coupleId,
      { p_reserved_parent_kind: "story", p_reserved_parent_id: storyId, p_upload_purpose: "story_photo" },
    ));
    expect((await send(couple.first, pending.media_asset_id)).code).toBe("23514");
    expect(await storyRows(t)).toHaveLength(0);
  });

  test("posts a video, and the partner reads its kind and only that, since the file is sealed", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const storyId = newUuid();
    const up = await uploadAsset(t, couple.first, { ...video(couple.coupleId, "story", "story_photo"), parentId: storyId });
    const posted = await couple.first.as.mutation(api.stories.post_story, {
      p_story_id: storyId, p_media_asset_id: up.assetId, ...op(),
    });
    const [seen] = (await getStories(couple.second)).stories;
    expect(seen).toMatchObject({
      id: posted!.id,
      media_type: "video",
      mime_type: "application/octet-stream",
      width: null,
      height: null,
      duration_ms: null,
      encrypted_media: expect.objectContaining({ id: up.assetId }),
    });
    expect(await storyRows(t)).toHaveLength(1);
  });

  test("refuses a user without a couple and a couple without a subscription", async () => {
    const t = newTest();
    const single = await createSignedInUser(t);
    expect((await failure(getStories(single))).code).toBe("42501");

    const lapsed = await newCouple(t, { entitled: false });
    expect((await failure(getStories(lapsed.first))).code).toBe("42501");
  });

  test("a non-member cannot post or read", async () => {
    const t = newTest();
    const stranger = await createSignedInUser(t);
    expect((await failure(stranger.as.mutation(api.stories.post_story, {
      p_story_id: newUuid(),
      p_media_asset_id: newUuid(),
      ...op(),
    }))).code).toBe("42501");
    expect((await failure(markSeen(stranger, newUuid()))).code).toBe("42501");
  });

  test("the rate limit refuses the 31st post in an hour", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const attempts = [];
    for (let i = 0; i < 31; i += 1) attempts.push(await post(t, couple));
    for (const attempt of attempts.slice(0, 30)) await attempt.run();
    expect((await failure(attempts[30].run())).code).toBe("53300");
    expect(await storyRows(t)).toHaveLength(30);
  });
});

describe("story photo access", () => {
  test("the partner can sign the photo, and a non-member and a deleted story cannot", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const stranger = await createSignedInUser(t);
    const story = await post(t, couple);
    await story.run();
    const sign = (user: TestUser) =>
      user.as.mutation(api.media.get_media_signed_url, { p_media_asset_id: story.up.assetId });

    for (const user of [couple.first, couple.second]) {
      const [row] = await sign(user);
      expect(row).toMatchObject({ media_asset_id: story.up.assetId, bucket: "couple-media" });
      expect(row.signed_url).toContain("/media?asset=");
    }
    expect((await failure(sign(stranger))).code).toBe("42501");

    await remove(couple.first, story.storyId);
    expect((await failure(sign(couple.second))).code).toBe("42501");
  });

  test("the photo cannot be read before a story points at it", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const up = await storyPhoto(t, couple.first, couple.coupleId, newUuid());
    const error = await failure(
      couple.second.as.mutation(api.media.get_media_signed_url, { p_media_asset_id: up.assetId }),
    );
    expect(error.code).toBe("42501");
  });
});

describe("delete_story", () => {
  test("only the author deletes, the story leaves the list, and its photo is queued for deletion", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const story = await post(t, couple);
    await story.run();

    expect((await failure(remove(couple.second, story.storyId))).code).toBe("42501");
    expect((await getStories(couple.second)).stories).toHaveLength(1);
    expect((await assetRow(t, story.up.assetId))?.storage_delete_status).toBe("none");

    expect(await remove(couple.first, story.storyId)).toBeNull();
    expect((await getStories(couple.first)).stories).toEqual([]);
    expect((await getStories(couple.second)).stories).toEqual([]);
    const asset = await assetRow(t, story.up.assetId);
    expect(asset?.storage_delete_status).toBe("pending");
    const timestamp = await transactionClock(t);
    expect(asset?.deleted_at).toBe(timestamp(NOW));
    expect((await storyRows(t))[0].deleted_at).toBe(timestamp(NOW));
  });

  test("the author deletes it after the subscription ended, and a retry from before that is the same delete", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const [early, late] = [await post(t, couple), await post(t, couple)];
    await early.run();
    await late.run();
    const retried = { p_story_id: early.storyId, ...op() };
    await couple.first.as.mutation(api.stories.delete_story, retried);
    await endSubscriptions(t);

    expect(await couple.first.as.mutation(api.stories.delete_story, retried)).toBeNull();
    expect((await failure(remove(couple.second, late.storyId))).message).toBe("only the author can delete a story");
    expect(await remove(couple.first, late.storyId)).toBeNull();
    expect((await storyRows(t)).every((story) => story.deleted_at !== undefined)).toBe(true);
    expect((await assetRow(t, late.up.assetId))?.storage_delete_status).toBe("pending");
  });

  test("a missing or already deleted story is fine", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    expect(await remove(couple.first, newUuid())).toBeNull();
    const story = await post(t, couple);
    await story.run();
    await remove(couple.first, story.storyId);
    expect(await remove(couple.first, story.storyId)).toBeNull();
    expect(await remove(couple.second, story.storyId)).toBeNull();
  });

  test("a retry of the post after the delete does not bring the story back", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const story = await post(t, couple);
    await story.run();
    await remove(couple.first, story.storyId);
    expect(await story.run()).toBeNull();
    expect((await getStories(couple.first)).stories).toEqual([]);
  });
});

describe("get_stories pages", () => {
  test("after the phone's cursor it sends only stories that changed: seen, described or deleted", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const kept = await post(t, couple);
    await kept.run();
    const gone = await post(t, couple);
    await gone.run();
    const [first] = await storyPages(couple.second);
    const cursor = first.stories.at(-1)!;
    expect((await readStoryPage(couple.second, cursor)).stories).toEqual([]);

    tick();
    await markSeen(couple.second, kept.storyId);
    expect((await readStoryPage(couple.second, cursor)).stories.map((story) => story.id)).toEqual([kept.storyId]);
    tick();
    const described = op();
    await couple.first.as.mutation(api.media.update_accessibility_text, {
      ...described, p_target: { kind: "story", story_id: kept.storyId },
      p_text: await couple.first.seal("media_description", kept.storyId, described.p_client_operation_id, "A dog on a beach", "g"),
    });
    tick();
    await remove(couple.first, gone.storyId);
    const changes = (await storyPages(couple.second, cursor)).flatMap((page) => page.stories);
    expect(changes.map((story) => [story.id, shown(story).accessibility_text, story.deleted_at !== null])).toEqual([
      [kept.storyId, "A dog on a beach", false],
      [gone.storyId, null, true],
    ]);
    expect((await getStories(couple.second)).stories.map((story) => story.id)).toEqual([kept.storyId]);
  });

  // A report ends the relationship, so no phone reads this couple's stories afterwards. The test
  // checks the cursor `get_stories` pages by, which must move whenever what it returns changes.
  test("hiding and restoring a story's photo moves the story's cursor", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const story = await post(t, couple);
    await story.run();
    const updatedAt = async () => (await storyRows(t)).find((row) => row.id === story.storyId)!.updated_at;
    const posted = await updatedAt();

    const reportId = await couple.second.as.mutation(api.reports.submit_leave_and_report, {
      p_reason: "privacy", p_note: null, p_target_kind: "media_asset", p_target_id: story.up.assetId,
      p_target_aux_id: null, p_block_reported_user: false, ...op(),
    });
    const moderate = (action: string) => t.mutation(internal.moderation.apply_report_moderation_action, {
      p_report_id: reportId, p_action_kind: action, p_operator_identifier: "ops@paeonia.no",
    });
    tick();
    await moderate("hide");
    const hidden = await updatedAt();
    expect(hidden > posted).toBe(true);
    tick();
    await moderate("restore");
    expect((await updatedAt()) > hidden).toBe(true);
  });

  test("a couple with thousands of stories reads them in bounded pages", async () => {
    const t = newTest({ enforceLimits: true });
    const couple = await newCouple(t);
    const count = 4_200;
    await t.run(async (ctx) => {
      for (let i = 0; i < count; i += 1) {
        // Groups of stories share a millisecond, so the cursor's tie break on the id is used.
        const at = new Date(Date.parse(NOW) - Math.floor(i / 5)).toISOString();
        await ctx.db.insert("stories", {
          id: newUuid(), couple_id: couple.coupleId, author_user_id: couple.first.userId,
          media_asset_id: newUuid(), created_at: at, updated_at: at,
        });
      }
    });
    const pages = await storyPages(couple.first);
    expect(Math.max(...pages.map((page) => page.stories.length))).toBeLessThanOrEqual(100);
    expect(new Set(pages.flatMap((page) => page.stories.map((story) => story.id))).size).toBe(count);
  }, 60_000);
});

describe("mark_story_seen", () => {
  test("the partner's first view is kept, and the author's own view changes nothing", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const story = await post(t, couple);
    await story.run();

    expect(await markSeen(couple.first, story.storyId)).toBeNull();
    expect((await getStories(couple.first)).stories[0].seen_at).toBeNull();

    expect(await markSeen(couple.second, story.storyId)).toBeNull();
    const timestamp = await transactionClock(t);
    expect((await getStories(couple.first)).stories[0].seen_at).toBe(timestamp(NOW));

    tick(3600);
    await markSeen(couple.second, story.storyId.toUpperCase());
    expect((await getStories(couple.first)).stories[0].seen_at).toBe(timestamp(NOW));
  });

  test("a missing or deleted story is a no-op, and another couple's story is refused", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const other = await newCouple(t);
    expect(await markSeen(couple.second, newUuid())).toBeNull();

    const story = await post(t, couple);
    await story.run();
    expect((await failure(markSeen(other.second, story.storyId))).code).toBe("42501");
    await remove(couple.first, story.storyId);
    expect(await markSeen(couple.second, story.storyId)).toBeNull();
    expect((await storyRows(t))[0].seen_at).toBeUndefined();
  });
});

describe("story_posted push", () => {
  test("queues one alert per partner device and never carries the caption", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    await addDevice(t, couple.second.userId, { locale: "en", token: "a" });
    await addDevice(t, couple.second.userId, { locale: "nb-NO", token: "b" });
    await addDevice(t, couple.first.userId, { locale: "en", token: "c" });
    const story = await post(t, couple, { caption: "Secret caption" });
    await story.run();

    const rows = await outbox(t);
    expect(rows).toHaveLength(2);
    expect(new Set(rows.map((row) => row.recipient_user_id))).toEqual(new Set([couple.second.userId]));
    const timestamp = await transactionClock(t);
    expect(rows[0].payload).toEqual({
      type: "story_posted",
      expires_at: timestamp("2026-10-11T12:00:00.000Z"),
      couple_id: couple.coupleId,
      story_id: story.storyId,
      actor_user_id: couple.first.userId,
      route: "us",
      deeplink: `paeonia://stories/story?storyId=${story.storyId}`,
    });
    expect(JSON.stringify(rows)).not.toContain("Secret caption");
    expect(rows[0].apns_collapse_id).toBe(`story:${couple.coupleId}`);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("follows the memories preference", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    await addDevice(t, couple.second.userId);
    await t.run(async (ctx) => {
      const preference = await ctx.db.query("notification_preferences").withIndex("by_user_id", (q) => q.eq("user_id", couple.second.userId)).unique();
      await ctx.db.patch(preference!._id, { memories_enabled: false });
    });
    await (await post(t, couple)).run();
    expect(await outbox(t)).toHaveLength(0);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });
});

describe("cleanup", () => {
  test("cleanup soft-deletes the couple's stories and purge removes them, sparing other couples", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const other = await newCouple(t);
    await (await post(t, couple)).run();
    await (await post(t, couple, { user: couple.second })).run();
    const spared = await post(t, other);
    await spared.run();

    const row = await t.run(async (ctx) => (await ctx.db.query("couples").collect()).find((c) => c.id === couple.coupleId)!);
    await t.run((ctx) => cleanupCoupleContent(ctx, row, NOW));
    const afterCleanup = await storyRows(t);
    expect(afterCleanup.filter((story) => story.couple_id === couple.coupleId).map((story) => story.deleted_at)).toEqual([NOW, NOW]);
    expect(afterCleanup.find((story) => story.couple_id === other.coupleId)?.deleted_at).toBeUndefined();

    await t.run((ctx) => purgeCoupleContent(ctx, row));
    expect((await storyRows(t)).map((story) => story.id)).toEqual([spared.storyId]);
  });
});

describe("set_note", () => {
  const setNote = async (user: Member, text: string | null, operation = op()) => {
    const row = await user.as.mutation(api.stories.set_note, {
      p_text: text === null ? null : await sealOnce(user, "note", user.userId, operation, text), ...operation,
    });
    return row && { ...row, text: row.text === null ? null : unsealed(row.text), text_revision: undefined };
  };
  /** The notes a phone reads, unsealed. */
  const notesSeenBy = async (user: Member) =>
    (await getStories(user)).notes.map((note) => ({ ...note, text: note.text === null ? null : unsealed(note.text), text_revision: undefined }));

  test("both partners see each note, and a new note replaces the old one", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const timestamp = await transactionClock(t);
    expect(await setNote(couple.first, "miss you")).toEqual({ user_id: couple.first.userId, text: "miss you", created_at: timestamp(NOW), text_revision: undefined });
    tick();
    const later = new Date(Date.now()).toISOString();
    await setNote(couple.first, "coffee later?");
    await setNote(couple.second, "on my way");

    const notes = await notesSeenBy(couple.second);
    expect(notes).toHaveLength(2);
    expect(notes).toContainEqual({ user_id: couple.first.userId, text: "coffee later?", created_at: later, text_revision: undefined });
    expect(notes).toContainEqual({ user_id: couple.second.userId, text: "on my way", created_at: later, text_revision: undefined });
  });

  test("null removes the note", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    await setNote(couple.first, "hi");
    expect(await setNote(couple.first, null)).toBeNull();
    expect((await getStories(couple.first)).notes).toEqual([]);
  });

  test("refuses a note that is not sealed as this user's note for this write", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const operation = op();
    const attempt = (text: string) => failure(couple.first.as.mutation(api.stories.set_note, { p_text: text, ...operation }));
    expect((await attempt("hi")).code).toBe("42501");
    // Another user's note, another write, or a caption.
    expect((await attempt(await couple.first.seal("note", couple.second.userId, operation.p_client_operation_id, "hi"))).code).toBe("42501");
    expect((await attempt(await couple.first.seal("note", couple.first.userId, newUuid(), "hi"))).code).toBe("42501");
    expect((await attempt(await couple.first.seal("story_caption", couple.first.userId, operation.p_client_operation_id, "hi"))).code).toBe("42501");
    expect(await t.run((ctx) => ctx.db.query("couple_notes").collect())).toEqual([]);
  });

  test("a late retry does not bring back an older note", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const first = op();
    const second = op();
    await setNote(couple.first, "newer", second);
    expect(await setNote(couple.first, "older", first)).toEqual(expect.objectContaining({ text: "newer" }));
  });

  test("needs an entitled couple", async () => {
    const t = newTest();
    const single = await createSignedInUser(t, { name: "Solo" });
    expect((await failure(single.as.mutation(api.stories.set_note, { p_text: "hi", ...op() }))).code).toBe("42501");
  });

  test("cleanup and purge delete the couple's notes", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const other = await newCouple(t);
    await setNote(couple.first, "hi");
    await setNote(other.first, "stays");
    const row = await t.run(async (ctx) => (await ctx.db.query("couples").collect()).find((c) => c.id === couple.coupleId)!);
    await t.run((ctx) => cleanupCoupleContent(ctx, row, NOW));
    const notes = await t.run((ctx) => ctx.db.query("couple_notes").collect());
    expect(notes.map((note) => unsealed(note.text!))).toEqual(["stays"]);
  });
});

describe("delete_expired_notes", () => {
  const setNote = async (user: Member, text: string) => {
    const operation = op();
    return user.as.mutation(api.stories.set_note, { p_text: await sealOnce(user, "note", user.userId, operation, text), ...operation });
  };
  const noteTexts = async (user: Member) =>
    (await getStories(user)).notes.map((note) => unsealed(note.text!));

  test("deletes notes older than 24 hours and keeps newer notes and every story", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const old = await setNote(couple.first, "old");
    const story = await post(t, couple);
    await story.run();
    tick(23 * 3600);
    await setNote(couple.second, "new");
    vi.setSystemTime(new Date(Date.parse(old!.created_at) + 24 * 3600_000));

    expect(await t.mutation(internal.stories.delete_expired_notes, {})).toEqual({ deleted: 1 });
    expect(await noteTexts(couple.first)).toEqual(["new"]);
    expect((await getStories(couple.first)).stories.map((row) => row.id)).toEqual([story.storyId]);
  });

  test("a note set again restarts its 24 hours", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    await setNote(couple.first, "first");
    tick(20 * 3600);
    await setNote(couple.first, "again");
    tick(5 * 3600);

    expect(await t.mutation(internal.stories.delete_expired_notes, {})).toEqual({ deleted: 0 });
    expect(await noteTexts(couple.first)).toEqual(["again"]);
  });
});

test("story descriptions come from the private asset and outsiders cannot read them", async () => {
  const t = newTest();
  const couple = await newCouple(t);
  const outsider = await createSignedInUser(t);
  const story = await post(t, couple, { caption: "Good morning", description: "Sunlight on two mugs" });
  expect(shown((await story.run())!).accessibility_text).toBe("Sunlight on two mugs");
  const read = await getStories(couple.second);
  expect(shown(read.stories[0])).toMatchObject({ caption: "Good morning", accessibility_text: "Sunlight on two mugs" });
  // A description that was never sealed reads as none.
  await t.run(async (ctx) => {
    const asset = await ctx.db.query("media_assets").withIndex("by_uuid", (q) => q.eq("id", story.up.assetId)).unique();
    await ctx.db.patch(asset!._id, { accessibility_text: "plain words" });
  });
  expect((await getStories(couple.second)).stories[0].accessibility_text).toBeNull();
  expect((await failure(getStories(outsider))).code).toBe("42501");
});
