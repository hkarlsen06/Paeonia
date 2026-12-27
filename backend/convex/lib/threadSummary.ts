import type { Doc } from "../_generated/dataModel";
import { listActiveMembers } from "./access";
import { dailyQuestionThreadLink, isSharedRound, loadQuestionRounds } from "./dailyQuestionRounds";
import type { ReaderCtx, WriterCtx } from "./db";
import { getByUuid, withUpdatedAt } from "./db";
import { nowIso } from "./time";

// What a chat's row keeps so the chat list (`threads:get_conversation_threads`) and the app icon
// (`lib/badges.ts`) read a bounded number of rows: `counted_message_id`, the newest message that
// `marksUnread`, and `unread_for_user_id`, the member that message waits for. Both come
// from `refreshThreadSummary`, which also moves `updated_at`, the order the chat list pages in.
// Every write that changes what a chat's row shows calls it:
// - a new message, call or ask to talk row (`insertThreadMessage`, `endCall`, `talk:ask_to_talk`) or
//   ask for location (`locationAsk:ask_for_location`)
// - an ask to talk answered or expired (`closeTalk`), or an ask for location (`patchLocationAsk`,
//   but never for a "Not now")
// - an edit, a taken back message, a message hidden or shown by moderation
// - a read mark (`chatPresence:mark_thread_read`)
// - the chat's subject deleted, a memory or a story (`deleteThreadOfSubject`, the one way a chat is
//   deleted while its couple lasts), or a memory hidden or shown by moderation
// - an answer added, deleted or moderated, which can open or close a question's chat (`touchQuestionThread`)
// A chat the app does not list waits for nobody, so the icon never counts a chat that cannot be
// opened and read, and such chats never fill the icon's capped read of unread chats.

/** Rewrites the chat's kept state from its messages and read marks, and moves its `updated_at`. */
export async function refreshThreadSummary(
  ctx: WriterCtx,
  threadId: string,
  preloaded?: {
    thread?: Doc<"conversation_threads">;
    newestMessage?: Doc<"thread_messages">;
    subjectShows?: boolean;
  },
): Promise<void> {
  const thread = preloaded?.thread ?? (await getByUuid(ctx, "conversation_threads", threadId));
  if (!thread) return;
  const messages = () =>
    ctx.db.query("thread_messages").withIndex("by_thread_id_created_at_id", (q) => q.eq("thread_id", thread.id)).order("desc");
  const newest = preloaded?.newestMessage ?? (await messages().first());
  let counted = newest && marksUnread(newest) ? newest : null;
  if (newest && !counted) {
    // An older message can count: the newest was taken back or hidden, an ask closed, or moderation
    // showed an older message again. Past the window, the stored message still counts if it did.
    counted = (await messages().take(RECOUNT_LIMIT)).find(marksUnread) ?? null;
    const stored = counted ? null : await getByUuid(ctx, "thread_messages", thread.counted_message_id);
    if (stored && marksUnread(stored)) counted = stored;
  }
  await ctx.db.patch(thread._id, withUpdatedAt({
    counted_message_id: counted?.id,
    unread_for_user_id: await waitingReader(ctx, thread, counted, preloaded?.subjectShows),
  }));
}

/** How far back `refreshThreadSummary` looks for a counted message when the newest one does not count. */
const RECOUNT_LIMIT = 50;

/**
 * Whether a message can make its chat wait for the other member. A taken back or hidden one never
 * does, so an older unread message counts again. A completed call and a declined one never do: the
 * person called chose to decline, and the caller sent the row. An ask to talk does only while it is open,
 * and an ask whose alert waits for the partner's morning only from then (`talk:deliver_talk`).
 * An ask for location never does, so it leaves the asker's own unread mark alone. The partner it
 * waits for comes from the ask itself (`chatWithWaitingAsk` in lib/locationAsk.ts).
 */
function marksUnread(message: Doc<"thread_messages">): boolean {
  if (message.deleted_at !== undefined || message.moderation_status !== "visible") return false;
  if (message.call) return message.call.outcome !== "completed" && message.call.end !== "declined";
  if (message.talk) return message.talk.state === "asked" && (message.talk.deliver_at ?? "") <= nowIso();
  return !message.location_ask;
}

/** Moves the question's chat, if the couple has one, so the chat list checks again whether it can be opened. */
export async function touchQuestionThread(ctx: WriterCtx, coupleId: string, questionId: string): Promise<void> {
  const link = await dailyQuestionThreadLink(ctx, coupleId, questionId);
  if (link) await refreshThreadSummary(ctx, link.thread_id);
}

/**
 * The member the chat waits for: the chat is listed, its newest counted message is shown, and the
 * other member has not read through it on any phone. Undefined when it waits for nobody.
 */
async function waitingReader(
  ctx: ReaderCtx,
  thread: Doc<"conversation_threads">,
  counted: Doc<"thread_messages"> | null,
  preloadedSubjectShows?: boolean,
): Promise<string | undefined> {
  if (thread.deleted_at !== undefined || thread.moderation_status !== "visible") return undefined;
  if (!counted) return undefined;
  const [shows, members] = await Promise.all([
    preloadedSubjectShows !== undefined ? Promise.resolve(preloadedSubjectShows) : subjectShowsChat(ctx, thread),
    listActiveMembers(ctx, thread.couple_id),
  ]);
  if (!shows) return undefined;
  const reader = members.find((member) => member.user_id !== counted.sender_user_id);
  if (!reader) return undefined;
  const read = await ctx.db
    .query("thread_read_states")
    .withIndex("by_thread_id_user_id", (q) => q.eq("thread_id", thread.id).eq("user_id", reader.user_id))
    .unique();
  return hasReadThrough(read, counted) ? undefined : reader.user_id;
}

/** Whether a member's read mark is at the message or after it. */
export function hasReadThrough(
  read: Doc<"thread_read_states"> | null | undefined,
  message: Doc<"thread_messages">,
): boolean {
  return !!read && (read.last_read_message_created_at > message.created_at ||
    (read.last_read_message_created_at === message.created_at && read.last_read_message_id >= message.id));
}

/** True when a memory can have a chat in the couple: it is the couple's, not deleted, and shown. */
export function memoryShowsChat(memory: Doc<"memories"> | null, coupleId: string): boolean {
  return memory !== null && memory.couple_id === coupleId && memory.deleted_at === undefined && memory.moderation_status === "visible";
}

/** True when a story can have a chat in the couple: it is the couple's and not deleted. */
export function storyShowsChat(story: Doc<"stories"> | null, coupleId: string): boolean {
  return story !== null && story.couple_id === coupleId && story.deleted_at === undefined;
}

/** Whether the chat list shows the chat, as far as its subject decides (`isChatSubjectAvailable`). */
export async function subjectShowsChat(ctx: ReaderCtx, thread: Doc<"conversation_threads">): Promise<boolean> {
  switch (thread.kind) {
    case "daily_question":
      return await questionChatIsOpen(ctx, thread);
    case "memory": {
      const link = await ctx.db.query("memory_threads").withIndex("by_thread_id", (q) => q.eq("thread_id", thread.id)).unique();
      return memoryShowsChat(await getByUuid(ctx, "memories", link?.memory_id), thread.couple_id);
    }
    case "story": {
      const link = await ctx.db.query("story_threads").withIndex("by_thread_id", (q) => q.eq("thread_id", thread.id)).unique();
      return storyShowsChat(await getByUuid(ctx, "stories", link?.story_id), thread.couple_id);
    }
    case "couple":
    case "game":
      return true;
  }
}

/** A question's chat opens only while some day of the question has both answers visible, as `get_conversation_threads` says. */
async function questionChatIsOpen(ctx: ReaderCtx, thread: Doc<"conversation_threads">): Promise<boolean> {
  const link = await ctx.db
    .query("daily_question_threads")
    .withIndex("by_thread_id", (q) => q.eq("thread_id", thread.id))
    .unique();
  return link !== null && (await loadQuestionRounds(ctx, thread.couple_id, link.question_id)).some(isSharedRound);
}
