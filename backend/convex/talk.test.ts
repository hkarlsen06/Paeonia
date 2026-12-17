import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
// "Want to talk?": who may ask and answer, what an ask leaves in the couple chat, its alert, its
// expiry and the app icon.
import { api } from "./_generated/api";
import { enrollPair } from "./encryption.testHelpers";
import { newUuid } from "./lib/ids";
import { failure, op } from "./media.testing";
import { deliverDuePushes } from "./push.testing";
import { addDevice, createCouple, createSignedInUser, newTest, type TestConvex, type TestUser } from "./test.setup";
import type { SealingUser } from "./media.testing";

const START = Date.parse("2026-11-22T12:00:00.000Z");

beforeEach(() => {
  vi.useFakeTimers();
  vi.setSystemTime(new Date(START));
});
afterEach(() => {
  vi.useRealTimers();
});

const ask = (user: TestUser, id = newUuid()) => user.as.mutation(api.talk.ask_to_talk, { p_message_id: id });
const answer = (user: TestUser, id: string, kind: "in_10_min" | "tonight", plannedFor?: string) =>
  user.as.mutation(api.talk.answer_talk, { p_message_id: id, p_answer: kind, p_planned_for: plannedFor ?? null });
const talkRows = (t: TestConvex) =>
  t.run(async (ctx) => (await ctx.db.query("thread_messages").collect()).filter((row) => row.talk !== undefined));
const talkPushes = (t: TestConvex) =>
  t.run(async (ctx) => (await ctx.db.query("notification_outbox").collect()).filter((row) => row.kind === "talk_asked"));
const iconOf = async (user: TestUser) => (await user.as.query(api.badges.get_badges, {})).icon;

async function setup() {
  const t = newTest();
  const couple = await createCouple(t);
  await addDevice(t, couple.first.userId);
  await addDevice(t, couple.second.userId);
  return { t, couple };
}

describe("access", () => {
  test("someone outside the couple, or without access, can neither ask nor answer", async () => {
    const { t, couple } = await setup();
    const asked = await ask(couple.first);
    const stranger = await createSignedInUser(t, {});
    const other = await createCouple(t);
    const unpaid = await createCouple(t, { entitled: false });
    for (const outsider of [stranger, unpaid.first]) {
      expect((await failure(ask(outsider))).code).toBe("42501");
    }
    for (const outsider of [stranger, other.first, unpaid.first]) {
      const refused = await failure(answer(outsider, asked.message_id, "in_10_min"));
      expect(["42501", "P0002"]).toContain(refused.code);
    }
    // The asker cannot answer their own ask.
    expect((await failure(answer(couple.first, asked.message_id, "in_10_min"))).code).toBe("42501");
    expect(await talkRows(t)).toMatchObject([{ id: asked.message_id, talk: { state: "asked" } }]);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });
});

describe("asking", () => {
  test("leaves an open ask in the couple chat and sends the partner one alert", async () => {
    const { t, couple } = await setup();
    const asked = await ask(couple.first);
    expect(asked.talk).toMatchObject({ state: "asked", answer: null, planned_for: null });
    expect(Date.parse(asked.talk!.expires_at) - Date.parse(asked.created_at)).toBe(2 * 3_600_000);
    const page = await couple.second.as.query(api.threads.get_thread_messages, { p_thread_id: asked.thread_id, p_limit: 10 });
    expect(page.messages).toMatchObject([{ message_id: asked.message_id, body: null, call: null, talk: { state: "asked" } }]);

    // Asking again while one is open returns it and sends nothing more.
    expect((await ask(couple.first)).message_id).toBe(asked.message_id);
    const sent = await deliverDuePushes(t);
    expect(sent).toHaveLength(1);
    expect(sent[0]).toMatchObject({ title: "Your partner wants to talk", payload: { type: "talk_asked", expires_at: asked.talk!.expires_at } });
    expect(await talkPushes(t)).toHaveLength(1);
    // The ask waits for the partner, so it counts on their icon and not on the asker's.
    expect(await iconOf(couple.second)).toBe(1);
    expect(await iconOf(couple.first)).toBe(0);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("reaches a partner who shows as busy without a sound, and one who is free time-sensitive", async () => {
    const { t, couple: plain } = await setup();
    const couple = await enrollPair(t, plain);
    const setTalk = async (member: SealingUser, busy: boolean, previous: string | null) => {
      const setAt = new Date().toISOString();
      const quiet = busy ? new Date(Date.now() + 3_600_000).toISOString() : "1970-01-01T00:00:00.000Z";
      await member.as.mutation(api.memberStatus.set_talk_status, {
        p_set_at: setAt, p_quiet_through: quiet, p_expected_set_at: previous,
        p_sealed_talk: await member.seal(
          "member_talk", member.userId, `${Date.parse(setAt)}:${Date.parse(quiet)}`,
          JSON.stringify({ busy, busy_until: busy ? quiet : null, source: "focus" }).padEnd(128),
        ),
      });
      return setAt;
    };
    const busySince = await setTalk(couple.bob, true, null);
    await ask(couple.alice);
    const [busy] = await deliverDuePushes(t);
    expect(busy.deliver_quietly).toBe(true);
    vi.setSystemTime(new Date(Date.now() + 1000));
    await setTalk(couple.bob, false, busySince);
    await ask(couple.bob);
    const [free] = await deliverDuePushes(t);
    expect(free.deliver_quietly).toBe(false);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("cannot be deleted", async () => {
    const { t, couple } = await setup();
    const asked = await ask(couple.first);
    const refusal = await failure(
      couple.first.as.mutation(api.threads.delete_thread_message, { p_message_id: asked.message_id, ...op() }),
    );
    expect(refusal.code).toBe("23514");
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });
});

describe("answering", () => {
  test("in 10 min plans the call ten minutes out and stops the ask counting", async () => {
    const { t, couple } = await setup();
    const asked = await ask(couple.first);
    const answered = await answer(couple.second, asked.message_id, "in_10_min");
    expect(answered.talk).toMatchObject({ state: "answered", answer: "in_10_min" });
    expect(Date.parse(answered.talk!.planned_for!) - START).toBeGreaterThanOrEqual(10 * 60_000);
    expect(Date.parse(answered.talk!.planned_for!) - START).toBeLessThan(10 * 60_000 + 1000);
    expect(await iconOf(couple.second)).toBe(0);
    // The same answer again changes nothing, and another one is refused.
    expect((await answer(couple.second, asked.message_id, "in_10_min")).talk?.answer).toBe("in_10_min");
    expect((await failure(answer(couple.second, asked.message_id, "tonight", "2026-11-22T20:00:00.000Z"))).code).toBe("P0002");
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("tonight takes a time ahead and within a day", async () => {
    const { t, couple } = await setup();
    const asked = await ask(couple.first);
    expect((await failure(answer(couple.second, asked.message_id, "tonight"))).code).toBe("22023");
    expect((await failure(answer(couple.second, asked.message_id, "tonight", "2026-11-22T11:00:00.000Z"))).code).toBe("23514");
    expect((await failure(answer(couple.second, asked.message_id, "tonight", "2026-11-23T13:00:00.000Z"))).code).toBe("23514");
    const answered = await answer(couple.second, asked.message_id, "tonight", "2026-11-22T20:30:00.000Z");
    expect(answered.talk).toMatchObject({ state: "answered", answer: "tonight", planned_for: "2026-11-22T20:30:00.000Z" });
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("tells the asker when the partner can talk, with a time on the asker's own clock", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    const askerPhone = await addDevice(t, couple.first.userId, { timeZone: "Europe/Oslo", locale: "nb-NO" });
    await addDevice(t, couple.second.userId, { timeZone: "America/New_York", locale: "en-US" });
    const answeredPushes = async () =>
      (await deliverDuePushes(t)).filter((push) => push.payload.type === "talk_answered");

    const soon = await ask(couple.first);
    await answer(couple.second, soon.message_id, "in_10_min");
    expect(await answeredPushes()).toMatchObject([{
      target_device_id: askerPhone.id,
      title: "Partneren din kan prate om 10 min",
      body: "Dere får begge en påminnelse når det er tid.",
      payload: { talk_answer: "in_10_min", message_id: soon.message_id },
    }]);

    const later = await ask(couple.first);
    await answer(couple.second, later.message_id, "tonight", "2026-11-22T21:00:00.000Z");
    expect(await answeredPushes()).toMatchObject([{ target_device_id: askerPhone.id, title: "Partneren din kan prate klokka 22:00" }]);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("a call that connects answers the open ask", async () => {
    const { t, couple } = await setup();
    const asked = await ask(couple.first);
    const callId = newUuid();
    await couple.second.as.mutation(api.calls.start_call, { p_call_id: callId, p_device_id: newUuid(), p_video: false });
    expect((await talkRows(t))[0].talk?.state).toBe("asked");
    await couple.first.as.mutation(api.calls.answer_call, { p_call_id: callId, p_device_id: newUuid() });
    expect((await talkRows(t))[0].talk).toMatchObject({ state: "answered", answer: "call" });
    expect(await iconOf(couple.second)).toBe(0);
    expect((await failure(answer(couple.second, asked.message_id, "in_10_min"))).code).toBe("P0002");
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });
});

describe("asking for later", () => {
  test("an ask for the partner's morning waits to alert and to count until then, and stays open two hours after", async () => {
    const { t, couple } = await setup();
    const morning = "2026-11-22T15:00:00.000Z";
    const asked = await couple.first.as.mutation(api.talk.ask_to_talk, { p_message_id: newUuid(), p_deliver_at: morning });
    expect(asked.talk?.expires_at).toBe("2026-11-22T17:00:00.000Z");
    expect(asked.talk?.deliver_at).toBe(morning);
    expect(await deliverDuePushes(t)).toEqual([]);
    // Until the morning the ask doesn't make the chat wait for the partner.
    expect(await iconOf(couple.second)).toBe(0);
    vi.advanceTimersByTime(Date.parse(morning) - START);
    await t.finishInProgressScheduledFunctions();
    expect(await iconOf(couple.second)).toBe(1);
    expect((await deliverDuePushes(t)).map((push) => push.payload.type)).toEqual(["talk_asked"]);
    expect((await failure(couple.first.as.mutation(api.talk.ask_to_talk, {
      p_message_id: newUuid(), p_deliver_at: "2026-11-25T15:00:00.000Z",
    }))).code).toBe("23514");
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });
});

describe("expiry", () => {
  test("an unanswered ask expires after two hours, lowers the icon, and its late alert is dropped", async () => {
    const { t, couple } = await setup();
    const asked = await ask(couple.first);
    expect(await iconOf(couple.second)).toBe(1);
    vi.setSystemTime(new Date(START + 2 * 3_600_000));
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    expect((await talkRows(t))[0].talk?.state).toBe("expired");
    expect(await iconOf(couple.second)).toBe(0);
    expect((await deliverDuePushes(t)).filter((push) => push.payload.type === "talk_asked")).toEqual([]);
    const badgePushes = await t.run(async (ctx) =>
      (await ctx.db.query("notification_outbox").collect()).filter(
        (row) => row.kind === "badge_update" && row.recipient_user_id === couple.second.userId,
      ),
    );
    expect(badgePushes).toHaveLength(1);
    expect((await failure(answer(couple.second, asked.message_id, "in_10_min"))).code).toBe("P0002");
    // A new ask can be made once the old one expired.
    expect((await ask(couple.first)).message_id).not.toBe(asked.message_id);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });
});
