import { v } from "convex/values";
import { mutation } from "./lib/functions";
import { getCurrentEntitledCoupleId, listActiveMembers } from "./lib/access";
import { requireUserId } from "./lib/auth";
import { withUpdatedAt } from "./lib/db";
import { fail } from "./lib/errors";
import { sealedNickname } from "./lib/profileNames";

/**
 * Sets what the caller calls their partner, or clears it with null, an empty string or only spaces.
 * The nickname is a personal envelope: the partner never reads it, and neither does the server.
 * Fails with `42501` when the caller has no partner. Returns the stored envelope and its revision.
 */
export const set_partner_nickname = mutation({
  // A personal envelope bound to the couple and this revision.
  args: { p_nickname: v.union(v.null(), v.string()), p_nickname_revision: v.optional(v.string()) },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    const members = await listActiveMembers(ctx, coupleId);
    const member = members.find((row) => row.user_id === userId);
    if (!member || !members.some((row) => row.user_id !== userId)) {
      return fail("42501", "a partner is required to set a nickname");
    }
    const sealed = await sealedNickname(ctx, userId, coupleId, {
      nickname: args.p_nickname, revision: args.p_nickname_revision,
    });
    if (member.partner_nickname !== sealed.partner_nickname || member.nickname_revision !== sealed.nickname_revision) {
      await ctx.db.patch(member._id, withUpdatedAt(sealed));
    }
    return { partner_nickname: sealed.partner_nickname ?? null, nickname_revision: sealed.nickname_revision ?? null };
  },
});
