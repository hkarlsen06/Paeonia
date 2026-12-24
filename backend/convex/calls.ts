import { readerMutation } from "./lib/protectedReader";
import { v } from "convex/values";
import { internal } from "./_generated/api";
import type { Doc } from "./_generated/dataModel";
import { action, internalAction, internalMutation, internalQuery, query } from "./_generated/server";
import { mutation } from "./lib/functions";
import { findCurrentCouple, getCurrentEntitledCoupleId, isActiveCoupleMember, listActiveMembers } from "./lib/access";
import { requireUserId } from "./lib/auth";
import {
  CALL_STREAK_MIN_MS,
  callView,
  coupleChatThreadId,
  endCall,
  HEARTBEAT_TIMEOUT_MS,
  isCallMember,
  liveCallOfCouple,
  MAX_CALL_MS,
  RING_MS,
  RING_REACH_GRACE_MS,
} from "./lib/calls";
import { authorizeThreadSend } from "./lib/chatEncryption";
import { toClientOperation } from "./lib/clientOperationArgs";
import { runClientOperation } from "./lib/clientOperations";
import { getOrCreateCoupleDayAt } from "./lib/coupleDays";
import { chainIsRunning, recordChainPage } from "./lib/cronRuns";
import type { ReaderCtx, WriterCtx } from "./lib/db";
import { getByUuid } from "./lib/db";
import { fail } from "./lib/errors";
import { uuidArg } from "./lib/ids";
import { endCoupleGameActivities } from "./lib/liveActivities";
import { signLiveTicket } from "./lib/liveTicket";
import { answerOpenTalks } from "./lib/talk";
import { isPaused, locationPreference, shownPartnerTimeZone } from "./lib/locationPause";
import { consumeRateLimit } from "./lib/rateLimits";
import { btrimToNull, charLength } from "./lib/text";
import { applyCoupleActivity } from "./lib/streaks";
import { callQualityReport } from "./lib/validators";
import { addMs, nowIso } from "./lib/time";
import { canWriteInThread, insertThreadMessage } from "./threads";

// Voice and video calls between partners. Convex owns each live call in `calls`, the relay carries
// the WebRTC setup messages on the `call` channel, and Cloudflare TURN carries media that cannot go
// directly. The rules are in docs/features/calling.md and lib/calls.ts.

const CALL_NOT_RINGING = "call_not_ringing";
const CALL_NOT_LIVE = "call_not_live";

/**
 * The live call `callId` with the caller as a member of it. Fails with 42501 for someone outside the
 * call, and with P0002 `call_not_live` once the call is gone.
 */
async function requireLiveCallMember(ctx: ReaderCtx, userId: string, callId: string): Promise<Doc<"calls">> {
  const call = await getByUuid(ctx, "calls", callId);
  if (!call) return fail("P0002", CALL_NOT_LIVE);
  if (!isCallMember(call, userId)) return fail("42501", "live call access is required");
  return call;
}

/** The call when the viewer takes part in it. Null when it is gone. Fails for someone outside it. */
async function memberCallOrNull(ctx: ReaderCtx, userId: string, callId: string): Promise<Doc<"calls"> | null> {
  const call = await getByUuid(ctx, "calls", callId);
  if (call && !isCallMember(call, userId)) fail("42501", "live call access is required");
  return call;
}

/**
 * Starts a call to the partner from `p_device_id` with the id the app proposes, as a video call
 * when `p_video` is true. A video call rings as one on the partner's phones and stays one in the
 * chat row it leaves. `p_video` changes nothing about a call that is already live. When the couple
 * already has a live call, which always includes the viewer, the viewer joins it on this phone
 * instead:
 *
 * - the partner's ringing call is answered (`outcome: "answered"`),
 * - the viewer's own ringing call moves here and keeps ringing (`outcome: "ringing"`, as for a new call),
 * - a running call moves here (`outcome: "rejoined"`). The app may have closed during the call, or
 *   the viewer may be in it on another phone, which then ends its part. The heartbeat clock restarts.
 *
 * Sending the same id again while that call is live joins it again, which raises its
 * `devices_version`. An id of a call that already ended refuses with P0002, even while another
 * call is live, so a late retry never takes over a newer call.
 */
export const start_call = mutation({
  args: { p_call_id: v.string(), p_device_id: v.string(), p_video: v.boolean() },
  handler: async (ctx, args): Promise<StartedCall> => {
    const userId = await requireUserId(ctx);
    const callId = uuidArg(args.p_call_id);
    const deviceId = uuidArg(args.p_device_id);
    // An ended call left its row in the chat under its own id, so a late retry never rings or joins again.
    // A call in progress finishes even if the subscription lapses, so a member rejoins it without one.
    const [endedMsg, couple] = await Promise.all([
      getByUuid(ctx, "thread_messages", callId),
      findCurrentCouple(ctx, userId),
    ]);
    if (endedMsg) return fail("P0002", CALL_NOT_RINGING);
    const running = couple ? await liveCallOfCouple(ctx, couple.id) : null;
    if (running?.state === "active" && isCallMember(running, userId)) {
      await consumeRateLimit(ctx, "callJoin", userId);
      return await joinLiveCall(ctx, running, userId, deviceId);
    }
    const coupleId = await getCurrentEntitledCoupleId(ctx, userId);

    const live = couple?.id === coupleId ? running : await liveCallOfCouple(ctx, coupleId);
    if (live) {
      if (!isCallMember(live, userId)) return fail("42501", "live call access is required");
      await consumeRateLimit(ctx, "callJoin", userId);
      return await joinLiveCall(ctx, live, userId, deviceId);
    }
    // Another couple's call keeps its id.
    const [existingCall, members] = await Promise.all([
      getByUuid(ctx, "calls", callId),
      listActiveMembers(ctx, coupleId),
    ]);
    if (existingCall) return fail("P0002", CALL_NOT_RINGING);
    await consumeRateLimit(ctx, "callRing", userId);
    const partner = members.find((member) => member.user_id !== userId);
    if (!partner) return fail("42501", "active entitled couple access is required");

    const now = nowIso();
    const ringExpiresAt = addMs(now, RING_MS);
    await ctx.db.insert("calls", {
      id: callId,
      couple_id: coupleId,
      caller_user_id: userId,
      callee_user_id: partner.user_id,
      caller_device_id: deviceId,
      devices_version: 1,
      state: "ringing",
      is_video: args.p_video,
      ring_expires_at: ringExpiresAt,
      turn_usernames: [],
      turn_mint_user_ids: [],
      created_at: now,
    });
    await ctx.scheduler.runAt(Date.parse(ringExpiresAt), internal.calls.ring_timed_out, { call_id: callId });
    await ctx.scheduler.runAfter(0, internal.push.send_call_ring, { call_id: callId });
    if (!(await chainIsRunning(ctx, "call_sweep"))) await scheduleCallSweep(ctx);
    return { call_id: callId, outcome: "ringing", devices_version: 1 };
  },
});

/** `devices_version` is the row's once this phone is in the call on it. */
type StartedCall =
  | { call_id: string; outcome: "ringing" | "answered"; devices_version: number }
  | { call_id: string; outcome: "rejoined"; devices_version: number; is_caller: boolean; answered_at: string };

/** `start_call` for a viewer whose couple already has `call`. */
async function joinLiveCall(ctx: WriterCtx, call: Doc<"calls">, userId: string, deviceId: string): Promise<StartedCall> {
  const isCaller = call.caller_user_id === userId;
  const devices_version = call.devices_version + 1;
  if (call.state === "ringing") {
    if (isCaller) {
      await ctx.db.patch(call._id, { caller_device_id: deviceId, devices_version });
      return { call_id: call.id, outcome: "ringing", devices_version };
    }
    return { call_id: call.id, outcome: "answered", devices_version: await answer(ctx, call, deviceId) };
  }
  const now = nowIso();
  await ctx.db.patch(
    call._id,
    isCaller
      ? { caller_device_id: deviceId, caller_seen_at: now, devices_version }
      : { callee_device_id: deviceId, callee_seen_at: now, devices_version },
  );
  return {
    call_id: call.id,
    outcome: "rejoined",
    devices_version,
    is_caller: isCaller,
    answered_at: call.answered_at ?? call.created_at,
  };
}

/**
 * Moves a ringing call to active, answered from `deviceId`, and returns its new `devices_version`.
 * The heartbeat clock starts now, any running game Live Activity for the couple ends so turn
 * and result pushes go out at once, and the call answers every open ask to talk in the couple chat.
 */
async function answer(ctx: WriterCtx, call: Doc<"calls">, deviceId: string): Promise<number> {
  const now = nowIso();
  const devices_version = call.devices_version + 1;
  await ctx.db.patch(call._id, {
    state: "active",
    callee_device_id: deviceId,
    devices_version,
    answered_at: now,
    caller_seen_at: now,
    callee_seen_at: now,
  });
  await endCoupleGameActivities(ctx, call.couple_id);
  await ctx.scheduler.runAt(Date.parse(now) + CALL_STREAK_MIN_MS, internal.calls.record_call_streak_day, {
    call_id: call.id,
  });
  await answerOpenTalks(ctx, call.couple_id);
  return devices_version;
}

/**
 * The callee answers from `p_device_id`. The first phone wins. Anything but a ringing call refuses
 * with P0002. Returns the row's `devices_version` with this phone in the call.
 */
export const answer_call = mutation({
  args: { p_call_id: v.string(), p_device_id: v.string() },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const deviceId = uuidArg(args.p_device_id);
    const call = await memberCallOrNull(ctx, userId, uuidArg(args.p_call_id));
    if (!call || call.state !== "ringing" || call.callee_user_id !== userId) return fail("P0002", CALL_NOT_RINGING);
    return { devices_version: await answer(ctx, call, deviceId) };
  },
});

/**
 * A phone of the callee's reports that it showed the ring, from a VoIP push or from the live query.
 * The first report keeps the call from ending as unreachable (`ring_sent`). Refuses with 42501
 * unless the viewer is the call's callee. Does nothing once the call is gone or stops ringing, or
 * after the first report.
 */
export const ring_reached = mutation({
  args: { p_call_id: v.string(), p_device_id: v.string() },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    uuidArg(args.p_device_id);
    const call = await memberCallOrNull(ctx, userId, uuidArg(args.p_call_id));
    if (!call) return null;
    if (call.callee_user_id !== userId) return fail("42501", "only the callee can report a ring");
    await consumeRateLimit(ctx, "callRingReached", userId);
    if (call.state === "ringing" && call.callee_rang_at === undefined) {
      await ctx.db.patch(call._id, { callee_rang_at: nowIso() });
    }
    return null;
  },
});

/**
 * Called by `push:send_call_ring` after the ring pushes: `reached` is how many phones APNs accepted
 * one for. When none did, the callee's app can still ring from the live query, so the call gets
 * `RING_REACH_GRACE_MS` from its start to hear `ring_reached` before it ends.
 */
export const ring_sent = internalMutation({
  args: { call_id: v.string(), reached: v.number() },
  handler: async (ctx, args) => {
    const call = await getByUuid(ctx, "calls", args.call_id);
    if (args.reached > 0 || call?.state !== "ringing" || call.callee_rang_at !== undefined) return null;
    await ctx.scheduler.runAt(Date.parse(call.created_at) + RING_REACH_GRACE_MS, internal.calls.end_unrung_call, {
      call_id: call.id,
    });
    return null;
  },
});

/** Ends a ring that nothing reached as unreachable. Scheduled by `ring_sent`. */
export const end_unrung_call = internalMutation({
  args: { call_id: v.string() },
  handler: async (ctx, args) => {
    const call = await getByUuid(ctx, "calls", args.call_id);
    if (call?.state === "ringing" && call.callee_rang_at === undefined) await endCall(ctx, call, "unreachable");
    return null;
  },
});

/** The longest reply a decline carries, the limit of any chat message. */
const MAX_REPLY_LENGTH = 4000;

/**
 * The couple of the call `callId` when `userId` is the person it called, read from the live call or
 * from the row an ended call left in the couple chat. Fails with 42501 for the caller and for
 * anyone outside the call, and with P0002 when the call left nothing, as after the couple ended.
 */
async function coupleOfCallTo(ctx: ReaderCtx, userId: string, callId: string, call: Doc<"calls"> | null): Promise<string> {
  if (call) return call.couple_id;
  const row = await getByUuid(ctx, "thread_messages", callId);
  if (!row || row.call === undefined) return fail("P0002", CALL_NOT_LIVE);
  if (row.sender_user_id === userId || !(await isActiveCoupleMember(ctx, userId, row.couple_id))) {
    return fail("42501", "only the callee can reply to a call");
  }
  return row.couple_id;
}

/**
 * The callee declines. The call ends as missed, without a missed-call push. Does nothing once it no
 * longer rings.
 *
 * With `p_reply` the callee also writes that text in the couple chat, right under the call's row
 * and as a reply to it, and the caller gets the usual message push. `p_client_operation_id` is
 * then required and becomes the reply's message id, so the phone's outbox can send the same
 * decline again and the reply is written once. The reply is still written when the call no longer rings, because it ran out, the
 * caller hung up, or the callee answered on another device. A ringing call ends even when the
 * couple's access has lapsed. The reply is then refused, as any message is, and `reply_message_id`
 * is null. `thread_id` is the couple chat's thread. Returns null for a decline without a reply.
 *
 * `p_could_not_answer` says the callee's phone rang but could not take the call, such as when the
 * microphone was refused before an answer on the Lock Screen. The ring then ends as
 * `could_not_answer`, which `get_ring_outcome` tells the caller, so they don't read it as no answer.
 */
export const decline_call = mutation({
  args: {
    p_call_id: v.string(),
    p_reply: v.optional(v.string()),
    p_message_auth: v.optional(v.string()),
    p_client_operation_id: v.optional(v.string()),
    p_client_id: v.optional(v.string()),
    p_client_sequence: v.optional(v.number()),
    p_local_created_at: v.optional(v.string()),
    p_could_not_answer: v.optional(v.boolean()),
  },
  handler: async (ctx, args): Promise<{
    reply_message_id: string | null; thread_id: string; unavailable?: boolean;
  } | null> => {
    const userId = await requireUserId(ctx);
    const callId = uuidArg(args.p_call_id);
    const call = await memberCallOrNull(ctx, userId, callId);
    if (call && call.callee_user_id !== userId) return fail("42501", "only the callee can decline a call");
    const reply = btrimToNull(args.p_reply);
    if (reply === null) {
      if (call?.state === "ringing") await endCall(ctx, call, args.p_could_not_answer === true ? "could_not_answer" : "declined");
      return null;
    }

    // Everything that can refuse the reply runs before the call ends, so a refusal undoes nothing.
    if (args.p_client_operation_id === undefined) return fail("23514", "a reply needs a client operation id");
    const messageId = uuidArg(args.p_client_operation_id);
    const coupleId = await coupleOfCallTo(ctx, userId, callId, call);
    const content = await authorizeThreadSend(ctx, userId, coupleId, `call:${callId}`, {
      p_client_operation_id: messageId, p_message_auth: args.p_message_auth, p_body: args.p_reply,
    });
    if (!content.sealed_body && charLength(reply) > MAX_REPLY_LENGTH) return fail("23514", "thread message body is too long");
    const decline = async () => {
      const sent = await getByUuid(ctx, "thread_messages", messageId);
      if (sent) {
        if (sent.sender_user_id !== userId || sent.couple_id !== coupleId || sent.sealed_body !== content.sealed_body ||
            (content.sealed_body && sent.message_auth?.route !== `call:${callId}`) ||
            (sent.reply_to_message_id !== undefined && sent.reply_to_message_id !== callId)) {
          return fail("23505", "client operation replay mismatch");
        }
        return { reply_message_id: sent.id, thread_id: sent.thread_id };
      }
      await consumeRateLimit(ctx, "threadMessage", userId);

      if (call?.state === "ringing") await endCall(ctx, call, "declined");
      const threadId = await coupleChatThreadId(ctx, coupleId, userId);
      if (!(await canWriteInThread(ctx, userId, await getByUuid(ctx, "conversation_threads", threadId)))) {
        return { reply_message_id: null, thread_id: threadId };
      }
      // A call and its reply share one transaction. Keep the reply just below the call's row.
      const callRow = await getByUuid(ctx, "thread_messages", callId);
      const now = nowIso();
      const createdAt = callRow && callRow.created_at >= now ? addMs(callRow.created_at, 1) : now;
      const quotesCall =
        callRow?.thread_id === threadId && callRow.deleted_at === undefined && callRow.moderation_status === "visible";
      await insertThreadMessage(ctx, userId, threadId, content, null, quotesCall ? { messageId: callId } : {}, {
        id: messageId,
        createdAt,
      });
      return { reply_message_id: messageId, thread_id: threadId };
    };

    if (!content.sealed_body) return decline();
    const { p_client_id, p_client_sequence, p_local_created_at } = args;
    if (p_client_id === undefined || p_client_sequence === undefined || !Number.isSafeInteger(p_client_sequence) ||
        p_local_created_at === undefined) {
      return fail("23514", "an encrypted reply needs a client operation");
    }
    const kind = "decline_call_with_reply";
    const operation = toClientOperation({
      p_client_operation_id: messageId, p_client_id, p_client_sequence, p_local_created_at,
    }, {
      kind, scope: "conversation_threads",
      request: [kind, coupleId, callId, content.sealed_body, p_client_id, p_client_sequence, p_local_created_at],
    });
    const result = await runClientOperation(ctx, userId, operation, async () => ({
      ...await decline(), call_id: callId,
    }));
    if (result.call_id !== callId || (result.reply_message_id !== null && result.reply_message_id !== messageId)) {
      return fail("23505", "client operation replay mismatch");
    }
    const { reply_message_id, thread_id } = result;
    if (reply_message_id === null) return { reply_message_id, thread_id };

    // The first response can arrive after an edit or a deletion. Telling this phone to
    // confirm its queued text in that case would put the older version back in the chat.
    const current = await getByUuid(ctx, "thread_messages", messageId);
    const thread = await getByUuid(ctx, "conversation_threads", thread_id);
    if (!current || current.deleted_at || current.edited_at || current.moderation_status !== "visible" ||
        current.sender_user_id !== userId || current.thread_id !== thread_id || current.couple_id !== coupleId ||
        current.sealed_body !== content.sealed_body || current.message_auth?.route !== `call:${callId}` ||
        !await canWriteInThread(ctx, userId, thread)) {
      return { reply_message_id: null, thread_id, unavailable: true };
    }
    return { reply_message_id, thread_id };
  },
});

/**
 * Either member ends the call. A ringing call the caller ends is missed, one the callee ends is
 * declined, and a running one is completed with its length. Does nothing once the call is gone, or
 * when `p_device_id` is a phone the member's part of the call moved away from, which may not have
 * heard of the move yet. `p_asleep` says a running call ended by itself in sleep mode, on its timer
 * or after a drop, and not by a tap on End. Its row in the chat then says it ended while they slept.
 */
export const end_call = mutation({
  args: { p_call_id: v.string(), p_device_id: v.optional(v.string()), p_asleep: v.optional(v.boolean()) },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const call = await memberCallOrNull(ctx, userId, uuidArg(args.p_call_id));
    if (!call) return null;
    const holder = call.caller_user_id === userId ? call.caller_device_id : call.callee_device_id;
    if (args.p_device_id !== undefined && holder !== undefined && holder !== uuidArg(args.p_device_id)) return null;
    const reason = call.state === "active" ? "hung_up" : call.caller_user_id === userId ? "canceled" : "declined";
    await endCall(ctx, call, reason, { asleep: args.p_asleep === true });
    return null;
  },
});

/**
 * A heartbeat writes only once the member's last one is this old. Both phones watch the call row, so
 * a phone that sent heartbeats as fast as it could would rerun both of their `get_live_call` on each.
 * The app sends one every 25 seconds, and the sweep waits `HEARTBEAT_TIMEOUT_MS`.
 */
const HEARTBEAT_WRITE_MS = 10_000;

/** A phone's heartbeat during a running call. Does nothing while it rings or once it is gone. */
export const call_heartbeat = mutation({
  args: { p_call_id: v.string() },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const call = await memberCallOrNull(ctx, userId, uuidArg(args.p_call_id));
    if (call?.state !== "active") return null;
    const now = nowIso();
    const isCaller = call.caller_user_id === userId;
    const seenAt = (isCaller ? call.caller_seen_at : call.callee_seen_at) ?? call.answered_at ?? call.created_at;
    if (seenAt > addMs(now, -HEARTBEAT_WRITE_MS)) return null;
    await ctx.db.patch(call._id, isCaller ? { caller_seen_at: now } : { callee_seen_at: now });
    return null;
  },
});

/**
 * The live call of the viewer's couple, or null. Membership is enough, because a call in progress
 * finishes even if the subscription lapses. Reads no clock: the ring timeout and the heartbeat
 * sweep end calls, which changes the row.
 */
export const get_live_call = query({
  args: {},
  handler: async (ctx) => {
    const userId = await requireUserId(ctx);
    const couple = await findCurrentCouple(ctx, userId);
    const call = couple ? await liveCallOfCouple(ctx, couple.id) : null;
    return call && isCallMember(call, userId) ? callView(call) : null;
  },
});

/**
 * How the ring of call `p_call_id` ended, for a phone of the viewer's that rang until the call's
 * row went away. Read from the row the call left in the couple chat. `declined_elsewhere` goes only
 * to the person called, when they declined on another of their devices. Everything else is
 * `missed`, so the caller cannot tell a decline from a ring that ran out. The exceptions are for the
 * caller: `unreachable` when no phone of the callee's could ring, and `could_not_answer` when one
 * rang but could not take the call. Fails with 42501 for anyone outside the call's couple, and for a
 * call that left no row.
 */
export const get_ring_outcome = query({
  args: { p_call_id: v.string() },
  handler: async (
    ctx,
    args,
  ): Promise<{ outcome: "declined_elsewhere" | "missed" | "unreachable" | "could_not_answer" }> => {
    const userId = await requireUserId(ctx);
    const row = await getByUuid(ctx, "thread_messages", uuidArg(args.p_call_id));
    const couple = await findCurrentCouple(ctx, userId);
    if (!row?.call || couple?.id !== row.couple_id) return fail("42501", "call access is required");
    // The row's sender is the caller.
    const isCaller = row.sender_user_id === userId;
    if (isCaller && row.call.end === "unreachable") return { outcome: "unreachable" };
    if (isCaller && row.call.end === "could_not_answer") return { outcome: "could_not_answer" };
    return { outcome: !isCaller && row.call.end === "declined" ? "declined_elsewhere" : "missed" };
  },
});

/**
 * What the call screen shows about the partner: their time zone, or null when it is not really
 * known. Also null while the partner does not share their location, since a time zone says roughly
 * where they are.
 */
export const get_call_context = query({
  args: {},
  handler: async (ctx) => {
    const userId = await requireUserId(ctx);
    const couple = await findCurrentCouple(ctx, userId);
    if (!couple) return fail("42501", "active couple membership is required");
    const partner = (await listActiveMembers(ctx, couple.id)).find((member) => member.user_id !== userId);
    return { partner_time_zone_id: partner === undefined ? null : await shownPartnerTimeZone(ctx, couple.id, partner.user_id) };
  },
});

/**
 * A relay ticket for the call's setup messages, on the couple's `call` channel. Only for a member of
 * the live call. Null while the relay is not configured, like the game ticket.
 */
export const create_call_live_ticket = readerMutation("calls:create_call_live_ticket", {
  args: { p_call_id: v.string() },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const call = await requireLiveCallMember(ctx, userId, uuidArg(args.p_call_id));
    await consumeRateLimit(ctx, "liveTicket", userId);
    return await signLiveTicket(ctx, { coupleId: call.couple_id, userId, channel: "call" });
  },
});

// ---- Quality reports ----

/** The largest value each measured number may take. A phone that sends more is refused. */
const REPORT_LIMITS = {
  answer_to_audio_activated_ms: 3_600_000,
  answer_to_recording_ms: 3_600_000,
  answer_to_audio_sent_ms: 3_600_000,
  answer_to_audio_received_ms: 3_600_000,
  answer_to_audio_played_ms: 3_600_000,
  answer_to_connected_ms: 3_600_000,
  reconnects: 10_000,
  reconnecting_seconds: 86_400,
  longest_reconnect_seconds: 86_400,
  network_changes: 10_000,
  path_switches: 10_000,
  audio_interruptions: 1_000_000,
  audio_interruption_ms: 86_400_000,
  audio_concealed_percent: 100,
  median_rtt_ms: 60_000,
  audio_loss_percent: 100,
  video_loss_percent: 100,
  video_received_seconds: 86_400,
  screen_captured_fps: 1_000,
  encoder_resets: 100_000_000,
  encoder_failed_frames: 100_000_000,
  encoder_dropped_frames: 100_000_000,
  seconds_until_serious: 86_400,
  battery_start_percent: 100,
  battery_end_percent: 100,
  unplugged_seconds: 86_400,
} as const;
/** Objects whose numbers each have one limit. */
const REPORT_OBJECT_LIMITS = { thermal_seconds: 86_400 } as const;
/** The largest value each number of one sent video stream may take, `limits` aside, which are shares. */
const SENT_VIDEO_LIMITS = {
  seconds: 86_400,
  fps: 1_000,
  source_fps: 1_000,
  width: 16_384,
  height: 16_384,
  encode_ms: 60_000,
  qp: 255,
  key_frames_per_minute: 100_000,
} as const;
const MAX_LIMIT_SHARE = 100;
const RECEIVED_VIDEO_LIMITS = {
  seconds: 86_400,
  fps: 1_000,
  frames_dropped: 100_000_000,
  freezes: 1_000_000,
  decode_ms: 60_000,
} as const;
/** WebRTC's network types, each at most once. */
const MAX_NETWORK_TYPES = 5;
const MAX_APP_BUILD_LENGTH = 32;
/** A four-character code, or its eight hexadecimal digits when a byte is not printable. */
const MAX_PIXEL_FORMAT_LENGTH = 8;
/** WebRTC names encoders such as `VideoToolbox`, or several joined for simulcast. */
const MAX_ENCODER_LENGTH = 64;

/** The couple and caller of call `callId`, from its live row or the row it left in the couple chat. */
async function reportedCall(ctx: ReaderCtx, callId: string): Promise<{ couple_id: string; caller_user_id: string } | null> {
  const live = await getByUuid(ctx, "calls", callId);
  if (live) return live;
  const row = await getByUuid(ctx, "thread_messages", callId);
  return row?.call ? { couple_id: row.couple_id, caller_user_id: row.sender_user_id } : null;
}

/**
 * Stores what the viewer's phone measured about the connection of call `p_call_id`, sent once when
 * the call ends on that phone. Only an active member of the call's couple may report, while the
 * couple is active, so nothing arrives after the relationship ends and its reports are deleted. A
 * second report from the same person for the same call changes nothing. Fails with 42501 for anyone
 * else, and with 22023 for a number that is negative, not finite or too large.
 */
export const report_call_quality = mutation({
  args: { p_call_id: v.string(), p_report: callQualityReport },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const callId = uuidArg(args.p_call_id);
    const report = args.p_report;
    const inRange = (value: number | undefined, max: number) =>
      value === undefined || (Number.isFinite(value) && value >= 0 && value <= max);
    // The limits name numbers of the stream, which the types check.
    const fitsLimits = <T extends object>(stream: T, limits: { readonly [K in keyof T]?: number }) =>
      (Object.entries(limits) as [keyof T, number][]).every(([field, max]) => inRange(stream[field] as number | undefined, max));
    for (const [field, max] of Object.entries(REPORT_LIMITS)) {
      if (!inRange(report[field as keyof typeof REPORT_LIMITS], max)) return fail("22023", `${field} is out of range`);
    }
    for (const [field, max] of Object.entries(REPORT_OBJECT_LIMITS)) {
      if (!Object.values(report[field as keyof typeof REPORT_OBJECT_LIMITS] ?? {}).every((value) => inRange(value, max))) {
        return fail("22023", `${field} is out of range`);
      }
    }
    const networkTypes = report.network_types ?? [];
    if (networkTypes.length > MAX_NETWORK_TYPES || new Set(networkTypes).size !== networkTypes.length) {
      return fail("22023", "network_types must list each type once");
    }
    if (report.app_build.length > MAX_APP_BUILD_LENGTH) return fail("22023", "app_build is too long");
    if ((report.screen_pixel_format?.length ?? 0) > MAX_PIXEL_FORMAT_LENGTH) {
      return fail("22023", "screen_pixel_format is too long");
    }
    for (const [role, stream] of Object.entries(report.video_sent ?? {})) {
      const shares = Object.values(stream.limits ?? {});
      if (!fitsLimits(stream, SENT_VIDEO_LIMITS) || !shares.every((share) => inRange(share, MAX_LIMIT_SHARE))) {
        return fail("22023", `video_sent.${role} is out of range`);
      }
      if ((stream.encoder?.length ?? 0) > MAX_ENCODER_LENGTH) return fail("22023", `video_sent.${role}.encoder is too long`);
    }
    for (const [role, stream] of Object.entries(report.video_received ?? {})) {
      if (!fitsLimits(stream, RECEIVED_VIDEO_LIMITS)) return fail("22023", `video_received.${role} is out of range`);
    }

    const call = await reportedCall(ctx, callId);
    const couple = await findCurrentCouple(ctx, userId);
    if (!call || couple?.id !== call.couple_id) return fail("42501", "call access is required");
    const existing = await ctx.db
      .query("call_reports")
      .withIndex("by_call_id_user_id", (q) => q.eq("call_id", callId).eq("user_id", userId))
      .first();
    if (existing) return null;
    await ctx.db.insert("call_reports", {
      ...report,
      call_id: callId,
      couple_id: call.couple_id,
      user_id: userId,
      role: call.caller_user_id === userId ? "caller" : "callee",
      created_at: nowIso(),
    });
    return null;
  },
});

/** The newest call reports on this backend, newest first, for `scripts/call-reports`. */
export const recent_call_reports = internalQuery({
  args: { limit: v.optional(v.number()) },
  handler: async (ctx, args) => {
    const limit = Math.min(Math.max(Math.floor(args.limit ?? 20), 1), 200);
    const rows = await ctx.db.query("call_reports").withIndex("by_created_at").order("desc").take(limit);
    return rows.map(({ _id, _creationTime, ...row }) => row);
  },
});

/**
 * The calls that ended since `since`, from the rows they left in couple chats, with how many quality
 * reports each has, so `scripts/call-reports --summary` can say how many finished calls sent one. A
 * call leaves a row only when it ends while its couple is active.
 */
export const finished_calls_since = internalQuery({
  args: { since: v.string() },
  handler: async (ctx, args) => {
    const threads = await ctx.db
      .query("conversation_threads")
      .withIndex("by_kind_updated_at", (q) => q.eq("kind", "couple").gte("updated_at", args.since))
      .collect();
    const perThread = await Promise.all(
      threads.map(async (thread) => {
        const rows = await ctx.db
          .query("thread_messages")
          .withIndex("by_thread_id_created_at_id", (q) => q.eq("thread_id", thread.id).gte("created_at", args.since))
          .collect();
        const callRows = rows.filter((row) => row.call !== undefined);
        return await Promise.all(
          callRows.map(async (row) => {
            const reports = await ctx.db
              .query("call_reports")
              .withIndex("by_call_id_user_id", (q) => q.eq("call_id", row.id))
              .collect();
            return { call_id: row.id, outcome: row.call!.outcome, reports: reports.length, ended_at: row.created_at };
          }),
        );
      }),
    );
    return perThread.flat();
  },
});

/** Ends a call still ringing at its deadline as missed. Scheduled by `start_call`. */
export const ring_timed_out = internalMutation({
  args: { call_id: v.string() },
  handler: async (ctx, args) => {
    const call = await getByUuid(ctx, "calls", args.call_id);
    if (call?.state === "ringing") await endCall(ctx, call, "timed_out");
    return null;
  },
});

/**
 * Counts a running call toward the couple's streak for both partners once it has lasted a minute,
 * then schedules itself a minute into the next couple day so an overnight call counts both days
 * before the daily streak check passes midnight. Each partner's write uses a dedupe key of call,
 * couple day and person, and runs in this mutation, outside `endCall`.
 */
export const record_call_streak_day = internalMutation({
  args: { call_id: v.string() },
  handler: async (ctx, args) => {
    const call = await getByUuid(ctx, "calls", args.call_id);
    if (!call || call.state !== "active" || call.answered_at === undefined) return null;
    const now = nowIso();
    const nowMs = Date.parse(now);
    const answeredMs = Date.parse(call.answered_at);
    if (nowMs - answeredMs < CALL_STREAK_MIN_MS) return null;
    const staleBefore = addMs(now, -HEARTBEAT_TIMEOUT_MS);
    if ((call.caller_seen_at ?? call.answered_at) <= staleBefore || (call.callee_seen_at ?? call.answered_at) <= staleBefore) {
      return null;
    }
    if (call.answered_at <= addMs(now, -MAX_CALL_MS)) return null;
    const couple = await getByUuid(ctx, "couples", call.couple_id);
    if (!couple || couple.status !== "active") return null;
    const activeMembers = new Set((await listActiveMembers(ctx, call.couple_id)).map((member) => member.user_id));
    if (!activeMembers.has(call.caller_user_id) || !activeMembers.has(call.callee_user_id)) return null;

    const coupleDayId = await getOrCreateCoupleDayAt(ctx, call.couple_id, now);
    const coupleDay = await getByUuid(ctx, "couple_days", coupleDayId);
    if (!coupleDay) return null;

    const callerKey = `call_completed:${call.id}:${coupleDayId}:${call.caller_user_id}`;
    const calleeKey = `call_completed:${call.id}:${coupleDayId}:${call.callee_user_id}`;
    const alreadyRecorded =
      (await ctx.db.query("couple_activity_events").withIndex("by_dedupe_key", (q) => q.eq("dedupe_key", callerKey)).unique()) !== null &&
      (await ctx.db.query("couple_activity_events").withIndex("by_dedupe_key", (q) => q.eq("dedupe_key", calleeKey)).unique()) !== null;

    for (const [userId, dedupeKey] of [
      [call.caller_user_id, callerKey],
      [call.callee_user_id, calleeKey],
    ] as const) {
      await applyCoupleActivity(ctx, {
        couple_id: call.couple_id,
        user_id: userId,
        couple_day_id: coupleDayId,
        activity_kind: "call_completed",
        occurred_at: now,
        dedupe_key: dedupeKey,
        metadata: { call_id: call.id },
      });
    }

    if (!alreadyRecorded) {
      const nextAt = Date.parse(coupleDay.ends_at) + CALL_STREAK_MIN_MS;
      if (nextAt > nowMs && nextAt <= answeredMs + MAX_CALL_MS) {
        await ctx.scheduler.runAt(nextAt, internal.calls.record_call_streak_day, { call_id: call.id });
      }
    }
    return null;
  },
});

/** How often `sweep_calls` runs while there is a call. */
const CALL_SWEEP_MS = 15_000;

/** Schedules the next sweep of the calls. */
async function scheduleCallSweep(ctx: WriterCtx): Promise<void> {
  const next = await ctx.scheduler.runAfter(CALL_SWEEP_MS, internal.calls.sweep_calls, { continued: true });
  await recordChainPage(ctx, "call_sweep", next);
}

/**
 * Ends a running call that one member sent no heartbeat to for `HEARTBEAT_TIMEOUT_MS` as completed,
 * and one that has run for `MAX_CALL_MS`. Also ends a ringing call past its deadline, in case its
 * scheduled timeout was lost.
 *
 * `start_call` starts it, and it schedules itself (`continued`) until no call is left. The
 * `sweep-calls` cron also sweeps, and starts it again when it stopped with a call still there. A
 * call that starts while the last run finishes is not missed: this run reads the `calls` rows that
 * `start_call` inserts into, and `start_call` reads this run's job, so one of the two runs again.
 */
export const sweep_calls = internalMutation({
  args: { continued: v.optional(v.boolean()) },
  handler: async (ctx, args) => {
    const now = nowIso();
    const staleBefore = addMs(now, -HEARTBEAT_TIMEOUT_MS);
    const answeredBefore = addMs(now, -MAX_CALL_MS);
    for (const call of await ctx.db.query("calls").withIndex("by_state", (q) => q.eq("state", "active")).collect()) {
      const since = call.answered_at ?? call.created_at;
      if ((call.caller_seen_at ?? since) <= staleBefore || (call.callee_seen_at ?? since) <= staleBefore) {
        await endCall(ctx, call, "lost");
      } else if (since <= answeredBefore) {
        await endCall(ctx, call, "too_long");
      }
    }
    for (const call of await ctx.db.query("calls").withIndex("by_state", (q) => q.eq("state", "ringing")).collect()) {
      if (call.ring_expires_at <= now) await endCall(ctx, call, "timed_out");
    }
    if ((await ctx.db.query("calls").first()) === null) return null;
    // A continued run is itself the job that `chainIsRunning` looks up, so it must not ask.
    if (args.continued || !(await chainIsRunning(ctx, "call_sweep"))) await scheduleCallSweep(ctx);
    return null;
  },
});

/**
 * What one ring needs per phone of the callee that has a PushKit token. Empty once the call no
 * longer rings. `caller_name` is what the callee calls the caller, their nickname included, so a
 * locked phone rings with the name they chose even when it has not heard of a new nickname yet.
 */
export const prepare_call_ring = internalQuery({
  args: { call_id: v.string() },
  handler: async (ctx, args) => {
    const call = await getByUuid(ctx, "calls", args.call_id);
    if (call?.state !== "ringing") return [];
    const devices = await ctx.db
      .query("user_devices")
      .withIndex("by_user_id_disabled_at", (q) => q.eq("user_id", call.callee_user_id).eq("disabled_at", undefined))
      .collect();
    // Rows from before `register_user_device` kept each PushKit token on one row can still share one.
    // A second ring for the same call can make iOS close the app before it rings, so each token
    // rings once, from the row seen last.
    const byToken = new Map<string, Doc<"user_devices">>();
    for (const device of devices) {
      const token = device.voip_push_token;
      if (token === undefined) continue;
      const kept = byToken.get(token);
      if (!kept || kept.last_seen_at < device.last_seen_at) byToken.set(token, device);
    }
    return [...byToken].map(([token, device]) => ({
      device_id: device.id,
      voip_push_token: token,
      apns_environment: device.apns_environment,
      call_id: call.id,
      caller_user_id: call.caller_user_id,
      caller_name: null,
      ring_expires_at: call.ring_expires_at,
      is_video: call.is_video,
    }));
  },
});

// ---- TURN ----

/** TURN credentials last as long as the longest call, and the call's end revokes them sooner. */
const TURN_TTL_SECONDS = MAX_CALL_MS / 1000;
const CLOUDFLARE_TURN_API = "https://rtc.live.cloudflare.com/v1/turn/keys";
/** How many sets of TURN credentials one member can get for one call. Enough for a few reconnects. */
const MAX_TURN_MINTS_PER_MEMBER = 4;
/** The phones give a call 30 seconds to connect, so a slow Cloudflare must not use them up. */
const TURN_REQUEST_TIMEOUT_MS = 5_000;
/** Cloudflare's public STUN server, which needs no credentials. A direct connection needs nothing else. */
const STUN_ONLY: IceServer[] = [{ urls: ["stun:stun.cloudflare.com:3478"] }];

/**
 * Checks that the viewer is a member of the live call. When `mint` is true, also counts one set of
 * TURN credentials for them. Past `MAX_TURN_MINTS_PER_MEMBER` it counts nothing and says
 * `minted: false`, or refuses with P0003 `turn_limit_reached` when the viewer must relay.
 * `relay_only` is true only while the viewer has paused location sharing, so someone who pauses to
 * hide where they are does not give their partner their IP address either. The rule and its reason are in docs/features/calling.md.
 */
export const ice_server_access = internalMutation({
  args: { call_id: v.string(), mint: v.boolean() },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const call = await requireLiveCallMember(ctx, userId, uuidArg(args.call_id));
    const relayOnly = isPaused(await locationPreference(ctx, call.couple_id, userId));
    if (args.mint) {
      const minted = call.turn_mint_user_ids.filter((id) => id === userId).length;
      if (minted >= MAX_TURN_MINTS_PER_MEMBER) {
        // Each rejoin starts again, so a call with many can run out. Only a member who must relay needs TURN.
        if (relayOnly) return fail("P0003", "turn_limit_reached");
        return { call_id: call.id, relay_only: false, minted: false };
      }
      await ctx.db.patch(call._id, { turn_mint_user_ids: [...call.turn_mint_user_ids, userId] });
    }
    return { call_id: call.id, relay_only: relayOnly, minted: args.mint };
  },
});

/** Reserve before contacting Cloudflare to enforce the cap under concurrent requests.
 * Return at most two failed reservations per member so an outage cannot cause unlimited retries. */
export const refund_failed_turn_mint = internalMutation({
  args: { call_id: v.string() },
  handler: async (ctx, args) => {
    const userId = await requireUserId(ctx);
    const call = await getByUuid(ctx, "calls", args.call_id);
    if (!call) return;
    const refunds = call.turn_refund_user_ids ?? [];
    const reservations = [...call.turn_mint_user_ids];
    const index = reservations.indexOf(userId);
    if (index < 0 || refunds.filter((id) => id === userId).length >= 2) return;
    reservations.splice(index, 1);
    await ctx.db.patch(call._id, {
      turn_mint_user_ids: reservations,
      turn_refund_user_ids: [...refunds, userId],
    });
  },
});

/** Records TURN usernames on the call so its end revokes them. False when the call already ended. */
export const record_turn_usernames = internalMutation({
  args: { call_id: v.string(), usernames: v.array(v.string()) },
  handler: async (ctx, args) => {
    const call = await getByUuid(ctx, "calls", args.call_id);
    if (!call) return false;
    await ctx.db.patch(call._id, { turn_usernames: [...call.turn_usernames, ...args.usernames] });
    return true;
  },
});

type IceServer = { urls: string[]; username?: string; credential?: string };

/** Reads Cloudflare's `iceServers`, keeping only well-formed entries. */
function parseIceServers(body: unknown): IceServer[] {
  const list = (body as { iceServers?: unknown })?.iceServers;
  if (!Array.isArray(list)) return [];
  return list.flatMap((entry): IceServer[] => {
    const urls = typeof entry?.urls === "string" ? [entry.urls] : entry?.urls;
    if (!Array.isArray(urls) || !urls.every((url) => typeof url === "string")) return [];
    return [{
      urls,
      ...(typeof entry.username === "string" ? { username: entry.username } : {}),
      ...(typeof entry.credential === "string" ? { credential: entry.credential } : {}),
    }];
  });
}

/**
 * STUN and TURN servers for a member of the live call, with TURN credentials from Cloudflare that last
 * `MAX_CALL_MS` and carry the call id as their custom identifier. The call's end revokes them. Each member
 * gets at most `MAX_TURN_MINTS_PER_MEMBER` sets per call, and then `STUN_ONLY`, or P0003
 * `turn_limit_reached` when they must relay.
 * `relay_only` is true while the viewer has paused location sharing, so the partner's phone never
 * gets their address then. Everyone else connects directly and falls back to TURN. When Cloudflare
 * gives no TURN server, a viewer who must relay is refused with P0003 `turn_unavailable`, and
 * everyone else gets `STUN_ONLY`, because most calls connect directly and should not fail with
 * Cloudflare's API. Without `CLOUDFLARE_TURN_KEY_ID` and `CLOUDFLARE_TURN_API_TOKEN` (a local
 * backend) the list is empty and nothing is counted.
 */
export const get_call_ice_servers = action({
  args: { p_call_id: v.string() },
  handler: async (ctx, args): Promise<{ ice_servers: IceServer[]; relay_only: boolean }> => {
    const keyId = process.env.CLOUDFLARE_TURN_KEY_ID;
    const token = process.env.CLOUDFLARE_TURN_API_TOKEN;
    const mint = Boolean(keyId && token);
    const access: { call_id: string; relay_only: boolean; minted: boolean } = await ctx.runMutation(
      internal.calls.ice_server_access,
      { call_id: args.p_call_id, mint },
    );
    if (!keyId || !token) return { ice_servers: [], relay_only: access.relay_only };
    if (!access.minted) return { ice_servers: STUN_ONLY, relay_only: false };

    const iceServers = await mintIceServers(keyId, token, access.call_id);
    const usernames = iceServers.flatMap((server) => (server.username ? [server.username] : []));
    const hasRelay = iceServers.some((server) =>
      server.username && server.credential && server.urls.some((url) => /^turns?:/i.test(url))
    );
    if (!hasRelay) {
      await ctx.runMutation(internal.calls.refund_failed_turn_mint, { call_id: access.call_id });
      return access.relay_only ? fail("P0003", "turn_unavailable") : { ice_servers: STUN_ONLY, relay_only: false };
    }
    const live: boolean = await ctx.runMutation(internal.calls.record_turn_usernames, {
      call_id: access.call_id,
      usernames,
    });
    if (!live) {
      await revokeTurnUsernames(usernames);
      return fail("P0002", CALL_NOT_LIVE);
    }
    return { ice_servers: iceServers, relay_only: access.relay_only };
  },
});

/** Cloudflare's STUN and TURN servers for the call. Empty when it refuses, fails or takes too long. */
async function mintIceServers(keyId: string, token: string, callId: string): Promise<IceServer[]> {
  const timeout = new AbortController();
  const timer = setTimeout(() => timeout.abort(), TURN_REQUEST_TIMEOUT_MS);
  try {
    const request = () => fetch(`${CLOUDFLARE_TURN_API}/${keyId}/credentials/generate-ice-servers`, {
      method: "POST",
      headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
      body: JSON.stringify({ ttl: TURN_TTL_SECONDS, customIdentifier: callId }),
      signal: timeout.signal,
    });
    let response = await request();
    // Share the original deadline. Never replay an ambiguous transport failure.
    if ([502, 503, 504].includes(response.status) && !timeout.signal.aborted) {
      await response.body?.cancel();
      response = await request();
    }
    if (!response.ok) {
      console.error("TURN credentials failed", { status: response.status });
      return [];
    }
    return parseIceServers(await response.json());
  } catch (error) {
    console.error("TURN credentials failed", { error: String(error) });
    return [];
  } finally {
    clearTimeout(timer);
  }
}

async function revokeTurnUsernames(usernames: string[]): Promise<void> {
  const keyId = process.env.CLOUDFLARE_TURN_KEY_ID;
  const token = process.env.CLOUDFLARE_TURN_API_TOKEN;
  if (!keyId || !token) return;
  await Promise.all(
    [...new Set(usernames)].map(async (username) => {
      try {
        const response = await fetch(
          `${CLOUDFLARE_TURN_API}/${keyId}/credentials/${encodeURIComponent(username)}/revoke`,
          { method: "POST", headers: { Authorization: `Bearer ${token}` } },
        );
        if (!response.ok) console.error("TURN revoke failed", { status: response.status });
      } catch (error) {
        // The credentials still expire after `TURN_TTL_SECONDS`.
        console.error("TURN revoke failed", { error: String(error) });
      }
    }),
  );
}

/** Revokes the TURN credentials of a call that ended. Scheduled by `endCall`. */
export const revoke_turn_credentials = internalAction({
  args: { usernames: v.array(v.string()) },
  handler: async (_ctx, args) => {
    await revokeTurnUsernames(args.usernames);
    return null;
  },
});
