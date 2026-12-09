import { v } from "convex/values";
import type { Doc } from "./_generated/dataModel";
import { internalMutation } from "./_generated/server";
import { getCurrentEntitledCoupleId, listActiveMembers } from "./lib/access";
import { assertNoPendingAccountDeletion } from "./lib/accountDeletion";
import { requireUserId } from "./lib/auth";
import { queueBadgeUpdate } from "./lib/badges";
import { createPlanFromTalk } from "./lib/callPlans";
import { coupleChatThreadId } from "./lib/calls";
import { resolveMemberStreakTimeZone } from "./lib/streakDeadlines";
import { getByUuid } from "./lib/db";
import { coupleChatDeepLink } from "./lib/deepLinks";
import { fail } from "./lib/errors";
import { mutation } from "./lib/functions";
import { optionalTimestampArg, uuidArg } from "./lib/ids";
import { enqueueNotificationForUser } from "./lib/notifications";
import { consumeRateLimit } from "./lib/rateLimits";
import { closeTalk, openTalksOfCouple, TALK_ASK_MS, TALK_LATEST_MS, TALK_SOON_MS, talkOfMessage } from "./lib/talk";
import { refreshThreadSummary } from "./lib/threadSummary";
import { addMs, nowIso } from "./lib/time";
import { internal } from "./_generated/api";

// "Want to talk?" (docs/features/calling.md). An ask is a row in the couple chat. The partner answers it
// with a call, "In 10 min" or a time tonight, and it expires after `TALK_ASK_MS` (lib/talk.ts).

const TALK_NOT_OPEN = "talk_not_open";

/** The ask as `ask_to_talk` and `answer_talk` return it, the same fields its chat row has. */
function askView(message: Doc<"thread_messages">) {
  return {
    message_id: message.id,
    thread_id: message.thread_id,
    sender_user_id: message.sender_user_id,
    created_at: message.created_at,
    talk: talkOfMessage(message),
  };
}

/**
 * Asks the partner to talk: writes the ask in the couple chat with the id the app proposes and sends
 * the partner an alert with Now, In 10 min and Tonight. With `p_deliver_at`, from the night
 * question's "Ask to talk then", the alert waits until that time, within `TALK_LATEST_MS`, and the
 * ask stays open for `TALK_ASK_MS` after it. While the caller already has an open ask, it returns
 * that one and sends nothing, so asking again never sends a second alert. Sending the same id again
 * returns the ask as it is now.
 */
export const ask_to_talk = mutation({
  args: { p_message_id: v.string(), p_deliver_at: v.optional(v.union(v.null(), v.string())) },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const messageId = uuidArg(args.p_message_id);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    await assertNoPendingAccountDeletion(ctx, userId);
    const existing = await getByUuid(ctx, "thread_messages", messageId);
    if (existing) {
      if (existing.talk === undefined || existing.sender_user_id !== userId || existing.couple_id !== coupleId) {
        return fail("23505", "message id is already used");
      }
      return askView(existing);
    }
    const partner = (await listActiveMembers(ctx, coupleId)).find((member) => member.user_id !== userId);
    if (!partner) return fail("42501", "partner is required");
    const now = nowIso();
    const deliverAt = optionalTimestampArg(args.p_deliver_at) ?? now;
    if (deliverAt < now || deliverAt > addMs(now, TALK_LATEST_MS)) return fail("23514", "the time must be within a day");
    const open = (await openTalksOfCouple(ctx, coupleId, now)).find((message) => message.sender_user_id === userId);
    if (open) return askView(open);
    await consumeRateLimit(ctx, "talkAsk", userId);

    const threadId = await coupleChatThreadId(ctx, coupleId, userId);
    const expiresAt = addMs(deliverAt, TALK_ASK_MS);
    const waits = deliverAt > now;
    await ctx.db.insert("thread_messages", {
      id: messageId,
      thread_id: threadId,
      couple_id: coupleId,
      sender_user_id: userId,
      talk: { state: "asked", expires_at: expiresAt, deliver_at: waits ? deliverAt : undefined },
      moderation_status: "visible",
      created_at: now,
      updated_at: now,
    });
    await refreshThreadSummary(ctx, threadId);
    await ctx.scheduler.runAt(Date.parse(expiresAt), internal.talk.expire_talk, { message_id: messageId });
    if (waits) await ctx.scheduler.runAt(Date.parse(deliverAt), internal.talk.deliver_talk, { message_id: messageId });
    await enqueueNotificationForUser(ctx, {
      recipient_user_id: partner.user_id,
      kind: "talk_asked",
      payload: {
        type: "talk_asked",
        couple_id: coupleId,
        actor_user_id: userId,
        route: "chat",
        deeplink: coupleChatDeepLink,
        thread_id: threadId,
        message_id: messageId,
        expires_at: expiresAt,
      },
      dedupe_key: `talk_asked:${messageId}`,
      apns_push_type: "alert",
      apns_collapse_id: `talk:${messageId}`,
      scheduled_for: deliverAt,
    });
    const message = await getByUuid(ctx, "thread_messages", messageId);
    return askView(message!);
  },
});

/**
 * The partner answers an open ask with a time: "in_10_min" plans the call ten minutes from now, and
 * "tonight" at `p_planned_for`, which the answerer picked on their own clock and which must be
 * ahead and within `TALK_LATEST_MS`. The answer makes a one-off planned call on the answerer's
 * clock, whose reminder reaches both phones at the time itself (lib/callPlans.ts), and tells the
 * asker when they talk (`talk_answered`). Fails with P0002 `talk_not_open` once the ask was answered,
 * expired or is gone. Sending the same answer again returns the ask unchanged.
 */
export const answer_talk = mutation({
  args: {
    p_message_id: v.string(),
    p_answer: v.union(v.literal("in_10_min"), v.literal("tonight")),
    p_planned_for: v.optional(v.union(v.null(), v.string())),
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    await assertNoPendingAccountDeletion(ctx, userId);
    const message = await getByUuid(ctx, "thread_messages", uuidArg(args.p_message_id));
    if (!message?.talk || message.couple_id !== coupleId || message.deleted_at !== undefined) {
      return fail("P0002", TALK_NOT_OPEN);
    }
    if (message.sender_user_id === userId) return fail("42501", "only the partner can answer an ask to talk");
    const talk = message.talk;
    if (talk.state === "answered" && talk.answer === args.p_answer) return askView(message);
    const now = nowIso();
    if (talk.state !== "asked" || talk.expires_at <= now) return fail("P0002", TALK_NOT_OPEN);
    const plannedFor = args.p_answer === "in_10_min" ? addMs(now, TALK_SOON_MS) : optionalTimestampArg(args.p_planned_for);
    if (plannedFor === undefined) return fail("22023", "a time is required");
    if (plannedFor <= now || plannedFor > addMs(now, TALK_LATEST_MS)) return fail("23514", "the time must be within a day");
    await closeTalk(ctx, message, { ...talk, state: "answered", answer: args.p_answer, answered_at: now, planned_for: plannedFor });
    await createPlanFromTalk(ctx, message, userId, await resolveMemberStreakTimeZone(ctx, userId), plannedFor);
    await enqueueNotificationForUser(ctx, {
      recipient_user_id: message.sender_user_id,
      kind: "talk_answered",
      payload: {
        type: "talk_answered",
        couple_id: coupleId,
        actor_user_id: userId,
        route: "chat",
        deeplink: coupleChatDeepLink,
        thread_id: message.thread_id,
        message_id: message.id,
        talk_answer: args.p_answer,
        planned_for: plannedFor,
      },
      dedupe_key: `talk_answered:${message.id}`,
    });
    return askView((await getByUuid(ctx, "thread_messages", message.id))!);
  },
});

/**
 * An ask whose alert waited reaches its time: it starts to make the chat wait for the partner and
 * counts on their app icon. Does nothing once it was answered or is gone.
 */
export const deliver_talk = internalMutation({
  args: { message_id: v.string() },
  handler: async (ctx, args) => {
    const message = await getByUuid(ctx, "thread_messages", args.message_id);
    if (message?.talk?.state !== "asked") return null;
    await refreshThreadSummary(ctx, message.thread_id);
    const waiting = (await listActiveMembers(ctx, message.couple_id)).find((member) => member.user_id !== message.sender_user_id);
    if (waiting) await ctx.scheduler.runAfter(0, internal.talk.refresh_badge, { user_id: waiting.user_id });
    return null;
  },
});

/** Expires an ask nobody answered, `TALK_ASK_MS` after it was made. Does nothing once it was answered or is gone. */
export const expire_talk = internalMutation({
  args: { message_id: v.string() },
  handler: async (ctx, args) => {
    const message = await getByUuid(ctx, "thread_messages", args.message_id);
    if (message?.talk?.state !== "asked") return null;
    await closeTalk(ctx, message, { ...message.talk, state: "expired" });
    return null;
  },
});

/** Lowers the app icon on the phones of the partner an ask waited for, once it closed (`closeTalk`). */
export const refresh_badge = internalMutation({
  args: { user_id: v.string() },
  handler: async (ctx, args) => {
    await queueBadgeUpdate(ctx, args.user_id);
    return null;
  },
});
