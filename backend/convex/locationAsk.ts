import { v } from "convex/values";
import { internal } from "./_generated/api";
import type { Doc } from "./_generated/dataModel";
import { internalMutation, query } from "./_generated/server";
import { getCurrentEntitledCoupleId, listActiveMembers } from "./lib/access";
import { assertNoPendingAccountDeletion } from "./lib/accountDeletion";
import { requireUserId } from "./lib/auth";
import { coupleChatThreadId } from "./lib/calls";
import { getByUuid, type ReaderCtx } from "./lib/db";
import { coupleChatDeepLink } from "./lib/deepLinks";
import { fail } from "./lib/errors";
import { mutation } from "./lib/functions";
import { uuidArg } from "./lib/ids";
import {
  LOCATION_ASK_AGAIN_MS, LOCATION_ASK_MS, locationAskOfMessage, patchLocationAsk, recentLocationAsks, takesLocationAsks,
} from "./lib/locationAsk";
import { isSharingUnpaused, locationPreference } from "./lib/locationPause";
import { enqueueNotificationForUser } from "./lib/notifications";
import { refreshThreadSummary } from "./lib/threadSummary";
import { addMs, nowIso } from "./lib/time";

// "Ask for location" on the Us tab. Someone who shares asks a partner who does not. The partner
// answers by turning sharing on themselves, with their own signed consent (`location.ts`), or with
// "Not now", which the asker never hears about (lib/locationAsk.ts).

const nextAskAt = (ask: Doc<"thread_messages">) => addMs(ask.location_ask!.expires_at, LOCATION_ASK_AGAIN_MS);

/** The asker's partner while an ask makes sense: the asker shares now and the partner has sharing off. */
async function partnerToAsk(ctx: ReaderCtx, coupleId: string, userId: string): Promise<string | null> {
  const partner = (await listActiveMembers(ctx, coupleId)).find((member) => member.user_id !== userId);
  if (!partner || !isSharingUnpaused(await locationPreference(ctx, coupleId, userId))) return null;
  // A paused partner still has sharing on. Nothing here tells the asker about the pause.
  if ((await locationPreference(ctx, coupleId, partner.user_id))?.is_enabled) return null;
  return (await takesLocationAsks(ctx, partner.user_id)) ? partner.user_id : null;
}

/**
 * What the Us tab shows about asking: whether an ask can be made at all, whether the caller's own ask
 * is open, and when they can ask again. The app compares `next_ask_at` with its own clock.
 */
export const get_location_ask = query({
  args: {},
  handler: async (ctx) => {
    const userId = await requireUserId(ctx);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    const last = (await recentLocationAsks(ctx, coupleId)).find((message) => message.sender_user_id === userId);
    return {
      can_ask: (await partnerToAsk(ctx, coupleId, userId)) !== null,
      is_open: last?.location_ask?.state === "asked",
      next_ask_at: last ? nextAskAt(last) : null,
    };
  },
});

/**
 * Asks the partner to share their location: writes the ask in the couple chat with the id the app
 * proposes and alerts the partner. While the caller's last ask is open, or ended less than
 * `LOCATION_ASK_AGAIN_MS` ago, it fails with 55000. Sending the same id again changes nothing.
 */
export const ask_for_location = mutation({
  args: { p_message_id: v.string() },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const messageId = uuidArg(args.p_message_id);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    await assertNoPendingAccountDeletion(ctx, userId);
    const existing = await getByUuid(ctx, "thread_messages", messageId);
    if (existing) {
      if (!existing.location_ask || existing.sender_user_id !== userId || existing.couple_id !== coupleId) {
        return fail("23505", "message id is already used");
      }
      return null;
    }
    const partnerId = await partnerToAsk(ctx, coupleId, userId);
    if (partnerId === null) return fail("55000", "the partner cannot be asked for their location now");
    const now = nowIso();
    const last = (await recentLocationAsks(ctx, coupleId)).find((message) => message.sender_user_id === userId);
    if (last && nextAskAt(last) > now) return fail("55000", "it is too soon to ask for location again");

    const threadId = await coupleChatThreadId(ctx, coupleId, userId);
    const expiresAt = addMs(now, LOCATION_ASK_MS);
    await ctx.db.insert("thread_messages", {
      id: messageId,
      thread_id: threadId,
      couple_id: coupleId,
      sender_user_id: userId,
      location_ask: { state: "asked", expires_at: expiresAt },
      moderation_status: "visible",
      created_at: now,
      updated_at: now,
    });
    await refreshThreadSummary(ctx, threadId);
    await ctx.scheduler.runAt(Date.parse(expiresAt), internal.locationAsk.expire_location_ask, { message_id: messageId });
    await enqueueNotificationForUser(ctx, {
      recipient_user_id: partnerId,
      kind: "location_asked",
      // One updated phone allows the ask. Only phones that can show it should invite a reply.
      reaches: (device) => device.takes_location_asks === true,
      payload: {
        type: "location_asked",
        couple_id: coupleId,
        actor_user_id: userId,
        route: "chat",
        deeplink: coupleChatDeepLink,
        thread_id: threadId,
        message_id: messageId,
        expires_at: expiresAt,
      },
      dedupe_key: `location_asked:${messageId}`,
      apns_collapse_id: `location-ask:${messageId}`,
    });
    return null;
  },
});

/**
 * The partner says "Not now". Only their own chat shows it, and nothing is sent to the asker.
 * Declining an ask that was declined, answered or ran out changes nothing.
 */
export const decline_location_ask = mutation({
  args: { p_message_id: v.string() },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    await assertNoPendingAccountDeletion(ctx, userId);
    const message = await getByUuid(ctx, "thread_messages", uuidArg(args.p_message_id));
    if (!message?.location_ask || message.couple_id !== coupleId) return fail("P0002", "ask not found");
    if (message.sender_user_id === userId) return fail("42501", "only the partner can answer an ask for location");
    if (locationAskOfMessage(message, userId)?.state === "asked") {
      await patchLocationAsk(ctx, message, { declined_at: nowIso() });
    }
    return null;
  },
});

/** Ends an ask at its time, also one the partner declined, so both look the same to the asker. */
export const expire_location_ask = internalMutation({
  args: { message_id: v.string() },
  handler: async (ctx, args) => {
    const message = await getByUuid(ctx, "thread_messages", args.message_id);
    if (message?.location_ask?.state === "asked") await patchLocationAsk(ctx, message, { state: "expired" });
    return null;
  },
});
