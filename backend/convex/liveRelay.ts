import { v } from "convex/values";
import { internal } from "./_generated/api";
import { internalAction, internalQuery, type MutationCtx } from "./_generated/server";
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
 * Closes the couple's live drawing, game, call and presence rooms on the relay when their
 * relationship ends (`endRelationshipForPair`), so no socket opened before the end keeps passing
 * messages. A failure tries again a few times, unless the couple was brought back meanwhile. Each
 * socket ends on its own within 10 minutes regardless.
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
    const failure = await postRevocation({ coupleId: args.couple_id, revokedAtMs: revokedAt });
    if (failure === null) return null;
    await tryAgain(`revoking couple ${args.couple_id}`, failure, args.attempt, (delay, attempt) =>
      ctx.scheduler.runAfter(delay, internal.liveRelay.revoke_couple, { ...args, revoked_at: revokedAt, attempt }));
    return null;
  },
});

/**
 * Closes the couple's presence room on the relay when either partner turns "Show when I'm here" on
 * or off (`set_shows_presence`), and makes it refuse the tickets signed before. The app reconnects
 * with a new ticket, which checks the setting again. A failure tries again a few times.
 */
export const revoke_presence = internalAction({
  args: {
    couple_id: v.string(),
    /** When the first try ran, after the change committed. Retries sign the same time. */
    revoked_at: v.optional(v.number()),
    attempt: v.optional(v.number()),
  },
  handler: async (ctx, args): Promise<null> => {
    const revokedAt = args.revoked_at ?? Date.now();
    const failure = await postRevocation({ coupleId: args.couple_id, revokedAtMs: revokedAt, channel: "presence" });
    if (failure === null) return null;
    await tryAgain(`revoking the presence room of couple ${args.couple_id}`, failure, args.attempt, (delay, attempt) =>
      ctx.scheduler.runAfter(delay, internal.liveRelay.revoke_presence, { ...args, revoked_at: revokedAt, attempt }));
    return null;
  },
});

/**
 * Closes every live room of the couple and makes the relay refuse the tickets signed before, when
 * the keys their frames are sealed with change: an epoch rotated or accepted, a device revoked, an
 * account enrolled or reset. The sockets reconnect, and the new tickets name the epoch current then
 * (`signLiveTicket`). Call it from the mutation that commits the change (`revokeLiveRooms`). A
 * failure tries again a few times. Each socket ends on its own within 10 minutes regardless.
 */
export const revoke_rooms = internalAction({
  args: {
    couple_id: v.string(),
    /** When the first try ran, after the change committed. Retries sign the same time. */
    revoked_at: v.optional(v.number()),
    attempt: v.optional(v.number()),
  },
  handler: async (ctx, args): Promise<null> => {
    const revokedAt = args.revoked_at ?? Date.now();
    const failure = await postRevocation({ coupleId: args.couple_id, revokedAtMs: revokedAt });
    if (failure === null) return null;
    await tryAgain(`revoking the rooms of couple ${args.couple_id}`, failure, args.attempt, (delay, attempt) =>
      ctx.scheduler.runAfter(delay, internal.liveRelay.revoke_rooms, { ...args, revoked_at: revokedAt, attempt }));
    return null;
  },
});

/** Schedules `revoke_rooms` from the mutation that changed the couple's keys, so it runs only once that commits. */
export async function revokeLiveRooms(ctx: Pick<MutationCtx, "scheduler">, coupleId: string): Promise<void> {
  await ctx.scheduler.runAfter(0, internal.liveRelay.revoke_rooms, { couple_id: coupleId });
}

/** Posts a signed revocation. Returns why it failed, or null when it went through or the relay is not configured. */
async function postRevocation(args: Parameters<typeof signRelayRevocation>[0]): Promise<string | null> {
  try {
    const signed = await signRelayRevocation(args);
    if (!signed) return null;
    const response = await fetch(signed.url, { method: "POST", headers: { Authorization: `Bearer ${signed.token}` } });
    return response.ok ? null : `status ${response.status}`;
  } catch (error) {
    return error instanceof Error ? error.message : String(error);
  }
}

/** Schedules the next try of a failed revocation, or logs that every try failed. */
async function tryAgain(
  what: string,
  failure: string,
  attempt = 0,
  schedule: (delay: number, attempt: number) => Promise<unknown>,
): Promise<void> {
  const delay = RETRY_DELAYS_MS[attempt];
  if (delay === undefined) {
    console.error(`[live-relay] ${what} failed every try: ${failure}`);
    return;
  }
  console.warn(`[live-relay] ${what} failed (${failure}), trying again`);
  await schedule(delay, attempt + 1);
}
