import { v } from "convex/values";
import { query } from "./_generated/server";
import { canAccessCoupleContent } from "./lib/access";
import { assertNoPendingAccountDeletion } from "./lib/accountDeletion";
import { requireUserId } from "./lib/auth";
import { sha256Hex } from "./lib/crypto";
import { getByUuid, type ReaderCtx } from "./lib/db";
import { refuseEncryption, requireSealed } from "./lib/encryption";
import { checkedPair } from "./lib/encryptionTrust";
import { fail } from "./lib/errors";
import { receiptMembership, requireContinuousMembership } from "./lib/operationReceipts";
import { subjectShowsChat } from "./lib/threadSummary";

const uuid = /^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$/;

/** The local outbox sometimes needs the server-assigned IDs to reconcile
 * dependent messages and joined memories. Never send the old response body. */
async function identifiers(ctx: ReaderCtx, userId: string, couple: string, kind: string, stored: unknown) {
  const decline = kind === "decline_call_with_reply";
  if (!decline && kind !== "create_memory" && kind !== "send_thread_message" && !kind.endsWith("_thread_with_message")) return {};
  if (!stored || typeof stored !== "object") return refuseEncryption();
  const result = stored as Record<string, unknown>;
  if (kind === "create_memory") {
    if (typeof result.memory_id !== "string") return refuseEncryption();
    const memory = await getByUuid(ctx, "memories", result.memory_id);
    if (!memory || memory.couple_id !== couple || memory.deleted_at || memory.moderation_status !== "visible") {
      return { unavailable: true };
    }
    return { memory_id: memory.id };
  }
  const call = decline ? result.call_id : undefined;
  if (decline && (typeof call !== "string" || !uuid.test(call))) return refuseEncryption();
  const route = typeof call === "string" ? { call_id: call } : {};
  const messageId = decline ? result.reply_message_id : result.message_id;
  if (typeof result.thread_id !== "string") return refuseEncryption();
  // The callee could still dismiss the ring while the couple's subscription was paused.
  // In this case the operation succeeded but no reply was sent.
  if (decline && messageId === null) return { ...route, thread_id: result.thread_id };
  if (typeof messageId !== "string") return refuseEncryption();
  const message = await getByUuid(ctx, "thread_messages", messageId);
  const thread = await getByUuid(ctx, "conversation_threads", result.thread_id);
  if (!message || message.deleted_at || message.moderation_status !== "visible" ||
      message.sender_user_id !== userId || message.couple_id !== couple || message.edited_at ||
      (decline && (!message.sealed_body || message.body_revision !== messageId || message.message_auth?.route !== `call:${call}` ||
        (message.reply_to_message_id !== undefined && message.reply_to_message_id !== call))) ||
      !thread || thread.couple_id !== couple || thread.id !== message.thread_id ||
      message.view_once === "expired" || message.view_once === "opened" || !await subjectShowsChat(ctx, thread)) {
    return { ...route, unavailable: true };
  }
  const links = await ctx.db.query("thread_message_media")
    .withIndex("by_message_id_sort_order", q => q.eq("message_id", message.id)).take(10);
  return { ...route, message_id: message.id, thread_id: thread.id, media_asset_ids: links.map(row => row.media_asset_id) };
}

/** Resolve a lost acknowledgment without authorizing another write.
 * Absence only means there is no retained row. */
export const was_committed = query({
  args: {
    client_operation_id: v.string(), client_id: v.string(), client_sequence: v.number(),
    operation_kind: v.string(), couple_id: v.union(v.string(), v.null()), proof: v.string(),
    previous_epoch_id: v.optional(v.string()),
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const { client_operation_id: id, client_id: client, client_sequence: sequence,
      operation_kind: kind, couple_id: coupleId } = args;
    if (!uuid.test(id) || !uuid.test(client) || (coupleId !== null && !uuid.test(coupleId)) ||
        !Number.isSafeInteger(sequence) || sequence <= 0 || !/^[a-z0-9_]{1,120}$/.test(kind)) return refuseEncryption();
    const previous = args.previous_epoch_id;
    if (previous !== undefined && (!coupleId || !uuid.test(previous))) return refuseEncryption();
    const revision = await sha256Hex([
      "receipt1", userId, coupleId ?? "-", id, client, sequence, kind, ...(previous ? [previous] : []),
    ].join("\n"));
    await requireSealed(ctx, args.proof, {
      userId, coupleId, kind: "operation_receipt", object: id, revision, audience: coupleId ? "s" : "p", maxBytes: 0,
    });
    if (coupleId) {
      const pair = await checkedPair(ctx, userId);
      if (pair.couple.id !== coupleId || !await canAccessCoupleContent(ctx, userId, coupleId)) return refuseEncryption();
      if (previous) await requireContinuousMembership(ctx, userId, coupleId, previous);
    } else {
      await assertNoPendingAccountDeletion(ctx, userId);
    }
    const membership = await receiptMembership(ctx, userId, args);
    if (!membership || membership.coupleId !== coupleId) return refuseEncryption();
    const row = await ctx.db.query("client_operations").withIndex("by_user_id_client_operation_id",
      q => q.eq("user_id", userId).eq("client_operation_id", id)).unique();
    if (!row) return { committed: false };
    // A pre-stamp receipt cannot prove the original audience. Do not try to
    // infer it from cached content, today's pairing, or a client claim.
    const tag = "r1:" + membership.stamp + ":";
    if (row.client_id !== client || row.client_sequence !== sequence || row.operation_kind !== kind ||
        (row.response_hash?.startsWith("r1:") && !row.response_hash.startsWith(tag))) return refuseEncryption();

    // A reunion can restore the same couple and even the same membership
    // rows. Reject a receipt from before that boundary, including for a
    // personal draft followed by a pairing and another separation.
    const changed = await ctx.db.query("relationship_sync_events")
      .withIndex("by_user_id_created_at_id", q => q.eq("user_id", userId).gte("created_at", row.created_at))
      .filter(q => q.and(q.gt(q.field("_creationTime"), row._creationTime), q.or(
        q.eq(q.field("event_kind"), "relationship_started"),
        q.eq(q.field("event_kind"), "relationship_ended"),
        q.eq(q.field("event_kind"), "relationship_deleted"),
      ))).first();
    if (changed) return refuseEncryption();
    // Only the current signer, matching operation and continuous membership
    // reach this result. Leave the prior write intact. Its author can inspect
    // a stopped draft locally without sending a second copy.
    if (row.status !== "succeeded" || !row.completed_at || !/^p1:[a-f0-9]{64}$/.test(row.request_hash) ||
        !row.response_hash?.startsWith(tag) || !/^[a-f0-9]{64}$/.test(row.response_hash.slice(tag.length))) {
      return fail("42501", "operation receipt unavailable");
    }
    return { committed: true, ...coupleId ? await identifiers(ctx, userId, coupleId, kind, row.stored_response) : {} };
  },
});
