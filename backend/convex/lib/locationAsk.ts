import { internal } from "../_generated/api";
import type { Doc } from "../_generated/dataModel";
import { listActiveMembers } from "./access";
import type { ReaderCtx, WriterCtx } from "./db";
import { locationPreference } from "./locationPause";
import { listActiveUserDevices } from "./notifications";
import { hasReadThrough, refreshThreadSummary } from "./threadSummary";

// "Ask for location": an ask is a row in the couple chat with `location_ask` set (`locationAsk.ts`).
// It waits for the partner, and counts on their app icon, until they turn sharing on, say "Not now",
// or `LOCATION_ASK_MS` passes. The asker never learns of a "Not now": to them the ask stays open and
// then runs out, the same as one nobody saw. Only the partner's own view carries `declined`.

/** How long an ask stays open. A mutation scheduled at the ask expires it, since a query cannot read the clock. */
export const LOCATION_ASK_MS = 24 * 3_600_000;
/**
 * How long after an ask's end the same person can ask again. It counts from `expires_at`, whatever
 * the partner did, because a date that moved with a "Not now" would give it away.
 */
export const LOCATION_ASK_AGAIN_MS = 7 * 24 * 3_600_000;

/** An ask for location as `viewerId` reads it on its chat row, or null for any other row. */
export function locationAskOfMessage(message: Doc<"thread_messages">, viewerId: string) {
  const ask = message.location_ask;
  if (!ask) return null;
  const declined = ask.state === "asked" && ask.declined_at !== undefined && message.sender_user_id !== viewerId;
  return { state: declined ? ("declined" as const) : ask.state, expires_at: ask.expires_at };
}

/** Whether the ask still waits for the partner's answer. */
export function locationAskWaits(message: Doc<"thread_messages">): boolean {
  return message.location_ask?.state === "asked" && message.location_ask.declined_at === undefined;
}

/**
 * The couple's newest asks, newest first. One person asks at most once in `LOCATION_ASK_MS` +
 * `LOCATION_ASK_AGAIN_MS`, so ten hold every ask that is open or still keeps someone from asking.
 */
export async function recentLocationAsks(ctx: ReaderCtx, coupleId: string): Promise<Doc<"thread_messages">[]> {
  return await ctx.db
    .query("thread_messages")
    .withIndex("by_couple_id_location_ask_expires_at", (q) =>
      q.eq("couple_id", coupleId).gt("location_ask.expires_at", ""))
    .order("desc")
    .take(10);
}

/**
 * The chat where the partner's open ask waits for `userId`, until they read it or answer it. It is
 * read from the ask and never kept on the chat's row: the row holds one person's unread mark, and
 * the asker can have a message there they have not read. Someone who shares has no ask waiting, so
 * the asker's own badge never reads the ask, and a "Not now" does not make it count again.
 */
export async function chatWithWaitingAsk(ctx: ReaderCtx, coupleId: string, userId: string): Promise<string | null> {
  if ((await locationPreference(ctx, coupleId, userId))?.is_enabled) return null;
  const ask = (await recentLocationAsks(ctx, coupleId)).find((row) => row.sender_user_id !== userId && locationAskWaits(row));
  if (!ask) return null;
  const read = await ctx.db
    .query("thread_read_states")
    .withIndex("by_thread_id_user_id", (q) => q.eq("thread_id", ask.thread_id).eq("user_id", userId))
    .unique();
  return hasReadThrough(read, ask) ? null : ask.thread_id;
}

/**
 * Changes an ask and lowers the badge on the phones of the partner it waited for. Every change but a
 * "Not now" refreshes its chat, also when it ends an ask the partner declined. A write to the chat's
 * row reaches the asker's phone, so a "Not now" makes none.
 */
export async function patchLocationAsk(
  ctx: WriterCtx,
  message: Doc<"thread_messages">,
  change: Partial<NonNullable<Doc<"thread_messages">["location_ask"]>>,
): Promise<void> {
  const waited = locationAskWaits(message);
  await ctx.db.patch(message._id, { location_ask: { ...message.location_ask!, ...change } });
  if (change.declined_at === undefined) await refreshThreadSummary(ctx, message.thread_id);
  if (!waited) return;
  const partner = (await listActiveMembers(ctx, message.couple_id)).find((member) => member.user_id !== message.sender_user_id);
  if (partner) await ctx.scheduler.runAfter(0, internal.talk.refresh_badge, { user_id: partner.user_id });
}

/**
 * `userId` turned location sharing on or off. On accepts the partner's ask, also one they said "Not
 * now" to earlier that day. Off ends the ask they made themselves, because sharing goes both ways.
 */
export async function settleLocationAsks(ctx: WriterCtx, coupleId: string, userId: string, isEnabled: boolean): Promise<void> {
  for (const message of await recentLocationAsks(ctx, coupleId)) {
    if (message.location_ask?.state !== "asked" || (message.sender_user_id === userId) === isEnabled) continue;
    await patchLocationAsk(ctx, message, { state: isEnabled ? "accepted" : "expired" });
  }
}

/** Whether one of the person's phones has an app that shows the ask. An older one lists it as a photo. */
export async function takesLocationAsks(ctx: ReaderCtx, userId: string): Promise<boolean> {
  return (await listActiveUserDevices(ctx, userId)).some((device) => device.takes_location_asks === true);
}
