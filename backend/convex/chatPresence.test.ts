import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api, components } from "./_generated/api";
import { answeredRound, seedQuestion } from "./dailyChat.setup";
import { newUuid } from "./lib/ids";
import { gameChatSubjectId } from "./lib/gameChatSubjects";
import { chatOpenRoom, chatTypingRoom, removePresenceRooms, setPresent } from "./lib/presence";
import { endRelationshipForPair } from "./lib/relationshipEnd";
import { encryptedPair } from "./encryption.testHelpers";
import { failure, op } from "./media.testing";
import { sealedSend } from "./sealedChat.testHelpers";
import { createCouple, createSignedInUser, newTest, transactionClock, type TestConvex, type TestCouple } from "./test.setup";

beforeEach(() => {
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-10-11T12:00:00.000Z"));
});
afterEach(() => {
  vi.useRealTimers();
});

/** An encrypted couple, whose members seal what they write like the phone does. */
async function sealedCouple() {
  const pair = await encryptedPair();
  return { t: pair.t, couple: { first: pair.alice, second: pair.bob, coupleId: pair.coupleId, pairId: pair.pairId } };
}

const tick = (seconds: number) => vi.setSystemTime(new Date(Date.now() + seconds * 1000));

/** A daily question both partners answered, so its chat can start. Returns the question id. */
async function answeredQuestion(t: TestConvex, couple: TestCouple) {
  const question = await seedQuestion(t);
  await answeredRound(t, couple, question);
  return question.id;
}

const presence = (user: TestCouple["first"], coupleId: string, questionId: string) =>
  user.as.query(api.chatPresence.get_chat_presence, { p_couple_id: coupleId, p_subject_kind: "daily_question", p_subject_id: questionId });

describe("typing", () => {
  test("game typing works before its first message and refuses other couples and unpaid members", async () => {
    vi.useFakeTimers();
    const t = newTest();
    const couple = await createCouple(t);
    const other = await createCouple(t);
    const unpaid = await createCouple(t, { entitled: false });
    const args = {
      p_couple_id: couple.coupleId, p_subject_kind: "game" as const,
      p_subject_id: await gameChatSubjectId(couple.coupleId, "ludo"),
    };
    await couple.first.as.mutation(api.chatPresence.set_chat_typing, { ...args, p_is_typing: true });
    expect((await couple.second.as.query(api.chatPresence.get_chat_presence, args)).partner_typing).toBe(true);
    expect(await t.run(ctx => ctx.db.query("game_threads").collect())).toEqual([]);
    expect((await failure(other.first.as.mutation(api.chatPresence.set_chat_typing, { ...args, p_is_typing: true }))).code).toBe("42501");
    expect((await failure(other.first.as.mutation(api.chatPresence.set_chat_typing, {
      ...args, p_couple_id: other.coupleId, p_is_typing: true,
    }))).code).toBe("22023");
    expect((await failure(unpaid.first.as.mutation(api.chatPresence.set_chat_typing, {
      p_couple_id: unpaid.coupleId, p_subject_kind: "game", p_is_typing: true,
      p_subject_id: await gameChatSubjectId(unpaid.coupleId, "ludo"),
    }))).code).toBe("42501");
    expect((await other.first.as.query(api.chatPresence.get_chat_presence, args)).partner_typing).toBe(false);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("the partner sees typing until it stops, and never their own", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    const questionId = await answeredQuestion(t, couple);

    await couple.first.as.mutation(api.chatPresence.set_chat_typing, { p_couple_id: couple.coupleId, p_subject_kind: "daily_question", p_subject_id: questionId, p_is_typing: true });
    expect((await presence(couple.second, couple.coupleId, questionId)).partner_typing).toBe(true);
    expect((await presence(couple.first, couple.coupleId, questionId)).partner_typing).toBe(false);

    tick(3);
    await couple.first.as.mutation(api.chatPresence.set_chat_typing, { p_couple_id: couple.coupleId, p_subject_kind: "daily_question", p_subject_id: questionId, p_is_typing: true });
    expect((await presence(couple.second, couple.coupleId, questionId)).partner_typing).toBe(true);

    await couple.first.as.mutation(api.chatPresence.set_chat_typing, { p_couple_id: couple.coupleId, p_subject_kind: "daily_question", p_subject_id: questionId, p_is_typing: false });
    expect((await presence(couple.second, couple.coupleId, questionId)).partner_typing).toBe(false);
    // A second stop, such as on send after the idle stop, changes nothing.
    await couple.first.as.mutation(api.chatPresence.set_chat_typing, { p_couple_id: couple.coupleId, p_subject_kind: "daily_question", p_subject_id: questionId, p_is_typing: false });
    expect((await presence(couple.second, couple.coupleId, questionId)).partner_typing).toBe(false);
  });

  test("strangers cannot type or read presence", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    const questionId = await answeredQuestion(t, couple);
    const stranger = await createSignedInUser(t);

    expect(
      await failure(stranger.as.mutation(api.chatPresence.set_chat_typing, { p_couple_id: couple.coupleId, p_subject_kind: "daily_question", p_subject_id: questionId, p_is_typing: true })),
    ).toEqual({ code: "42501", message: "active entitled couple access is required" });
    expect(await presence(stranger, couple.coupleId, questionId)).toEqual({
      partner_in_chat: false,
      partner_typing: false,
      partner_last_read_message_id: null,
      partner_read_at: null,
    });
  });

  test("typing ends 4 seconds after the last heartbeat, such as when the app was killed", async () => {
    // The presence component times sessions out with scheduled functions, so fake every timer.
    vi.useFakeTimers();
    const t = newTest();
    const couple = await createCouple(t);
    const questionId = await answeredQuestion(t, couple);
    await couple.first.as.mutation(api.chatPresence.set_chat_typing, { p_couple_id: couple.coupleId, p_subject_kind: "daily_question", p_subject_id: questionId, p_is_typing: true });
    expect((await presence(couple.second, couple.coupleId, questionId)).partner_typing).toBe(true);

    const lastHeartbeat = Date.now();
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    expect(Date.now() - lastHeartbeat).toBeGreaterThanOrEqual(4_000);
    expect((await presence(couple.second, couple.coupleId, questionId)).partner_typing).toBe(false);
  });

  test("joining a room stops at the hourly limit, while heartbeats and leaving stay free", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    const room = chatTypingRoom(couple.coupleId, { kind: "couple" });
    type Ctx = Parameters<typeof setPresent>[0];
    const set = (ctx: Ctx, present: boolean) => setPresent(ctx, room, couple.first.userId, present, 4_000);
    for (let batch = 0; batch < 6; batch += 1) {
      await t.run(async (ctx) => {
        for (let flip = 0; flip < (batch === 5 ? 49 : 50); flip += 1) {
          expect(await set(ctx, true)).toBe(false);
          expect(await set(ctx, false)).toBe(true);
        }
      });
    }
    await t.run(async (ctx) => {
      expect(await set(ctx, true)).toBe(false);
      for (let beat = 0; beat < 5; beat += 1) expect(await set(ctx, true)).toBe(true);
      expect(await set(ctx, false)).toBe(true);
      expect(await set(ctx, false)).toBe(false);
    });
    const refused = await failure(t.run((ctx) => set(ctx, true)));
    expect(refused).toMatchObject({ code: "53300", message: "too many requests: presenceJoin" });
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("ending the relationship or deleting the account clears typing", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    const questionId = await answeredQuestion(t, couple);
    const room = chatTypingRoom(couple.coupleId, { kind: "daily_question", daily_question_id: questionId });
    const typists = () => t.run((ctx) => ctx.runQuery(components.presence.public.listRoom, { roomId: room }));
    await couple.first.as.mutation(api.chatPresence.set_chat_typing, { p_couple_id: couple.coupleId, p_subject_kind: "daily_question", p_subject_id: questionId, p_is_typing: true });
    await couple.second.as.mutation(api.chatPresence.set_chat_typing, { p_couple_id: couple.coupleId, p_subject_kind: "daily_question", p_subject_id: questionId, p_is_typing: true });
    expect(await typists()).toHaveLength(2);

    await t.run((ctx) => endRelationshipForPair(ctx, couple.pairId, couple.first.userId, "user_left"));
    expect(await typists()).toEqual([]);
    expect((await failure(couple.second.as.mutation(api.chatPresence.set_chat_typing, { p_couple_id: couple.coupleId, p_subject_kind: "daily_question", p_subject_id: questionId, p_is_typing: true }))).code).toBe("42501");

    // Account deletion also clears whatever a user still has, in any room.
    const leftover = chatTypingRoom(newUuid(), { kind: "memory", memory_id: newUuid() });
    await t.run((ctx) => ctx.runMutation(components.presence.public.heartbeat, { roomId: leftover, userId: couple.first.userId, sessionId: "s" }));
    await t.run((ctx) => removePresenceRooms(ctx, [couple.first.userId], ""));
    expect(await t.run((ctx) => ctx.runQuery(components.presence.public.listUser, { userId: couple.first.userId }))).toEqual([]);
  });
});

describe("open chat", () => {
  const gameArgs = async (couple: TestCouple) => ({
    p_couple_id: couple.coupleId, p_subject_kind: "game" as const,
    p_subject_id: await gameChatSubjectId(couple.coupleId, "ludo"),
  });

  test("the partner sees the open chat until it closes, and never their own", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    const args = await gameArgs(couple);
    await couple.first.as.mutation(api.chatPresence.set_chat_open, { ...args, p_is_open: true });
    expect((await couple.second.as.query(api.chatPresence.get_chat_presence, args)).partner_in_chat).toBe(true);
    expect((await couple.first.as.query(api.chatPresence.get_chat_presence, args)).partner_in_chat).toBe(false);

    await couple.first.as.mutation(api.chatPresence.set_chat_open, { ...args, p_is_open: false });
    expect((await couple.second.as.query(api.chatPresence.get_chat_presence, args)).partner_in_chat).toBe(false);
  });

  test("typing counts as being in the chat", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    const args = await gameArgs(couple);
    await couple.first.as.mutation(api.chatPresence.set_chat_typing, { ...args, p_is_typing: true });
    expect(await couple.second.as.query(api.chatPresence.get_chat_presence, args)).toMatchObject({
      partner_in_chat: true, partner_typing: true,
    });
  });

  test("strangers, other couples and unpaid members cannot open or read it", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    const other = await createCouple(t);
    const unpaid = await createCouple(t, { entitled: false });
    const stranger = await createSignedInUser(t);
    const args = await gameArgs(couple);
    expect((await failure(stranger.as.mutation(api.chatPresence.set_chat_open, { ...args, p_is_open: true }))).code).toBe("42501");
    expect((await failure(other.first.as.mutation(api.chatPresence.set_chat_open, { ...args, p_is_open: true }))).code).toBe("42501");
    expect((await failure(other.first.as.mutation(api.chatPresence.set_chat_open, {
      ...args, p_couple_id: other.coupleId, p_is_open: true,
    }))).code).toBe("22023");
    expect((await failure(unpaid.first.as.mutation(api.chatPresence.set_chat_open, {
      ...(await gameArgs(unpaid)), p_is_open: true,
    }))).code).toBe("42501");

    await couple.first.as.mutation(api.chatPresence.set_chat_open, { ...args, p_is_open: true });
    expect((await stranger.as.query(api.chatPresence.get_chat_presence, args)).partner_in_chat).toBe(false);
    expect((await other.first.as.query(api.chatPresence.get_chat_presence, args)).partner_in_chat).toBe(false);
  });

  test("the open chat ends 30 seconds after the last heartbeat, and with the relationship", async () => {
    vi.useFakeTimers();
    const t = newTest();
    const couple = await createCouple(t);
    const args = await gameArgs(couple);
    await couple.first.as.mutation(api.chatPresence.set_chat_open, { ...args, p_is_open: true });
    const lastHeartbeat = Date.now();
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    expect(Date.now() - lastHeartbeat).toBeGreaterThanOrEqual(30_000);
    expect((await couple.second.as.query(api.chatPresence.get_chat_presence, args)).partner_in_chat).toBe(false);

    await couple.first.as.mutation(api.chatPresence.set_chat_open, { ...args, p_is_open: true });
    const room = chatOpenRoom(couple.coupleId, { kind: "game", game_kind: "ludo" });
    const open = () => t.run((ctx) => ctx.runQuery(components.presence.public.listRoom, { roomId: room }));
    expect(await open()).toHaveLength(1);
    await t.run((ctx) => endRelationshipForPair(ctx, couple.pairId, couple.first.userId, "user_left"));
    expect(await open()).toEqual([]);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });
});

describe("read receipts", () => {
  test("marking read moves forward only and the partner sees it", async () => {
    const { t, couple } = await sealedCouple();
    const questionId = await answeredQuestion(t, couple);
    const [first] = await couple.first.as.mutation(api.threads.create_daily_question_thread_with_message, {
      ...(await sealedSend(couple.first, `daily:${questionId}`, "one")),
      p_couple_id: couple.coupleId,
      p_question_id: questionId,
    });
    tick(5);
    const [second] = await couple.first.as.mutation(api.threads.send_thread_message, {
      ...(await sealedSend(couple.first, `thread:${first.thread_id}`, "two")),
      p_thread_id: first.thread_id,
    });

    await couple.second.as.mutation(api.chatPresence.mark_thread_read, {
      p_thread_id: first.thread_id,
      p_message_id: second.message_id,
    });
    await couple.second.as.mutation(api.chatPresence.mark_thread_read, {
      p_thread_id: first.thread_id,
      p_message_id: first.message_id,
    });

    const state = await presence(couple.first, couple.coupleId, questionId);
    expect(state.partner_last_read_message_id).toBe(second.message_id);
    expect(state.partner_read_at).toEqual(expect.any(String));
    expect((await presence(couple.second, couple.coupleId, questionId)).partner_last_read_message_id).toBeNull();
  });

  test("the thread list carries how far the caller has read", async () => {
    const { t, couple } = await sealedCouple();
    const questionId = await answeredQuestion(t, couple);
    const [message] = await couple.first.as.mutation(api.threads.create_daily_question_thread_with_message, {
      ...(await sealedSend(couple.first, `daily:${questionId}`, "hi")),
      p_couple_id: couple.coupleId,
      p_question_id: questionId,
    });
    const readThrough = async (user: TestCouple["first"]) =>
      (await user.as.query(api.threads.get_conversation_threads, {}))[0].viewer_read_through_at;

    const timestamp = await transactionClock(t);
    expect(await readThrough(couple.second)).toBeNull();
    tick(5);
    await couple.second.as.mutation(api.chatPresence.mark_thread_read, {
      p_thread_id: message.thread_id,
      p_message_id: message.message_id,
    });
    expect(await readThrough(couple.second)).toBe(timestamp("2026-10-11T12:00:00.000Z"));
    expect(await readThrough(couple.first)).toBeNull();
  });

  /** A chat where the first member wrote and the second read it, with a way to send and mark more. */
  async function readChat() {
    const { t, couple } = await sealedCouple();
    const questionId = await answeredQuestion(t, couple);
    const [first] = await couple.first.as.mutation(api.threads.create_daily_question_thread_with_message, {
      ...(await sealedSend(couple.first, `daily:${questionId}`, "one")),
      p_couple_id: couple.coupleId,
      p_question_id: questionId,
    });
    const threadId = first.thread_id;
    const send = async (user: typeof couple.first) => {
      tick(5);
      const [sent] = await user.as.mutation(api.threads.send_thread_message, {
        ...(await sealedSend(user, `thread:${threadId}`, "more")),
        p_thread_id: threadId,
      });
      tick(5);
      return sent.message_id;
    };
    const mark = (messageId: string) =>
      couple.second.as.mutation(api.chatPresence.mark_thread_read, { p_thread_id: threadId, p_message_id: messageId });
    const threadRow = () =>
      t.run((ctx) => ctx.db.query("conversation_threads").withIndex("by_uuid", (q) => q.eq("id", threadId)).unique());
    const markSeenByPartner = async () =>
      (await presence(couple.first, couple.coupleId, questionId)).partner_last_read_message_id;
    tick(5);
    await mark(first.message_id);
    return { couple, firstId: first.message_id, send, mark, threadRow, markSeenByPartner };
  }

  test("marking your own message with nothing new from the partner writes nothing", async () => {
    const { couple, firstId, send, mark, threadRow, markSeenByPartner } = await readChat();
    const own = await send(couple.second);
    const before = await threadRow();
    await mark(own);
    expect(await markSeenByPartner()).toBe(firstId);
    expect(await threadRow()).toEqual(before);
  });

  test("marking your own message still reads a partner message before it", async () => {
    const { couple, send, mark, markSeenByPartner } = await readChat();
    await send(couple.first);
    const own = await send(couple.second);
    await mark(own);
    expect(await markSeenByPartner()).toBe(own);
  });

  test("a message from another thread is refused", async () => {
    const { t, couple } = await sealedCouple();
    const questionA = await answeredQuestion(t, couple);
    const [a] = await couple.first.as.mutation(api.threads.create_daily_question_thread_with_message, {
      ...(await sealedSend(couple.first, `daily:${questionA}`, "a")),
      p_couple_id: couple.coupleId,
      p_question_id: questionA,
    });
    const questionB = await answeredQuestion(t, couple);
    const [b] = await couple.first.as.mutation(api.threads.create_daily_question_thread_with_message, {
      ...(await sealedSend(couple.first, `daily:${questionB}`, "b")),
      p_couple_id: couple.coupleId,
      p_question_id: questionB,
    });
    expect(
      await failure(couple.second.as.mutation(api.chatPresence.mark_thread_read, { p_thread_id: a.thread_id, p_message_id: b.message_id })),
    ).toEqual({ code: "23514", message: "read message must be in the thread" });
  });
});
