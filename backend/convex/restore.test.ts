import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api, internal } from "./_generated/api";
import type { Doc } from "./_generated/dataModel";
import type { MutationCtx } from "./_generated/server";
import { paired, provision } from "./encryptionTrust.testing";
import { newUuid } from "./lib/ids";
import { nowIso } from "./lib/time";
import { op, setMediaEnv } from "./media.testing";
import { restored } from "./restore.testHelpers";
import { createCouple, newTest, type TestConvex, type TestCouple } from "./test.setup";

beforeEach(() => {
  setMediaEnv();
  vi.stubEnv("INVITE_CODE_PEPPER", "synthetic-restore-only");
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-10-10T12:00:00.000Z"));
});
afterEach(() => {
  vi.useRealTimers();
  vi.unstubAllEnvs();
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

const addReaction = (ctx: MutationCtx, userId: string, coupleId: string, kind: Doc<"reactions">["target_kind"], targetId: string) =>
  ctx.db.insert("reactions", {
    target_kind: kind, target_id: targetId, couple_id: coupleId, user_id: userId, emoji: "p1.sealed",
    created_at: nowIso(), updated_at: nowIso(),
  });

describe("records of content deleted before a backup", () => {
  test("a deleted account loses its records and nobody else does, device keys least of all", async () => {
    const { t: before, alice, bob, coupleId } = await paired();
    const carol = await provision(before);
    const dave = await provision(before);
    const everyone = [alice, bob, carol, dave];
    await before.run(async (ctx) => {
      // More than one page, so the device keys are in a later one.
      for (let index = 0; index < 600; index += 1) await addReaction(ctx, alice.userId, coupleId, "daily_answer", newUuid());
      for (const { userId } of everyone) {
        await addReaction(ctx, userId, coupleId, "daily_answer", newUuid());
        await ctx.db.insert("favorites", {
          couple_id: coupleId, user_id: userId, kind: "daily_answer", target_id: newUuid(), ordinal: 1, created_at: nowIso(),
        });
        await ctx.db.insert("client_operations", {
          id: newUuid(), user_id: userId, client_operation_id: newUuid(), client_id: newUuid(), client_sequence: 1,
          local_created_at: nowIso(), operation_kind: "fixture", idempotency_scope: "fixture", request_hash: "fixture",
          status: "failed_terminal", attempt_count: 1, last_attempt_at: nowIso(), created_at: nowIso(), updated_at: nowIso(),
        });
        await ctx.db.insert("notification_outbox", {
          id: newUuid(), recipient_user_id: userId, target_device_id: newUuid(), push_token_hash: "fixture",
          apns_environment: "sandbox", kind: "date_reminder", payload_version: 1, redaction_level: "generic", payload: {},
          apns_push_type: "alert", scheduled_for: nowIso(), sent_at: nowIso(), created_at: nowIso(),
        });
      }
      for (let index = 0; index < 70; index += 1) {
        await ctx.db.insert("pairing_invites", {
          id: newUuid(), created_by_user_id: alice.userId, status: "expired", expires_at: nowIso(), created_at: nowIso(), updated_at: nowIso(),
        });
      }
    });
    const begin = async (subject: string) => {
      await before.mutation(internal.accountDeletion.begin_account_deletion, { clerk_user_id: subject });
      return before.run(async (ctx) => (await ctx.db.query("account_deletion_jobs").order("desc").first())!);
    };
    const finished = await begin(alice.subject);
    await before.mutation(internal.accountDeletion.mark_account_deletion_completed, { p_job_id: finished.id });
    // Clerk has not deleted this one, and an operator has to look at it.
    const stuck = await begin(dave.subject);
    await before.run((ctx) => ctx.db.patch(stuck._id, { status: "attention_required" }));

    const recordsOf = (backend: TestConvex, userId: string) => backend.run(async (ctx) => ({
      devices: (await ctx.db.query("encryption_devices").withIndex("by_user_id", (q) => q.eq("user_id", userId)).collect()).length,
      accounts: (await ctx.db.query("encryption_accounts").withIndex("by_user_current", (q) => q.eq("user_id", userId)).collect()).length,
      reactions: (await ctx.db.query("reactions").withIndex("by_user_id", (q) => q.eq("user_id", userId)).collect()).length,
      favorites: (await ctx.db.query("favorites").withIndex("by_user_id_created_at", (q) => q.eq("user_id", userId)).collect()).length,
      operations: (await ctx.db.query("client_operations").withIndex("by_user_id_created_at", (q) => q.eq("user_id", userId)).collect())
        .filter((row) => row.operation_kind === "fixture").length,
      invites: (await ctx.db.query("pairing_invites").collect()).filter((row) => row.created_by_user_id === userId && row.status === "expired").length,
      pushes: (await ctx.db.query("notification_outbox").collect())
        .filter((row) => row.recipient_user_id === userId && row.push_token_hash === "fixture").length,
    }));
    const t = await restored(before, { enforceLimits: true });
    const all = { devices: 1, accounts: 1, reactions: 1, favorites: 1, operations: 1, invites: 0, pushes: 1 };
    const none = { devices: 0, accounts: 0, reactions: 0, favorites: 0, operations: 0, invites: 0, pushes: 0 };
    expect((await recordsOf(t, alice.userId)).devices).toBe(1);
    for (let run = 0; run < 2; run += 1) {
      await requeue(t);
      expect(await recordsOf(t, alice.userId)).toEqual(none);
      expect(await recordsOf(t, bob.userId)).toEqual(all);
      expect(await recordsOf(t, carol.userId)).toEqual(all);
      // Everything goes once Clerk has deleted the account. Only the push history goes before that.
      expect(await recordsOf(t, dave.userId)).toEqual({ ...all, pushes: 0 });
    }
    // Asked by mistake about an account that is not deleted, the purge leaves its keys alone.
    for (const user of [bob, carol, dave]) {
      await t.mutation(internal.accountDeletion.purge_deleted_user_rows, { user_id: user.userId, step: 0 });
      expect(await recordsOf(t, user.userId)).toMatchObject({ devices: 1, accounts: 1, reactions: 1, favorites: 1 });
    }
  });

  test("reactions in a deleted chat go, and reactions people can still see stay", async () => {
    const before = newTest();
    const couple = await createCouple(before);
    const { first, second, coupleId } = couple;
    const react = async (ctx: MutationCtx, messages: string[]) => {
      for (const id of messages) for (const user of [first, second]) await addReaction(ctx, user.userId, coupleId, "thread_message", id);
    };
    const seeded = await before.run(async (ctx) => {
      const memory = await addMemory(ctx, couple, 1);
      const chat = await addChat(ctx, couple, "memory", 70);
      await ctx.db.insert("memory_threads", { memory_id: memory.id, thread_id: chat.id, created_at: nowIso() });
      const keptMemory = await addMemory(ctx, couple, 1);
      const keptChat = await addChat(ctx, couple, "memory", 3);
      await ctx.db.insert("memory_threads", { memory_id: keptMemory.id, thread_id: keptChat.id, created_at: nowIso() });
      const coupleChat = await addChat(ctx, couple, "couple", 3);
      for (const messages of [chat.messages, keptChat.messages, coupleChat.messages]) await react(ctx, messages);
      await addReaction(ctx, second.userId, coupleId, "memory", keptMemory.id);
      return { memory, kept: [...keptChat.messages, ...coupleChat.messages].flatMap((id) => [id, id]).concat(keptMemory.id).sort() };
    });
    await first.as.mutation(api.memories.hide_memory, { ...op(), p_memory_id: seeded.memory.id, p_expected_revision: 1 });
    const t = await restored(before, { enforceLimits: true });
    const targets = () => t.run(async (ctx) => (await ctx.db.query("reactions").collect()).map((row) => row.target_id).sort());
    expect(await targets()).toHaveLength(seeded.kept.length + 2 * 62);
    await requeue(t);
    expect(await targets()).toEqual(seeded.kept);
    await requeue(t);
    expect(await targets()).toEqual(seeded.kept);
  });

  test("replaced history keys go, and the ones an account uses or may still accept stay", async () => {
    const { t: before, alice, bob, coupleId } = await paired();
    const grants = { replaced: newUuid(), history: newUuid(), update: newUuid(), waiting: newUuid(), partner: newUuid() };
    await before.run(async (ctx) => {
      const addPages = async (userId: string, grant: string, count: number, expiresAt?: string) => {
        for (let page = 0; page < count; page += 1) {
          await ctx.db.insert("encryption_history_pages", {
            user_id: userId, couple_id: coupleId, request_id: newUuid(), grant_id: grant, page, packet: "sealed", expires_at: expiresAt,
          });
        }
      };
      await addPages(alice.userId, grants.replaced, 90);
      await addPages(alice.userId, grants.history, 45);
      await addPages(alice.userId, grants.update, 2);
      await addPages(alice.userId, grants.waiting, 2, new Date(Date.now() + 365 * DAY).toISOString());
      await addPages(bob.userId, grants.partner, 2);
      const account = (userId: string) => ctx.db.query("encryption_accounts").withIndex("by_user_current", (q) => q.eq("user_id", userId)).unique();
      await ctx.db.patch((await account(alice.userId))!._id, {
        history_id: grants.history, history_update: { couple_id: coupleId, grant_id: grants.update, receipt: "sealed" },
      });
      await ctx.db.patch((await account(bob.userId))!._id, { history_id: grants.partner });
    });
    const t = await restored(before, { enforceLimits: true });
    const pages = (grant: string) =>
      t.run(async (ctx) => (await ctx.db.query("encryption_history_pages").withIndex("by_grant_page", (q) => q.eq("grant_id", grant)).collect()).length);
    for (let run = 0; run < 2; run += 1) {
      await requeue(t);
      expect(await Promise.all(Object.values(grants).map(pages))).toEqual([0, 45, 2, 2, 2]);
    }
  });

  test("a code choice, a typed invitation and a one-off call plan go when their time comes, not before", async () => {
    const before = newTest();
    const { first, coupleId } = await createCouple(before);
    const inviteId = newUuid();
    const soon = new Date(Date.now() + 10 * 60_000).toISOString();
    await before.run(async (ctx) => {
      await ctx.db.insert("partner_check_choices", {
        couple_id: coupleId, scope: "a", id: newUuid(), device_id: newUuid(), archive_id: newUuid(), partner_archive_id: newUuid(),
        sealed: "sealed", expires_at: soon,
      });
      await ctx.db.insert("pairing_invites", {
        id: inviteId, created_by_user_id: first.userId, status: "accepted", expires_at: soon, created_at: nowIso(), updated_at: nowIso(),
      });
      await ctx.db.insert("typed_invite_locators", { invite_id: inviteId, code_hash: "locator", slot: { id: newUuid(), device_id: newUuid() } });
      await ctx.db.insert("pairing_invite_secrets", {
        invite_id: inviteId, code_hash: "secret", created_at: nowIso(),
        private_pair: {
          couple_id: coupleId, inviter_archive_id: newUuid(), joiner_archive_id: newUuid(),
          typed: { id: newUuid(), inviter_device_id: newUuid(), offer: "offer" },
        },
      });
    });
    await before.run(async (ctx) => {
      const plan = {
        couple_id: coupleId, local_time: "14:00", time_zone_id: "UTC", skipped_dates: [], revision: 3,
        created_by_user_id: first.userId, saved_by_user_id: first.userId, created_at: nowIso(), updated_at: nowIso(),
      };
      // The first plan's reminder went out before the backup, which left only its removal.
      await ctx.db.insert("call_plans", { ...plan, id: newUuid(), repeat: "once", date: "2026-10-10", last_occurrence_at: "2026-10-10T14:00:00.000Z" });
      await ctx.db.insert("call_plans", { ...plan, id: newUuid(), repeat: "once", date: "2026-10-12", next_at: "2026-10-12T14:00:00.000Z" });
      await ctx.db.insert("call_plans", { ...plan, id: newUuid(), repeat: "weekly", weekday: 1, next_at: "2026-10-12T14:00:00.000Z" });
    });
    const t = await restored(before, { enforceLimits: true });
    const left = () => t.run(async (ctx) => ({
      choices: (await ctx.db.query("partner_check_choices").collect()).length,
      slots: (await ctx.db.query("typed_invite_locators").collect()).filter((row) => row.slot).length,
      exchanges: (await ctx.db.query("pairing_invite_secrets").collect()).filter((row) => row.private_pair?.typed).length,
      plans: (await ctx.db.query("call_plans").collect()).map((row) => row.date ?? row.repeat).sort(),
    }));
    const pass = async (ms: number) => {
      for (let step = 0; step < 10; step += 1) {
        vi.advanceTimersByTime(ms / 10);
        await t.finishInProgressScheduledFunctions();
      }
    };
    for (let run = 0; run < 2; run += 1) {
      await t.mutation(internal.accountDeletion.requeue_after_restore, {});
      await pass(60_000);
      expect(await left()).toEqual({ choices: 1, slots: 1, exchanges: 1, plans: ["2026-10-10", "2026-10-12", "weekly"] });
    }
    await pass(10 * 60_000);
    expect(await left()).toEqual({ choices: 0, slots: 0, exchanges: 0, plans: ["2026-10-10", "2026-10-12", "weekly"] });
    await pass(5 * HOUR);
    expect((await left()).plans).toEqual(["2026-10-12", "weekly"]);
    await pass(3 * DAY);
    expect((await left()).plans).toEqual(["weekly"]);
    // Both invitation rows stay until retention deletes the invitation, so its code is never given out again.
    expect(await t.run((ctx) => ctx.db.query("typed_invite_locators").collect())).toHaveLength(1);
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
