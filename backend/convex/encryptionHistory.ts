import { readerQuery } from "./lib/protectedReader";
import { v } from "convex/values";
import { internal } from "./_generated/api";
import { internalMutation, query } from "./_generated/server";
import { requireUserId } from "./lib/auth";
import { sha256Hex } from "./lib/crypto";
import type { ReaderCtx } from "./lib/db";
import { activeEncryptionDevice, encryptionAccount, refuseEncryption, requireSealed, verifySignature } from "./lib/encryption";
import { challengeMessage, checkedPair, checkedRequest, checkPacket } from "./lib/encryptionTrust";
import { mutation } from "./lib/functions";
import { uuidArg } from "./lib/ids";
import { releasedHistoryPage } from "./lib/releasedHistory";
import { nowIso } from "./lib/time";

async function pageAt(ctx: ReaderCtx, grant: string, page: number) {
  if (!Number.isSafeInteger(page) || page < 0 || page >= 2048 || grant !== uuidArg(grant)) return refuseEncryption();
  return ctx.db.query("encryption_history_pages")
    .withIndex("by_grant_page", q => q.eq("grant_id", grant).eq("page", page)).unique();
}

export const released_page = readerQuery("encryptionHistory:released_page", {
  args: { id: v.string(), cursor: v.optional(v.string()) },
  handler: async (ctx, { id, cursor }) => {
    const approverId = await requireUserId(ctx);
    const { request } = await checkedRequest(ctx, id);
    if (request.approver_id !== approverId || request.scope === "personal" || !request.couple_id ||
      request.approval || (cursor?.length ?? 0) > 4096) return refuseEncryption();
    return releasedHistoryPage(ctx, {
      coupleId: request.couple_id, approverId, requesterId: request.user_id, cursor: cursor ?? null,
    });
  },
});

/** Each packet contains item-specific keys under a random grant key. Only the HPKE
 * approval contains that key. The ordinary shared history key cannot open these packets. */
export const store_page = mutation({
  args: {
    id: v.string(), device_id: v.string(), grant_id: v.string(), page: v.number(),
    packet: v.string(), signature: v.string(),
  },
  handler: async (ctx, { id, device_id, grant_id, page, packet, signature }) => {
    const approver = await requireUserId(ctx);
    const { request } = await checkedRequest(ctx, id);
    if (request.scope === "personal" || approver !== request.approver_id || request.approval ||
        !request.couple_id) return refuseEncryption();
    const device = await activeEncryptionDevice(ctx, approver, uuidArg(device_id), request.approver_archive_id);
    const existing = await pageAt(ctx, grant_id, page);
    checkPacket(packet, 32_768);
    const transcript = ["history1", challengeMessage(request), device.id, grant_id, page, await sha256Hex(packet)].join(".");
    await verifySignature(device.signing_key, transcript, signature);
    if (existing) {
      if (existing.request_id !== id || existing.packet !== packet) return refuseEncryption();
      return null;
    }
    if (page > 0 && (await pageAt(ctx, grant_id, page - 1))?.request_id !== id) return refuseEncryption();
    await ctx.db.insert("encryption_history_pages", {
      user_id: request.user_id, couple_id: request.couple_id, request_id: id,
      grant_id, page, packet, expires_at: request.expires_at,
    });
    return null;
  },
});

/** The requester verifies all parts before replacing the vault. After the claim, only the
 * signed-in owner inside the same relationship can fetch the committed history again. */
export const read_page = query({
  args: { grant_id: v.string(), page: v.number() },
  handler: async (ctx, { grant_id, page }) => {
    const owner = await requireUserId(ctx);
    const { couple, own } = await checkedPair(ctx, owner);
    const part = await pageAt(ctx, grant_id, page);
    if (!part || part.user_id !== owner || part.couple_id !== couple.id) return refuseEncryption();
    if (own.history_id !== grant_id && own.history_update?.grant_id !== grant_id) {
      const { request } = await checkedRequest(ctx, part.request_id);
      if (request.scope === "personal" || request.user_id !== owner || request.history_id !== grant_id ||
          !request.approval) return refuseEncryption();
    }
    return { packet: part.packet };
  },
});

/** A verified phone may ask again for items released since its last approval.
 * The grant is sealed to that user's existing archive. Neither party changes
 * keys, installs a device or gives the other access to a personal archive. */
export const accept_history = mutation({
  args: { id: v.string(), receipt: v.string() },
  handler: async (ctx, { id, receipt }) => {
    const userId = await requireUserId(ctx);
    const { request, account } = await checkedRequest(ctx, id);
    if (request.scope !== "history" || request.user_id !== userId || !request.approval || !request.approved_by ||
        !request.couple_id || !request.epoch_id) return refuseEncryption();
    await activeEncryptionDevice(ctx, request.approver_id, request.approved_by, request.approver_archive_id);
    const header = await requireSealed(ctx, receipt, {
      userId, coupleId: null, audience: "p", kind: "accepted_history", revision: id, maxBytes: 131_072,
      object: [request.couple_id, request.epoch_id, request.history_id ?? "-"].join(":"),
    });
    if (header.device !== request.device.id) return refuseEncryption();
    const previous = account.history_update?.grant_id;
    if (previous) await ctx.scheduler.runAfter(0, internal.encryptionHistory.prune_grant, { id: previous });
    await ctx.db.patch(account._id, {
      history_update: { couple_id: request.couple_id, grant_id: request.history_id, receipt },
    });
    await ctx.db.patch(request._id, { consumed_at: nowIso(), approval: undefined });
    // A response to a competing old request must never roll back this grant.
    const siblings = await ctx.db.query("encryption_requests")
      .withIndex("by_user_id", q => q.eq("user_id", userId)).order("desc").take(8);
    for (const pending of siblings) {
      if (!pending.consumed_at && pending.scope === "history") await ctx.db.delete(pending._id);
    }
    return null;
  },
});

/** Retire a previously claimed grant in bounded writes. Unclaimed packets
 * already have a short expiration handled by the ordinary retention sweep. */
export const prune_grant = internalMutation({
  args: { id: v.string() },
  handler: async (ctx, { id }) => {
    const pages = await ctx.db.query("encryption_history_pages")
      .withIndex("by_grant_page", q => q.eq("grant_id", id)).take(40);
    if (!pages.length) return;
    const account = await encryptionAccount(ctx, pages[0].user_id);
    if (account?.history_id === id || account?.history_update?.grant_id === id) return;
    for (const page of pages) await ctx.db.delete(page._id);
    if (pages.length === 40) await ctx.scheduler.runAfter(1000, internal.encryptionHistory.prune_grant, { id });
  },
});
