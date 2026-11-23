import { v } from "convex/values";
import { internal } from "./_generated/api";
import { internalAction, internalQuery } from "./_generated/server";
import { getByUuid } from "./lib/db";
import { signRelayRevocation } from "./lib/liveTicket";

/** Waits before each retry of a failed revocation, about 6 minutes in all. */
const RETRY_DELAYS_MS = [5_000, 30_000, 120_000, 240_000];

/** True while the couple is still ended by the end that scheduled the revocation. */
export const couple_still_ended = internalQuery({
  args: { couple_id: v.string(), ended_at: v.string() },
  handler: async (ctx, args): Promise<boolean> => {
    const couple = await getByUuid(ctx, "couples", args.couple_id);
    return couple?.status === "ended" && couple.ended_at === args.ended_at;
  },
});

/**
 * Closes the couple's live drawing, game and call rooms on the relay when their relationship
 * ends (`endRelationshipForPair`), so no socket opened before the end keeps passing messages.
 * A failure tries again a few times, unless the couple was brought back meanwhile. Each socket
 * ends on its own within 10 minutes regardless.
 */
export const revoke_couple = internalAction({
  args: {
    couple_id: v.string(),
    ended_at: v.string(),
    /** When the first try ran, after the end committed. Retries sign the same time. */
    revoked_at: v.optional(v.number()),
    attempt: v.optional(v.number()),
  },
  handler: async (ctx, args): Promise<null> => {
    // Not `ended_at`: a ticket mutation that started after the end began could still commit first.
    // Taken before the check below, so a couple brought back after the check keeps its new tickets.
    const revokedAt = args.revoked_at ?? Date.now();
    if (!(await ctx.runQuery(internal.liveRelay.couple_still_ended, { couple_id: args.couple_id, ended_at: args.ended_at }))) {
      return null;
    }
    let failure: string;
    try {
      const signed = await signRelayRevocation(args.couple_id, revokedAt);
      if (!signed) return null;
      const response = await fetch(signed.url, { method: "POST", headers: { Authorization: `Bearer ${signed.token}` } });
      if (response.ok) return null;
      failure = `status ${response.status}`;
    } catch (error) {
      failure = error instanceof Error ? error.message : String(error);
    }
    const attempt = args.attempt ?? 0;
    const delay = RETRY_DELAYS_MS[attempt];
    if (delay === undefined) {
      console.error(`[live-relay] revoking couple ${args.couple_id} failed every try: ${failure}`);
      return null;
    }
    console.warn(`[live-relay] revoking couple ${args.couple_id} failed (${failure}), trying again`);
    await ctx.scheduler.runAfter(delay, internal.liveRelay.revoke_couple, {
      ...args,
      revoked_at: revokedAt,
      attempt: attempt + 1,
    });
    return null;
  },
});
