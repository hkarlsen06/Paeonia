import { internal } from "../_generated/api";
import { v, type Infer } from "convex/values";
import type { Doc } from "../_generated/dataModel";
import { dailyQuestionThreadLink } from "./dailyQuestionRounds";
import type { ReaderCtx, WriterCtx } from "./db";
import { getByUuid, withUpdatedAt } from "./db";
import { fail } from "./errors";
import { gameChatSubjectId } from "./gameChatSubjects";
import { uuidArg } from "./ids";
import { queueOldMediaAssetIfOrphaned, threadMessageMediaIds } from "./mediaOrphans";
import { deleteReactionsOf } from "./reactions";
import { nowIso } from "./time";
import { memoryShowsChat, refreshThreadSummary, storyShowsChat } from "./threadSummary";
import type { GameKind } from "./games";
import { GAME_KINDS, threadKind } from "./validators";

// A chat thread is about a question, memory, story or game kind, or about nothing in particular
// (the couple chat). The kind is the thread's `conversation_threads.kind`. Each kind but the
// couple chat has its own link table from the subject to the thread: `daily_question_threads`,
// `memory_threads` and `story_threads`, with game kinds linked by `game_threads`. A couple has one
// couple chat, so its subject has no id and the thread is found by couple and kind. Everything
// that works for any chat (typing, creating the thread with its first message, pushes) finds the
// thread and checks the subject here, so a new kind is one more case in these functions.

export type ThreadSubjectKind = Infer<typeof threadKind>;

export type ThreadSubject = { kind: "couple" } | { kind: Exclude<ThreadSubjectKind, "couple">; id: string };

/**
 * A chat named the way a thread row names its subject (`threads:get_conversation_threads`), so the
 * app reads both alike. A game chat is named by its game, and the couple chat by its kind alone.
 */
export type ChatPlace =
  | { kind: "couple" }
  | { kind: "game"; game_kind: GameKind }
  | { kind: "daily_question"; daily_question_id: string }
  | { kind: "memory"; memory_id: string }
  | { kind: "story"; story_id: string };

/** The arguments of a function that names a chat by its subject. The couple chat sends no id. */
export const threadSubjectArgs = { p_subject_kind: threadKind, p_subject_id: v.optional(v.union(v.null(), v.string())) };

export function threadSubjectOf(args: { p_subject_kind: ThreadSubjectKind; p_subject_id?: string | null }): ThreadSubject {
  if (args.p_subject_kind === "couple") return { kind: "couple" };
  if (args.p_subject_id == null) return fail("22023", "chat subject id is required");
  return { kind: args.p_subject_kind, id: uuidArg(args.p_subject_id) };
}

/** The couple's own chat, or null before anyone has written in it. */
export async function coupleChatThread(ctx: ReaderCtx, coupleId: string): Promise<Doc<"conversation_threads"> | null> {
  return await ctx.db
    .query("conversation_threads")
    .withIndex("by_couple_id_kind", (q) => q.eq("couple_id", coupleId).eq("kind", "couple"))
    .unique();
}

/**
 * The thread of the couple's chat about the subject, or null before anyone has written.
 * A thread that belongs to another couple is never returned.
 */
export async function threadIdOfSubject(
  ctx: ReaderCtx,
  coupleId: string,
  subject: ThreadSubject,
): Promise<string | null> {
  switch (subject.kind) {
    case "couple":
      return (await coupleChatThread(ctx, coupleId))?.id ?? null;
    case "game": {
      const link = await ctx.db.query("game_threads").withIndex("by_subject_id", q => q.eq("subject_id", subject.id)).unique();
      return await threadIdInCouple(ctx, coupleId, link?.thread_id);
    }
    case "daily_question":
      return (await dailyQuestionThreadLink(ctx, coupleId, subject.id))?.thread_id ?? null;
    case "memory": {
      const link = await ctx.db
        .query("memory_threads")
        .withIndex("by_memory_id", (q) => q.eq("memory_id", subject.id))
        .unique();
      return await threadIdInCouple(ctx, coupleId, link?.thread_id);
    }
    case "story": {
      const link = await ctx.db
        .query("story_threads")
        .withIndex("by_story_id", (q) => q.eq("story_id", subject.id))
        .unique();
      return await threadIdInCouple(ctx, coupleId, link?.thread_id);
    }
  }
}

async function threadIdInCouple(ctx: ReaderCtx, coupleId: string, threadId: string | undefined) {
  const thread = await getByUuid(ctx, "conversation_threads", threadId);
  return thread && thread.couple_id === coupleId ? thread.id : null;
}

/** What the thread is about, or null when its link row is gone. */
export async function subjectOfThread(
  ctx: ReaderCtx,
  thread: Pick<Doc<"conversation_threads">, "id" | "kind">,
): Promise<ThreadSubject | null> {
  switch (thread.kind) {
    case "couple":
      return { kind: "couple" };
    case "game": {
      const link = await ctx.db.query("game_threads").withIndex("by_thread_id", q => q.eq("thread_id", thread.id)).unique();
      return link ? { kind: "game", id: link.subject_id } : null;
    }
    case "daily_question": {
      const link = await ctx.db
        .query("daily_question_threads")
        .withIndex("by_thread_id", (q) => q.eq("thread_id", thread.id))
        .unique();
      return link ? { kind: "daily_question", id: link.question_id } : null;
    }
    case "memory": {
      const link = await ctx.db
        .query("memory_threads")
        .withIndex("by_thread_id", (q) => q.eq("thread_id", thread.id))
        .unique();
      return link ? { kind: "memory", id: link.memory_id } : null;
    }
    case "story": {
      const link = await ctx.db
        .query("story_threads")
        .withIndex("by_thread_id", (q) => q.eq("thread_id", thread.id))
        .unique();
      return link ? { kind: "story", id: link.story_id } : null;
    }
  }
}

/**
 * Whether the subject exists for this couple and can have a chat: the question is in the
 * catalog, the memory is shown, the story is not deleted. Every couple has its couple chat. Whether the couple's days of a
 * question allow a chat is the question chat's own rule (`create_daily_question_thread_with_message`).
 */
export async function isChatSubjectAvailable(
  ctx: ReaderCtx,
  coupleId: string,
  subject: ThreadSubject,
): Promise<boolean> {
  switch (subject.kind) {
    case "couple":
      return true;
    case "game":
      return (await gameOfChatSubject(ctx, coupleId, subject.id)) !== null;
    case "daily_question":
      return (await getByUuid(ctx, "questions", subject.id)) !== null;
    case "memory":
      return memoryShowsChat(await getByUuid(ctx, "memories", subject.id), coupleId);
    case "story":
      return storyShowsChat(await getByUuid(ctx, "stories", subject.id), coupleId);
  }
}

/** The game whose chat in this couple has this subject id, or null when the id names no game chat of the couple. */
async function gameOfChatSubject(ctx: ReaderCtx, coupleId: string, subjectId: string): Promise<GameKind | null> {
  const link = await ctx.db.query("game_threads").withIndex("by_subject_id", q => q.eq("subject_id", subjectId)).unique();
  if (link) return link.couple_id === coupleId ? link.game_kind : null;
  // Opening a game chat does not create its thread. Its canonical room can already show typing.
  for (const kind of GAME_KINDS) {
    if (await gameChatSubjectId(coupleId, kind) === subjectId) return kind;
  }
  return null;
}

/** The subject as a `ChatPlace`, or null when a game chat's id names no game chat of the couple. */
export async function chatPlaceOf(ctx: ReaderCtx, coupleId: string, subject: ThreadSubject): Promise<ChatPlace | null> {
  switch (subject.kind) {
    case "couple":
      return { kind: "couple" };
    case "game": {
      const game = await gameOfChatSubject(ctx, coupleId, subject.id);
      return game === null ? null : { kind: "game", game_kind: game };
    }
    case "daily_question":
      return { kind: "daily_question", daily_question_id: subject.id };
    case "memory":
      return { kind: "memory", memory_id: subject.id };
    case "story":
      return { kind: "story", story_id: subject.id };
  }
}

/**
 * Deletes the chat about a subject that was deleted, a memory or a story. Every such delete goes
 * through here, so the chat stops waiting for anyone and leaves the app icon. The
 * thread keeps its messages as hidden rows until the couple's content is purged. The media of
 * its messages is queued for storage deletion once nothing else shows it. Does nothing when the
 * subject never had a chat.
 */
export async function deleteThreadOfSubject(
  ctx: WriterCtx,
  coupleId: string,
  subject: ThreadSubject,
): Promise<void> {
  const thread = await getByUuid(ctx, "conversation_threads", await threadIdOfSubject(ctx, coupleId, subject));
  if (!thread || thread.deleted_at !== undefined) return;
  await ctx.db.patch(thread._id, withUpdatedAt({ deleted_at: nowIso() }));
  await refreshThreadSummary(ctx, thread.id);
  await purgeDeletedThreadPage(ctx, thread.id, null);
}

// The deleted thread already blocks reads, signed links, new messages and reactions.
// Each message can need ten orphan checks. The first page shares the transaction
// with the memory or story deletion, including that subject's own media.
export async function purgeDeletedThreadPage(ctx: WriterCtx, threadId: string, cursor: string | null): Promise<void> {
  const result = await ctx.db.query("thread_messages")
    .withIndex("by_thread_id_created_at_id", q => q.eq("thread_id", threadId))
    .paginate({ cursor, numItems: 8 });
  for (const message of result.page) {
    await deleteReactionsOf(ctx, "thread_message", message.id);
    await queueOldMediaAssetIfOrphaned(ctx, ...await threadMessageMediaIds(ctx, message.id));
  }
  if (!result.isDone) {
    await ctx.scheduler.runAfter(1000, internal.threads.purge_deleted_thread_page, {
      thread_id: threadId, cursor: result.continueCursor,
    });
  }
}

/**
 * Takes a message back. The row stays as a tombstone (`deleted_at`), so the chat shows "Message
 * deleted" where it was and a reply that quoted it still has something to point at. Its text,
 * its reactions and its media files go.
 */
export async function tombstoneThreadMessage(ctx: WriterCtx, message: Doc<"thread_messages">): Promise<void> {
  const media = await removeMessageContent(ctx, message);
  await refreshThreadSummary(ctx, message.thread_id);
  await queueOldMediaAssetIfOrphaned(ctx, ...media);
}

/** The caller refreshes the chat once after its last removal and checks the returned files for deletion. */
export async function removeMessageContent(ctx: WriterCtx, message: Doc<"thread_messages">): Promise<string[]> {
  await ctx.db.patch(message._id, withUpdatedAt({
    deleted_at: nowIso(),
    sealed_body: undefined,
    message_auth: undefined,
    body_revision: undefined,
    edited_at: undefined,
    // Out of the expiry cron's index: nothing is left to expire.
    view_once_expires_at: undefined,
  }));
  await deleteReactionsOf(ctx, "thread_message", message.id);
  return threadMessageMediaIds(ctx, message.id);
}
