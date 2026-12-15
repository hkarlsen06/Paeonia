import { readerQuery } from "./lib/protectedReader";
import { v } from "convex/values";
import { mutation } from "./lib/functions";
import { getCurrentEntitledCoupleId } from "./lib/access";
import { requireUserId } from "./lib/auth";
import { clientOperationArgs } from "./lib/clientOperationArgs";
import { coupleReactionsChangedAfter, setReaction } from "./lib/reactions";
import { reactionTargetKind } from "./lib/validators";

/**
 * Sets the caller's emoji reaction to one thing, or takes it back with a sealed empty string. `p_kind`
 * says what `p_target_id` is: a story, a memory, a widget drawing revision, a finished game creation,
 * or an answer or message in a question chat. Each person has one reaction per thing, and a new
 * emoji replaces the old one. `lib/reactions.ts` has the access rule of each kind. A first reaction
 * to something the partner made sends one gentle push (see `notifyOfReaction`), except in the chat.
 */
export const set_reaction = mutation({
  args: {
    p_kind: reactionTargetKind,
    p_target_id: v.string(),
    p_emoji: v.union(v.null(), v.string()),
    p_operation: v.optional(v.object(clientOperationArgs)),
  },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    await setReaction(ctx, userId, args.p_kind, args.p_target_id, args.p_emoji, args.p_operation);
    return null;
  },
});

/**
 * The caller's couple's reactions on stories, memories, widget drawings and game creations that
 * changed after `p_after`, oldest change first, a page at a time. A taken back reaction comes with
 * a null `emoji`. The app keeps what it got, subscribes again from `next_cursor` while a page read
 * something, and looks a thing up by `target_kind` and `target_id`. Reactions in a question chat
 * come with the chat's own rows instead. Fails with `42501` without an entitled couple.
 */
export const get_reactions = readerQuery("reactions:get_reactions", {
  args: { p_after: v.optional(v.union(v.null(), v.string())) },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);
    return { couple_id: coupleId, ...(await coupleReactionsChangedAfter(ctx, coupleId, args.p_after ?? null)) };
  },
});
