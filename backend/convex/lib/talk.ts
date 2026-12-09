import { internal } from "../_generated/api";
import type { Doc } from "../_generated/dataModel";
import { listActiveMembers } from "./access";
import type { ReaderCtx, WriterCtx } from "./db";
import { addMs, nowIso } from "./time";
import { coupleChatThread } from "./threadSubjects";
import { refreshThreadSummary } from "./threadSummary";

// "Want to talk?": an ask is a row in the couple chat with `talk` set (`talk.ts`). It waits for the
// partner, and counts on their app icon, until they answer with a time, a call between the two
// connects, or `TALK_ASK_MS` passes. See docs/features/calling.md.

/** How long an ask stays open. A mutation scheduled at the ask expires it, since a query cannot read the clock. */
export const TALK_ASK_MS = 2 * 3_600_000;
/** "In 10 min" plans the call this long after the answer. */
export const TALK_SOON_MS = 10 * 60_000;
/** The latest a "Tonight" answer may pick, counted from the answer. */
export const TALK_LATEST_MS = 24 * 3_600_000;

export type TalkRecord = NonNullable<Doc<"thread_messages">["talk"]>;

/** An ask to talk as the app reads it on its chat row, or null for any other row. */
export function talkOfMessage(message: Doc<"thread_messages">) {
  if (!message.talk) return null;
  return {
    state: message.talk.state,
    expires_at: message.talk.expires_at,
    answer: message.talk.answer ?? null,
    planned_for: message.talk.planned_for ?? null,
    deliver_at: message.talk.deliver_at ?? null,
  };
}

/**
 * The asks still open in the couple chat, found directly through `by_couple_id_talk_state` so
 * answering a call never scans recent chat messages.
 */
export async function openTalksOfCouple(ctx: ReaderCtx, coupleId: string, _now: string): Promise<Doc<"thread_messages">[]> {
  const rows = await ctx.db
    .query("thread_messages")
    .withIndex("by_couple_id_talk_state", (q) => q.eq("couple_id", coupleId).eq("talk.state", "asked"))
    .collect();
  return rows.filter((message) => message.deleted_at === undefined);
}

/**
 * Closes an open ask with `talk`, refreshes its chat, and lowers the badge on the phones of the
 * partner it waited for. The badge push goes from `talk.ts`, so this file stays out of the badge
 * code's import graph.
 */
export async function closeTalk(ctx: WriterCtx, message: Doc<"thread_messages">, talk: TalkRecord): Promise<void> {
  await ctx.db.patch(message._id, { talk });
  await refreshThreadSummary(ctx, message.thread_id);
  const waiting = (await listActiveMembers(ctx, message.couple_id)).find((member) => member.user_id !== message.sender_user_id);
  if (waiting) await ctx.scheduler.runAfter(0, internal.talk.refresh_badge, { user_id: waiting.user_id });
}

/** A call between the partners connected, so every open ask in their chat is answered. */
export async function answerOpenTalks(ctx: WriterCtx, coupleId: string): Promise<void> {
  const now = nowIso();
  for (const message of await openTalksOfCouple(ctx, coupleId, now)) {
    await closeTalk(ctx, message, { ...message.talk!, state: "answered", answer: "call", answered_at: now });
  }
}
