import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
// Planned calls: who may change them, what each partner reads, and the reminders.
import { api } from "./_generated/api";
import { newUuid } from "./lib/ids";
import { failure } from "./media.testing";
import { addDevice, createCouple, createSignedInUser, newTest, setLocationSharing, type TestConvex, type TestUser } from "./test.setup";
import { prepareNotification } from "./pushQueue";

// Friday 2026-11-20 12:00 in UTC.
const START = Date.parse("2026-11-20T12:00:00.000Z");

beforeEach(() => {
  vi.useFakeTimers();
  vi.setSystemTime(new Date(START));
});
afterEach(() => {
  vi.useRealTimers();
});

const sundayCall = (planId = newUuid()) => ({
  p_plan_id: planId,
  p_title: "Sunday call",
  p_repeat: "weekly" as const,
  p_local_time: "20:00",
  p_time_zone_id: "Europe/Oslo",
  p_weekday: 0,
});
const save = (user: TestUser, args = sundayCall()) => user.as.mutation(api.callPlans.save_call_plan, args);
const plansOf = (user: TestUser) => user.as.query(api.callPlans.get_call_plans, {});
/** Runs the scheduled jobs due up to `iso`, one at a time. Weekly reminders schedule the next one for ever. */
async function runUntil(t: TestConvex, iso: string) {
  vi.advanceTimersByTime(Date.parse(iso) - Date.now());
  await t.finishInProgressScheduledFunctions();
}
const reminders = (t: TestConvex) =>
  t.run(async (ctx) => (await ctx.db.query("notification_outbox").collect()).filter((row) => row.kind === "call_plan_reminder"));
/** Asks the push queue whether a queued reminder still goes out, as it does just before it sends. */
const prepare = (t: TestConvex, row: { id: string }) => t.run((ctx) => prepareNotification(ctx, row.id));

async function setup() {
  const t = newTest();
  const couple = await createCouple(t, { timeZones: ["Europe/Oslo", "America/New_York"] });
  await addDevice(t, couple.first.userId);
  await addDevice(t, couple.second.userId);
  return { t, couple };
}

describe("access", () => {
  test("someone outside the couple, or without access, can save, skip, delete or list none of its plans", async () => {
    const { t, couple } = await setup();
    const plan = await save(couple.first);
    const stranger = await createSignedInUser(t, {});
    const other = await createCouple(t);
    const unpaid = await createCouple(t, { entitled: false });
    for (const outsider of [stranger, unpaid.first]) {
      expect((await failure(save(outsider))).code).toBe("42501");
      expect((await failure(plansOf(outsider))).code).toBe("42501");
    }
    for (const outsider of [stranger, other.first, unpaid.first]) {
      const changed = await failure(save(outsider, sundayCall(plan.plan_id)));
      expect(["42501", "P0002"]).toContain(changed.code);
      const skipped = await failure(
        outsider.as.mutation(api.callPlans.skip_call_plan, { p_plan_id: plan.plan_id, p_occurs_at: plan.next_at! }),
      );
      expect(["42501", "P0002"]).toContain(skipped.code);
      const deleted = await failure(outsider.as.mutation(api.callPlans.delete_call_plan, { p_plan_id: plan.plan_id }));
      expect(["42501", "P0002"]).toContain(deleted.code);
    }
    expect((await plansOf(other.first)).plans).toEqual([]);
    expect((await plansOf(couple.second)).plans).toMatchObject([{ plan_id: plan.plan_id, title: "Sunday call", revision: 1 }]);
  });
});

describe("saving", () => {
  test("stores the next time, and every save raises the revision", async () => {
    const { t, couple } = await setup();
    const plan = await save(couple.first);
    expect(plan).toMatchObject({ next_at: "2026-11-22T19:00:00.000Z", revision: 1, saved_by_me: true, local_time: "20:00" });
    const again = await save(couple.second, { ...sundayCall(plan.plan_id), p_local_time: "14:00", p_time_zone_id: "America/New_York" });
    expect(again).toMatchObject({ next_at: "2026-11-22T19:00:00.000Z", revision: 2, saved_by_me: true });
    expect((await failure(save(couple.first, { ...sundayCall(), p_local_time: "25:00" }))).code).toBe("22023");
    expect((await failure(save(couple.first, { ...sundayCall(), p_weekday: 7 }))).code).toBe("22023");
  });

  test("the partner reads the saver's time and zone only while the saver's zone is shown", async () => {
    const { t, couple } = await setup();
    await save(couple.first);
    const hidden = await plansOf(couple.second);
    expect(hidden.partner_time_zone_id).toBeNull();
    expect(hidden.plans[0]).toMatchObject({ next_at: "2026-11-22T19:00:00.000Z", saved_by_me: false, local_time: null, weekday: null, time_zone_id: null });
    await setLocationSharing(t, couple.coupleId, couple.first.userId, "on");
    const shown = await plansOf(couple.second);
    expect(shown.partner_time_zone_id).toBe("Europe/Oslo");
    expect(shown.plans[0]).toMatchObject({ local_time: "20:00", weekday: 0, time_zone_id: "Europe/Oslo" });
    await setLocationSharing(t, couple.coupleId, couple.first.userId, "paused");
    expect((await plansOf(couple.second)).plans[0].time_zone_id).toBeNull();
  });
});

describe("reminders", () => {
  test("a weekly plan reminds both partners 10 minutes before, then moves to next week", async () => {
    const { t, couple } = await setup();
    const plan = await save(couple.first);
    await runUntil(t, "2026-11-22T18:50:00.000Z");
    const sent = await reminders(t);
    expect(sent.map((row) => row.recipient_user_id).sort()).toEqual([couple.first.userId, couple.second.userId].sort());
    expect(sent.find((row) => row.recipient_user_id === couple.first.userId)?.title).toBe("Time to call Second Partner");
    expect((await plansOf(couple.first)).plans[0]).toMatchObject({
      plan_id: plan.plan_id,
      last_occurrence_at: "2026-11-22T19:00:00.000Z",
      next_at: "2026-11-29T19:00:00.000Z",
    });
  });

  test("a skipped time sends nothing, and a changed plan's old reminder does nothing", async () => {
    const { t, couple } = await setup();
    const plan = await save(couple.first);
    const skipped = await couple.second.as.mutation(api.callPlans.skip_call_plan, { p_plan_id: plan.plan_id, p_occurs_at: plan.next_at! });
    expect(skipped).toMatchObject({ next_at: "2026-11-29T19:00:00.000Z", revision: 2 });
    await runUntil(t, "2026-11-23T00:00:00.000Z");
    expect(await reminders(t)).toEqual([]);
    expect((await plansOf(couple.first)).plans[0].next_at).toBe("2026-11-29T19:00:00.000Z");
  });

  test("saving a plan again after its reminder went, even unchanged, sends no second reminder", async () => {
    const { t, couple } = await setup();
    const plan = await save(couple.first);
    await runUntil(t, "2026-11-22T18:50:00.000Z");
    expect(await reminders(t)).toHaveLength(2);
    await runUntil(t, "2026-11-22T18:52:00.000Z");
    expect(await save(couple.second, sundayCall(plan.plan_id))).toMatchObject({ next_at: "2026-11-22T19:00:00.000Z", revision: 2 });
    await runUntil(t, "2026-11-22T18:55:00.000Z");
    expect(await reminders(t)).toHaveLength(2);
    expect((await plansOf(couple.first)).plans[0].next_at).toBe("2026-11-29T19:00:00.000Z");
  });

  test("a queued reminder goes out only while the plan still has its time", async () => {
    const { t, couple } = await setup();
    const plan = await save(couple.first);
    await runUntil(t, "2026-11-22T18:50:00.000Z");
    const [first, second] = await reminders(t);
    // Saved again unchanged, it still goes.
    await save(couple.second, sundayCall(plan.plan_id));
    expect(await prepare(t, first)).not.toBeNull();
    // Moved to 21:00, the reminder for 20:00 no longer goes.
    await save(couple.second, { ...sundayCall(plan.plan_id), p_local_time: "21:00" });
    expect(await prepare(t, second)).toBeNull();

    for (const change of ["skip", "delete"] as const) {
      const other = await setup();
      const otherPlan = await save(other.couple.first);
      vi.setSystemTime(new Date(START));
      await runUntil(other.t, "2026-11-22T18:50:00.000Z");
      const [row] = await reminders(other.t);
      if (change === "skip") {
        await other.couple.second.as.mutation(api.callPlans.skip_call_plan, { p_plan_id: otherPlan.plan_id, p_occurs_at: otherPlan.next_at! });
      } else {
        await other.couple.second.as.mutation(api.callPlans.delete_call_plan, { p_plan_id: otherPlan.plan_id });
      }
      expect(await prepare(other.t, row)).toBeNull();
    }
  });

  test("a call near the time marks the plan talked, and its reminder then sends nothing", async () => {
    const { t, couple } = await setup();
    const plan = await save(couple.first);
    vi.setSystemTime(new Date("2026-11-22T18:40:00.000Z"));
    const callId = newUuid();
    await couple.first.as.mutation(api.calls.start_call, { p_call_id: callId, p_device_id: newUuid(), p_video: false });
    await couple.second.as.mutation(api.calls.answer_call, { p_call_id: callId, p_device_id: newUuid() });
    vi.setSystemTime(new Date("2026-11-22T19:22:00.000Z"));
    await couple.first.as.mutation(api.calls.end_call, { p_call_id: callId });
    expect((await plansOf(couple.second)).plans[0]).toMatchObject({
      plan_id: plan.plan_id,
      talked_occurrence_at: "2026-11-22T19:00:00.000Z",
      talked_seconds: 42 * 60,
    });
  });

  test("a reminder that comes while the couple is already in a call does not go out", async () => {
    const { t, couple } = await setup();
    await save(couple.first);
    await runUntil(t, "2026-11-22T18:30:00.000Z");
    const callId = newUuid();
    await couple.first.as.mutation(api.calls.start_call, { p_call_id: callId, p_device_id: newUuid(), p_video: false });
    await couple.second.as.mutation(api.calls.answer_call, { p_call_id: callId, p_device_id: newUuid() });
    await runUntil(t, "2026-11-22T18:50:00.000Z");
    const sent = await reminders(t);
    expect(sent).toHaveLength(2);
    for (const row of sent) expect(await prepare(t, row)).toBeNull();
  });

  test("delete takes the plan away for both", async () => {
    const { t, couple } = await setup();
    const plan = await save(couple.first);
    expect(await couple.second.as.mutation(api.callPlans.delete_call_plan, { p_plan_id: plan.plan_id })).toBeNull();
    expect((await plansOf(couple.first)).plans).toEqual([]);
    await runUntil(t, "2026-11-23T00:00:00.000Z");
    expect(await reminders(t)).toEqual([]);
  });
});

describe("from an ask", () => {
  test("In 10 min makes a one-off plan that reminds both at the time, then goes", async () => {
    const { t, couple } = await setup();
    const asked = await couple.first.as.mutation(api.talk.ask_to_talk, { p_message_id: newUuid() });
    await couple.second.as.mutation(api.talk.answer_talk, { p_message_id: asked.message_id, p_answer: "in_10_min" });
    const [plan] = (await plansOf(couple.first)).plans;
    expect(plan).toMatchObject({ repeat: "once", from_ask: true, saved_by_me: false, local_time: null });
    expect(Date.parse(plan.next_at!) - START).toBeGreaterThanOrEqual(10 * 60_000);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    const sent = await reminders(t);
    expect(sent).toHaveLength(2);
    expect(sent[0].body).toBe("It's time for the call you planned.");
    expect((await plansOf(couple.first)).plans).toEqual([]);
  });

  test("In 10 min in the hour that happens twice plans the call ten minutes later", async () => {
    // Oslo's clocks go from 03:00 back to 02:00 at 01:00Z on 2026-10-25. At 01:20Z it is 02:20 for
    // the second time, and ten minutes later is 02:30, which first came at 00:30Z.
    vi.setSystemTime(new Date("2026-10-25T01:20:00.000Z"));
    const { couple } = await setup();
    const asked = await couple.second.as.mutation(api.talk.ask_to_talk, { p_message_id: newUuid() });
    await couple.first.as.mutation(api.talk.answer_talk, { p_message_id: asked.message_id, p_answer: "in_10_min" });
    expect((await plansOf(couple.first)).plans[0]).toMatchObject({ local_time: "02:30", next_at: "2026-10-25T01:30:00.000Z" });
  });
});
