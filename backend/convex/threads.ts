import { readerMutation, readerQuery } from "./lib/protectedReader";
import { v } from "convex/values";
import { internal } from "./_generated/api";
import type { Doc } from "./_generated/dataModel";
import { mutation } from "./lib/functions";
import {
  canAccessCoupleContent,
  getCurrentEntitledCoupleId,
  isActiveCoupleMember,
  listActiveMembers,
} from "./lib/access";
import { requireUserId } from "./lib/auth";
import { authorizeThreadEdit, authorizeThreadSend, type ThreadContent } from "./lib/chatEncryption";
import { clientOperationArgs, toClientOperation } from "./lib/clientOperationArgs";
import { runClientOperation } from "./lib/clientOperations";
import { getOrCreateCoupleDayAt } from "./lib/coupleDays";
import { dailyQuestionThreadLink, isSharedRound, loadQuestionRounds } from "./lib/dailyQuestionRounds";
import type { ReaderCtx, WriterCtx } from "./lib/db";
import { getByUuid, withUpdatedAt } from "./lib/db";
import { checkViolation, fail, uniqueViolation } from "./lib/errors";
import { coupleChatDeepLink, memoryDeepLink, storyDeepLink } from "./lib/deepLinks";
import { newUuid, optionalTimestampArg, optionalUuidArg, timestampArg, uuidArg } from "./lib/ids";
import { enqueueNotificationForUser, enqueuePartnerNotification } from "./lib/notifications";
import { consumeRateLimit } from "./lib/rateLimits";
import { applyCoupleActivity } from "./lib/streaks";
import { btrimToNull, charLength } from "./lib/text";
import { nowIso } from "./lib/time";
import {
  isChatSubjectAvailable,
  subjectOfThread,
  threadIdOfSubject,
  tombstoneThreadMessage,
  type ThreadSubject,
  type ThreadSubjectKind,
} from "./lib/threadSubjects";
import { gameKind } from "./lib/validators";
import { callOfMessage, projectThreadMessages } from "./lib/threadMessageProjection";
import { talkOfMessage } from "./lib/talk";
import { refreshThreadSummary, subjectShowsChat } from "./lib/threadSummary";
import { saveWindowHasEnded, VIEW_ONCE_SAVE_WINDOW_MS, viewOnceExpiryOf } from "./lib/viewOnce";
import { topicOfQuestion } from "./lib/topics";

import { finishedGameForChat, gameChatSource, gameChatSubjectId, normalizeGameChatSource, type GameChatSource } from "./lib/gameChatSubjects";
import { requireMediaProtection } from "./lib/mediaEncryption";
import { isUsableMediaAsset } from "./lib/mediaAssetState";

const nullableMediaIds = v.optional(v.union(v.null(), v.array(v.string())));

/** Port of `assert_conversation_thread_allowed`. */
async function assertConversationThreadAllowed(ctx: ReaderCtx, coupleId: string, creatorUserId: string): Promise<void> {
  if (!(await isActiveCoupleMember(ctx, creatorUserId, coupleId))) {
    fail("23514", "thread creator must be an active couple member");
  }
}

/** Port of `assert_daily_question_thread_allowed`. */
async function assertDailyQuestionThreadAllowed(ctx: ReaderCtx, coupleId: string, threadId: string): Promise<void> {
  const thread = await getByUuid(ctx, "conversation_threads", threadId);
  if (!thread) fail("23503", "thread was not found");
  if (thread.kind !== "daily_question") fail("23514", "daily question thread must use daily_question kind");
  if (coupleId !== thread.couple_id) fail("23514", "daily question thread couple mismatch");
}

/** Port of `assert_memory_thread_allowed`, for the memory and story kinds. */
async function assertSubjectThreadAllowed(ctx: ReaderCtx, threadId: string, kind: "memory" | "story"): Promise<void> {
  const thread = await getByUuid(ctx, "conversation_threads", threadId);
  if (!thread) fail("23503", "thread was not found");
  if (thread.kind !== kind) fail("23514", `${kind} thread must use ${kind} kind`);
}

/** Port of `assert_thread_message_allowed`. */
async function assertThreadMessageAllowed(ctx: ReaderCtx, threadId: string, senderUserId: string): Promise<void> {
  const thread = await getByUuid(ctx, "conversation_threads", threadId);
  if (
    !thread ||
    thread.deleted_at !== undefined ||
    thread.moderation_status !== "visible" ||
    !(await isActiveCoupleMember(ctx, senderUserId, thread.couple_id))
  ) {
    fail("23514", "message sender must be an active visible thread member");
  }
}

/** Port of `assert_thread_message_media_allowed`. */
async function assertThreadMessageMediaAllowed(ctx: ReaderCtx, messageId: string, mediaAssetId: string): Promise<void> {
  const message = await getByUuid(ctx, "thread_messages", messageId);
  if (!message) fail("23503", "thread message was not found");
  const thread = await getByUuid(ctx, "conversation_threads", message.thread_id);
  if (!thread) fail("23503", "conversation thread was not found");
  const asset = await getByUuid(ctx, "media_assets", mediaAssetId);
  if (
    !asset ||
    asset.owner_user_id !== message.sender_user_id ||
    asset.couple_id !== thread.couple_id ||
    asset.reserved_parent_kind !== "thread_message_media" ||
    asset.reserved_parent_id !== messageId ||
    !["thread_media", "voice_note"].includes(asset.upload_purpose) ||
    !["image", "video", "voice"].includes(asset.media_type) ||
    !isUsableMediaAsset(asset)
  ) {
    fail("23514", "thread message media asset is not usable");
  }
  await requireMediaProtection(ctx, message.sender_user_id, asset);
}

/** Inserts a conversation_threads row after `assert_conversation_thread_allowed`. */
export async function insertConversationThread(
  ctx: WriterCtx,
  row: { couple_id: string; kind: ThreadSubjectKind; created_by_user_id: string },
): Promise<string> {
  await assertConversationThreadAllowed(ctx, row.couple_id, row.created_by_user_id);
  const id = newUuid();
  const now = nowIso();
  await ctx.db.insert("conversation_threads", {
    id,
    ...row,
    moderation_status: "visible",
    created_at: now,
    updated_at: now,
  });
  return id;
}

/**
 * Port of the `handle_thread_message_created` trigger. Records the streak
 * activity, then queues the partner alert. Push problems never fail the send.
 * A message to a chat the list hides, such as a memory moderation hid or a question
 * whose answers are gone, is kept for when the chat shows again, but sends no push.
 */
export async function handleThreadMessageCreated(
  ctx: WriterCtx,
  message: Doc<"thread_messages">,
  preloadedThread?: Doc<"conversation_threads">,
): Promise<boolean | undefined> {
  if (message.deleted_at !== undefined || message.moderation_status !== "visible") return undefined;
  const thread = preloadedThread ?? (await getByUuid(ctx, "conversation_threads", message.thread_id));
  if (!thread || thread.deleted_at !== undefined || thread.moderation_status !== "visible") return undefined;
  const subject = await subjectOfThread(ctx, thread);
  if (!subject) return undefined;

  await applyCoupleActivity(ctx, {
    couple_id: thread.couple_id,
    user_id: message.sender_user_id,
    couple_day_id: await getOrCreateCoupleDayAt(ctx, thread.couple_id, message.created_at),
    activity_kind: "thread_message_sent",
    occurred_at: message.created_at,
    dedupe_key: `thread_message_sent:${message.id}`,
    metadata: { thread_id: message.thread_id },
  });
  const shows = await subjectShowsChat(ctx, thread);
  if (!shows) return false;

  const payload: Record<string, unknown> = {
    type: "thread_message_sent",
    couple_id: thread.couple_id,
    thread_id: message.thread_id,
    message_id: message.id,
    actor_user_id: message.sender_user_id,
  };
  Object.assign(payload, threadPushRoute(subject));
  if (subject.kind === "game") {
    // The game chat's route needs the kind, which only the link row has.
    const link = await ctx.db.query("game_threads").withIndex("by_thread_id", q => q.eq("thread_id", thread.id)).unique();
    if (link) {
      payload.game_kind = link.game_kind;
      payload.deeplink = `paeonia://daily/game-chat?kind=${link.game_kind}`;
    }
  }
  try {
    await enqueuePartnerNotification(ctx, {
      couple_id: thread.couple_id,
      actor_user_id: message.sender_user_id,
      kind: "thread_message_sent",
      payload,
      dedupe_key: `thread_message_sent:${message.id}`,
      redaction_level: "private",
      apns_push_type: "alert",
      apns_collapse_id: `thread:${message.thread_id}`,
      scheduled_for: nowIso(),
    });
  } catch {
    // Push delivery must never make sending a message fail.
  }
  return true;
}

/**
 * Where a chat push opens. The payload carries the subject's id, so the app finds the chat
 * without a lookup: the question's chat, the memory's comments or the story's replies. The couple
 * chat needs no id, and the push keeps the thread and message ids like every chat push.
 */
function threadPushRoute(subject: ThreadSubject): Record<string, string> {
  switch (subject.kind) {
    case "couple":
      return { route: "chat", deeplink: coupleChatDeepLink };
    case "daily_question":
      return {
        route: "daily",
        deeplink: `paeonia://daily/chat?questionId=${subject.id}`,
        question_id: subject.id,
      };
    case "memory":
      return { route: "memories", deeplink: memoryDeepLink(subject.id, { comments: true }), memory_id: subject.id };
    case "game":
      return { route: "daily", game_chat_id: subject.id };
    case "story":
      return { route: "stories", deeplink: storyDeepLink(subject.id, { replies: true }), story_id: subject.id };
  }
}

/**
 * A reply must point at a shown message in the same thread. A call's row counts: a voice or
 * video message sent from the no-answer screen and a reply to a missed call reply to it.
 */
async function assertReplyTargetAllowed(ctx: ReaderCtx, threadId: string, replyToMessageId: string): Promise<void> {
  const target = await getByUuid(ctx, "thread_messages", replyToMessageId);
  if (!target || target.thread_id !== threadId) fail("23514", "reply target must be in the same thread");
  if (target.talk !== undefined) fail("23514", "asks to talk cannot be replied to");
  if (target.deleted_at !== undefined || target.moderation_status !== "visible") {
    fail("23514", "reply target is not available");
  }
  // A quote would show the picture without opening it.
  if (target.view_once !== undefined) fail("23514", "a view-once message cannot be replied to");
}

/**
 * A reply to an answer must point at a shown answer to the thread's question, on a day
 * whose answers the sender can read: their own answer, or the partner's on a day they
 * answered too.
 */
async function assertAnswerReplyTargetAllowed(
  ctx: ReaderCtx,
  threadId: string,
  userId: string,
  replyToAnswerId: string,
): Promise<void> {
  const link = await ctx.db
    .query("daily_question_threads")
    .withIndex("by_thread_id", (q) => q.eq("thread_id", threadId))
    .unique();
  const answer = await getByUuid(ctx, "daily_question_answers", replyToAnswerId);
  const instance = answer ? await getByUuid(ctx, "daily_question_instances", answer.instance_id) : null;
  if (!link || !instance || instance.couple_id !== link.couple_id || instance.question_id !== link.question_id) {
    fail("23514", "reply target must be in the same thread");
  }
  const rounds = await loadQuestionRounds(ctx, link.couple_id, link.question_id);
  const round = rounds.find((item) => item.answers.some((visible) => visible.id === replyToAnswerId));
  if (!round || !round.answers.some((visible) => visible.user_id === userId)) {
    fail("23514", "reply target is not available");
  }
}

/** A message can reply to an earlier message, a question answer or a finished game result. */
export type ThreadMessageReply = { messageId?: string; answerId?: string; gameResultSource?: GameChatSource };

async function assertGameResultReplyAllowed(ctx: ReaderCtx, thread: Doc<"conversation_threads">, source: GameChatSource) {
  const link = await ctx.db.query("game_threads").withIndex("by_thread_id", q => q.eq("thread_id", thread.id)).unique();
  if (!link || source.kind !== link.game_kind || !(await finishedGameForChat(ctx, thread.couple_id, source))) {
    fail("23514", "reply target is not available in this game chat");
  }
}

/** Whether `userId` may write in the thread: it is shown, and their couple has access. */
export async function canWriteInThread(
  ctx: ReaderCtx,
  userId: string,
  thread: Doc<"conversation_threads"> | null,
): Promise<boolean> {
  return (
    thread !== null &&
    thread.deleted_at === undefined &&
    thread.moderation_status === "visible" &&
    (await canAccessCoupleContent(ctx, userId, thread.couple_id))
  );
}

/**
 * Port of `internal.insert_thread_message`. Returns the new message id. `fixed` gives a text
 * message the id and the time its caller already chose, as a reply sent with a declined call does
 * (`calls:decline_call`). `viewOnce` makes the message one photo or video that the partner opens once.
 */
export async function insertThreadMessage(
  ctx: WriterCtx,
  userId: string,
  threadId: string,
  content: ThreadContent,
  mediaAssetIds: string[] | null | undefined,
  reply: ThreadMessageReply = {},
  fixed: { id?: string; createdAt?: string } = {},
  viewOnce = false,
  preloadedAuthorizedThread?: Doc<"conversation_threads">,
): Promise<string> {
  const thread = preloadedAuthorizedThread ?? (await getByUuid(ctx, "conversation_threads", threadId));
  if (!thread || (!preloadedAuthorizedThread && !(await canWriteInThread(ctx, userId, thread)))) {
    fail("42501", "active entitled thread access is required");
  }

  const mediaIds = (mediaAssetIds ?? []).map(uuidArg);
  if (mediaIds.length > 10) fail("23514", "thread messages can include at most 10 media assets");
  if (new Set(mediaIds).size !== mediaIds.length) fail("23514", "thread message media asset ids must be unique");
  const normalizedBody = btrimToNull(content.body);
  if (normalizedBody !== null && charLength(normalizedBody) > 4000) {
    fail("23514", "thread message body is too long");
  }
  if (normalizedBody === null && !content.sealed_body && mediaIds.length === 0) fail("23514", "thread message must include text or media");

  let messageId = content.id ?? fixed.id ?? newUuid();
  if (mediaIds.length > 0) {
    const firstAsset = await getByUuid(ctx, "media_assets", mediaIds[0]);
    if (!firstAsset) fail("23514", "thread message media asset is not usable");
    if (content.id && content.id !== firstAsset.reserved_parent_id) return fail("42501", "message attachment mismatch");
    messageId = firstAsset.reserved_parent_id;
    if (viewOnce && firstAsset.media_type !== "image" && firstAsset.media_type !== "video") {
      fail("23514", "a view-once message must be a photo or a video");
    }
  }
  if (viewOnce) {
    const hasReply = [reply.messageId, reply.answerId, reply.gameResultSource].some(target => target !== undefined);
    if (normalizedBody !== null || content.sealed_body || mediaIds.length !== 1 || hasReply) {
      fail("23514", "a view-once message is one photo or video, with no text and no reply");
    }
  }

  if (!preloadedAuthorizedThread) {
    await assertThreadMessageAllowed(ctx, thread.id, userId);
  }
  if ([reply.messageId, reply.answerId, reply.gameResultSource].filter(target => target !== undefined).length > 1) {
    fail("23514", "a message can reply to one target");
  }
  if (reply.messageId !== undefined) await assertReplyTargetAllowed(ctx, thread.id, reply.messageId);
  if (reply.answerId !== undefined) await assertAnswerReplyTargetAllowed(ctx, thread.id, userId, reply.answerId);
  if (reply.gameResultSource !== undefined) await assertGameResultReplyAllowed(ctx, thread, reply.gameResultSource);
  // A live call reserves its id for the chat entry written when the call ends.
  if (await getByUuid(ctx, "thread_messages", messageId) || await getByUuid(ctx, "calls", messageId)) {
    uniqueViolation("thread_messages_pkey");
  }
  const now = fixed.createdAt ?? nowIso();
  const docId = await ctx.db.insert("thread_messages", {
    id: messageId,
    thread_id: thread.id,
    couple_id: thread.couple_id,
    sender_user_id: userId,
    body: normalizedBody ?? undefined,
    sealed_body: content.sealed_body,
    message_auth: content.message_auth,
    body_revision: content.body_revision,
    reply_to_message_id: reply.messageId,
    reply_to_answer_id: reply.answerId,
    reply_to_game_result_source: reply.gameResultSource,
    ...(viewOnce ? { view_once: "unopened" as const, view_once_expires_at: viewOnceExpiryOf(now) } : {}),
    moderation_status: "visible",
    created_at: now,
    updated_at: now,
  });
  const insertedMessage = (await ctx.db.get(docId))!;
  const subjectShows = await handleThreadMessageCreated(ctx, insertedMessage, thread);

  for (const [index, mediaAssetId] of mediaIds.entries()) {
    await assertThreadMessageMediaAllowed(ctx, messageId, mediaAssetId);
    const sortOrder = index + 1;
    if (sortOrder > 10) checkViolation("thread_message_media", "thread_message_media_sort_order_check");
    await ctx.db.insert("thread_message_media", {
      message_id: messageId,
      media_asset_id: mediaAssetId,
      sort_order: sortOrder,
    });
  }
  await refreshThreadSummary(ctx, thread.id, {
    thread,
    ...(fixed.createdAt === undefined ? { newestMessage: insertedMessage } : {}),
    subjectShows,
  });
  return messageId;
}

function mediaFingerprint(body: string | null | undefined, mediaIds: string[] | null | undefined): [string, string[]] {
  return [btrimToNull(body) ?? "", (mediaIds ?? []).map(uuidArg)];
}

/** A view-once message adds a mark to the request, so a replay can't turn it into a normal one. */
function viewOnceFingerprint(viewOnce: boolean): string[] {
  return viewOnce ? ["view_once"] : [];
}

/** A reply adds its target to the request. A plain message adds nothing. */
function replyFingerprint(reply: ThreadMessageReply): string[] {
  if (reply.messageId !== undefined) return [reply.messageId];
  if (reply.answerId !== undefined) return [`answer:${reply.answerId}`];
  if (reply.gameResultSource !== undefined) return [`game-result:${JSON.stringify(reply.gameResultSource)}`];
  return [];
}

export const send_thread_message = mutation({
  args: {
    p_thread_id: v.string(),
    p_body: v.optional(v.union(v.null(), v.string())),
    p_media_asset_ids: nullableMediaIds,
    p_message_auth: v.optional(v.string()),
    p_reply_to_game_result_source: v.optional(v.union(v.null(), gameChatSource)),
    p_reply_to_message_id: v.optional(v.union(v.null(), v.string())),
    p_reply_to_answer_id: v.optional(v.union(v.null(), v.string())),
    p_view_once: v.optional(v.boolean()),
    ...clientOperationArgs,
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const threadId = uuidArg(args.p_thread_id);
    const viewOnce = args.p_view_once === true;
    const reply = {
      gameResultSource: args.p_reply_to_game_result_source ? normalizeGameChatSource(args.p_reply_to_game_result_source) : undefined,
      messageId: optionalUuidArg(args.p_reply_to_message_id),
      answerId: optionalUuidArg(args.p_reply_to_answer_id),
    };
    const thread = await getByUuid(ctx, "conversation_threads", threadId);
    if (!thread || thread.deleted_at !== undefined || thread.moderation_status !== "visible" || !(await canAccessCoupleContent(ctx, userId, thread.couple_id))) {
      return fail("42501", "active entitled thread access is required");
    }
    if ([reply.messageId, reply.answerId, reply.gameResultSource].filter(target => target !== undefined).length > 1) {
      return fail("23514", "a message can reply to one target");
    }
    const content = await authorizeThreadSend(ctx, userId, thread.couple_id, `thread:${threadId}`, args, reply);
    const stored = await runClientOperation(
      ctx,
      userId,
      toClientOperation(args, {
        kind: "send_thread_message",
        scope: "conversation_threads",
        request: [
          "send_thread_message",
          threadId,
          ...mediaFingerprint(args.p_body, args.p_media_asset_ids),
          ...replyFingerprint(reply),
          ...viewOnceFingerprint(viewOnce),
        ],
      }),
      async () => {
        await consumeRateLimit(ctx, "threadMessage", userId);
        const messageId = await insertThreadMessage(ctx, userId, threadId, content, args.p_media_asset_ids, reply, {}, viewOnce, thread);
        return { thread_id: threadId, message_id: messageId };
      },
    );
    return [stored];
  },
});

/** How long after sending the sender can still change a message's text. */
export const MESSAGE_EDIT_WINDOW_MS = 5 * 60 * 1000;

/**
 * Replaces the text of the caller's own message within five minutes of sending.
 * Voice messages have no text to change, and a photo or video message keeps a caption.
 * Saving the same text again changes nothing. The live message query carries
 * the edit to both phones, so there is no push.
 */
export const edit_thread_message = mutation({
  args: {
    p_message_id: v.string(),
    p_body: v.string(),
    p_message_auth: v.optional(v.string()),
    p_expected_revision: v.optional(v.string()),
    p_body_revision: v.optional(v.string()),
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const message = await getByUuid(ctx, "thread_messages", uuidArg(args.p_message_id));
    if (!message || message.sender_user_id !== userId) fail("42501", "only the sender can edit a message");
    const thread = await getByUuid(ctx, "conversation_threads", message.thread_id);
    if (
      !thread ||
      thread.deleted_at !== undefined ||
      thread.moderation_status !== "visible" ||
      !(await canAccessCoupleContent(ctx, userId, thread.couple_id))
    ) {
      fail("42501", "active entitled thread access is required");
    }
    if (message.deleted_at !== undefined || message.moderation_status !== "visible") {
      fail("23514", "message is not available");
    }
    if (message.call !== undefined) fail("23514", "calls cannot be edited");
    if (message.talk !== undefined) fail("23514", "asks to talk cannot be edited");
    if (Date.now() - Date.parse(message.created_at) > MESSAGE_EDIT_WINDOW_MS) {
      fail("23514", "messages can only be edited for 5 minutes after sending");
    }
    if (message.body === undefined && message.sealed_body === undefined) fail("23514", "only messages with text can be edited");
    // A photo's or a video's caption can change. A voice message has nothing to read, so it can't.
    for (const link of await ctx.db
      .query("thread_message_media")
      .withIndex("by_message_id_sort_order", (q) => q.eq("message_id", message.id))
      .collect()) {
      if ((await getByUuid(ctx, "media_assets", link.media_asset_id))?.media_type === "voice") {
        fail("23514", "only messages with text can be edited");
      }
    }
    const encrypted = await authorizeThreadEdit(ctx, message, args);
    let body: string | undefined;
    if (encrypted) {
      if (encrypted.sealed_body === message.sealed_body) return null;
    } else {
      body = btrimToNull(args.p_body) ?? undefined;
      if (body === undefined) fail("23514", "an edited message must keep its text");
      if (charLength(body) > 4000) fail("23514", "thread message body is too long");
      if (body === message.body) return null;
    }

    await consumeRateLimit(ctx, "threadMessage", userId);
    const now = nowIso();
    await ctx.db.patch(message._id, { body, ...encrypted, edited_at: now, updated_at: now });
    await refreshThreadSummary(ctx, message.thread_id);
    return null;
  },
});

/**
 * Takes back the caller's own message, whatever it holds: text, photos, videos or a voice message.
 * There is no time limit. The row stays as a tombstone (`deleted_at`) so the chat shows
 * "Message deleted" where it was and a reply that quoted it still has something to point at.
 * The text, the reactions and the media files go. A partner who has not read the message yet
 * gets a silent push that removes its alert from their phone, and a chat alert still waiting
 * to be sent is dropped at send time (`rowStillWanted`). The streak credit for sending stays.
 * Deleting a missing or already deleted message changes nothing, so a retry from the offline
 * queue is safe. Only the sender can delete.
 */
export const delete_thread_message = mutation({
  args: { p_message_id: v.string(), ...clientOperationArgs },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const messageId = uuidArg(args.p_message_id);
    await runClientOperation(
      ctx,
      userId,
      toClientOperation(args, {
        kind: "delete_thread_message",
        scope: `thread_message:${messageId}`,
        request: ["delete_thread_message", messageId],
      }),
      async () => {
        const message = await getByUuid(ctx, "thread_messages", messageId);
        if (!message) return null;
        if (message.sender_user_id !== userId) fail("42501", "only the sender can delete a message");
        const thread = await getByUuid(ctx, "conversation_threads", message.thread_id);
        if (!thread || !(await canAccessCoupleContent(ctx, userId, thread.couple_id))) {
          return fail("42501", "active entitled thread access is required");
        }
        if (message.call !== undefined) fail("23514", "calls cannot be deleted");
        if (message.talk !== undefined) fail("23514", "asks to talk cannot be deleted");
        if (message.deleted_at !== undefined) return null;
        await tombstoneThreadMessage(ctx, message);
        await withdrawMessageAlert(ctx, thread, message);
        return null;
      },
    );
    return null;
  },
});

/**
 * What a person does to a view-once message. Replaying an operation, or a repeat of what is already
 * done, changes nothing.
 * - `open`: the partner opens it, once. Ten minutes later `finish_view_once` removes the media unless
 *   someone kept it.
 * - `save`: keeps it as a normal message. The sender can until the partner opens it, and the partner
 *   until the save window after the open ends. Later, or on an expired message, it fails with
 *   `view_once_gone`.
 * - `screenshot`: the partner took a screenshot or recorded the screen while it was open.
 * The row's `updated_at` and the chat's summary move, so both phones see the change live.
 */
export const act_on_view_once_message = readerMutation("threads:act_on_view_once_message", {
  args: {
    p_message_id: v.string(),
    p_action: v.union(v.literal("open"), v.literal("save"), v.literal("screenshot")),
    ...clientOperationArgs,
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const messageId = uuidArg(args.p_message_id);
    await runClientOperation(
      ctx,
      userId,
      toClientOperation(args, {
        kind: "act_on_view_once_message",
        scope: `thread_message:${messageId}`,
        request: ["act_on_view_once_message", messageId, args.p_action],
      }),
      async () => {
        await consumeRateLimit(ctx, "viewOnceAction", userId);
        const message = await getByUuid(ctx, "thread_messages", messageId);
        const thread = message ? await getByUuid(ctx, "conversation_threads", message.thread_id) : null;
        if (!message || !thread || !(await canWriteInThread(ctx, userId, thread))) {
          return fail("42501", "active entitled thread access is required");
        }
        if (message.deleted_at !== undefined || message.moderation_status !== "visible") {
          return fail("23514", "message is not available");
        }
        if (message.view_once === undefined && message.saved_by_user_id === undefined) {
          return fail("23514", "message is not a view-once message");
        }
        // Kept: nothing is left to do, as when a keep arrives twice.
        if (message.view_once === undefined) return null;
        const isSender = message.sender_user_id === userId;
        if (args.p_action !== "save" && isSender) fail("42501", "only the partner can open a view-once message");

        const now = nowIso();
        const expired =
          message.view_once === "expired" ||
          (message.view_once === "unopened" && message.view_once_expires_at !== undefined && message.view_once_expires_at <= now);
        if (expired) fail("view_once_gone", "this message is gone");

        switch (args.p_action) {
          case "open":
            if (message.view_once === "opened") return null;
            await ctx.db.patch(
              message._id,
              withUpdatedAt({ view_once: "opened" as const, view_once_opened_at: now, view_once_expires_at: undefined }),
            );
            await ctx.scheduler.runAfter(VIEW_ONCE_SAVE_WINDOW_MS, internal.viewOnce.finish_view_once, { message_id: message.id });
            break;
          case "save":
            if (message.view_once === "opened" && (isSender || saveWindowHasEnded(message, now))) {
              fail("view_once_gone", "this message is gone");
            }
            await ctx.db.patch(
              message._id,
              withUpdatedAt({
                view_once: undefined,
                view_once_expires_at: undefined,
                view_once_opened_at: undefined,
                saved_by_user_id: userId,
              }),
            );
            break;
          case "screenshot":
            if (message.screenshot_at !== undefined) return null;
            await ctx.db.patch(message._id, withUpdatedAt({ screenshot_at: now }));
            break;
        }
        await refreshThreadSummary(ctx, message.thread_id);
        return null;
      },
    );
    return null;
  },
});

/**
 * Tells the partner's phones to remove the alert of a message that was taken back. Skipped
 * when the partner has already read the message, since opening the chat clears its alert.
 * A push problem never fails the delete.
 */
async function withdrawMessageAlert(ctx: WriterCtx, thread: Doc<"conversation_threads">, message: Doc<"thread_messages">) {
  try {
    for (const member of await listActiveMembers(ctx, thread.couple_id)) {
      if (member.user_id === message.sender_user_id) continue;
      const read = await ctx.db
        .query("thread_read_states")
        .withIndex("by_thread_id_user_id", (q) => q.eq("thread_id", thread.id).eq("user_id", member.user_id))
        .unique();
      if (read && (read.last_read_message_created_at > message.created_at ||
        (read.last_read_message_created_at === message.created_at && read.last_read_message_id >= message.id))) continue;
      await enqueueNotificationForUser(ctx, {
        recipient_user_id: member.user_id,
        kind: "thread_message_deleted",
        payload: {
          type: "thread_message_deleted",
          couple_id: thread.couple_id,
          thread_id: thread.id,
          message_id: message.id,
          actor_user_id: message.sender_user_id,
        },
        dedupe_key: `thread_message_deleted:${message.id}`,
        apns_push_type: "background",
      });
    }
  } catch {
    // Push delivery must never make deleting a message fail.
  }
}

/**
 * Starts the chat about a question with its first message, or adds to the chat that
 * already exists. A couple has one chat per question, whatever day the question came
 * back on. Starting it needs a day on which both partners answered the question.
 * The caller names the couple, so a message queued offline in one couple can never land
 * in the chat of a couple the user joined later. The first message can reply to an answer,
 * since the answers are on the page before anyone has written.
 */
export const create_daily_question_thread_with_message = mutation({
  args: {
    p_couple_id: v.string(),
    p_question_id: v.string(),
    p_body: v.optional(v.union(v.null(), v.string())),
    p_media_asset_ids: nullableMediaIds,
    p_message_auth: v.optional(v.string()),
    p_reply_to_answer_id: v.optional(v.union(v.null(), v.string())),
    p_view_once: v.optional(v.boolean()),
    ...clientOperationArgs,
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const coupleId = uuidArg(args.p_couple_id);
    const questionId = uuidArg(args.p_question_id);
    const viewOnce = args.p_view_once === true;
    const reply = { answerId: optionalUuidArg(args.p_reply_to_answer_id) };
    if (!(await canAccessCoupleContent(ctx, userId, coupleId))) {
      return fail("42501", "active entitled couple access is required");
    }
    const content = await authorizeThreadSend(ctx, userId, coupleId, `daily:${questionId}`, args, reply);
    const stored = await runClientOperation(
      ctx,
      userId,
      toClientOperation(args, {
        kind: "create_daily_question_thread_with_message",
        scope: "conversation_threads",
        request: [
          "create_daily_question_thread_with_message",
          coupleId,
          questionId,
          ...mediaFingerprint(args.p_body, args.p_media_asset_ids),
          ...replyFingerprint(reply),
          ...viewOnceFingerprint(viewOnce),
        ],
      }),
      async () => {
        await consumeRateLimit(ctx, "threadMessage", userId);
        if (!(await getByUuid(ctx, "questions", questionId))) {
          return fail("22023", "daily question was not found");
        }

        const rounds = await loadQuestionRounds(ctx, coupleId, questionId);
        if (!rounds.some((round) => round.answers.some((answer) => answer.user_id === userId))) {
          fail("42501", "you must answer this daily question before starting its thread");
        }
        if (!rounds.some(isSharedRound)) {
          fail("23514", "daily question thread requires both partners to answer");
        }

        const existing = await dailyQuestionThreadLink(ctx, coupleId, questionId);
        let threadId = existing?.thread_id;
        if (!threadId) {
          threadId = await insertConversationThread(ctx, {
            couple_id: coupleId,
            kind: "daily_question",
            created_by_user_id: userId,
          });
          await assertDailyQuestionThreadAllowed(ctx, coupleId, threadId);
          await ctx.db.insert("daily_question_threads", {
            couple_id: coupleId,
            question_id: questionId,
            thread_id: threadId,
            created_at: nowIso(),
          });
        }
        const messageId = await insertThreadMessage(
          ctx, userId, threadId, content, args.p_media_asset_ids, reply, {}, viewOnce,
        );
        return { thread_id: threadId, message_id: messageId };
      },
    );
    return [stored];
  },
});

/**
 * Starts the chat about a memory or a story with its first message, or adds to the chat that
 * already exists. Either partner can write: the comments on a memory are for both, and the
 * replies to a story start with the partner who watched it and go on between both. A subject
 * that is gone, deleted or another couple's is refused like a missing one.
 */
async function startSubjectThreadWithMessage(
  ctx: WriterCtx,
  userId: string,
  subject: ThreadSubject & { kind: "memory" | "story" },
  content: ThreadContent,
  mediaAssetIds: string[] | null | undefined,
  viewOnce: boolean,
) {
  const row =
    subject.kind === "memory"
      ? await getByUuid(ctx, "memories", subject.id)
      : await getByUuid(ctx, "stories", subject.id);
  if (
    !row ||
    !(await isChatSubjectAvailable(ctx, row.couple_id, subject)) ||
    !(await canAccessCoupleContent(ctx, userId, row.couple_id))
  ) {
    return fail("42501", `active entitled ${subject.kind} access is required`);
  }
  let threadId = await threadIdOfSubject(ctx, row.couple_id, subject);
  if (!threadId) {
    threadId = await insertConversationThread(ctx, {
      couple_id: row.couple_id,
      kind: subject.kind,
      created_by_user_id: userId,
    });
    await assertSubjectThreadAllowed(ctx, threadId, subject.kind);
    const link = { thread_id: threadId, created_at: nowIso() };
    if (subject.kind === "memory") {
      await ctx.db.insert("memory_threads", { memory_id: subject.id, ...link });
    } else {
      await ctx.db.insert("story_threads", { story_id: subject.id, ...link });
    }
  }
  const messageId = await insertThreadMessage(ctx, userId, threadId, content, mediaAssetIds, {}, {}, viewOnce);
  return { thread_id: threadId, message_id: messageId };
}

export const create_memory_thread_with_message = mutation({
  args: {
    p_memory_id: v.string(),
    p_body: v.optional(v.union(v.null(), v.string())),
    p_media_asset_ids: nullableMediaIds,
    p_message_auth: v.optional(v.string()),
    p_view_once: v.optional(v.boolean()),
    ...clientOperationArgs,
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const memoryId = uuidArg(args.p_memory_id);
    const memory = await getByUuid(ctx, "memories", memoryId);
    if (!memory || !(await canAccessCoupleContent(ctx, userId, memory.couple_id))) {
      return fail("42501", "active entitled memory access is required");
    }
    const content = await authorizeThreadSend(ctx, userId, memory.couple_id, `memory:${memoryId}`, args);
    const stored = await runClientOperation(
      ctx,
      userId,
      toClientOperation(args, {
        kind: "create_memory_thread_with_message",
        scope: "conversation_threads",
        request: [
          "create_memory_thread_with_message",
          memoryId,
          ...mediaFingerprint(args.p_body, args.p_media_asset_ids),
          ...viewOnceFingerprint(args.p_view_once === true),
        ],
      }),
      async () => {
        await consumeRateLimit(ctx, "threadMessage", userId);
        return await startSubjectThreadWithMessage(
          ctx,
          userId,
          { kind: "memory", id: memoryId },
          content,
          args.p_media_asset_ids,
          args.p_view_once === true,
        );
      },
    );
    return [stored];
  },
});

export const create_story_thread_with_message = mutation({
  args: {
    p_story_id: v.string(),
    p_body: v.optional(v.union(v.null(), v.string())),
    p_media_asset_ids: nullableMediaIds,
    p_message_auth: v.optional(v.string()),
    p_view_once: v.optional(v.boolean()),
    ...clientOperationArgs,
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const storyId = uuidArg(args.p_story_id);
    const story = await getByUuid(ctx, "stories", storyId);
    if (!story || !(await canAccessCoupleContent(ctx, userId, story.couple_id))) {
      return fail("42501", "active entitled story access is required");
    }
    const content = await authorizeThreadSend(ctx, userId, story.couple_id, `story:${storyId}`, args);
    const stored = await runClientOperation(
      ctx,
      userId,
      toClientOperation(args, {
        kind: "create_story_thread_with_message",
        scope: "conversation_threads",
        request: [
          "create_story_thread_with_message",
          storyId,
          ...mediaFingerprint(args.p_body, args.p_media_asset_ids),
          ...viewOnceFingerprint(args.p_view_once === true),
        ],
      }),
      async () => {
        await consumeRateLimit(ctx, "threadMessage", userId);
        return await startSubjectThreadWithMessage(
          ctx,
          userId,
          { kind: "story", id: storyId },
          content,
          args.p_media_asset_ids,
          args.p_view_once === true,
        );
      },
    );
    return [stored];
  },
});

export const create_game_thread_with_message = mutation({
  args: {
    p_couple_id: v.string(),
    p_game_kind: gameKind,
    p_reply_to_game_result_source: v.optional(v.union(v.null(), gameChatSource)),
    p_body: v.optional(v.union(v.null(), v.string())),
    p_media_asset_ids: nullableMediaIds,
    p_message_auth: v.optional(v.string()),
    p_view_once: v.optional(v.boolean()),
    ...clientOperationArgs,
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const coupleId = uuidArg(args.p_couple_id);
    const subjectId = await gameChatSubjectId(coupleId, args.p_game_kind);
    if (!(await canAccessCoupleContent(ctx, userId, coupleId))) {
      return fail("42501", "active entitled couple access is required");
    }
    const reply = { gameResultSource: args.p_reply_to_game_result_source ? normalizeGameChatSource(args.p_reply_to_game_result_source) : undefined };
    const viewOnce = args.p_view_once === true;
    const content = await authorizeThreadSend(ctx, userId, coupleId, `game:${args.p_game_kind}`, args, reply);
    const stored = await runClientOperation(ctx, userId, toClientOperation(args, {
      kind: "create_game_thread_with_message", scope: "conversation_threads",
      request: [
        "create_game_thread_with_message", coupleId, args.p_game_kind, ...mediaFingerprint(args.p_body, args.p_media_asset_ids),
        ...replyFingerprint(reply), ...viewOnceFingerprint(viewOnce),
      ],
    }), async () => {
      await consumeRateLimit(ctx, "threadMessage", userId);
      let threadId = await threadIdOfSubject(ctx, coupleId, { kind: "game", id: subjectId });
      if (!threadId) {
        threadId = await insertConversationThread(ctx, { couple_id: coupleId, kind: "game", created_by_user_id: userId });
        await ctx.db.insert("game_threads", {
          subject_id: subjectId, couple_id: coupleId, game_kind: args.p_game_kind, thread_id: threadId, created_at: nowIso(),
        });
      }
      const messageId = await insertThreadMessage(ctx, userId, threadId, content, args.p_media_asset_ids, reply, {}, viewOnce);
      return { thread_id: threadId, message_id: messageId };
    });
    return [stored];
  },
});

/**
 * Writes in the couple chat, the one chat a couple has that is not about anything in particular.
 * The first message starts its thread, and later ones that were queued before the phone knew the
 * thread join it. The caller names the couple, so a message queued offline in one couple never
 * lands in the chat of a couple the user joined later.
 */
export const create_couple_thread_with_message = mutation({
  args: {
    p_couple_id: v.string(),
    p_body: v.optional(v.union(v.null(), v.string())),
    p_media_asset_ids: nullableMediaIds,
    p_message_auth: v.optional(v.string()),
    p_view_once: v.optional(v.boolean()),
    ...clientOperationArgs,
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const coupleId = uuidArg(args.p_couple_id);
    const viewOnce = args.p_view_once === true;
    if (!(await canAccessCoupleContent(ctx, userId, coupleId))) {
      return fail("42501", "active entitled couple access is required");
    }
    const content = await authorizeThreadSend(ctx, userId, coupleId, `couple:${coupleId}`, args);
    const stored = await runClientOperation(ctx, userId, toClientOperation(args, {
      kind: "create_couple_thread_with_message", scope: "conversation_threads",
      request: [
        "create_couple_thread_with_message", coupleId, ...mediaFingerprint(args.p_body, args.p_media_asset_ids),
        ...viewOnceFingerprint(viewOnce),
      ],
    }), async () => {
      await consumeRateLimit(ctx, "threadMessage", userId);
      const threadId =
        (await threadIdOfSubject(ctx, coupleId, { kind: "couple" })) ??
        (await insertConversationThread(ctx, { couple_id: coupleId, kind: "couple", created_by_user_id: userId }));
      const messageId = await insertThreadMessage(ctx, userId, threadId, content, args.p_media_asset_ids, {}, {}, viewOnce);
      return { thread_id: threadId, message_id: messageId };
    });
    return [stored];
  },
});

/** Chats one `get_conversation_threads` page holds. Each costs about ten reads. */
const THREAD_PAGE_SIZE = 100;

/**
 * The caller's couple's chats that changed after the cursor (`p_updated_after` and
 * `p_cursor_thread_id`, the last row the app got), oldest change first. A chat moves when a
 * message arrives, changes or goes, when either person reads it, and when its question chat opens
 * or closes (`lib/threadSummary.ts`). A deleted chat comes once more with `deleted_at` set, and a
 * question chat that can't be opened, because no day of the question has both answers shown, comes
 * with `available` false. The app keeps what it got and subscribes again from the last row while a
 * page has any. Each row has the newest message for the preview and whether the chat waits for the caller.
 */
export const get_conversation_threads = readerQuery("threads:get_conversation_threads", {
  args: {
    p_updated_after: v.optional(v.union(v.null(), v.string())),
    p_cursor_thread_id: v.optional(v.union(v.null(), v.string())),
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    const updatedAfter = optionalTimestampArg(args.p_updated_after);
    const cursorId = optionalUuidArg(args.p_cursor_thread_id) ?? "";
    let threads: Doc<"conversation_threads">[];
    if (updatedAfter === undefined) {
      threads = await ctx.db
        .query("conversation_threads")
        .withIndex("by_couple_id_updated_at_id", (q) => q.eq("couple_id", coupleId))
        .take(THREAD_PAGE_SIZE);
    } else {
      threads = await ctx.db
        .query("conversation_threads")
        .withIndex("by_couple_id_updated_at_id", (q) =>
          q.eq("couple_id", coupleId).eq("updated_at", updatedAfter).gt("id", cursorId))
        .take(THREAD_PAGE_SIZE);
      if (threads.length < THREAD_PAGE_SIZE) {
        threads.push(...(await ctx.db
          .query("conversation_threads")
          .withIndex("by_couple_id_updated_at_id", (q) => q.eq("couple_id", coupleId).gt("updated_at", updatedAfter))
          .take(THREAD_PAGE_SIZE - threads.length)));
      }
    }

    const rows = await Promise.all(
      threads.map(async (thread) => {
        const [daily, game, memory, story, last, viewerRead] = await Promise.all([
          thread.kind === "daily_question"
            ? ctx.db.query("daily_question_threads").withIndex("by_thread_id", (q) => q.eq("thread_id", thread.id)).unique()
            : Promise.resolve(null),
          thread.kind === "game"
            ? ctx.db.query("game_threads").withIndex("by_thread_id", (q) => q.eq("thread_id", thread.id)).unique()
            : Promise.resolve(null),
          thread.kind === "memory"
            ? ctx.db.query("memory_threads").withIndex("by_thread_id", (q) => q.eq("thread_id", thread.id)).unique()
            : Promise.resolve(null),
          thread.kind === "story"
            ? ctx.db.query("story_threads").withIndex("by_thread_id", (q) => q.eq("thread_id", thread.id)).unique()
            : Promise.resolve(null),
          ctx.db
            .query("thread_messages")
            .withIndex("by_thread_id_created_at_id", (q) => q.eq("thread_id", thread.id))
            .order("desc")
            .first(),
          ctx.db
            .query("thread_read_states")
            .withIndex("by_thread_id_user_id", (q) => q.eq("thread_id", thread.id).eq("user_id", userId))
            .unique(),
        ]);
        const visible =
          thread.deleted_at === undefined &&
          thread.moderation_status === "visible" &&
          last !== null &&
          last.deleted_at === undefined &&
          last.moderation_status === "visible";
        const [available, topic, lastMedia] = await Promise.all([
          daily === null
            ? Promise.resolve(true)
            : loadQuestionRounds(ctx, coupleId, daily.question_id).then((rounds) => rounds.some(isSharedRound)),
          daily ? topicOfQuestion(ctx, daily.question_id) : Promise.resolve(null),
          visible
            ? ctx.db
                .query("thread_message_media")
                .withIndex("by_message_id_sort_order", (q) => q.eq("message_id", last.id))
                .first()
            : Promise.resolve(null),
        ]);
        const lastMediaAsset = lastMedia ? await getByUuid(ctx, "media_assets", lastMedia.media_asset_id) : null;
        return {
          thread_id: thread.id,
          couple_id: thread.couple_id,
          kind: thread.kind,
          daily_question_id: daily?.question_id ?? null,
          memory_id: memory?.memory_id ?? null,
          story_id: story?.story_id ?? null,
          game_kind: game?.game_kind ?? null,
          available: available && (thread.kind !== "game" || game !== null),
          created_by_user_id: thread.created_by_user_id,
          created_at: thread.created_at,
          updated_at: thread.updated_at,
          deleted_at: thread.deleted_at ?? null,
          moderation_status: thread.moderation_status,
          last_message_id: last?.id ?? null,
          last_message_at: last?.created_at ?? null,
          last_message_sender_user_id: last?.sender_user_id ?? null,
          last_message_deleted_at: last?.deleted_at ?? null,
          last_message_moderation_status: last?.moderation_status ?? null,
          last_message_body: visible ? last.sealed_body ?? last.body ?? null : null,
          ...(visible && last.body_revision ? { last_message_body_revision: last.body_revision } : {}),
          ...(visible && last.message_auth ? { last_message_auth: last.message_auth } : {}),
          last_message_media_type: lastMediaAsset?.media_type ?? null,
          last_message_call: visible ? callOfMessage(last, userId) : null,
          last_message_talk: visible ? talkOfMessage(last) : null,
          viewer_read_through_at: viewerRead?.last_read_message_created_at ?? null,
          viewer_read_through_message_id: viewerRead?.last_read_message_id ?? null,
          // Decided like the app icon's badge, which passes over completed calls.
          has_unread: thread.unread_for_user_id === userId,
          topic_key: topic?.key ?? null,
          private_topic: topic?.private ?? false,
        };
      }),
    );
    return rows;
  },
});

const MAX_MESSAGE_PAGE = 100;

/**
 * One page of a thread's messages, oldest first. Without a cursor it is the newest page.
 * `p_before_created_at` and `p_before_message_id` are the oldest message the app has, and
 * give the page just before it. `has_more` is true when older messages remain.
 */
export const get_thread_messages = readerQuery("threads:get_thread_messages", {
  args: {
    p_thread_id: v.string(),
    p_limit: v.number(),
    p_before_created_at: v.optional(v.union(v.null(), v.string())),
    p_before_message_id: v.optional(v.union(v.null(), v.string())),
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    if (!Number.isFinite(args.p_limit) || args.p_limit < 1) fail("23514", "limit must be 1 or more");
    const limit = Math.min(Math.floor(args.p_limit), MAX_MESSAGE_PAGE);
    const thread = await getByUuid(ctx, "conversation_threads", uuidArg(args.p_thread_id));
    if (!thread || !(await canAccessCoupleContent(ctx, userId, thread.couple_id))) return { messages: [], has_more: false };

    const beforeAt = args.p_before_created_at ? timestampArg(args.p_before_created_at) : null;
    const beforeId = args.p_before_message_id ? uuidArg(args.p_before_message_id) : "";
    const newestFirst = ctx.db
      .query("thread_messages")
      .withIndex("by_thread_id_created_at_id", (q) =>
        beforeAt === null ? q.eq("thread_id", thread.id) : q.eq("thread_id", thread.id).lte("created_at", beforeAt),
      )
      .order("desc");
    const messages = [];
    let hasMore = false;
    for await (const message of newestFirst) {
      // Messages sharing the cursor's millisecond sort by id, so skip the ones already sent.
      if (message.created_at === beforeAt && message.id >= beforeId) continue;
      if (messages.length === limit) {
        hasMore = true;
        break;
      }
      messages.push(message);
    }
    messages.reverse();
    const rows = await projectThreadMessages(ctx, thread, messages, userId);
    return { messages: rows, has_more: hasMore };
  },
});
