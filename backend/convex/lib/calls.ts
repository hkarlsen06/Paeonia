import { internal } from "../_generated/api";
import type { Doc } from "../_generated/dataModel";
import { findCurrentCouple } from "./access";
import type { ReaderCtx, WriterCtx } from "./db";
import { getByUuid } from "./db";
import { markPlansTalked } from "./callPlans";
import { coupleChatDeepLink } from "./deepLinks";
import { newUuid } from "./ids";
import { enqueueNotificationForUser } from "./notifications";
import { coupleChatThread } from "./threadSubjects";
import { nowIso } from "./time";
import { refreshThreadSummary } from "./threadSummary";
import { GAME_KINDS } from "./validators";

// A couple's live call. The `calls` row exists only while the call rings or runs, and every way a
// call ends goes through `endCall`, which deletes the row and leaves the call's row in the couple
// chat. See docs/features/calling.md.

/** How long a call rings before it ends as missed. */
export const RING_MS = 45_000;
/** How long an answered call must run before it counts toward the couple's streak. */
export const CALL_STREAK_MIN_MS = 60_000;
/**
 * A running call ends when one member has sent no heartbeat for this long. The partner's phone
 * waits 60 seconds for a phone that went quiet to come back, and the quiet phone's last beat may be
 * one 25-second interval older than that wait. Allow five more seconds for delivery.
 */
export const HEARTBEAT_TIMEOUT_MS = 90_000;
/**
 * A running call ends this long after the answer, as completed. Couples fall asleep on a call, so it
 * is longer than a night. Without it a call and its TURN credentials could run for ever.
 */
export const MAX_CALL_MS = 12 * 60 * 60_000;
/**
 * A call the caller cancels this soon after it started sends no missed-call push. It was most
 * likely a tap by mistake, and the partner's phone rang for a moment at most. The chat still gets
 * the call's row.
 */
export const QUICK_CANCEL_MS = 5_000;
/**
 * How long a ring that no phone of the callee's received by push waits for the callee's app to say
 * it showed the ring. A phone with Paeonia open rings from the live query, and that plus its ack
 * (`calls:ring_reached`) takes about a second. Past this the call ends as `unreachable`, so the
 * caller does not hear a ringback for a phone that cannot ring.
 */
export const RING_REACH_GRACE_MS = 5_000;

/**
 * Why a call ended. A missed call that the callee did not choose (`canceled` by the caller, or
 * `timed_out`, or `unreachable` when no phone of theirs could ring) sends the callee a missed-call
 * push, unless the caller canceled within `QUICK_CANCEL_MS`. `declined` and `left` (sign-out,
 * leaving the relationship, account deletion) send none. Neither does `could_not_answer`, when the
 * callee's phone rang but could not take the call, such as with the microphone refused, because
 * that phone tells its person itself. `too_long` is a running call that reached `MAX_CALL_MS`.
 */
export type CallEnd =
  | "declined"
  | "could_not_answer"
  | "canceled"
  | "timed_out"
  | "unreachable"
  | "hung_up"
  | "lost"
  | "too_long"
  | "left";

/**
 * How a ring ended without an answer, kept on the missed call's row in the chat. The caller never
 * reads it from the chat, so a decline looks to them like a ring that ran out (`callOfMessage`).
 * `calls:get_ring_outcome` tells the caller only `unreachable` and `could_not_answer`, which end the
 * ring at once.
 */
export type RingEnd = Exclude<CallEnd, "hung_up" | "lost" | "too_long">;

/** The couple's live call, or null. */
export async function liveCallOfCouple(ctx: ReaderCtx, coupleId: string): Promise<Doc<"calls"> | null> {
  return await ctx.db
    .query("calls")
    .withIndex("by_couple_id", (q) => q.eq("couple_id", coupleId))
    .first();
}

/** True while the couple is in an answered call. A ringing call does not count. */
export async function hasActiveCall(ctx: ReaderCtx, coupleId: string): Promise<boolean> {
  return (await liveCallOfCouple(ctx, coupleId))?.state === "active";
}

export function isCallMember(call: Doc<"calls">, userId: string): boolean {
  return call.caller_user_id === userId || call.callee_user_id === userId;
}

/** The live call as the app reads it (`calls:get_live_call`). */
export function callView(call: Doc<"calls">) {
  return {
    call_id: call.id,
    caller_user_id: call.caller_user_id,
    callee_user_id: call.callee_user_id,
    state: call.state,
    is_video: call.is_video,
    caller_device_id: call.caller_device_id,
    callee_device_id: call.callee_device_id ?? null,
    devices_version: call.devices_version,
    ring_expires_at: call.ring_expires_at,
    answered_at: call.answered_at ?? null,
    created_at: call.created_at,
  };
}

/**
 * Ends the call: deletes its row, writes its row in the couple chat while the couple is still
 * active, sends the missed-call push when `reason` calls for one, and revokes the call's TURN
 * credentials. A ringing call ends as missed, a running one as completed with its length. `asleep`
 * marks a completed call that ended by itself in sleep mode, so its row says so.
 */
export async function endCall(
  ctx: WriterCtx,
  call: Doc<"calls">,
  reason: CallEnd,
  options: { asleep?: boolean } = {},
): Promise<void> {
  const now = nowIso();
  await ctx.db.delete(call._id);
  if (call.turn_usernames.length > 0) {
    await ctx.scheduler.runAfter(0, internal.calls.revoke_turn_credentials, { usernames: call.turn_usernames });
  }
  const couple = await getByUuid(ctx, "couples", call.couple_id);
  if (!couple || couple.status !== "active") return;

  const completed = call.state === "active" && call.answered_at !== undefined;
  const activity = completed ? await callActivitySummary(ctx, call.couple_id, call.answered_at!, now) : null;
  const record: NonNullable<Doc<"thread_messages">["call"]> = {
    ...(completed
      ? {
          outcome: "completed",
          duration_seconds: Math.max(0, Math.round((Date.parse(now) - Date.parse(call.answered_at!)) / 1000)),
          ...(activity && activity.games.length > 0 ? { games: activity.games } : {}),
          ...(activity?.dailyQuestionInstanceId ? { daily_question_instance_id: activity.dailyQuestionInstanceId } : {}),
          ...(options.asleep ? { asleep: true } : {}),
        }
      : reason === "hung_up" || reason === "lost" || reason === "too_long"
        ? { outcome: "missed" }
        : { outcome: "missed", end: reason satisfies RingEnd }),
    ...(call.is_video ? { is_video: true } : {}),
  };
  const threadId = await coupleChatThreadId(ctx, call.couple_id, call.caller_user_id);
  // The row's id is the call's id, so a call writes one row at most, and `start_call` can tell an ended call by it.
  if (await getByUuid(ctx, "thread_messages", call.id)) return;
  await ctx.db.insert("thread_messages", {
    id: call.id,
    thread_id: threadId,
    couple_id: call.couple_id,
    sender_user_id: call.caller_user_id,
    call: record,
    moderation_status: "visible",
    created_at: now,
    updated_at: now,
  });
  await refreshThreadSummary(ctx, threadId);
  if (record.outcome === "completed" && call.answered_at !== undefined) {
    await markPlansTalked(ctx, call.couple_id, call.answered_at, record.duration_seconds ?? 0);
    await touchCallMemories(ctx, call.id, now);
  }

  const quickCancel = reason === "canceled" && Date.parse(now) - Date.parse(call.created_at) < QUICK_CANCEL_MS;
  if (record.outcome === "missed" && (reason === "timed_out" || reason === "unreachable" || (reason === "canceled" && !quickCancel))) {
    try {
      await enqueueNotificationForUser(ctx, {
        recipient_user_id: call.callee_user_id,
        kind: "missed_call",
        payload: {
          type: "missed_call",
          couple_id: call.couple_id,
          actor_user_id: call.caller_user_id,
          route: "chat",
          deeplink: coupleChatDeepLink,
          thread_id: threadId,
          message_id: call.id,
          ...(call.is_video ? { video: true } : {}),
        },
        dedupe_key: `missed_call:${call.id}`,
        apns_push_type: "alert",
        apns_collapse_id: `call:${call.id}`,
        scheduled_for: now,
      });
    } catch {
      // A push problem must never keep a call from ending.
    }
  }
}

/**
 * A call memory shows the call's length, games and question (`get_memories`), which exist only once
 * the call's row does. The memory was made at the call's first photo, so its `updated_at` moves
 * now, or the phones, which page memories by it, would never read them. `revision` stays, so no
 * waiting edit conflicts with it.
 */
async function touchCallMemories(ctx: WriterCtx, callId: string, now: string): Promise<void> {
  const links = ctx.db.query("memory_media").withIndex("by_call_id_created_at", (q) => q.eq("call_id", callId));
  const touched = new Set<string>();
  for await (const link of links) {
    if (touched.has(link.memory_id)) continue;
    touched.add(link.memory_id);
    const memory = await getByUuid(ctx, "memories", link.memory_id);
    if (memory && memory.deleted_at === undefined) await ctx.db.patch(memory._id, { updated_at: now });
  }
}

/**
 * The couple chat's thread, started by `creatorUserId` when nobody has written in it yet: the
 * caller for a call's row, the person called for a reply to a call that left no row yet, and the
 * asker for an ask to talk (`talk.ts`).
 */
export async function coupleChatThreadId(ctx: WriterCtx, coupleId: string, creatorUserId: string): Promise<string> {
  const existing = await coupleChatThread(ctx, coupleId);
  if (existing) return existing.id;
  const id = newUuid();
  const now = nowIso();
  await ctx.db.insert("conversation_threads", {
    id,
    couple_id: coupleId,
    kind: "couple",
    created_by_user_id: creatorUserId,
    moderation_status: "visible",
    created_at: now,
    updated_at: now,
  });
  return id;
}

/** Ends the couple's live call, if any. Leaving the relationship calls it before the couple ends. */
export async function endLiveCallOfCouple(ctx: WriterCtx, coupleId: string): Promise<void> {
  const call = await liveCallOfCouple(ctx, coupleId);
  if (call) await endCall(ctx, call, "left");
}

/** Ends the live call `userId` takes part in, if any. Signing out calls it. */
export async function endLiveCallOfUser(ctx: WriterCtx, userId: string): Promise<void> {
  const couple = await findCurrentCouple(ctx, userId);
  const call = couple ? await liveCallOfCouple(ctx, couple.id) : null;
  if (call && isCallMember(call, userId)) await endCall(ctx, call, "left");
}

/** Deletes the couple's call reports. Returns the rows deleted. */
export async function deleteCoupleCallReports(ctx: WriterCtx, coupleId: string): Promise<number> {
  const rows = await ctx.db
    .query("call_reports")
    .withIndex("by_couple_id", (q) => q.eq("couple_id", coupleId))
    .collect();
  for (const row of rows) await ctx.db.delete(row._id);
  return rows.length;
}

type GameKind = (typeof GAME_KINDS)[number];
const GAME_KIND_SET = new Set<string>(GAME_KINDS);
const MAX_CALL_GAME_EVENTS = 500;
const MAX_CALL_DAILY_EVENTS = 20;

/**
 * Games played and the daily question answered while a call ran, from `couple_activity_events`
 * between the answer and the end. Kept small and read-only so `endCall` never imports game code.
 */
async function callActivitySummary(
  ctx: ReaderCtx,
  coupleId: string,
  answeredAt: string,
  endedAt: string,
): Promise<{ games: GameKind[]; dailyQuestionInstanceId?: string }> {
  const gameEvents = await ctx.db
    .query("couple_activity_events")
    .withIndex("by_couple_id_activity_kind_occurred_at", (q) =>
      q
        .eq("couple_id", coupleId)
        .eq("activity_kind", "game_turn_completed")
        .gte("occurred_at", answeredAt)
        .lte("occurred_at", endedAt),
    )
    .take(MAX_CALL_GAME_EVENTS);
  const games: GameKind[] = [];
  for (const event of gameEvents) {
    const kind = (event.metadata as { kind?: unknown } | undefined)?.kind;
    if (typeof kind === "string" && GAME_KIND_SET.has(kind) && !games.includes(kind as GameKind)) {
      games.push(kind as GameKind);
    }
  }

  const answerEvents = await ctx.db
    .query("couple_activity_events")
    .withIndex("by_couple_id_activity_kind_occurred_at", (q) =>
      q
        .eq("couple_id", coupleId)
        .eq("activity_kind", "daily_answer_submitted")
        .gte("occurred_at", answeredAt)
        .lte("occurred_at", endedAt),
    )
    .order("desc")
    .take(MAX_CALL_DAILY_EVENTS);
  let dailyQuestionInstanceId: string | undefined;
  for (const event of answerEvents) {
    let instanceId = (event.metadata as { instance_id?: unknown } | undefined)?.instance_id;
    if (typeof instanceId !== "string" && event.dedupe_key.startsWith("daily_answer_submitted:")) {
      const answerId = event.dedupe_key.slice("daily_answer_submitted:".length);
      instanceId = (await getByUuid(ctx, "daily_question_answers", answerId))?.instance_id;
    }
    if (typeof instanceId !== "string") continue;
    const instance = await getByUuid(ctx, "daily_question_instances", instanceId);
    if (instance && instance.couple_id === coupleId && instance.couple_day_id !== undefined && instance.status !== "shuffled") {
      dailyQuestionInstanceId = instance.id;
      break;
    }
  }

  return { games, dailyQuestionInstanceId };
}
