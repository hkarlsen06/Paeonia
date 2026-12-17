import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api, internal } from "./_generated/api";
import { seedCatalog, textQuestions } from "./daily.setup";
import { encryptedPair } from "./encryption.testHelpers";
import { newUuid } from "./lib/ids";
import { op, photo, setMediaEnv, uploadAsset } from "./media.testing";
import { makeMemory } from "./reports.fixtures";
import { sealedSend } from "./sealedChat.testHelpers";
import { addDevice, createCouple, createSignedInUser, newTest, type TestConvex, type TestCouple } from "./test.setup";

const NOW = "2026-10-10T12:00:00.000Z";

beforeEach(() => {
  setMediaEnv();
  vi.useFakeTimers();
  vi.setSystemTime(new Date(NOW));
});
afterEach(() => {
  vi.useRealTimers();
});

/** An encrypted couple, whose members seal what they write like the phone does. */
async function sealedCouple() {
  const pair = await encryptedPair();
  const couple: TestCouple = { first: pair.alice, second: pair.bob, coupleId: pair.coupleId, pairId: pair.pairId };
  return { ...pair, couple };
}
type Member = Awaited<ReturnType<typeof encryptedPair>>["alice"];

async function answerDaily(user: Member, instanceId: string) {
  const operation = op();
  const answerId = newUuid();
  const text = await user.seal("daily_text", `${answerId}:${instanceId}`, operation.p_client_operation_id, "An answer", "g");
  await user.as.mutation(api.daily.submit_daily_answer, {
    ...operation, p_instance_id: instanceId, p_payload: { answer_id: answerId, text },
  });
}

const outbox = (t: TestConvex) => t.run((ctx) => ctx.db.query("notification_outbox").collect());

/** The first partner posts a story, which waits for the second partner until they open it. */
async function postStory(t: TestConvex, couple: TestCouple): Promise<string> {
  const storyId = newUuid();
  const up = await uploadAsset(t, couple.first, { ...photo(couple.coupleId, "story", "story_photo"), parentId: storyId });
  await couple.first.as.mutation(api.stories.post_story, { p_story_id: storyId, p_media_asset_id: up.assetId, ...op() });
  return storyId;
}

/** The first partner makes a memory and the second partner comments on it. */
async function commentOnMemory(t: TestConvex, couple: TestCouple): Promise<{ memoryId: string; threadId: string; messageId: string }> {
  const { id: memoryId } = await makeMemory(t, couple);
  const [row] = await couple.second.as.mutation(api.threads.create_memory_thread_with_message, {
    ...(await sealedSend(couple.second as Member, `memory:${memoryId}`, "Best weekend")),
    p_memory_id: memoryId,
  });
  return { memoryId, threadId: row.thread_id, messageId: row.message_id };
}

describe("get_badges", () => {
  test("refuses a caller who is not signed in", async () => {
    const t = newTest();
    await expect(t.query(api.badges.get_badges, { p_refresh_key: "renewed" })).rejects.toThrow();
  });

  test("is zero for someone without a couple", async () => {
    const t = newTest();
    const user = await createSignedInUser(t, {});
    expect(await user.as.query(api.badges.get_badges, {})).toEqual({ questions: 0, games: 0, us: 0, more: 0, icon: 0, next_change_in_ms: null });
  });

  test.each([
    { messages: true, answers: true, icon: 1 },
    { messages: false, answers: true, icon: 1 },
    { messages: true, answers: false, icon: 1 },
    { messages: false, answers: false, icon: 0 },
  ])("counts one daily conversation with both an unseen answer and a message, switches $messages/$answers", async ({ messages, answers, icon }) => {
    const { t, couple } = await sealedCouple();
    await seedCatalog(t, textQuestions(3));
    const [snapshot] = await couple.first.as.mutation(api.daily.start_daily_challenge_snapshot, op());
    const question = snapshot.questions[0];
    for (const user of [couple.first, couple.second]) await answerDaily(user as Member, question.instance_id);
    const [message] = await couple.second.as.mutation(api.threads.create_daily_question_thread_with_message, {
      ...(await sealedSend(couple.second as Member, `daily:${question.question_id}`, "A reply")),
      p_couple_id: couple.coupleId, p_question_id: question.question_id,
    });
    await couple.first.as.mutation(api.identity.set_notification_preference, {
      p_column: "messages_enabled", p_enabled: messages,
    });
    await couple.first.as.mutation(api.identity.set_notification_preference, {
      p_column: "partner_answered_enabled", p_enabled: answers,
    });
    expect(await couple.first.as.query(api.badges.get_badges, {})).toMatchObject({ questions: 1, icon });
    await couple.first.as.mutation(api.chatPresence.mark_daily_answer_seen, { p_instance_id: question.instance_id });
    expect(await couple.first.as.query(api.badges.get_badges, {})).toMatchObject({ questions: 1, icon: messages ? 1 : 0 });
    await couple.first.as.mutation(api.chatPresence.mark_thread_read, {
      p_thread_id: message.thread_id, p_message_id: message.message_id,
    });
    expect(await couple.first.as.query(api.badges.get_badges, {})).toMatchObject({ questions: 0, icon: 0 });
  });

  test("old unseen daily answers leave the badge but unread messages in their chat still count", async () => {
    const { t, couple } = await sealedCouple();
    await seedCatalog(t, textQuestions(3));
    const [snapshot] = await couple.first.as.mutation(api.daily.start_daily_challenge_snapshot, op());
    const question = snapshot.questions[0];
    for (const user of [couple.first, couple.second]) await answerDaily(user as Member, question.instance_id);
    vi.setSystemTime(new Date("2026-10-11T12:00:00.000Z"));
    expect(await couple.first.as.query(api.badges.get_badges, { p_refresh_key: "next-day" }))
      .toMatchObject({ questions: 0 });
    await couple.second.as.mutation(api.threads.create_daily_question_thread_with_message, {
      ...(await sealedSend(couple.second as Member, `daily:${question.question_id}`, "A later reply")),
      p_couple_id: couple.coupleId, p_question_id: question.question_id,
    });
    expect(await couple.first.as.query(api.badges.get_badges, {})).toMatchObject({ questions: 1 });
  });

  test("counts the partner's unseen story for the partner only, until it is opened", async () => {
    const { t, couple } = await sealedCouple();
    const storyId = await postStory(t, couple);
    expect(await couple.second.as.query(api.badges.get_badges, {})).toMatchObject({ us: 1, icon: 1 });
    expect(await couple.first.as.query(api.badges.get_badges, {})).toMatchObject({ us: 0, icon: 0 });
    await couple.second.as.mutation(api.stories.mark_story_seen, { p_story_id: storyId });
    expect(await couple.second.as.query(api.badges.get_badges, {})).toMatchObject({ us: 0, icon: 0 });
  });

  test("counts a memory comment on Questions until it is read", async () => {
    const { t, couple } = await sealedCouple();
    const { threadId, messageId } = await commentOnMemory(t, couple);
    expect(await couple.first.as.query(api.badges.get_badges, {})).toEqual({
      questions: 1,
      games: 0,
      us: 0,
      more: 0,
      icon: 1,
      next_change_in_ms: null,
    });
    expect(await couple.second.as.query(api.badges.get_badges, {})).toMatchObject({ questions: 0, icon: 0 });
    await couple.first.as.mutation(api.chatPresence.mark_thread_read, { p_thread_id: threadId, p_message_id: messageId });
    expect(await couple.first.as.query(api.badges.get_badges, {})).toMatchObject({ questions: 0, icon: 0 });
  });

  test("a memory comment stops counting once the memory is deleted", async () => {
    const { t, couple } = await sealedCouple();
    const { memoryId } = await commentOnMemory(t, couple);
    await couple.second.as.mutation(api.memories.hide_memory, { ...op(), p_memory_id: memoryId, p_expected_revision: 1 });
    expect(await couple.first.as.query(api.badges.get_badges, {})).toMatchObject({ questions: 0, icon: 0 });
  });

  test("chats of deleted memories never crowd a real unread chat out of the count", async () => {
    const { t, couple } = await sealedCouple();
    for (let i = 0; i < 100; i += 1) {
      // Spread the writes out so the per-account limits never refuse one.
      vi.setSystemTime(new Date(Date.parse(NOW) + i * 60 * 60 * 1000));
      const { id: memoryId } = await makeMemory(t, { ...couple, first: couple.second });
      await couple.second.as.mutation(api.threads.create_memory_thread_with_message, {
        ...(await sealedSend(couple.second as Member, `memory:${memoryId}`, "Look")), p_memory_id: memoryId,
      });
      await couple.second.as.mutation(api.memories.hide_memory, { ...op(), p_memory_id: memoryId, p_expected_revision: 1 });
    }
    await couple.second.as.mutation(api.threads.create_couple_thread_with_message, {
      ...(await sealedSend(couple.second as Member, `couple:${couple.coupleId}`, "Hi")), p_couple_id: couple.coupleId,
    });
    expect(await couple.first.as.query(api.badges.get_badges, {})).toMatchObject({ questions: 1 });
  });

  test("a missed call counts in the couple chat until it is read, and a completed call never does", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    const device = newUuid();
    const missed = newUuid();
    await couple.first.as.mutation(api.calls.start_call, { p_call_id: missed, p_device_id: device, p_video: false });
    await couple.first.as.mutation(api.calls.end_call, { p_call_id: missed });
    expect(await couple.second.as.query(api.badges.get_badges, {})).toMatchObject({ questions: 1, icon: 1 });
    // The caller sent it, so it waits for nobody else.
    expect(await couple.first.as.query(api.badges.get_badges, {})).toMatchObject({ questions: 0, icon: 0 });
    const threadId = (await t.run((ctx) => ctx.db.query("conversation_threads").first()))!.id;
    await couple.second.as.mutation(api.chatPresence.mark_thread_read, { p_thread_id: threadId, p_message_id: missed });
    expect(await couple.second.as.query(api.badges.get_badges, {})).toMatchObject({ questions: 0, icon: 0 });

    // Each call a second later, so the rows keep their order.
    const later = () => vi.setSystemTime(new Date(Date.now() + 1000));
    later();
    const completed = newUuid();
    await couple.first.as.mutation(api.calls.start_call, { p_call_id: completed, p_device_id: device, p_video: false });
    await couple.second.as.mutation(api.calls.answer_call, { p_call_id: completed, p_device_id: newUuid() });
    await couple.second.as.mutation(api.calls.end_call, { p_call_id: completed });
    expect(await couple.second.as.query(api.badges.get_badges, {})).toMatchObject({ questions: 0, icon: 0 });

    // A completed call after an unread missed one leaves the missed one counting.
    later();
    const missedAgain = newUuid();
    await couple.first.as.mutation(api.calls.start_call, { p_call_id: missedAgain, p_device_id: device, p_video: false });
    await couple.first.as.mutation(api.calls.end_call, { p_call_id: missedAgain });
    later();
    const another = newUuid();
    await couple.first.as.mutation(api.calls.start_call, { p_call_id: another, p_device_id: device, p_video: false });
    await couple.second.as.mutation(api.calls.answer_call, { p_call_id: another, p_device_id: newUuid() });
    await couple.first.as.mutation(api.calls.end_call, { p_call_id: another });
    expect(await couple.second.as.query(api.badges.get_badges, {})).toMatchObject({ questions: 1, icon: 1 });
  });

  test("counts a story reply on Questions for the story's author, not on Home, until it is read", async () => {
    const { t, couple } = await sealedCouple();
    const storyId = await postStory(t, couple);
    const [row] = await couple.second.as.mutation(api.threads.create_story_thread_with_message, {
      ...(await sealedSend(couple.second as Member, `story:${storyId}`, "Lovely")),
      p_story_id: storyId,
    });
    expect(await couple.first.as.query(api.badges.get_badges, {})).toEqual({
      questions: 1,
      games: 0,
      us: 0,
      more: 0,
      icon: 1,
      next_change_in_ms: null,
    });
    await couple.first.as.mutation(api.chatPresence.mark_thread_read, {
      p_thread_id: row.thread_id,
      p_message_id: row.message_id,
    });
    expect(await couple.first.as.query(api.badges.get_badges, {})).toMatchObject({ questions: 0, icon: 0 });
  });

  test("follows the Messages switch for memory comments and story replies on the icon only", async () => {
    const { t, couple } = await sealedCouple();
    await commentOnMemory(t, couple);
    await couple.first.as.mutation(api.identity.set_notification_preference, {
      p_column: "messages_enabled",
      p_enabled: false,
    });
    expect(await couple.first.as.query(api.badges.get_badges, {})).toMatchObject({ questions: 1, icon: 0 });
  });

  test("leaves a kind the person switched off out of the icon, but not out of its tab", async () => {
    const { t, couple } = await sealedCouple();
    await postStory(t, couple);
    await couple.second.as.mutation(api.identity.set_notification_preference, {
      p_column: "memories_enabled",
      p_enabled: false,
    });
    expect(await couple.second.as.query(api.badges.get_badges, {})).toMatchObject({ us: 1, icon: 0 });
  });
});

describe("get_badges over time", () => {
  // convex-test moves each transaction's clock a millisecond past the last one, so the edges are
  // checked a second either side, and the waits to the nearest second.
  const about = (ms: number) => expect.closeTo(ms, -3);

  /** The counts now, a second before the time they say they next change, and a second after. */
  async function aroundNextChange(user: TestCouple["first"]) {
    const now = await user.as.query(api.badges.get_badges, { p_refresh_key: "now" });
    expect(now.next_change_in_ms).not.toBeNull();
    const at = Date.now() + now.next_change_in_ms!;
    vi.setSystemTime(new Date(at - 1000));
    const before = await user.as.query(api.badges.get_badges, { p_refresh_key: "before" });
    vi.setSystemTime(new Date(at + 1000));
    const after = await user.as.query(api.badges.get_badges, { p_refresh_key: "after" });
    return { now, before, after };
  }

  test("an unseen story counts until it leaves the Us tab a day later", async () => {
    const { t, couple } = await sealedCouple();
    await postStory(t, couple);
    const { now, before, after } = await aroundNextChange(couple.second);
    expect(now).toMatchObject({ us: 1, next_change_in_ms: about(24 * 60 * 60 * 1000) });
    expect(before).toMatchObject({ us: 1 });
    expect(after).toMatchObject({ us: 0, next_change_in_ms: null });
  });

  test("a partner's game invite counts for 15 minutes", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    await couple.first.as.mutation(api.games.send_game_invite, { p_kind: "mind_meld" });
    const { now, before, after } = await aroundNextChange(couple.second);
    expect(now).toMatchObject({ games: 1, next_change_in_ms: about(15 * 60 * 1000) });
    expect(before).toMatchObject({ games: 1 });
    expect(after).toMatchObject({ games: 0, next_change_in_ms: null });
  });

  test("an unseen answer counts until the couple day ends", async () => {
    const { t, couple } = await sealedCouple();
    await seedCatalog(t, textQuestions(3));
    const [snapshot] = await couple.first.as.mutation(api.daily.start_daily_challenge_snapshot, op());
    await answerDaily(couple.second as Member, snapshot.questions[0].instance_id);
    const { now, before, after } = await aroundNextChange(couple.first);
    expect(now).toMatchObject({ questions: 1 });
    expect(before).toMatchObject({ questions: 1 });
    expect(after).toMatchObject({ questions: 0, next_change_in_ms: null });
  });

  test("everything stops counting when access ends", async () => {
    const { t, couple } = await sealedCouple();
    await t.run(async (ctx) => {
      for (const grant of await ctx.db.query("entitlement_grants").collect()) await ctx.db.delete(grant._id);
    });
    await t.mutation(internal.entitlementGrants.create_entitlement_grant, {
      p_user_id: couple.first.userId,
      p_grant_kind: "test",
      p_reason: "test",
      p_granted_by: "badges.test.ts",
      p_expires_at: new Date(Date.now() + 60 * 60 * 1000).toISOString(),
    });
    await commentOnMemory(t, couple);
    const { now, before, after } = await aroundNextChange(couple.first);
    expect(now).toMatchObject({ questions: 1, next_change_in_ms: about(60 * 60 * 1000) });
    expect(before).toMatchObject({ questions: 1 });
    expect(after).toEqual({ questions: 0, games: 0, us: 0, more: 0, icon: 0, next_change_in_ms: null });
  });

  test("the earliest change wins, and nothing that waits on a write alone sets one", async () => {
    const { t, couple } = await sealedCouple();
    await commentOnMemory(t, couple);
    expect(await couple.first.as.query(api.badges.get_badges, {})).toMatchObject({ questions: 1, next_change_in_ms: null });
    await postStory(t, couple);
    vi.setSystemTime(new Date(Date.now() + 60 * 60 * 1000));
    await couple.first.as.mutation(api.games.send_game_invite, { p_kind: "mind_meld" });
    expect(await couple.second.as.query(api.badges.get_badges, {})).toMatchObject({
      us: 1, games: 1, next_change_in_ms: about(15 * 60 * 1000),
    });
  });
});

describe("sync_badge", () => {
  test("refuses a caller who is not signed in", async () => {
    const t = newTest();
    await expect(t.mutation(api.badges.sync_badge, {})).rejects.toThrow();
  });

  test("queues one badge-only push per phone of the caller, and none while one is on the way", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    await addDevice(t, couple.second.userId);
    await addDevice(t, couple.second.userId);
    await addDevice(t, couple.first.userId);
    await couple.second.as.mutation(api.badges.sync_badge, {});
    await couple.second.as.mutation(api.badges.sync_badge, {});
    const rows = await outbox(t);
    expect(rows).toHaveLength(2);
    for (const row of rows) {
      expect(row).toMatchObject({
        kind: "badge_update",
        recipient_user_id: couple.second.userId,
        apns_push_type: "alert",
        payload: { type: "badge_update" },
      });
      expect(row.title).toBeUndefined();
      expect(row.body).toBeUndefined();
    }
  });
});
