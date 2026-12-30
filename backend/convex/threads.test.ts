import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api, internal } from "./_generated/api";
import { enrollPair, unsealed } from "./encryption.testHelpers";
import { sha256Hex } from "./lib/crypto";
import { getByUuid } from "./lib/db";
import { makeMemory } from "./reports.fixtures";
import { sealedReaction } from "./sealedChat.testHelpers";
import { deleteAnswer } from "./lib/dailyAnswers";
import { refreshThreadSummary } from "./lib/threadSummary";
import { answeredRound, answerIdOf, seedQuestion } from "./dailyChat.setup";
import type { SeededQuestion } from "./daily.setup";
import { newUuid } from "./lib/ids";
import { endCouple, failure, op, photo, setMediaEnv, uploadAsset } from "./media.testing";
import { deliverDuePushes } from "./push.testing";
import { addDevice, createCouple, createSignedInUser, endSubscriptions, grantLifetime, newTest, type TestConvex, type TestCouple, type TestUser } from "./test.setup";

beforeEach(() => {
  setMediaEnv();
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-10-10T12:00:00.000Z"));
});
afterEach(() => {
  vi.useRealTimers();
});

const tick = (seconds = 60) => vi.setSystemTime(new Date(Date.now() + seconds * 1000));
const outbox = (t: TestConvex) => t.run((ctx) => ctx.db.query("notification_outbox").collect());

async function newCouple(t: TestConvex, options?: Parameters<typeof createCouple>[1]) {
  const couple = await createCouple(t, options);
  const pair = await enrollPair(t, couple);
  return { ...couple, first: pair.alice, second: pair.bob };
}
type Member = Awaited<ReturnType<typeof newCouple>>["first"];

/** A memory the first partner wrote, with the sender and the memory both inside the couple. */
const createMemory = (t: TestConvex, couple: TestCouple) => makeMemory(t, couple).then(({ id }) => id);

/**
 * The arguments of a message the app would send: `p_body` (text, or null for a message of media only)
 * sealed for this send, and the placement proof for `route`. Everything else passes through.
 * A sender without keys sends what it has, to see which door refuses it first.
 */
type SendArgs = ReturnType<typeof op> & { p_body?: string; p_message_auth?: string; [other: string]: any }; // eslint-disable-line @typescript-eslint/no-explicit-any
async function sealedArgs(user: TestUser | Member, route: string, args: Record<string, unknown> = {}): Promise<SendArgs> {
  const { p_body: text = null, ...rest } = args;
  const operation = op(rest.p_client_operation_id as string | undefined);
  if (!("seal" in user)) return { ...operation, ...(text === null ? {} : { p_body: text as string }), ...rest };
  const revision = operation.p_client_operation_id;
  const media = ((rest.p_media_asset_ids as string[] | null | undefined) ?? []).map((id) => id.toLowerCase());
  const parent = media.length
    ? await user.as.run(async (ctx) => (await getByUuid(ctx, "media_assets", media[0]))?.reserved_parent_id)
    : undefined;
  const id = parent ?? revision;
  const reply = rest.p_reply_to_message_id ? `message:${(rest.p_reply_to_message_id as string).toLowerCase()}`
    : rest.p_reply_to_answer_id ? `answer:${(rest.p_reply_to_answer_id as string).toLowerCase()}` : "";
  const body = text === null ? undefined : await user.seal("thread_body", id, revision, text as string);
  const links = await sha256Hex([reply, media.join(","), rest.p_view_once ? "1" : "0"].join("|"));
  const digest = await sha256Hex([route, id, links, body ? await sha256Hex(body) : "-"].join("|"));
  return {
    ...operation, ...rest, ...(body === undefined ? {} : { p_body: body }),
    p_message_auth: await user.seal("thread_send", digest, revision, "1"),
  };
}

type Result = { thread_id: string; message_id: string }[];

/** The rows with their text unsealed. */
const withText = <T extends { body: string | null }>(rows: T[]) => rows.map((row) => ({ ...row, body: unsealed(row.body) }));
/** The arguments of an edit: the new text sealed for a new revision, and the proof for the one it replaces. */
async function sealedEdit(t: TestConvex, user: Member, messageId: string, text: string) {
  const id = messageId.toLowerCase();
  const message = (await t.run((ctx) => getByUuid(ctx, "thread_messages", id)))!;
  const revision = newUuid();
  const body = await user.seal("thread_body", id, revision, text);
  const object = `${id}:${message.body_revision}:${await sha256Hex(body)}`;
  return {
    p_message_id: messageId,
    p_body: body,
    p_body_revision: revision,
    p_expected_revision: message.body_revision,
    p_message_auth: await user.seal("thread_edit", object, revision, "1"),
  };
}

/** The chat list with the last message's text unsealed. */
const chatList = async (user: TestUser, args: Record<string, unknown> = {}) =>
  (await user.as.query(api.threads.get_conversation_threads, args)).map((row) => ({ ...row, last_message_body: unsealed(row.last_message_body) }));
const messagePage = async (user: TestUser, threadId: string, args: { p_limit?: number; p_before_created_at?: string; p_before_message_id?: string } = {}) => {
  const page = await user.as.query(api.threads.get_thread_messages, { p_thread_id: threadId, p_limit: 50, ...args });
  return { ...page, messages: withText(page.messages) };
};
const messagesOf = async (user: TestUser, threadId: string) => (await messagePage(user, threadId)).messages;

async function memoryThread(user: Member, memoryId: string, body = "Secret message text one"): Promise<Result> {
  const args = await sealedArgs(user, `memory:${memoryId}`, { p_body: body });
  return await user.as.mutation(api.threads.create_memory_thread_with_message, { ...args, p_memory_id: memoryId });
}

/** A round of a daily question that both partners answered (or only the listed users). */
async function dailyInstance(
  t: TestConvex,
  couple: TestCouple,
  answeredBy: TestUser[] = [couple.first, couple.second],
  question?: SeededQuestion,
  at?: string,
) {
  const seeded = question ?? (await seedQuestion(t));
  const instanceId = await answeredRound(t, couple, seeded, { answeredBy, at });
  return { instanceId, questionId: seeded.id };
}

const dailyThread = async (user: TestUser | Member, coupleId: string, questionId: string, body = "Secret message text two", extra: Record<string, unknown> = {}) =>
  user.as.mutation(api.threads.create_daily_question_thread_with_message, {
    ...(await sealedArgs(user, `daily:${questionId}`, { p_body: body, ...extra })),
    p_couple_id: coupleId,
    p_question_id: questionId,
  });

/** A keyless user reacts with what it has, to see which door refuses it first. */
const react = async (user: TestUser | Member, messageId: string, emoji: string | null) =>
  user.as.mutation(
    api.reactions.set_reaction,
    "seal" in user
      ? await sealedReaction(user, "thread_message", messageId, emoji)
      : { p_kind: "thread_message" as const, p_target_id: messageId, p_emoji: emoji, p_operation: op() },
  );

const send = async (user: TestUser | Member, threadId: string, args: Record<string, unknown> = {}) =>
  user.as.mutation(api.threads.send_thread_message, {
    ...(await sealedArgs(user, `thread:${threadId.toLowerCase()}`, { p_body: "hi", ...args })),
    p_thread_id: threadId,
  });

describe("memory threads", () => {
  test("the first message creates the thread and later messages reuse it", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const memoryId = await createMemory(t, couple);
    const [first] = await memoryThread(couple.first, memoryId);
    expect(await t.run((ctx) => ctx.db.query("memory_threads").collect())).toMatchObject([
      { memory_id: memoryId, thread_id: first.thread_id },
    ]);
    expect(await t.run((ctx) => ctx.db.query("conversation_threads").collect())).toMatchObject([
      { id: first.thread_id, couple_id: couple.coupleId, kind: "memory", created_by_user_id: couple.first.userId, moderation_status: "visible" },
    ]);
    const [second] = await memoryThread(couple.second, memoryId, "reply");
    expect(second.thread_id).toBe(first.thread_id);
    expect(second.message_id).not.toBe(first.message_id);
    expect(await t.run((ctx) => ctx.db.query("thread_messages").collect())).toHaveLength(2);
  });

  test("a replay returns the first result without another message", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const memoryId = await createMemory(t, couple);
    const args = { ...(await sealedArgs(couple.first, `memory:${memoryId}`, { p_body: "once" })), p_memory_id: memoryId };
    const first = await couple.first.as.mutation(api.threads.create_memory_thread_with_message, args);
    expect(await couple.first.as.mutation(api.threads.create_memory_thread_with_message, args)).toEqual(first);
    expect(await t.run((ctx) => ctx.db.query("thread_messages").collect())).toHaveLength(1);
    const other = await sealedArgs(couple.first, `memory:${memoryId}`, { p_body: "other", p_client_operation_id: args.p_client_operation_id });
    expect(
      await failure(couple.first.as.mutation(api.threads.create_memory_thread_with_message, { ...other, p_memory_id: memoryId })),
    ).toEqual({ code: "23505", message: "client operation replay hash mismatch" });
  });

  test("queues a generic alert and records the streak activity", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    await addDevice(t, couple.second.userId, { locale: "en", token: "b" });
    await addDevice(t, couple.first.userId, { locale: "en", token: "a" });
    const memoryId = await createMemory(t, couple);
    await t.run(async (ctx) => {
      for (const row of await ctx.db.query("notification_outbox").collect()) await ctx.db.delete(row._id);
    });

    const [result] = await memoryThread(couple.first, memoryId);
    const rows = await outbox(t);
    expect(rows).toHaveLength(1);
    const [row] = rows;
    expect(row.recipient_user_id).toBe(couple.second.userId);
    expect(row.payload).toEqual({
      type: "thread_message_sent",
      couple_id: couple.coupleId,
      thread_id: result.thread_id,
      message_id: result.message_id,
      actor_user_id: couple.first.userId,
      route: "memories",
      deeplink: `paeonia://memories/memory?memoryId=${memoryId}&comments=1`,
      memory_id: memoryId,
    });
    expect(row.apns_collapse_id).toBe(`thread:${result.thread_id}`);
    expect(row.redaction_level).toBe("generic");
    expect([row.title, row.body]).toEqual([undefined, undefined]);
    expect(JSON.stringify(rows)).not.toContain("Secret message");

    const events = await t.run((ctx) => ctx.db.query("couple_activity_events").collect());
    expect(events.filter((event) => event.activity_kind === "thread_message_sent")).toMatchObject([{ user_id: couple.first.userId }]);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("a disabled messages preference suppresses the alert but not the activity", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    await addDevice(t, couple.second.userId);
    const memoryId = await createMemory(t, couple);
    const [{ thread_id }] = await memoryThread(couple.first, memoryId);
    expect(await outbox(t)).toHaveLength(1);
    await t.run(async (ctx) => {
      const preference = await ctx.db.query("notification_preferences").withIndex("by_user_id", (q) => q.eq("user_id", couple.second.userId)).unique();
      await ctx.db.patch(preference!._id, { messages_enabled: false });
    });
    await send(couple.first, thread_id, { p_body: "Secret message text three" });
    expect((await outbox(t)).filter((row) => row.kind === "thread_message_sent")).toHaveLength(1);
    const events = await t.run((ctx) => ctx.db.query("couple_activity_events").collect());
    expect(events.filter((event) => event.activity_kind === "thread_message_sent")).toHaveLength(2);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("a missing or hidden memory is refused", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const denied = { code: "42501", message: "active entitled memory access is required" };
    expect(await failure(memoryThread(couple.first, newUuid()))).toEqual(denied);
    const memoryId = await createMemory(t, couple);
    await couple.first.as.mutation(api.memories.hide_memory, { ...op(), p_memory_id: memoryId, p_expected_revision: 1 });
    expect(await failure(memoryThread(couple.first, memoryId))).toEqual(denied);
  });
});

describe("daily question threads", () => {
  test("starts a thread once both partners answered and uses the daily payload", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    await addDevice(t, couple.second.userId, { locale: "en" });
    const { questionId } = await dailyInstance(t, couple);
    const [result] = await dailyThread(couple.first, couple.coupleId, questionId);
    expect(await t.run((ctx) => ctx.db.query("daily_question_threads").collect())).toMatchObject([
      { couple_id: couple.coupleId, question_id: questionId, thread_id: result.thread_id },
    ]);
    expect(await t.run((ctx) => ctx.db.query("conversation_threads").first())).toMatchObject({ kind: "daily_question" });
    const row = (await outbox(t)).find((item) => item.kind === "thread_message_sent")!;
    expect(row.payload).toEqual({
      type: "thread_message_sent",
      couple_id: couple.coupleId,
      thread_id: result.thread_id,
      message_id: result.message_id,
      actor_user_id: couple.first.userId,
      route: "daily",
      deeplink: `paeonia://daily/chat?questionId=${questionId}`,
      question_id: questionId,
    });
    const [again] = await dailyThread(couple.second, couple.coupleId, questionId, "reply");
    expect(again.thread_id).toBe(result.thread_id);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("a question that comes back keeps one chat for every round", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const question = await seedQuestion(t);
    await dailyInstance(t, couple, undefined, question, "2026-03-03T12:00:00.000Z");
    const [first] = await dailyThread(couple.first, couple.coupleId, question.id);
    // The question returns months later and both answer again.
    await dailyInstance(t, couple, undefined, question, "2026-10-09T12:00:00.000Z");
    const [second] = await dailyThread(couple.second, couple.coupleId, question.id, "again");
    expect(second.thread_id).toBe(first.thread_id);
    expect(await t.run((ctx) => ctx.db.query("daily_question_threads").collect())).toHaveLength(1);
    expect(await t.run((ctx) => ctx.db.query("conversation_threads").collect())).toHaveLength(1);
  });

  test("needs the caller's answer and the partner's answer", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const onlyPartner = await dailyInstance(t, couple, [couple.second]);
    expect(await failure(dailyThread(couple.first, couple.coupleId, onlyPartner.questionId))).toEqual({
      code: "42501",
      message: "you must answer this daily question before starting its thread",
    });
    const onlyMe = await dailyInstance(t, couple, [couple.first]);
    expect(await failure(dailyThread(couple.first, couple.coupleId, onlyMe.questionId))).toEqual({
      code: "23514",
      message: "daily question thread requires both partners to answer",
    });
    expect(await t.run((ctx) => ctx.db.query("conversation_threads").collect())).toHaveLength(0);
  });

  test("answers from two different rounds do not start a chat", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const question = await seedQuestion(t);
    await dailyInstance(t, couple, [couple.first], question, "2026-03-03T12:00:00.000Z");
    await dailyInstance(t, couple, [couple.second], question, "2026-10-09T12:00:00.000Z");
    expect(await failure(dailyThread(couple.first, couple.coupleId, question.id))).toEqual({
      code: "23514",
      message: "daily question thread requires both partners to answer",
    });
  });

  test("refuses unknown questions and rounds that were shuffled away", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    expect(await failure(dailyThread(couple.first, couple.coupleId, newUuid()))).toEqual({
      code: "22023",
      message: "daily question was not found",
    });
    const { questionId } = await dailyInstance(t, couple);
    await t.run(async (ctx) => {
      const instance = await ctx.db.query("daily_question_instances").first();
      await ctx.db.patch(instance!._id, { status: "shuffled" });
    });
    expect(await failure(dailyThread(couple.first, couple.coupleId, questionId))).toEqual({
      code: "42501",
      message: "you must answer this daily question before starting its thread",
    });
  });

  test("a message queued for one couple is refused once the user is in another", async () => {
    const t = newTest();
    const first = await newCouple(t);
    const { questionId } = await dailyInstance(t, first);
    const second = await newCouple(t);
    const denied = { code: "42501", message: "active entitled couple access is required" };
    // The user of the first couple names the other couple, or the couple they have left.
    expect(await failure(dailyThread(first.first, second.coupleId, questionId))).toEqual(denied);
    await endCouple(t, first.coupleId, first.first.userId);
    expect(await failure(dailyThread(first.first, first.coupleId, questionId))).toEqual(denied);
    expect(await t.run((ctx) => ctx.db.query("conversation_threads").collect())).toHaveLength(0);
  });

  test("strangers, former partners, and unentitled couples are refused", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const { questionId } = await dailyInstance(t, couple);
    const stranger = await createSignedInUser(t);
    const denied = { code: "42501", message: "active entitled couple access is required" };
    expect(await failure(dailyThread(stranger, couple.coupleId, questionId))).toEqual(denied);

    const unentitled = await newCouple(t, { entitled: false });
    expect(await failure(dailyThread(unentitled.first, unentitled.coupleId, (await dailyInstance(t, unentitled)).questionId))).toEqual(denied);

    await endCouple(t, couple.coupleId, couple.first.userId);
    expect(await failure(dailyThread(couple.first, couple.coupleId, questionId))).toEqual(denied);
    expect(await failure(dailyThread(couple.second, couple.coupleId, questionId))).toEqual(denied);
  });
});

describe("replies to answers", () => {
  const replyRow = async (user: TestUser, threadId: string, messageId: string) =>
    (await messagesOf(user, threadId)).find((row: { message_id: string }) => row.message_id === messageId);

  test("the first message and later ones can reply to an answer on the page", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const { instanceId, questionId } = await dailyInstance(t, couple);
    const partnerAnswer = await answerIdOf(t, instanceId, couple.second);
    const ownAnswer = await answerIdOf(t, instanceId, couple.first);
    const [first] = await dailyThread(couple.first, couple.coupleId, questionId, "so true", { p_reply_to_answer_id: partnerAnswer.toUpperCase() });
    expect(await replyRow(couple.second, first.thread_id, first.message_id)).toMatchObject({
      reply_to_answer_id: partnerAnswer,
      reply_to_message_id: null,
    });
    const [second] = await send(couple.first, first.thread_id, { p_body: "and mine", p_reply_to_answer_id: ownAnswer });
    expect(await replyRow(couple.first, first.thread_id, second.message_id)).toMatchObject({ reply_to_answer_id: ownAnswer });
  });

  test("an answer the sender can't read, from another question, or hidden is refused", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const question = await seedQuestion(t);
    await dailyInstance(t, couple, undefined, question, "2026-03-03T12:00:00.000Z");
    const [{ thread_id: threadId }] = await dailyThread(couple.first, couple.coupleId, question.id);
    // The question came back and only the partner has answered it so far.
    const { instanceId: unanswered } = await dailyInstance(t, couple, [couple.second], question);
    const unavailable = { code: "23514", message: "reply target is not available" };
    expect(await failure(send(couple.first, threadId, { p_reply_to_answer_id: await answerIdOf(t, unanswered, couple.second) }))).toEqual(
      unavailable,
    );

    const other = await dailyInstance(t, couple);
    expect(
      await failure(send(couple.first, threadId, { p_reply_to_answer_id: await answerIdOf(t, other.instanceId, couple.second) })),
    ).toEqual({ code: "23514", message: "reply target must be in the same thread" });
    expect(await failure(send(couple.first, threadId, { p_reply_to_answer_id: newUuid() }))).toEqual({
      code: "23514",
      message: "reply target must be in the same thread",
    });

    // Once the sender answers that day too, the partner's answer can be quoted, until it is hidden.
    const partnerAnswer = await answerIdOf(t, unanswered, couple.second);
    await t.run(async (ctx) => {
      const now = new Date().toISOString();
      await ctx.db.insert("daily_question_answers", {
        id: newUuid(),
        instance_id: unanswered,
        user_id: couple.first.userId,
        moderation_status: "visible",
        created_at: now,
        updated_at: now,
      });
    });
    await send(couple.first, threadId, { p_reply_to_answer_id: partnerAnswer });
    await t.run(async (ctx) => {
      const row = await ctx.db.query("daily_question_answers").withIndex("by_uuid", (q) => q.eq("id", partnerAnswer)).unique();
      await ctx.db.patch(row!._id, { moderation_status: "hidden" });
    });
    expect(await failure(send(couple.first, threadId, { p_reply_to_answer_id: partnerAnswer }))).toEqual(unavailable);
  });

  test("a memory chat has no answers to reply to, and a message replies to one thing", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const { instanceId, questionId } = await dailyInstance(t, couple);
    const answerId = await answerIdOf(t, instanceId, couple.second);
    const [{ thread_id: memoryThreadId }] = await memoryThread(couple.first, await createMemory(t, couple));
    expect(await failure(send(couple.first, memoryThreadId, { p_reply_to_answer_id: answerId }))).toEqual({
      code: "23514",
      message: "reply target must be in the same thread",
    });
    const [first] = await dailyThread(couple.first, couple.coupleId, questionId);
    expect(
      await failure(send(couple.second, first.thread_id, { p_reply_to_answer_id: answerId, p_reply_to_message_id: first.message_id })),
    ).toEqual({ code: "23514", message: "a message can reply to one target" });
  });
});

describe("reactions on messages", () => {
  const reactionsOn = async (user: TestUser, threadId: string, messageId: string) =>
    (await messagesOf(user, threadId))
      .find((row: { message_id: string }) => row.message_id === messageId)!
      .reactions.map((reaction: { user_id: string; emoji: string }) => ({ user_id: reaction.user_id, emoji: unsealed(reaction.emoji) }));

  async function sentMessage(t: TestConvex) {
    const couple = await newCouple(t);
    const { questionId } = await dailyInstance(t, couple);
    const [first] = await dailyThread(couple.first, couple.coupleId, questionId);
    return { couple, threadId: first.thread_id, messageId: first.message_id };
  }

  test("both partners react to a message, change it, and take it back", async () => {
    const t = newTest();
    const { couple, threadId, messageId } = await sentMessage(t);
    await react(couple.second, messageId.toUpperCase(), "❤️");
    await react(couple.first, messageId, "😂");
    expect(await reactionsOn(couple.first, threadId, messageId)).toEqual(
      expect.arrayContaining([
        { user_id: couple.second.userId, emoji: "❤️" },
        { user_id: couple.first.userId, emoji: "😂" },
      ]),
    );
    await react(couple.second, messageId, "🔥");
    await react(couple.first, messageId, null);
    expect(await reactionsOn(couple.second, threadId, messageId)).toEqual([{ user_id: couple.second.userId, emoji: "🔥" }]);
    expect(await t.run((ctx) => ctx.db.query("reactions").collect())).toHaveLength(1);
  });

  test("a removed message hides its reactions and takes no new ones", async () => {
    const t = newTest();
    const { couple, threadId, messageId } = await sentMessage(t);
    await react(couple.second, messageId, "❤️");
    await t.run(async (ctx) => {
      const row = await ctx.db.query("thread_messages").withIndex("by_uuid", (q) => q.eq("id", messageId)).unique();
      await ctx.db.patch(row!._id, { moderation_status: "hidden" });
    });
    expect(await reactionsOn(couple.first, threadId, messageId)).toEqual([]);
    expect(await failure(react(couple.second, messageId, "😂"))).toEqual({
      code: "23514",
      message: "reaction target is not available",
    });
  });

  test("a plain emoji, a missing operation and an emoji sealed for another message are refused", async () => {
    const t = newTest();
    const { couple, messageId } = await sentMessage(t);
    const refused = { code: "42501", message: "verified encryption required" };
    const mutate = (args: Record<string, unknown>) =>
      failure(couple.second.as.mutation(api.reactions.set_reaction, { p_kind: "thread_message", p_target_id: messageId, ...args } as never));
    expect(await mutate({ p_emoji: "❤️", p_operation: op() })).toEqual(refused);
    expect(await mutate({ p_emoji: null })).toEqual(refused);
    const sealed = await sealedReaction(couple.second, "thread_message", newUuid(), "❤️");
    expect(await mutate({ p_emoji: sealed.p_emoji, p_operation: sealed.p_operation })).toEqual(refused);
    expect(await t.run((ctx) => ctx.db.query("reactions").collect())).toEqual([]);
  });

  test("strangers, former partners, and unknown messages are refused", async () => {
    const t = newTest();
    const { couple, messageId } = await sentMessage(t);
    const denied = { code: "42501", message: "active entitled couple access is required" };
    const stranger = await createSignedInUser(t);
    expect(await failure(react(stranger, messageId, "❤️"))).toEqual(denied);
    expect(await failure(react(couple.first, newUuid(), "❤️"))).toEqual(denied);
    await endCouple(t, couple.coupleId, couple.first.userId);
    expect(await failure(react(couple.second, messageId, "❤️"))).toEqual(denied);
    expect(await t.run((ctx) => ctx.db.query("reactions").collect())).toEqual([]);
  });
});

describe("send_thread_message", () => {
  async function thread(t: TestConvex) {
    const couple = await newCouple(t);
    const memoryId = await createMemory(t, couple);
    const [{ thread_id }] = await memoryThread(couple.first, memoryId);
    return { couple, threadId: thread_id, memoryId };
  }

  test("returns the thread and message ids and keeps only the sealed text", async () => {
    const t = newTest();
    const { couple, threadId } = await thread(t);
    const [row] = await send(couple.second, threadId.toUpperCase(), { p_body: "hello" });
    expect(row.thread_id).toBe(threadId);
    const message = await t.run((ctx) => ctx.db.query("thread_messages").withIndex("by_uuid", (q) => q.eq("id", row.message_id)).unique());
    expect(message).toMatchObject({ sender_user_id: couple.second.userId, thread_id: threadId, body_revision: row.message_id });
    expect(message!.sealed_body).not.toContain("hello");
    expect(unsealed(message!.sealed_body)).toBe("hello");
  });

  test("a replay does not send twice", async () => {
    const t = newTest();
    const { couple, threadId } = await thread(t);
    const args = { ...(await sealedArgs(couple.first, `thread:${threadId}`, { p_body: "once" })), p_thread_id: threadId, p_media_asset_ids: null };
    const first = await couple.first.as.mutation(api.threads.send_thread_message, args);
    expect(await couple.first.as.mutation(api.threads.send_thread_message, args)).toEqual(first);
    expect(await t.run((ctx) => ctx.db.query("thread_messages").collect())).toHaveLength(2);
  });

  test("refuses a message that is not sealed for this send", async () => {
    const t = newTest();
    const { couple, threadId } = await thread(t);
    const refused = { code: "42501", message: "verified encryption required" };
    const call = (args: Record<string, unknown>) =>
      failure(couple.first.as.mutation(api.threads.send_thread_message, { ...op(), p_thread_id: threadId, ...args }));
    const sealed = await sealedArgs(couple.first, `thread:${threadId}`, { p_body: "hello" });
    expect(await call({ p_body: "hello" })).toEqual(refused);
    expect(await call({ p_body: "hello", p_message_auth: sealed.p_message_auth })).toEqual(refused);
    expect(await call({ ...sealed, p_client_operation_id: newUuid() })).toEqual(refused);
    expect(await call({ ...sealed, p_thread_id: newUuid() })).toEqual({ code: "42501", message: "active entitled thread access is required" });
    expect(await call({ ...sealed, p_body: await couple.first.seal("thread_body", sealed.p_client_operation_id, sealed.p_client_operation_id, "") })).toEqual(refused);
    expect(await call({ ...(await sealedArgs(couple.first, `thread:${newUuid()}`, { p_body: "hello" })) })).toEqual(refused);
    expect(await call({ ...sealed, p_media_asset_ids: Array.from({ length: 11 }, () => newUuid()) })).toEqual(refused);
    expect(await t.run((ctx) => ctx.db.query("thread_messages").collect())).toHaveLength(1);
  });

  test("a message needs text or media", async () => {
    const t = newTest();
    const { couple, threadId } = await thread(t);
    expect(await failure(send(couple.first, threadId, { p_body: null }))).toEqual({ code: "42501", message: "verified encryption required" });
  });

  test("rejects repeated media ids and unusable media", async () => {
    const t = newTest();
    const { couple, threadId } = await thread(t);
    const own = await uploadAsset(t, couple.first, photo(couple.coupleId, "thread_message_media", "thread_media"));
    expect(await failure(send(couple.first, threadId, { p_media_asset_ids: [own.assetId, own.assetId] }))).toEqual({
      code: "23514",
      message: "thread message media asset ids must be unique",
    });
    expect(await failure(send(couple.first, threadId, { p_media_asset_ids: [newUuid()] }))).toEqual({
      code: "42501",
      message: "verified encryption required",
    });
    const partnerPhoto = await uploadAsset(t, couple.second, photo(couple.coupleId, "thread_message_media", "thread_media"));
    expect(await failure(send(couple.first, threadId, { p_media_asset_ids: [partnerPhoto.assetId] }))).toEqual({
      code: "23514",
      message: "thread message media asset is not usable",
    });
    expect(await t.run((ctx) => ctx.db.query("thread_messages").collect())).toHaveLength(1);
  });

  test("sends a photo message under the id the upload reserved", async () => {
    const t = newTest();
    const { couple, threadId } = await thread(t);
    const a = await uploadAsset(t, couple.first, photo(couple.coupleId, "thread_message_media", "thread_media"));
    await t.run(async (ctx) => {
      const asset = await ctx.db.query("media_assets").withIndex("by_uuid", (q) => q.eq("id", a.assetId)).unique();
      await ctx.db.patch(asset!._id, { accessibility_text: "A red boat" });
    });
    const [row] = await send(couple.first, threadId, { p_body: null, p_media_asset_ids: [a.assetId] });
    expect(row.message_id).toBe(a.parentId);
    const messages = await messagesOf(couple.second, threadId);
    const message = messages.find((item: { message_id: string }) => item.message_id === a.parentId);
    expect(message).toMatchObject({ body: null, media_asset_ids: [a.assetId] });
    expect(message!.media).toEqual([
      {
        media_asset_id: a.assetId,
        media_type: "image",
        mime_type: "application/octet-stream",
        width: null,
        height: null,
        duration_ms: null,
        accessibility_text: "A red boat",
        encrypted_media: expect.objectContaining({ id: a.assetId, reserved_parent_id: a.parentId, upload_purpose: "thread_media" }),
      },
    ]);
    expect(message!.media_states).toEqual([
      {
        media_asset_id: a.assetId,
        sort_order: 1,
        asset_deleted_at: null,
        asset_moderation_status: "visible",
        asset_storage_delete_status: "none",
        updated_at: expect.any(String),
      },
    ]);
    const [url] = await couple.second.as.mutation(api.media.get_media_signed_url, { p_media_asset_id: a.assetId });
    expect(url.signed_url).toContain("/media?asset=");
  });

  test("a reply points at an earlier message in the same thread", async () => {
    const t = newTest();
    const { couple, threadId } = await thread(t);
    const [first] = await send(couple.first, threadId, { p_body: "question" });
    const [reply] = await send(couple.second, threadId, { p_body: "answer", p_reply_to_message_id: first.message_id.toUpperCase() });
    const rows = await messagesOf(couple.first, threadId);
    const replyRow = rows.find((row: { message_id: string }) => row.message_id === reply.message_id);
    expect(replyRow?.reply_to_message_id).toBe(first.message_id);
  });

  test("a reply to another thread's message or a removed message is refused", async () => {
    const t = newTest();
    const { couple, threadId } = await thread(t);
    const otherMemory = await createMemory(t, couple);
    const [{ message_id: elsewhere }] = await memoryThread(couple.first, otherMemory);
    expect(await failure(send(couple.first, threadId, { p_reply_to_message_id: elsewhere }))).toEqual({
      code: "23514",
      message: "reply target must be in the same thread",
    });
    const [target] = await send(couple.first, threadId, { p_body: "soon hidden" });
    await t.run(async (ctx) => {
      const row = await ctx.db.query("thread_messages").withIndex("by_uuid", (q) => q.eq("id", target.message_id)).unique();
      await ctx.db.patch(row!._id, { moderation_status: "hidden" });
    });
    expect(await failure(send(couple.second, threadId, { p_reply_to_message_id: target.message_id }))).toEqual({
      code: "23514",
      message: "reply target is not available",
    });
  });

  test("strangers and former partners cannot send", async () => {
    const t = newTest();
    const { couple, threadId } = await thread(t);
    const stranger = await createSignedInUser(t);
    const denied = { code: "42501", message: "active entitled thread access is required" };
    expect(await failure(send(stranger, threadId))).toEqual(denied);
    expect(await failure(send(couple.first, newUuid()))).toEqual(denied);
    await endCouple(t, couple.coupleId, couple.first.userId);
    expect(await failure(send(couple.first, threadId))).toEqual(denied);
    expect(await failure(send(couple.second, threadId))).toEqual(denied);
  });

  test("an unentitled couple cannot send", async () => {
    const t = newTest();
    const { couple, threadId } = await thread(t);
    await t.run(async (ctx) => {
      for (const grant of await ctx.db.query("entitlement_grants").collect()) await ctx.db.delete(grant._id);
    });
    expect(await failure(send(couple.first, threadId))).toEqual({
      code: "42501",
      message: "active entitled thread access is required",
    });
  });

  test("a deleted or hidden thread refuses messages", async () => {
    const t = newTest();
    const { couple, threadId, memoryId } = await thread(t);
    await couple.first.as.mutation(api.memories.hide_memory, { ...op(), p_memory_id: memoryId, p_expected_revision: 1 });
    expect(await failure(send(couple.first, threadId))).toEqual({
      code: "42501",
      message: "active entitled thread access is required",
    });
  });
});

describe("edit_thread_message", () => {
  async function sent(t: TestConvex) {
    const couple = await newCouple(t);
    const memoryId = await createMemory(t, couple);
    const [{ thread_id, message_id }] = await memoryThread(couple.first, memoryId, "frist try");
    return { couple, threadId: thread_id, messageId: message_id };
  }
  const row = (t: TestConvex, messageId: string) =>
    t.run((ctx) => ctx.db.query("thread_messages").withIndex("by_uuid", (q) => q.eq("id", messageId.toLowerCase())).unique());
  const edit = async (t: TestConvex, user: Member, messageId: string, text: string) =>
    user.as.mutation(api.threads.edit_thread_message, await sealedEdit(t, user, messageId, text));
  const text = async (t: TestConvex, messageId: string) => unsealed((await row(t, messageId))?.sealed_body);

  test("the sender changes the text and both partners read the edit", async () => {
    const t = newTest();
    const { couple, threadId, messageId } = await sent(t);
    tick(4 * 60);
    await edit(t, couple.first, messageId.toUpperCase(), "first try");
    expect(await text(t, messageId)).toBe("first try");
    expect(await row(t, messageId)).toMatchObject({ edited_at: new Date().toISOString() });
    const rows = await messagesOf(couple.second, threadId);
    expect(rows[0]).toMatchObject({ body: "first try", edited_at: new Date().toISOString() });
  });

  test("sending the same edit again leaves the first edit as it was", async () => {
    const t = newTest();
    const { couple, messageId } = await sent(t);
    const args = await sealedEdit(t, couple.first, messageId, "first try");
    await couple.first.as.mutation(api.threads.edit_thread_message, args);
    const edited = (await row(t, messageId))!;
    tick();
    await couple.first.as.mutation(api.threads.edit_thread_message, args);
    expect(await row(t, messageId)).toEqual(edited);
  });

  test("an edit that is not sealed for this message and revision is refused", async () => {
    const t = newTest();
    const { couple, messageId } = await sent(t);
    const args = await sealedEdit(t, couple.first, messageId, "first try");
    const refused = { code: "42501", message: "verified encryption required" };
    expect(await failure(couple.first.as.mutation(api.threads.edit_thread_message, { ...args, p_body: "first try" }))).toEqual(refused);
    expect(await failure(couple.first.as.mutation(api.threads.edit_thread_message, { p_message_id: messageId, p_body: "first try" }))).toEqual(refused);
    expect(await failure(couple.first.as.mutation(api.threads.edit_thread_message, { ...args, p_expected_revision: newUuid() }))).toEqual(refused);
    expect(await failure(couple.first.as.mutation(api.threads.edit_thread_message, { ...args, p_body_revision: newUuid() }))).toEqual(refused);
    expect(await text(t, messageId)).toBe("frist try");
  });

  test("closes five minutes after sending", async () => {
    const t = newTest();
    const { couple, messageId } = await sent(t);
    tick(5 * 60 + 1);
    expect(await failure(edit(t, couple.first, messageId, "late"))).toEqual({
      code: "23514",
      message: "messages can only be edited for 5 minutes after sending",
    });
  });

  test("only the sender can edit, and not to an empty text", async () => {
    const t = newTest();
    const { couple, messageId } = await sent(t);
    expect(await failure(edit(t, couple.second, messageId, "mine now"))).toEqual({
      code: "42501",
      message: "only the sender can edit a message",
    });
    expect(await failure(edit(t, couple.first, messageId, ""))).toEqual({ code: "42501", message: "verified encryption required" });
  });

  test("a message without text or a hidden message can't be edited", async () => {
    const t = newTest();
    const { couple, messageId } = await sent(t);
    await t.run(async (ctx) => {
      const message = await ctx.db.query("thread_messages").withIndex("by_uuid", (q) => q.eq("id", messageId)).unique();
      await ctx.db.patch(message!._id, { sealed_body: undefined });
    });
    expect(await failure(edit(t, couple.first, messageId, "words"))).toEqual({
      code: "23514",
      message: "only messages with text can be edited",
    });
    await t.run(async (ctx) => {
      const message = await ctx.db.query("thread_messages").withIndex("by_uuid", (q) => q.eq("id", messageId)).unique();
      await ctx.db.patch(message!._id, { moderation_status: "hidden" });
    });
    expect(await failure(edit(t, couple.first, messageId, "words"))).toEqual({
      code: "23514",
      message: "message is not available",
    });
  });

  test("a voice message can't be edited even with text", async () => {
    const t = newTest();
    const { couple, threadId } = await sent(t);
    const voice = await uploadAsset(t, couple.first, {
      kind: "thread_message_media",
      purpose: "voice_note",
      mediaType: "voice",
      extension: "m4a",
      mime: "audio/mp4",
      coupleId: couple.coupleId,
    });
    await send(couple.first, threadId, { p_body: "words", p_media_asset_ids: [voice.assetId] });
    expect(await failure(edit(t, couple.first, voice.parentId, "other words"))).toEqual({
      code: "23514",
      message: "only messages with text can be edited",
    });
  });

  test("a former partner can't edit", async () => {
    const t = newTest();
    const { couple, messageId } = await sent(t);
    await endCouple(t, couple.coupleId, couple.first.userId);
    expect(await failure(edit(t, couple.first, messageId, "still mine"))).toEqual({
      code: "42501",
      message: "active entitled thread access is required",
    });
  });
});

describe("delete_thread_message", () => {
  async function sent(t: TestConvex) {
    const couple = await newCouple(t);
    const memoryId = await createMemory(t, couple);
    const [{ thread_id, message_id }] = await memoryThread(couple.first, memoryId, "regret this");
    return { couple, threadId: thread_id, messageId: message_id };
  }
  const del = (user: TestUser, messageId: string, operationId?: string) =>
    user.as.mutation(api.threads.delete_thread_message, { ...op(operationId), p_message_id: messageId });
  const row = (t: TestConvex, messageId: string) =>
    t.run((ctx) => ctx.db.query("thread_messages").withIndex("by_uuid", (q) => q.eq("id", messageId)).unique());

  test("the sender's message stays as a bare marker without its text or reactions", async () => {
    const t = newTest();
    const { couple, threadId, messageId } = await sent(t);
    await react(couple.second, messageId, "❤️");
    tick();
    await del(couple.first, messageId.toUpperCase());
    expect(await row(t, messageId)).toMatchObject({ deleted_at: new Date().toISOString() });
    expect((await row(t, messageId))!.sealed_body).toBeUndefined();
    expect(await t.run((ctx) => ctx.db.query("reactions").collect())).toEqual([]);
    for (const user of [couple.first, couple.second]) {
      expect((await messagesOf(user, threadId)).find((item: { message_id: string }) => item.message_id === messageId)).toMatchObject({
        body: null,
        deleted_at: new Date().toISOString(),
        sender_user_id: couple.first.userId,
        media: [],
        reactions: [],
      });
    }
  });

  test("a photo message loses its file", async () => {
    const t = newTest();
    const { couple, threadId } = await sent(t);
    const a = await uploadAsset(t, couple.first, photo(couple.coupleId, "thread_message_media", "thread_media"));
    await send(couple.first, threadId, { p_body: "look", p_media_asset_ids: [a.assetId] });
    await del(couple.first, a.parentId);
    const asset = await t.run((ctx) => ctx.db.query("media_assets").withIndex("by_uuid", (q) => q.eq("id", a.assetId)).unique());
    expect(asset).toMatchObject({ storage_delete_status: "pending", deleted_at: expect.any(String) });
    expect(await failure(couple.second.as.mutation(api.media.get_media_signed_url, { p_media_asset_id: a.assetId }))).toEqual({
      code: "42501",
      message: "media asset is not available",
    });
    const shown = (await messagesOf(couple.second, threadId)).find((item: { message_id: string }) => item.message_id === a.parentId);
    expect(shown).toMatchObject({ body: null, media_asset_ids: [], media: [], media_states: [] });
  });

  test("a replay, a second delete and an unknown message change nothing", async () => {
    const t = newTest();
    const { couple, messageId } = await sent(t);
    const operationId = newUuid();
    await del(couple.first, messageId, operationId);
    const first = (await row(t, messageId))!.deleted_at;
    tick();
    await del(couple.first, messageId, operationId);
    await del(couple.first, messageId);
    await del(couple.first, newUuid());
    expect((await row(t, messageId))!.deleted_at).toBe(first);
  });

  describe("under the operation ID of a send, as the app takes back a message it tried to send", () => {
    const taken = { code: "23505", message: "client operation replay hash mismatch" };
    const everything = (t: TestConvex) =>
      t.run(async (ctx) => ({
        messages: (await ctx.db.query("thread_messages").collect()).map((message) => message.id),
        chats: (await ctx.db.query("conversation_threads").collect()).length,
      }));

    /** A send the phone can repeat with the same request, and what the server had before it. */
    async function trySend(t: TestConvex, isFirst: boolean) {
      const { couple, threadId } = await sent(t);
      const memoryId = await createMemory(t, couple);
      const args = await sealedArgs(couple.first, isFirst ? `memory:${memoryId}` : `thread:${threadId}`, { p_body: "regret this" });
      const send = () => isFirst
        ? couple.first.as.mutation(api.threads.create_memory_thread_with_message, { ...args, p_memory_id: memoryId })
        : couple.first.as.mutation(api.threads.send_thread_message, { ...args, p_thread_id: threadId });
      // A text takes the ID of its operation.
      const id = args.p_client_operation_id;
      return { couple, id, send, takeBack: () => del(couple.first, id, id), before: await everything(t) };
    }

    test.each([false, true])("a send that arrives after it makes nothing (first message of a chat: %s)", async (isFirst) => {
      const t = newTest();
      const { send, takeBack, before } = await trySend(t, isFirst);
      await takeBack();
      // The answer can get lost, and then the phone asks again.
      await takeBack();
      expect(await failure(send())).toEqual(taken);
      expect(await everything(t)).toEqual(before);
      await takeBack();
    });

    test.each([false, true])("it says that the message is there, and leaves it to the real deletion (first message of a chat: %s)", async (isFirst) => {
      const t = newTest();
      const { couple, id, send, takeBack } = await trySend(t, isFirst);
      expect(await send()).toMatchObject([{ message_id: id }]);
      for (let ask = 0; ask < 2; ask++) expect(await failure(takeBack())).toEqual(taken);
      expect(unsealed((await row(t, id))!.sealed_body)).toBe("regret this");

      await del(couple.first, id);
      expect(await row(t, id)).toMatchObject({ deleted_at: expect.any(String) });
      expect((await row(t, id))!.sealed_body).toBeUndefined();
      // The send's own replay does not bring it back.
      await send();
      expect((await row(t, id))!.sealed_body).toBeUndefined();
    });
  });

  test("only the sender can delete, and only while in the couple", async () => {
    const t = newTest();
    const { couple, messageId } = await sent(t);
    expect(await failure(del(couple.second, messageId))).toEqual({ code: "42501", message: "only the sender can delete a message" });
    const stranger = await createSignedInUser(t);
    expect(await failure(del(stranger, messageId))).toEqual({ code: "42501", message: "only the sender can delete a message" });
    await endCouple(t, couple.coupleId, couple.first.userId);
    expect(await failure(del(couple.first, messageId))).toEqual({
      code: "42501",
      message: "active entitled thread access is required",
    });
    expect((await row(t, messageId))!.deleted_at).toBeUndefined();
    expect(unsealed((await row(t, messageId))!.sealed_body)).toBe("regret this");
  });

  test("the sender takes a message back after the subscription ended, and nothing else gets through", async () => {
    const t = newTest();
    const { couple, threadId, messageId } = await sent(t);
    await addDevice(t, couple.second.userId, { locale: "en", token: "b" });
    await endSubscriptions(t);
    const refused = { code: "42501", message: "active entitled thread access is required" };
    expect(await failure(send(couple.first, threadId, {}))).toEqual(refused);
    expect(await failure(del(couple.second, messageId))).toEqual({ code: "42501", message: "only the sender can delete a message" });
    await del(couple.first, messageId);
    expect(await row(t, messageId)).toMatchObject({ deleted_at: expect.any(String) });
    expect((await row(t, messageId))!.sealed_body).toBeUndefined();
    expect((await outbox(t)).filter((push) => push.kind === "thread_message_deleted")).toHaveLength(1);

    await grantLifetime(t, couple.first.userId);
    expect((await messagesOf(couple.second, threadId)).find((item: { message_id: string }) => item.message_id === messageId))
      .toMatchObject({ body: null, deleted_at: expect.any(String) });
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("a deleted message takes no reply, edit or reaction, and a reply sent earlier keeps its place", async () => {
    const t = newTest();
    const { couple, threadId, messageId } = await sent(t);
    const [early] = await send(couple.second, threadId, { p_reply_to_message_id: messageId });
    await del(couple.first, messageId);
    expect(await failure(send(couple.second, threadId, { p_reply_to_message_id: messageId }))).toEqual({
      code: "23514",
      message: "reply target is not available",
    });
    expect(
      await failure(couple.first.as.mutation(api.threads.edit_thread_message, { p_message_id: messageId, p_body: "new" })),
    ).toEqual({ code: "23514", message: "message is not available" });
    expect(
      await failure(react(couple.second, messageId, "😂")),
    ).toEqual({ code: "23514", message: "reaction target is not available" });
    const quoting = (await messagesOf(couple.first, threadId)).find((item: { message_id: string }) => item.message_id === early.message_id);
    expect(quoting).toMatchObject({ reply_to_message_id: messageId });
  });

  test("a partner who has not read it gets a silent push that withdraws the alert", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    await addDevice(t, couple.second.userId, { locale: "en", token: "b" });
    const memoryId = await createMemory(t, couple);
    const [{ message_id: messageId }] = await memoryThread(couple.first, memoryId, "regret this");
    await del(couple.first, messageId);
    const pushes = (await outbox(t)).filter((row) => row.kind === "thread_message_deleted");
    expect(pushes).toMatchObject([
      {
        recipient_user_id: couple.second.userId,
        apns_push_type: "background",
        payload: { type: "thread_message_deleted", message_id: messageId },
      },
    ]);
    expect(JSON.stringify(pushes)).not.toContain("regret this");
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("a message the partner already read sends no push", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    await addDevice(t, couple.second.userId, { locale: "en", token: "b" });
    const memoryId = await createMemory(t, couple);
    const [{ thread_id: threadId, message_id: messageId }] = await memoryThread(couple.first, memoryId, "regret this");
    await couple.second.as.mutation(api.chatPresence.mark_thread_read, { p_thread_id: threadId, p_message_id: messageId });
    await del(couple.first, messageId);
    expect((await outbox(t)).filter((row) => row.kind === "thread_message_deleted")).toEqual([]);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("an alert still waiting to be sent is dropped", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    await addDevice(t, couple.second.userId, { locale: "en", token: "b" });
    const memoryId = await createMemory(t, couple);
    const [{ message_id: messageId }] = await memoryThread(couple.first, memoryId, "regret this");
    await del(couple.first, messageId);
    const delivered = await deliverDuePushes(t);
    expect(delivered.map((push) => push.payload.type)).not.toContain("thread_message_sent");
    expect(delivered.map((push) => push.payload.type)).toContain("thread_message_deleted");
    expect((await outbox(t)).find((row) => row.kind === "thread_message_sent")).toMatchObject({ last_error: expect.any(String) });
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });
});

describe("reads", () => {
  test("conversation read cursors distinguish messages with the same timestamp", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const memoryId = await createMemory(t, couple);
    const [first] = await memoryThread(couple.second, memoryId, "One");
    const [second] = await send(couple.second, first.thread_id, { p_body: "Two" });
    const [lower, higher] = [first.message_id, second.message_id].sort();
    await couple.first.as.mutation(api.chatPresence.mark_thread_read, {
      p_thread_id: first.thread_id, p_message_id: lower,
    });
    const [summary] = await couple.first.as.query(api.threads.get_conversation_threads, {});
    expect(summary).toMatchObject({
      last_message_id: higher,
      viewer_read_through_message_id: lower,
      last_message_at: summary.viewer_read_through_at,
    });
    expect(await couple.first.as.query(api.badges.get_badges, {})).toMatchObject({ questions: 1 });
  });

  test("get_conversation_threads lists every chat with its last message", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const memoryId = await createMemory(t, couple);
    const [{ thread_id: memoryThreadId }] = await memoryThread(couple.first, memoryId, "memory hello");
    tick();
    const { questionId } = await dailyInstance(t, couple);
    const [daily] = await dailyThread(couple.second, couple.coupleId, questionId, "daily hello");
    tick();
    const [last] = await send(couple.first, memoryThreadId, { p_body: "latest" });
    // A thread without messages sorts before the others, like a descending order with nulls first.
    await t.run(async (ctx) => {
      const now = new Date().toISOString();
      await ctx.db.insert("conversation_threads", {
        id: "00000000-0000-4000-8000-0000000000aa",
        couple_id: couple.coupleId,
        kind: "memory",
        created_by_user_id: couple.first.userId,
        moderation_status: "visible",
        created_at: now,
        updated_at: now,
      });
    });

    const listed = await chatList(couple.second);
    const rows = ["00000000-0000-4000-8000-0000000000aa", memoryThreadId, daily.thread_id]
      .map((id) => listed.find((row: { thread_id: string }) => row.thread_id === id)!);
    expect(listed).toHaveLength(3);
    expect(rows[1]).toEqual({
      thread_id: memoryThreadId,
      couple_id: couple.coupleId,
      kind: "memory",
      daily_question_id: null,
      memory_id: memoryId,
      story_id: null,
      game_kind: null,
      available: true,
      created_by_user_id: couple.first.userId,
      created_at: expect.any(String),
      updated_at: expect.any(String),
      deleted_at: null,
      moderation_status: "visible",
      private_topic: false,
      topic_key: null,
      last_message_id: last.message_id,
      last_message_at: new Date().toISOString(),
      last_message_sender_user_id: couple.first.userId,
      last_message_deleted_at: null,
      last_message_moderation_status: "visible",
      last_message_body: "latest",
      last_message_body_revision: last.message_id,
      last_message_auth: expect.objectContaining({ route: `thread:${memoryThreadId}` }),
      last_message_media_type: null,
      last_message_call: null,
      last_message_talk: null,
      last_message_opened: null,
      viewer_read_through_at: null,
      viewer_read_through_message_id: null,
      has_unread: true,
    });
    expect(rows[2]).toMatchObject({ kind: "daily_question", daily_question_id: questionId, memory_id: null, last_message_body: "daily hello", has_unread: false });
    expect(rows[0]).toMatchObject({ last_message_id: null, last_message_at: null, last_message_body: null, has_unread: false });
  });

  test("get_conversation_threads marks a question chat unavailable once no round has both answers", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const deleted = await dailyInstance(t, couple);
    await dailyThread(couple.second, couple.coupleId, deleted.questionId);
    const hidden = await dailyInstance(t, couple);
    await dailyThread(couple.second, couple.coupleId, hidden.questionId);
    const questionIds = async () =>
      (await couple.first.as.query(api.threads.get_conversation_threads, {}))
        .filter((row: { available: boolean }) => row.available)
        .map((row: { daily_question_id: string | null }) => row.daily_question_id);
    expect(await questionIds()).toHaveLength(2);

    await t.run(async (ctx) => {
      const answerOf = async (instanceId: string) =>
        (await ctx.db
          .query("daily_question_answers")
          .withIndex("by_instance_id_user_id", (q) => q.eq("instance_id", instanceId).eq("user_id", couple.second.userId))
          .unique())!;
      await ctx.db.patch((await answerOf(deleted.instanceId))._id, { deleted_at: new Date().toISOString() });
      await ctx.db.patch((await answerOf(hidden.instanceId))._id, { moderation_status: "hidden" });
    });
    expect(await questionIds()).toEqual([]);
  });

  test("get_conversation_threads keeps a question chat while another round still has both answers", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const question = await seedQuestion(t);
    const early = await dailyInstance(t, couple, undefined, question, "2026-03-03T12:00:00.000Z");
    await dailyInstance(t, couple, undefined, question, "2026-10-09T12:00:00.000Z");
    await dailyThread(couple.second, couple.coupleId, question.id);
    await t.run(async (ctx) => {
      const answers = await ctx.db
        .query("daily_question_answers")
        .withIndex("by_instance_id_user_id", (q) => q.eq("instance_id", early.instanceId))
        .collect();
      for (const answer of answers) await ctx.db.patch(answer._id, { deleted_at: new Date().toISOString() });
    });
    const rows = await couple.first.as.query(api.threads.get_conversation_threads, {});
    expect(rows.map((row: { daily_question_id: string | null; available: boolean }) => [row.daily_question_id, row.available]))
      .toEqual([[question.id, true]]);
  });

  test("get_thread_messages pages from the newest message back", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const [{ thread_id }] = await memoryThread(couple.first, await createMemory(t, couple), "m1");
    const ids: string[] = [];
    for (const body of ["m2", "m3", "m4", "m5"]) {
      tick();
      ids.push((await send(couple.second, thread_id, { p_body: body }))[0].message_id);
    }
    const newest = await messagePage(couple.first, thread_id, { p_limit: 2 });
    expect(newest.messages.map((row: { message_id: string }) => row.message_id)).toEqual(ids.slice(-2));
    expect(newest.has_more).toBe(true);
    const [oldest] = newest.messages;
    const older = await messagePage(couple.first, thread_id, {
      p_limit: 2,
      p_before_created_at: oldest.created_at,
      p_before_message_id: oldest.message_id,
    });
    expect(older.messages.map((row: { message_id: string }) => row.message_id)).toEqual(ids.slice(0, 2));
    expect(older.has_more).toBe(true);
    const first = older.messages[0];
    const last = await messagePage(couple.first, thread_id, {
      p_limit: 2,
      p_before_created_at: first.created_at,
      p_before_message_id: first.message_id,
    });
    expect(last.messages.map((row) => row.body)).toEqual(["m1"]);
    expect(last.has_more).toBe(false);
  });

  test("get_thread_messages orders by time and hides the text of removed messages", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const memoryId = await createMemory(t, couple);
    const [{ thread_id, message_id }] = await memoryThread(couple.first, memoryId, "first");
    tick();
    const [second] = await send(couple.second, thread_id, { p_body: "second" });
    await t.run(async (ctx) => {
      const message = await ctx.db.query("thread_messages").withIndex("by_uuid", (q) => q.eq("id", second.message_id)).unique();
      await ctx.db.patch(message!._id, { moderation_status: "hidden" });
    });
    const rows = await messagesOf(couple.first, thread_id);
    expect(rows.map((row: { message_id: string }) => row.message_id)).toEqual([message_id, second.message_id]);
    expect(rows[0]).toEqual({
      thread_id,
      message_id,
      sender_user_id: couple.first.userId,
      body: "first",
      body_revision: message_id,
      message_auth: expect.objectContaining({ route: `memory:${memoryId}` }),
      reply_to_message_id: null,
      reply_to_answer_id: null,
      reply_to_game_result_source: null,
      created_at: expect.any(String),
      edited_at: null,
      deleted_at: null,
      moderation_status: "visible",
      media_asset_ids: [],
      media: [],
      media_states: [],
      reactions: [],
      call: null,
      talk: null,
      view_once: null,
      saved_by_user_id: null,
      screenshot_at: null,
    });
    expect(rows[1]).toMatchObject({ body: null, moderation_status: "hidden" });
  });

  test("an open chat reads the same page from the newest rows, the window's names and the rows it lacks", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const [{ thread_id, message_id }] = await memoryThread(couple.first, await createMemory(t, couple), "m1");
    for (const body of ["m2", "m3", "m4"]) {
      tick();
      await send(couple.second, thread_id, { p_body: body });
    }
    type Row = { message_id: string; digest: string };
    const read = async (args: object) =>
      (await couple.first.as.query(api.threads.get_thread_messages, { p_thread_id: thread_id, p_limit: 3, ...args })) as
        { messages: Row[]; has_more: boolean; window?: string[] };
    const idOf = (name: string) => name.split(":")[0];
    const before = await read({ p_newest: 2 });
    expect(before.messages.map((row) => `${row.message_id}:${row.digest}`)).toEqual(before.window!.slice(-2));
    expect(before.has_more).toBe(true);

    // A reaction leaves the message row alone, and a moderator's change leaves `updated_at` alone.
    const [reacted, hidden, untouched] = before.window!.map(idOf);
    await couple.first.as.mutation(api.reactions.set_reaction, await sealedReaction(couple.first, "thread_message", reacted, "❤️"));
    await t.run(async (ctx) => {
      await ctx.db.patch((await getByUuid(ctx, "thread_messages", hidden))!._id, { moderation_status: "hidden" });
    });
    const after = await read({ p_newest: 0 });
    expect(after.messages).toEqual([]);
    expect(after.window!.filter((name) => !before.window!.includes(name)).map(idOf)).toEqual([reacted, hidden]);
    const lacking = await read({ p_message_ids: [reacted, hidden, untouched] });
    expect(lacking.messages.map((row) => `${row.message_id}:${row.digest}`)).toEqual(after.window);
    expect(lacking.messages.map(({ digest: _, ...row }) => row)).toEqual((await read({})).messages);

    // Only this chat's messages, and only for its couple.
    const [other] = await memoryThread(couple.first, await createMemory(t, couple), "elsewhere");
    expect((await read({ p_message_ids: [other.message_id, message_id] })).messages.map((row) => row.message_id)).toEqual([message_id]);
    const stranger = await createSignedInUser(t);
    expect(await stranger.as.query(api.threads.get_thread_messages, { p_thread_id: thread_id, p_limit: 3, p_message_ids: [message_id] }))
      .toEqual({ messages: [], has_more: false });
  });

  test("strangers and former partners get nothing", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const memoryId = await createMemory(t, couple);
    const [{ thread_id }] = await memoryThread(couple.first, memoryId);
    const stranger = await createSignedInUser(t);
    const read = (user: TestUser) => messagesOf(user, thread_id);
    expect(await read(stranger)).toEqual([]);
    expect(await read(couple.second)).toHaveLength(1);
    expect(await failure(stranger.as.query(api.threads.get_conversation_threads, {}))).toEqual({
      code: "42501",
      message: "active entitled couple access is required",
    });
    await endCouple(t, couple.coupleId, couple.first.userId);
    expect(await read(couple.first)).toEqual([]);
    expect(await read(couple.second)).toEqual([]);
    expect(await failure(couple.second.as.query(api.threads.get_conversation_threads, {}))).toMatchObject({ code: "42501" });
  });

  test("an unentitled couple gets nothing", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const memoryId = await createMemory(t, couple);
    const [{ thread_id }] = await memoryThread(couple.first, memoryId);
    await t.run(async (ctx) => {
      for (const grant of await ctx.db.query("entitlement_grants").collect()) await ctx.db.delete(grant._id);
    });
    expect(await messagesOf(couple.first, thread_id)).toEqual([]);
    expect(await failure(couple.first.as.query(api.threads.get_conversation_threads, {}))).toMatchObject({ code: "42501" });
  });
});

describe("the chat list's kept state", () => {
  type Row = { thread_id: string; updated_at: string; has_unread: boolean; available: boolean; last_message_body: string | null; deleted_at: string | null };
  const page = (user: TestUser, after?: Row) =>
    chatList(user, after ? { p_updated_after: after.updated_at, p_cursor_thread_id: after.thread_id } : {}) as Promise<Row[]>;
  /** Every page after `after`, as the app follows them. */
  async function changesAfter(user: TestUser, after?: Row) {
    const rows: Row[] = [];
    for (;;) {
      const next = await page(user, after);
      if (next.length === 0) return rows;
      rows.push(...next);
      after = next.at(-1);
    }
  }
  const badge = async (user: TestUser) => (await user.as.query(api.badges.get_badges, {})).questions;

  test("taking back the newest message keeps the chat unread while an older message waits", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const [first] = await memoryThread(couple.first, await createMemory(t, couple), "first");
    tick(1);
    const [second] = await send(couple.first, first.thread_id, { p_body: "second" });
    tick(1);
    await couple.first.as.mutation(api.threads.delete_thread_message, { ...op(), p_message_id: second.message_id });
    const [cursor] = await changesAfter(couple.second);
    expect(cursor).toMatchObject({ thread_id: first.thread_id, has_unread: true, last_message_id: first.message_id });
    expect(await badge(couple.second)).toBe(1);

    // Hidden and shown again behind the taken back message, the older message waits again.
    const moderateFirst = (moderation_status: "hidden" | "visible") => t.run(async (ctx) => {
      const row = (await ctx.db.query("thread_messages").withIndex("by_uuid", (q) => q.eq("id", first.message_id)).unique())!;
      await ctx.db.patch(row._id, { moderation_status });
      await refreshThreadSummary(ctx, first.thread_id);
    });
    await moderateFirst("hidden");
    expect(await badge(couple.second)).toBe(0);
    // Nothing is left to show, and the app hides a taken back message.
    expect((await chatList(couple.second))[0]).toMatchObject({
      last_message_id: second.message_id, last_message_deleted_at: expect.any(String), last_message_body: null,
    });
    await moderateFirst("visible");
    expect(await badge(couple.second)).toBe(1);
  });

  test("send, edit, read, delete and a closed question chat each send the chat again with the right state", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const memoryId = await createMemory(t, couple);
    const [sent] = await memoryThread(couple.first, memoryId, "hello");
    let [cursor] = await changesAfter(couple.second);
    expect(cursor).toMatchObject({ thread_id: sent.thread_id, has_unread: true, last_message_body: "hello" });
    expect(await badge(couple.second)).toBe(1);
    expect(await page(couple.second, cursor)).toEqual([]);

    tick(1);
    await couple.first.as.mutation(api.threads.edit_thread_message, await sealedEdit(t, couple.first, sent.message_id, "hello again"));
    [cursor] = await changesAfter(couple.second, cursor);
    expect(cursor).toMatchObject({ last_message_body: "hello again", has_unread: true });

    tick(1);
    await couple.second.as.mutation(api.chatPresence.mark_thread_read, { p_thread_id: sent.thread_id, p_message_id: sent.message_id });
    [cursor] = await changesAfter(couple.second, cursor);
    expect(cursor).toMatchObject({ has_unread: false });
    expect(await badge(couple.second)).toBe(0);

    tick(1);
    const [reply] = await send(couple.first, sent.thread_id, { p_body: "are you there" });
    [cursor] = await changesAfter(couple.second, cursor);
    expect(cursor).toMatchObject({ has_unread: true, last_message_body: "are you there" });
    tick(1);
    await couple.first.as.mutation(api.threads.delete_thread_message, { ...op(), p_message_id: reply.message_id });
    [cursor] = await changesAfter(couple.second, cursor);
    // The message before it is the newest one left.
    expect(cursor).toMatchObject({
      has_unread: false, last_message_id: sent.message_id, last_message_body: "hello again", last_message_deleted_at: null,
    });
    expect(await badge(couple.second)).toBe(0);

    // A day before, so the answer itself no longer waits on today's card.
    const { questionId, instanceId } = await dailyInstance(t, couple, undefined, undefined, "2026-10-09T12:00:00.000Z");
    tick(1);
    const [daily] = await dailyThread(couple.first, couple.coupleId, questionId, "about the question");
    [cursor] = await changesAfter(couple.second, cursor);
    expect(cursor).toMatchObject({ thread_id: daily.thread_id, available: true, has_unread: true });
    expect(await badge(couple.second)).toBe(1);
    tick(1);
    await t.run(async (ctx) => {
      const answer = await ctx.db.query("daily_question_answers")
        .withIndex("by_instance_id_user_id", (q) => q.eq("instance_id", instanceId).eq("user_id", couple.second.userId)).unique();
      await deleteAnswer(ctx, couple.coupleId, answer!);
    });
    [cursor] = await changesAfter(couple.second, cursor);
    expect(cursor).toMatchObject({ thread_id: daily.thread_id, available: false, has_unread: false });
    expect(await badge(couple.second)).toBe(0);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("a call that ended after the last message leaves the chat unread, and hiding the message clears it", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const [sent] = await couple.first.as.mutation(api.threads.create_couple_thread_with_message, {
      ...(await sealedArgs(couple.first, `couple:${couple.coupleId}`, { p_body: "call me" })), p_couple_id: couple.coupleId,
    });
    tick(1);
    await t.run(async (ctx) => {
      await ctx.db.insert("thread_messages", {
        id: newUuid(), thread_id: sent.thread_id, couple_id: couple.coupleId, sender_user_id: couple.second.userId,
        call: { outcome: "completed", duration_seconds: 60 }, moderation_status: "visible",
        created_at: new Date().toISOString(), updated_at: new Date().toISOString(),
      });
      await refreshThreadSummary(ctx, sent.thread_id);
    });
    expect(await badge(couple.second)).toBe(1);

    const thread = () => t.run((ctx) => ctx.db.query("conversation_threads").withIndex("by_uuid", (q) => q.eq("id", sent.thread_id)).unique());
    const before = (await thread())!.updated_at;
    const reportId = await couple.second.as.mutation(api.reports.submit_leave_and_report, {
      ...op(), p_reason: "privacy", p_note: null, p_target_kind: "thread_message", p_target_id: sent.message_id,
      p_target_aux_id: null, p_block_reported_user: false,
    });
    tick(1);
    await t.mutation(internal.moderation.apply_report_moderation_action, {
      p_report_id: reportId, p_action_kind: "hide", p_operator_identifier: "ops@paeonia.no",
    });
    expect((await thread())!.updated_at > before).toBe(true);
    expect((await thread())!.unread_for_user_id).toBeUndefined();
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("a memory hidden by moderation stops its chat waiting, and showing it again brings the wait back", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const memoryId = await createMemory(t, couple);
    const [sent] = await memoryThread(couple.first, memoryId, "hello");
    const thread = () => t.run((ctx) => ctx.db.query("conversation_threads").withIndex("by_uuid", (q) => q.eq("id", sent.thread_id)).unique());
    expect((await thread())!.unread_for_user_id).toBe(couple.second.userId);

    // A partner who left can still report, and the couple can come back with the report open.
    await couple.second.as.mutation(api.relationship.leave_relationship, op());
    const reportId = await couple.second.as.mutation(api.reports.submit_leave_and_report, {
      ...op(), p_reason: "privacy", p_note: null, p_target_kind: "memory", p_target_id: memoryId,
      p_target_aux_id: null, p_block_reported_user: false,
    });
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    const moderate = (action: string) => t.mutation(internal.moderation.apply_report_moderation_action, {
      p_report_id: reportId, p_action_kind: action, p_operator_identifier: "ops@paeonia.no",
    });
    await moderate("hide");
    expect((await thread())!.unread_for_user_id).toBeUndefined();

    await t.run(async (ctx) => {
      const row = (await ctx.db.query("couples").withIndex("by_uuid", (q) => q.eq("id", couple.coupleId)).unique())!;
      await ctx.db.patch(row._id, { status: "active", ended_at: undefined, end_reason: undefined, delete_after: undefined });
      for (const member of await ctx.db.query("couple_members").withIndex("by_couple_id_user_id", (q) => q.eq("couple_id", couple.coupleId)).collect()) {
        await ctx.db.patch(member._id, { status: "active", left_at: undefined });
      }
    });
    // Any later refresh of the chat, such as a read mark, still finds nobody waiting.
    await t.run((ctx) => refreshThreadSummary(ctx, sent.thread_id));
    expect(await badge(couple.second)).toBe(0);
    tick(1);
    await moderate("restore");
    expect((await thread())!.unread_for_user_id).toBe(couple.second.userId);
    expect(await badge(couple.second)).toBe(1);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("over a thousand chats read in bounded pages, and the badge reads only the ones that wait", async () => {
    const t = newTest({ enforceLimits: true });
    const couple = await newCouple(t);
    const count = 1_200;
    // A few years of comments and replies. Reading them all at once, four or more index reads
    // each, passes Convex's 4,096 per call.
    for (let chunk = 0; chunk < count; chunk += 200) await t.run(async (ctx) => {
      const now = new Date().toISOString();
      for (let i = chunk; i < chunk + 200; i += 1) {
        const id = newUuid();
        const at = new Date(Date.now() - (count - i) * 60_000).toISOString();
        const messageId = newUuid();
        // The summary a new unread message leaves. Computing it here for each chat took most of a minute.
        await ctx.db.insert("conversation_threads", {
          id, couple_id: couple.coupleId, kind: "memory", created_by_user_id: couple.first.userId,
          moderation_status: "visible", created_at: at, updated_at: now,
          counted_message_id: messageId, unread_for_user_id: couple.second.userId,
        });
        const memoryId = newUuid();
        await ctx.db.insert("memories", {
          id: memoryId, couple_id: couple.coupleId, title: "Trip", memory_date: "2026-10-01", created_by_user_id: couple.first.userId,
          last_edited_by_user_id: couple.first.userId, revision: 1, moderation_status: "visible", created_at: at, updated_at: at,
        });
        await ctx.db.insert("memory_threads", { memory_id: memoryId, thread_id: id, created_at: at });
        await ctx.db.insert("thread_messages", {
          id: messageId, thread_id: id, couple_id: couple.coupleId, sender_user_id: couple.first.userId,
          sealed_body: `message ${i}`, moderation_status: "visible", created_at: at, updated_at: at,
        });
      }
    });
    const rows = await changesAfter(couple.second);
    expect(new Set(rows.map((row) => row.thread_id)).size).toBe(count);
    expect(rows.every((row) => row.has_unread)).toBe(true);
    expect(await badge(couple.second)).toBe(99);
    expect(await badge(couple.first)).toBe(0);
  }, 180_000);
});
