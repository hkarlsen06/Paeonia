import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api, internal } from "./_generated/api";
import type { Doc } from "./_generated/dataModel";
import type { MutationCtx } from "./_generated/server";
import { newUuid } from "./lib/ids";
import { nowIso } from "./lib/time";
import { op, setMediaEnv } from "./media.testing";
import { restored } from "./restore.testHelpers";
import { createCouple, newTest, type TestConvex, type TestCouple } from "./test.setup";

beforeEach(() => {
  setMediaEnv();
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-10-10T12:00:00.000Z"));
});
afterEach(() => {
  vi.useRealTimers();
});

const HOUR = 3_600_000;
const DAY = 24 * HOUR;
const wait = (ms: number) => vi.setSystemTime(new Date(Date.now() + ms));
type Asset = Doc<"media_assets">;

/** A finalized file of the first partner. Its bytes are its asset id. Past its upload grace unless `fields` say so. */
async function addFile(
  ctx: MutationCtx, couple: TestCouple, kind: Asset["reserved_parent_kind"], parentId: string, fields: Partial<Asset> = {},
): Promise<string> {
  const id = newUuid();
  const personal = kind === "profile_photo";
  await ctx.db.insert("media_assets", {
    id, owner_user_id: couple.first.userId, ...(personal ? {} : { couple_id: couple.coupleId }),
    reserved_parent_kind: kind, reserved_parent_id: parentId, reserved_by_client_operation_id: newUuid(),
    bucket: personal ? "profile-photos" : "couple-media", storage_path: id, media_type: "image",
    upload_purpose: personal ? "profile_photo" : "memory_photo", expected_media_type: "image",
    expected_bucket: personal ? "profile-photos" : "couple-media", mime_type: "application/octet-stream", byte_size: 36,
    upload_status: "finalized", upload_expires_at: nowIso(), upload_finalized_at: nowIso(), moderation_status: "visible",
    storage_delete_status: "none", storage_delete_attempts: 0, storage_id: await ctx.storage.store(new Blob([id])),
    created_at: nowIso(), updated_at: nowIso(), ...fields,
  });
  return id;
}

const visible = () => ({ moderation_status: "visible" as const, created_at: nowIso(), updated_at: nowIso() });

/** A memory with `count` Live Photos, so each has two files. */
async function addMemory(ctx: MutationCtx, couple: TestCouple, count: number) {
  const id = newUuid();
  const files: string[] = [];
  await ctx.db.insert("memories", {
    id, couple_id: couple.coupleId, title: "p1.sealed", memory_date: "2026-09-01", created_by_user_id: couple.first.userId,
    last_edited_by_user_id: couple.first.userId, revision: 1, ...visible(),
  });
  for (let index = 0; index < count; index += 1) {
    const linkId = newUuid();
    const still = await addFile(ctx, couple, "memory_media", linkId);
    const motion = await addFile(ctx, couple, "memory_media", linkId, { media_type: "video" });
    files.push(still, motion);
    await ctx.db.insert("memory_media", {
      id: linkId, memory_id: id, media_asset_id: still, motion_media_asset_id: motion, owner_user_id: couple.first.userId,
      sort_order: index, ...visible(),
    });
  }
  return { id, files };
}

/** A chat where the first partner sent `count` messages with one file each, every other a voice message. */
async function addChat(ctx: MutationCtx, couple: TestCouple, kind: Doc<"conversation_threads">["kind"], count: number) {
  const id = newUuid();
  const files: string[] = [];
  const messages: string[] = [];
  await ctx.db.insert("conversation_threads", {
    id, couple_id: couple.coupleId, kind, created_by_user_id: couple.first.userId, ...visible(),
  });
  for (let index = 0; index < count; index += 1) {
    const messageId = newUuid();
    const file = await addFile(ctx, couple, "thread_message_media", messageId, index % 2 ? { media_type: "voice", upload_purpose: "voice_note" } : {});
    await ctx.db.insert("thread_messages", {
      id: messageId, thread_id: id, couple_id: couple.coupleId, sender_user_id: couple.first.userId, ...visible(),
    });
    await ctx.db.insert("thread_message_media", { message_id: messageId, media_asset_id: file, sort_order: 1 });
    files.push(file);
    messages.push(messageId);
  }
  return { id, files, messages };
}

async function addStory(ctx: MutationCtx, couple: TestCouple) {
  const id = newUuid();
  const file = await addFile(ctx, couple, "story", id);
  await ctx.db.insert("stories", {
    id, couple_id: couple.coupleId, author_user_id: couple.first.userId, media_asset_id: file, created_at: nowIso(), updated_at: nowIso(),
  });
  return { id, file };
}

/** The bytes of every stored file, which name its asset. */
const storedFiles = (t: TestConvex) =>
  t.run(async (ctx) => {
    const files = await ctx.db.system.query("_storage").collect();
    const assets = await ctx.db.query("media_assets").collect();
    return files.map((file) => assets.find((asset) => asset.storage_id === file._id)?.id ?? "unknown").sort();
  });

/** The file jobs of `days` days: each day every cron that deletes files, and all the pages it schedules. */
async function runFileJobs(t: TestConvex, days: number) {
  for (let day = 0; day < days; day += 1) {
    wait(DAY);
    await t.mutation(internal.media.sweep_orphan_storage, {});
    await t.mutation(internal.viewOnce.expire_view_once_messages, {});
    await t.mutation(internal.dataExport.expire_data_exports, {});
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    for (;;) {
      if ((await t.mutation(internal.media.cleanup_media_storage, {})).deleted === 0) break;
    }
  }
}

const requeue = async (t: TestConvex) => {
  await t.mutation(internal.accountDeletion.requeue_after_restore, {});
  await t.finishAllScheduledFunctions(vi.runAllTimers);
};

const openViewOnce = (ctx: MutationCtx, messageId: string, openedAt: string) =>
  ctx.db.query("thread_messages").withIndex("by_uuid", (q) => q.eq("id", messageId)).unique()
    .then((message) => ctx.db.patch(message!._id, { view_once: "opened", view_once_opened_at: openedAt }));

describe("files of content deleted before a backup", () => {
  test("requeue_after_restore deletes the files whose cleanup the restore dropped, and no others", async () => {
    const before = newTest();
    const couple = await createCouple(before);
    const { first, coupleId } = couple;

    const seeded = await before.run(async (ctx) => {
      const memory = await addMemory(ctx, couple, 30);
      const memoryChat = await addChat(ctx, couple, "memory", 20);
      await ctx.db.insert("memory_threads", { memory_id: memory.id, thread_id: memoryChat.id, created_at: nowIso() });
      const story = await addStory(ctx, couple);
      const storyChat = await addChat(ctx, couple, "story", 20);
      await ctx.db.insert("story_threads", { story_id: story.id, thread_id: storyChat.id, created_at: nowIso() });

      const topicId = newUuid();
      const questionId = newUuid();
      await ctx.db.insert("question_collections", {
        id: topicId, kind: "topic", key: "flirt", private: true, status: "active", created_at: nowIso(), updated_at: nowIso(),
      });
      await ctx.db.insert("daily_question_instances", {
        id: newUuid(), couple_id: coupleId, question_id: questionId, question_version_id: newUuid(),
        topic_collection_id: topicId, status: "active", created_at: nowIso(),
      });
      const topicChat = await addChat(ctx, couple, "daily_question", 3);
      await ctx.db.insert("daily_question_threads", { couple_id: coupleId, question_id: questionId, thread_id: topicChat.id, created_at: nowIso() });

      const coupleChat = await addChat(ctx, couple, "couple", 4);
      await openViewOnce(ctx, coupleChat.messages[0], nowIso());
      const keptMemory = await addMemory(ctx, couple, 40);
      const keptStory = await addStory(ctx, couple);
      const letterId = newUuid();
      const letterImage = await addFile(ctx, couple, "letter", letterId);
      await ctx.db.insert("letters", {
        id: letterId, couple_id: coupleId, author_user_id: first.userId, recipient_user_id: couple.second.userId,
        media_asset_id: letterImage, state: "sealed", delivery_kind: "together", waits_since: nowIso(),
        moderation_status: "visible", created_at: nowIso(),
      });
      const avatar = await addFile(ctx, couple, "profile_photo", first.userId);
      const profile = await ctx.db.query("profiles").withIndex("by_user_id", (q) => q.eq("user_id", first.userId)).unique();
      await ctx.db.patch(profile!._id, { profile_photo_asset_id: avatar });
      // Uploaded and not attached yet: its message still waits on the phone.
      const waiting = await addFile(ctx, couple, "thread_message_media", newUuid(), { orphan_check_at: new Date(Date.now() + 7 * DAY).toISOString() });
      return {
        memory, story,
        deleted: [...memory.files, ...memoryChat.files, story.file, ...storyChat.files, ...topicChat.files, coupleChat.files[0]],
        kept: [...coupleChat.files.slice(1), ...keptMemory.files, keptStory.file, letterImage, avatar],
        waiting,
      };
    });
    await first.as.mutation(api.memories.hide_memory, { ...op(), p_memory_id: seeded.memory.id, p_expected_revision: 1 });
    await first.as.mutation(api.stories.delete_story, { ...op(), p_story_id: seeded.story.id });
    await first.as.mutation(api.topics.set_private_topics_consent, { p_consents: false, p_notice: "2026-11-18" });

    // Without the step, the files whose page was still to come stay for good: of the memory all but
    // its first 20 photos, of each chat all but its first 8 messages.
    const forgotten = await restored(before);
    const t = await restored(forgotten, { enforceLimits: true });
    await runFileJobs(forgotten, 40);
    const left = (await storedFiles(forgotten)).filter((id) => seeded.deleted.includes(id));
    expect(left).toHaveLength(2 * 10 + 12 + 12 + 3 + 1);

    await requeue(t);
    // The message the phone still held arrives, and a second run changes nothing.
    await t.run(async (ctx) => {
      const messageId = (await ctx.db.query("media_assets").withIndex("by_uuid", (q) => q.eq("id", seeded.waiting)).unique())!.reserved_parent_id;
      const chat = await ctx.db.query("conversation_threads").withIndex("by_couple_id_kind", (q) => q.eq("couple_id", coupleId).eq("kind", "couple")).unique();
      await ctx.db.insert("thread_messages", {
        id: messageId, thread_id: chat!.id, couple_id: coupleId, sender_user_id: first.userId, ...visible(),
      });
      await ctx.db.insert("thread_message_media", { message_id: messageId, media_asset_id: seeded.waiting, sort_order: 1 });
    });
    await requeue(t);
    await runFileJobs(t, 10);
    expect(await storedFiles(t)).toEqual([...seeded.kept, seeded.waiting].sort());
  });

  test("a view-once photo opened just before the restore can still be kept until its ten minutes end", async () => {
    const before = newTest();
    const couple = await createCouple(before);
    const chat = await before.run(async (ctx) => {
      const made = await addChat(ctx, couple, "couple", 2);
      for (const message of made.messages) await openViewOnce(ctx, message, nowIso());
      return made;
    });
    wait(5 * 60_000);
    const t = await restored(before);
    await t.mutation(internal.accountDeletion.requeue_after_restore, {});
    await t.finishInProgressScheduledFunctions();
    vi.advanceTimersByTime(60_000);
    await t.finishInProgressScheduledFunctions();
    await t.run(async (ctx) => {
      const message = await ctx.db.query("thread_messages").withIndex("by_uuid", (q) => q.eq("id", chat.messages[0])).unique();
      await ctx.db.patch(message!._id, { view_once: undefined, view_once_opened_at: undefined, saved_by_user_id: couple.second.userId });
    });
    expect(await storedFiles(t)).toEqual([...chat.files].sort());
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    await runFileJobs(t, 2);
    expect(await storedFiles(t)).toEqual([chat.files[0]]);
  });
});

describe("files the backup itself gets out of step with its rows", () => {
  test("a file whose row was already deleted is found, however old it is", async () => {
    const before = newTest();
    const couple = await createCouple(before);
    const kept = await before.run((ctx) => addStory(ctx, couple));
    const gone = await before.run((ctx) => addFile(ctx, couple, "story", newUuid()));
    await runFileJobs(before, 3);
    const t = await restored(before);
    // The file list is read at another moment than the rows, so it can hold a file deleted in between.
    await t.run(async (ctx) => {
      const asset = await ctx.db.query("media_assets").withIndex("by_uuid", (q) => q.eq("id", gone)).unique();
      await ctx.db.patch(asset!._id, { storage_id: undefined, storage_delete_status: "deleted", deleted_at: nowIso() });
    });
    await runFileJobs(t, 2);
    expect(await storedFiles(t)).toEqual([kept.file, "unknown"].sort());
    await requeue(t);
    await runFileJobs(t, 1);
    expect(await storedFiles(t)).toEqual([kept.file]);
  });

  test("a download whose files the backup left out still expires, and its owner can still delete the account", async () => {
    const before = newTest();
    const couple = await createCouple(before);
    for (const user of [couple.first, couple.second]) {
      await before.run(async (ctx) => {
        const exportId = newUuid();
        const bytes = new Blob([exportId]);
        await ctx.db.insert("data_exports", {
          id: exportId, user_id: user.userId, status: "ready", locale: "en", include_files: true, progress: 1, row_count: 1,
          file_count: 0, skipped_file_count: 0, part_count: 1, byte_size: bytes.size, created_at: nowIso(), updated_at: nowIso(),
          expires_at: new Date(Date.now() + 3 * DAY).toISOString(),
        });
        await ctx.db.insert("data_export_parts", {
          id: newUuid(), export_id: exportId, part_number: 1, file_name: "1.zip", asset_ids: [], created_at: nowIso(),
          storage_id: await ctx.storage.store(bytes),
        });
      });
    }
    const t = await restored(before);
    expect(await storedFiles(t)).toEqual([]);
    await t.mutation(internal.accountDeletion.begin_account_deletion, { clerk_user_id: couple.first.subject });
    wait(4 * DAY);
    await t.mutation(internal.dataExport.expire_data_exports, {});
    expect(await t.run((ctx) => ctx.db.query("data_exports").collect())).toMatchObject([{ user_id: couple.second.userId, status: "expired" }]);
    expect(await t.run((ctx) => ctx.db.query("data_export_parts").collect())).toEqual([]);
  });

  test("a download that was being built is given up on, so the hourly job never asks the new pool about the old one's work", async () => {
    const before = newTest();
    const couple = await createCouple(before);
    await couple.first.as.mutation(api.dataExport.request_data_export, { p_include_files: false, p_language: "en" });
    const t = await restored(before);
    const download = () => t.run((ctx) => ctx.db.query("data_exports").first());
    expect((await download())?.build_work_id).toBeDefined();
    await requeue(t);
    expect(await download()).toMatchObject({ status: "preparing" });
    expect((await download())?.build_work_id).toBeUndefined();
    wait(3 * HOUR);
    await t.mutation(internal.dataExport.expire_data_exports, {});
    expect(await download()).toMatchObject({ status: "failed", error_code: "export_timed_out" });
  });
});
