import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api } from "../_generated/api";
import { currentQuestionFor, seedCatalog, textQuestions } from "../daily.setup";
import { enrollPair } from "../encryption.testHelpers";
import { op, sealedMemory } from "../media.testing";
import { addDevice, createCouple, newTest, setTimeZone, type TestConvex } from "../test.setup";
import { newUuid } from "./ids";
import {
  applyCoupleActivity,
  applyStreakRestore,
  detectStreakBreak,
  getCoupleStreakForCouple,
  getCoupleStreakParticipationForUser,
  refreshStreakAfterDeviceTimeZoneChange,
  refreshStreakAfterProfileTimeZoneChange,
  UNUSABLE_STREAK_PAYMENT,
} from "./streaks";
import { getOrCreateCoupleDayAt } from "./coupleDays";
import {
  eveningReminderAt,
  getCoupleDayStreakQualifiedAt,
  resolveNextActivityDeadlineAt,
  resolveStreakDeadlineAt,
} from "./streakDeadlines";

beforeEach(() => {
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-10-10T12:00:00.000Z"));
});
afterEach(() => {
  vi.useRealTimers();
});

async function streakState(t: TestConvex, coupleId: string) {
  return await t.run((ctx) =>
    ctx.db.query("streak_states").withIndex("by_couple_id", (q) => q.eq("couple_id", coupleId)).unique(),
  );
}

async function insertDay(t: TestConvex, coupleId: string, localDate: string, startsAt: string, endsAt: string) {
  const id = newUuid();
  await t.run((ctx) =>
    ctx.db.insert("couple_days", {
      id,
      couple_id: coupleId,
      local_date: localDate,
      anchor_time_zone_id: "UTC",
      starts_at: startsAt,
      ends_at: endsAt,
      created_at: "2026-10-10T00:00:00.000Z",
    }),
  );
  return id;
}

describe("streak deadlines", () => {
  test("daylight saving uses midnight after the next local day, not a fixed 48 hours", async () => {
    const t = newTest();
    const couple = await createCouple(t, { timeZones: ["Europe/Oslo", "Europe/Oslo"] });
    const result = await t.run(async (ctx) => [
      await resolveNextActivityDeadlineAt(ctx, couple.coupleId, "2026-03-28T12:00:00.000Z"),
      await resolveNextActivityDeadlineAt(ctx, couple.coupleId, "2026-10-24T12:00:00.000Z"),
    ]);
    expect(result).toEqual(["2026-03-29T22:00:00.000Z", "2026-10-25T23:00:00.000Z"]);
  });

  test("the streak waits for the partner whose midnight comes last, and a device zone beats the profile zone", async () => {
    const t = newTest();
    const couple = await createCouple(t, { timeZones: ["Europe/Oslo", "Europe/Oslo"] });
    const observed = "2099-07-13T12:00:00.000Z";
    await addDevice(t, couple.second.userId, { timeZone: "America/Los_Angeles" });
    expect(await t.run((ctx) => resolveNextActivityDeadlineAt(ctx, couple.coupleId, observed))).toBe(
      "2099-07-15T07:00:00.000Z",
    );
    await setTimeZone(t, couple.second.userId, "Pacific/Auckland");
    expect(await t.run((ctx) => resolveNextActivityDeadlineAt(ctx, couple.coupleId, observed))).toBe(
      "2099-07-15T07:00:00.000Z",
    );
    expect(await t.run((ctx) => resolveStreakDeadlineAt(ctx, couple.coupleId, observed, 1))).toBe(
      "2099-07-14T07:00:00.000Z",
    );
  });

  test("ignores disabled devices and devices with invalid zones", async () => {
    const t = newTest();
    const couple = await createCouple(t, { timeZones: ["Europe/Oslo", "Europe/Oslo"] });
    const observed = "2099-07-13T12:00:00.000Z";
    const disabled = await addDevice(t, couple.second.userId, { timeZone: "Pacific/Auckland" });
    await t.run((ctx) => ctx.db.patch(disabled._id, { disabled_at: "2026-10-10T11:00:00.000Z" }));
    await addDevice(t, couple.second.userId, { timeZone: "Mars/Olympus" });
    expect(await t.run((ctx) => resolveNextActivityDeadlineAt(ctx, couple.coupleId, observed))).toBe(
      "2099-07-14T22:00:00.000Z",
    );
  });

  test("validates its inputs", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    await expect(t.run((ctx) => resolveStreakDeadlineAt(ctx, couple.coupleId, "2026-01-01T00:00:00.000Z", 3))).rejects.toThrow(
      /23514.*local deadline offset must be one or two days/,
    );
    await expect(t.run((ctx) => resolveStreakDeadlineAt(ctx, null, "2026-01-01T00:00:00.000Z", 1))).rejects.toThrow(
      /23514.*couple and observed timestamp are required/,
    );
    await expect(
      t.run((ctx) => resolveStreakDeadlineAt(ctx, newUuid(), "2026-01-01T00:00:00.000Z", 1)),
    ).rejects.toThrow(/23514.*active couple members are required/);
  });

  test("drawings from both partners start the streak, and zone changes move the live deadline", async () => {
    const t = newTest();
    const couple = await createCouple(t, { timeZones: ["Europe/Oslo", "Pacific/Auckland"] });
    const observed = "2099-07-13T12:00:00.000Z";
    const device = await addDevice(t, couple.second.userId, { timeZone: "America/Los_Angeles" });
    const dayId = await t.run((ctx) => getOrCreateCoupleDayAt(ctx, couple.coupleId, observed));
    await t.run(async (ctx) => {
      await applyCoupleActivity(ctx, {
        couple_id: couple.coupleId,
        user_id: couple.first.userId,
        couple_day_id: dayId,
        activity_kind: "widget_drawing_saved",
        occurred_at: observed,
        dedupe_key: "streak-deadline-test:drawing",
      });
      await applyCoupleActivity(ctx, {
        couple_id: couple.coupleId,
        user_id: couple.second.userId,
        couple_day_id: dayId,
        activity_kind: "widget_drawing_saved",
        occurred_at: observed,
        dedupe_key: "streak-deadline-test:partner-drawing",
      });
    });
    expect(await streakState(t, couple.coupleId)).toMatchObject({ current_count: 1 });
    const event = await t.run((ctx) =>
      ctx.db.query("couple_activity_events").withIndex("by_dedupe_key", (q) => q.eq("dedupe_key", "streak-deadline-test:drawing")).unique(),
    );
    expect(event?.activity_kind).toBe("widget_drawing_saved");

    // Profile zone changes do not matter while a device zone is active.
    await setTimeZone(t, couple.second.userId, "America/Los_Angeles");
    await t.run((ctx) => refreshStreakAfterProfileTimeZoneChange(ctx, couple.second.userId, "Pacific/Auckland", "America/Los_Angeles"));
    expect((await streakState(t, couple.coupleId))?.next_activity_deadline_at).toBe("2099-07-15T07:00:00.000Z");

    // Travel reported by the active device moves the deadline again.
    const lastSeen = "2026-10-10T12:00:01.000Z";
    await t.run((ctx) => ctx.db.patch(device._id, { time_zone_id: "Pacific/Auckland", last_seen_at: lastSeen }));
    await t.run((ctx) =>
      refreshStreakAfterDeviceTimeZoneChange(
        ctx,
        couple.second.userId,
        { time_zone_id: "Pacific/Auckland", last_seen_at: lastSeen },
        { time_zone_id: "America/Los_Angeles", last_seen_at: device.last_seen_at },
      ),
    );
    expect((await streakState(t, couple.coupleId))?.next_activity_deadline_at).toBe("2099-07-15T12:00:00.000Z");
  });
});

describe("mutual participation", () => {
  async function setup() {
    const t = newTest();
    const couple = await createCouple(t, { timeZones: ["UTC", "UTC"] });
    const yesterday = await insertDay(t, couple.coupleId, "2026-10-09", "2026-10-09T00:00:00.000Z", "2026-10-10T00:00:00.000Z");
    const today = await insertDay(t, couple.coupleId, "2026-10-10", "2026-10-10T00:00:00.000Z", "2026-10-11T00:00:00.000Z");
    const activity = (userId: string, dayId: string, kind: string, at: string, key: string) =>
      t.run((ctx) =>
        applyCoupleActivity(ctx, {
          couple_id: couple.coupleId,
          user_id: userId,
          couple_day_id: dayId,
          activity_kind: kind,
          occurred_at: at,
          dedupe_key: key,
        }),
      );
    return { t, couple, yesterday, today, activity };
  }

  test("one partner cannot start or extend the streak, repeat events do not qualify the day", async () => {
    const { t, couple, yesterday, today, activity } = await setup();
    await activity(couple.first.userId, yesterday, "daily_answer_submitted", "2026-10-09T10:00:00.000Z", "first-a");
    expect(await streakState(t, couple.coupleId)).toBeNull();
    await activity(couple.first.userId, yesterday, "widget_drawing_saved", "2026-10-09T11:00:00.000Z", "second-a");
    expect(await t.run((ctx) => getCoupleDayStreakQualifiedAt(ctx, couple.coupleId, yesterday))).toBeNull();

    await activity(couple.second.userId, yesterday, "memory_created", "2026-10-09T12:00:00.000Z", "first-b");
    expect(await streakState(t, couple.coupleId)).toMatchObject({ current_count: 1, longest_count: 1, last_qualified_date: "2026-10-09" });
    expect(await t.run((ctx) => getCoupleDayStreakQualifiedAt(ctx, couple.coupleId, yesterday))).toBe(
      "2026-10-09T12:00:00.000Z",
    );

    await activity(couple.first.userId, today, "thread_message_sent", "2026-10-10T10:00:00.000Z", "next-day-a");
    expect((await streakState(t, couple.coupleId))?.current_count).toBe(1);

    expect(
      await t.run((ctx) =>
        getCoupleStreakParticipationForUser(ctx, couple.coupleId, couple.first.userId, "2026-10-10T23:30:00.000Z"),
      ),
    ).toEqual({ current_user_contributed_today: true, partner_contributed_today: false });
    expect(
      await t.run((ctx) =>
        getCoupleStreakParticipationForUser(ctx, couple.coupleId, couple.second.userId, "2026-10-10T23:30:00.000Z"),
      ),
    ).toEqual({ current_user_contributed_today: false, partner_contributed_today: true });
  });

  test("both partners on the next day extend the streak", async () => {
    const { t, couple, yesterday, today, activity } = await setup();
    await activity(couple.first.userId, yesterday, "memory_created", "2026-10-09T10:00:00.000Z", "a1");
    await activity(couple.second.userId, yesterday, "memory_created", "2026-10-09T11:00:00.000Z", "b1");
    await activity(couple.first.userId, today, "memory_created", "2026-10-10T09:00:00.000Z", "a2");
    await activity(couple.second.userId, today, "memory_created", "2026-10-10T10:00:00.000Z", "b2");
    expect(await streakState(t, couple.coupleId)).toMatchObject({
      current_count: 2,
      longest_count: 2,
      last_qualified_date: "2026-10-10",
      restorable_count: 0,
      // Local midnight two days after 2026-10-10 in UTC.
      next_activity_deadline_at: "2026-10-12T00:00:00.000Z",
    });
  });

  /** Qualifies 2026-10-09 and makes it a three-day streak. The deadline is 2026-10-11T00:00Z. */
  async function threeDayStreak(ctx: Awaited<ReturnType<typeof setup>>, freezeUsedAt?: string) {
    const { t, couple, yesterday, activity } = ctx;
    await activity(couple.first.userId, yesterday, "memory_created", "2026-10-09T10:00:00.000Z", "a1");
    await activity(couple.second.userId, yesterday, "memory_created", "2026-10-09T11:00:00.000Z", "b1");
    const state = await streakState(t, couple.coupleId);
    await t.run((db) => db.db.patch(state!._id, { current_count: 3, longest_count: 3, freeze_used_at: freezeUsedAt }));
  }

  test("a gap longer than the deadline restarts a short streak at one without a restore offer", async () => {
    const { t, couple, yesterday, activity } = await setup();
    await activity(couple.first.userId, yesterday, "memory_created", "2026-10-09T10:00:00.000Z", "a1");
    await activity(couple.second.userId, yesterday, "memory_created", "2026-10-09T11:00:00.000Z", "b1");
    // Deadline was 2026-10-11T00:00Z. A day qualifying after it breaks the streak.
    const late = await insertDay(t, couple.coupleId, "2026-10-12", "2026-10-12T00:00:00.000Z", "2026-10-13T00:00:00.000Z");
    await activity(couple.first.userId, late, "memory_created", "2026-10-12T09:00:00.000Z", "a3");
    await activity(couple.second.userId, late, "memory_created", "2026-10-12T10:00:00.000Z", "b3");
    const state = await streakState(t, couple.coupleId);
    expect(state).toMatchObject({ current_count: 1, longest_count: 1, restorable_count: 0 });
    expect(state!.restore_deadline).toBeUndefined();
  });

  test("a three-day streak without a freeze comes back for free when both show up the day after the missed one", async () => {
    const ctx = await setup();
    const { t, couple, activity } = ctx;
    await threeDayStreak(ctx, "2026-10-01T00:00:00.000Z");
    // 2026-10-10 is missed, and the cron has not stored the break. 2026-10-11 is the free save day.
    const saveDay = await insertDay(t, couple.coupleId, "2026-10-11", "2026-10-11T00:00:00.000Z", "2026-10-12T00:00:00.000Z");
    await activity(couple.first.userId, saveDay, "memory_created", "2026-10-11T09:00:00.000Z", "a3");
    await activity(couple.second.userId, saveDay, "memory_created", "2026-10-11T23:59:00.000Z", "b3");
    const state = await streakState(t, couple.coupleId);
    expect(state).toMatchObject({
      current_count: 4,
      longest_count: 4,
      last_qualified_date: "2026-10-11",
      restorable_count: 0,
      saved_on: "2026-10-11",
      freeze_used_at: "2026-10-01T00:00:00.000Z",
    });
    expect(state!.save_deadline).toBeUndefined();
    expect(state!.restore_deadline).toBeUndefined();
  });

  describe("after a break: one free save day, then two restore days", () => {
    // The streak ran through 2026-10-09 and 2026-10-10 is missed. In UTC, 2026-10-11 is the free
    // save day, 2026-10-12 and 2026-10-13 are the restore days, and the streak is gone on 2026-10-14.
    async function broken() {
      const ctx = await setup();
      await threeDayStreak(ctx, "2026-10-01T00:00:00.000Z");
      const { t, couple, activity } = ctx;
      const day = (date: string) =>
        insertDay(t, couple.coupleId, date, `${date}T00:00:00.000Z`, `${addDay(date)}T00:00:00.000Z`);
      const both = async (date: string, at = "12:00") => {
        const dayId = await day(date);
        await activity(couple.first.userId, dayId, "memory_created", `${date}T${at}:00.000Z`, `a-${date}`);
        await activity(couple.second.userId, dayId, "memory_created", `${date}T${at}:00.000Z`, `b-${date}`);
      };
      const restore = (transactionId: string) =>
        t.run((db) =>
          applyStreakRestore(db, {
            couple_id: couple.coupleId,
            purchaser_user_id: couple.first.userId,
            product_id: newUuid(),
            environment: "sandbox",
            transaction_id: transactionId,
          }),
        );
      const read = (now: string) => {
        vi.setSystemTime(new Date(now));
        return t.run((db) => getCoupleStreakForCouple(db, couple.coupleId));
      };
      /** Pays from an app that can close a payment, so Apple's purchase time decides. */
      const pay = (transactionId: string, paidAt: string, buyer = couple.first.userId) =>
        t.run((db) =>
          applyStreakRestore(db, {
            couple_id: couple.coupleId,
            purchaser_user_id: buyer,
            product_id: newUuid(),
            environment: "sandbox",
            transaction_id: transactionId,
            purchased_at: paidAt,
            goes_by_purchase_time: true,
          }),
        );
      return { ...ctx, day, both, restore, pay, read, state: () => streakState(t, couple.coupleId) };
    }
    const addDay = (date: string) => new Date(Date.parse(`${date}T00:00:00.000Z`) + 86_400_000).toISOString().slice(0, 10);
    const refused = { ok: false, error: "No streak is available to restore", status: 409 };
    const unusable = (reason: keyof typeof UNUSABLE_STREAK_PAYMENT) => ({
      ok: false,
      error: UNUSABLE_STREAK_PAYMENT[reason],
      status: 409,
    });

    test("the cron stores the break with both windows, and the save day still brings it back", async () => {
      const { both, read, state } = await broken();
      expect(await read("2026-10-11T00:30:00.000Z")).toMatchObject({
        current_count: 0,
        save_available: true,
        restore_available: false,
        restorable_count: 3,
        save_deadline: "2026-10-12T00:00:00.000Z",
        restore_deadline: "2026-10-14T00:00:00.000Z",
      });
      expect(await state()).toMatchObject({ restorable_count: 3, restorable_through_date: "2026-10-09" });
      await both("2026-10-11", "23:30");
      expect(await state()).toMatchObject({ current_count: 4, restorable_count: 0, saved_on: "2026-10-11" });
    });

    test("one partner on the save day is not enough, and the next day starts a new streak while the restore stays open", async () => {
      const { couple, day, both, activity, read, state } = await broken();
      await activity(couple.first.userId, await day("2026-10-11"), "memory_created", "2026-10-11T09:00:00.000Z", "a-only");
      await both("2026-10-12", "00:00");
      expect(await state()).toMatchObject({
        current_count: 1,
        longest_count: 3,
        last_qualified_date: "2026-10-12",
        restorable_count: 3,
        restorable_through_date: "2026-10-09",
        restore_deadline: "2026-10-14T00:00:00.000Z",
      });
      expect((await state())!.saved_on).toBeUndefined();
      expect(await read("2026-10-12T12:00:00.000Z")).toMatchObject({
        current_count: 1,
        save_available: false,
        restore_available: true,
        restorable_count: 3,
      });
    });

    test.each([
      ["on the free save day", "2026-10-11T12:00:00.000Z", null],
      ["on the first restore day", "2026-10-12T00:00:00.000Z", ["2026-10-11", "2026-10-13T00:00:00.000Z"]],
      ["in the last minute of the second restore day", "2026-10-13T23:59:00.000Z", ["2026-10-12", "2026-10-14T00:00:00.000Z"]],
      ["on the day after", "2026-10-14T00:00:00.000Z", null],
    ] as const)("a paid restore %s", async (_name, now, restoredFrom) => {
      const { restore, state } = await broken();
      vi.setSystemTime(new Date(now));
      const result = await restore(`restore-${now}`);
      if (restoredFrom === null) {
        expect(result).toEqual(refused);
        expect((await state())!.restored_at).toBeUndefined();
        return;
      }
      expect(result).toEqual({ ok: true, restoredCount: 3, replayed: false });
      // The streak goes on from yesterday, so the couple keeps all of today.
      expect(await state()).toMatchObject({
        current_count: 3,
        last_qualified_date: restoredFrom[0],
        next_activity_deadline_at: restoredFrom[1],
        restorable_count: 0,
        restored_at: now,
      });
    });

    test("a restore counts the days of the new streak since the break on top of the old count", async () => {
      const { both, restore, state } = await broken();
      await both("2026-10-12");
      vi.setSystemTime(new Date("2026-10-13T09:00:00.000Z"));
      expect(await restore("restore-after-one-day")).toEqual({ ok: true, restoredCount: 4, replayed: false });
      // Today is still open: the deadline stays at the end of 2026-10-13.
      expect(await state()).toMatchObject({
        current_count: 4,
        longest_count: 4,
        last_qualified_date: "2026-10-12",
        next_activity_deadline_at: "2026-10-14T00:00:00.000Z",
        restorable_count: 0,
      });
      await both("2026-10-13");
      expect(await state()).toMatchObject({ current_count: 5, restorable_count: 0 });
    });

    test("a restore after both showed up on both restore days adds both days", async () => {
      const { both, restore, state } = await broken();
      await both("2026-10-12");
      await both("2026-10-13");
      expect(await state()).toMatchObject({ current_count: 2, restorable_count: 3 });
      vi.setSystemTime(new Date("2026-10-13T15:00:00.000Z"));
      expect(await restore("restore-after-two-days")).toEqual({ ok: true, restoredCount: 5, replayed: false });
      expect(await state()).toMatchObject({ current_count: 5, last_qualified_date: "2026-10-13", restorable_count: 0 });
    });

    test("after the second restore day the old streak is gone for good, and a new one counts from one", async () => {
      const { both, read, state } = await broken();
      await read("2026-10-11T00:30:00.000Z");
      expect(await read("2026-10-14T00:00:00.000Z")).toMatchObject({
        current_count: 0,
        save_available: false,
        restore_available: false,
        restorable_count: 0,
        save_deadline: null,
        restore_deadline: null,
      });
      await both("2026-10-14");
      const gone = { save_available: false, restore_available: false, restorable_count: 0, restore_deadline: null };
      expect(await state()).toMatchObject({ current_count: 1, longest_count: 3 });
      expect(await read("2026-10-14T13:00:00.000Z")).toMatchObject({ current_count: 1, ...gone });
      await both("2026-10-15");
      expect(await read("2026-10-15T13:00:00.000Z")).toMatchObject({ current_count: 2, ...gone });
      // The new streak gets its evening reminders, although the row keeps the old one's offer.
      expect((await state())!.evening_reminder_at).toBe("2026-10-16T19:00:00.000Z");
    });

    describe("a payment from an app that can close it, arriving late", () => {
      const paidInTime = "2026-10-12T22:00:00.000Z";

      test("restores the streak from the day before it arrives when nobody showed up since", async () => {
        const { read, pay, state } = await broken();
        await read("2026-10-11T00:30:00.000Z");
        vi.setSystemTime(new Date("2026-10-20T09:00:00.000Z"));
        expect(await pay("late", paidInTime)).toEqual({ ok: true, restoredCount: 3, replayed: false });
        expect(await state()).toMatchObject({ current_count: 3, last_qualified_date: "2026-10-19", restorable_count: 0 });
      });

      test.each([
        ["began while it could be bought", ["2026-10-13", "2026-10-14", "2026-10-15", "2026-10-16"]],
        ["began after that", ["2026-10-14", "2026-10-15", "2026-10-16", "2026-10-17"]],
      ])("adds the old days to a new streak that %s and still goes on", async (_name, dates) => {
        const { read, both, pay, state } = await broken();
        await read("2026-10-11T00:30:00.000Z");
        for (const date of dates) await both(date);
        vi.setSystemTime(new Date(`${dates[3]}T20:00:00.000Z`));
        expect(await pay("late", paidInTime)).toEqual({ ok: true, restoredCount: 7, replayed: false });
        expect(await state()).toMatchObject({ current_count: 7, last_qualified_date: dates[3], restorable_count: 0 });
      });

      test("restores the old streak when only a short new one broke since", async () => {
        const skipped = await broken();
        await skipped.both("2026-10-13");
        // Nobody shows up on 2026-10-14, so the new streak of one day is over.
        vi.setSystemTime(new Date("2026-10-15T09:00:00.000Z"));
        expect(await skipped.pay("late", paidInTime)).toEqual({ ok: true, restoredCount: 3, replayed: false });
        expect(await skipped.state()).toMatchObject({ current_count: 3, last_qualified_date: "2026-10-14" });

        const startedAgain = await broken();
        await startedAgain.both("2026-10-13");
        await startedAgain.both("2026-10-16");
        expect(await startedAgain.pay("late", paidInTime)).toEqual({ ok: true, restoredCount: 4, replayed: false });
        expect(await startedAgain.state()).toMatchObject({ current_count: 4, last_qualified_date: "2026-10-16" });
      });

      test("never goes to a longer streak that broke since", async () => {
        const long = await broken();
        for (const date of ["2026-10-13", "2026-10-14", "2026-10-15"]) await long.both(date);
        // 2026-10-16 is missed, 2026-10-17 is its free save day, and the new streak can be bought back now.
        expect(await long.read("2026-10-18T09:00:00.000Z")).toMatchObject({ restore_available: true, restorable_count: 3 });
        expect(await long.pay("late", paidInTime)).toEqual(unusable("gone"));
        expect(await long.read("2026-10-18T09:00:00.000Z")).toMatchObject({ restore_available: true, restorable_count: 3 });
        // A payment for the new one still counts.
        expect(await long.pay("new", "2026-10-18T09:00:00.000Z")).toMatchObject({ ok: true, restoredCount: 3 });
      });

      test("made after the deadline restores nothing, also when a new streak goes on", async () => {
        const { read, both, pay } = await broken();
        await read("2026-10-11T00:30:00.000Z");
        vi.setSystemTime(new Date("2026-10-14T09:00:00.000Z"));
        expect(await pay("late", "2026-10-14T08:00:00.000Z")).toEqual(unusable("late"));
        await both("2026-10-14");
        expect(await pay("late", "2026-10-14T08:00:00.000Z")).toEqual(unusable("late"));
      });

      describe("made on the free save day by a phone whose clock is ahead", () => {
        const paidEarly = "2026-10-11T23:55:00.000Z";
        const waits = { ok: false, error: "No streak is available to restore", status: 409 };

        test("waits for the restore days", async () => {
          const { read, pay, state } = await broken();
          await read(paidEarly);
          expect(await pay("early", paidEarly)).toEqual(waits);
          expect((await state())!.restored_at).toBeUndefined();
          vi.setSystemTime(new Date("2026-10-12T00:05:00.000Z"));
          expect(await pay("early", paidEarly)).toEqual({ ok: true, restoredCount: 3, replayed: false });
        });

        test("is not needed when both show up before the day ends", async () => {
          const { read, both, pay } = await broken();
          await read(paidEarly);
          expect(await pay("early", paidEarly)).toEqual(waits);
          await both("2026-10-11", "23:57");
          expect(await pay("early", paidEarly)).toEqual(unusable("alreadyBack"));
        });

        test("a payment from before the streak broke was never for it", async () => {
          const { read, pay } = await broken();
          await read("2026-10-12T00:05:00.000Z");
          expect(await pay("before", "2026-10-10T23:55:00.000Z")).toEqual(unusable("gone"));
        });
      });

      test("from the other partner too says the streak is already back, whatever came first", async () => {
        const { couple, pay, state } = await broken();
        vi.setSystemTime(new Date("2026-10-13T09:00:00.000Z"));
        expect(await pay("first", "2026-10-13T08:59:00.000Z")).toMatchObject({ ok: true });
        expect(await pay("second", paidInTime, couple.second.userId)).toEqual(unusable("alreadyBack"));
        expect(await pay("second", "2026-10-13T09:01:00.000Z", couple.second.userId)).toEqual(unusable("alreadyBack"));
        // Both arrive much later, and the streak breaks once more before the second one does.
        vi.setSystemTime(new Date("2026-10-16T09:00:00.000Z"));
        expect(await pay("second", paidInTime, couple.second.userId)).toEqual(unusable("alreadyBack"));
        expect(await state()).toMatchObject({ restorable_count: 3, restorable_through_date: "2026-10-12" });
      });

      test("for a streak that a late day already brought back says so", async () => {
        const { read, both, pay, state } = await broken();
        await read("2026-10-12T10:00:00.000Z");
        // The missed day was on a phone that was offline.
        await both("2026-10-10");
        await both("2026-10-11");
        await both("2026-10-12");
        expect(await state()).toMatchObject({ current_count: 6, restorable_count: 0 });
        expect(await pay("late", "2026-10-12T10:30:00.000Z")).toEqual(unusable("alreadyBack"));
      });
    });
  });

  test("a ready freeze carries the streak over one missed day, then cools down", async () => {
    const ctx = await setup();
    const { t, couple, activity } = ctx;
    await threeDayStreak(ctx);
    // 2026-10-10 is missed. 2026-10-11 qualifies before the frozen deadline 2026-10-12T00:00Z.
    const afterGap = await insertDay(t, couple.coupleId, "2026-10-11", "2026-10-11T00:00:00.000Z", "2026-10-12T00:00:00.000Z");
    await activity(couple.first.userId, afterGap, "memory_created", "2026-10-11T09:00:00.000Z", "a3");
    await activity(couple.second.userId, afterGap, "memory_created", "2026-10-11T10:00:00.000Z", "b3");
    expect(await streakState(t, couple.coupleId)).toMatchObject({
      current_count: 4,
      restorable_count: 0,
      freeze_used_at: "2026-10-11T00:00:00.000Z",
      next_activity_deadline_at: "2026-10-13T00:00:00.000Z",
    });

    // Two missed days later the freeze is still cooling down, so the streak breaks.
    const late = await insertDay(t, couple.coupleId, "2026-10-14", "2026-10-14T00:00:00.000Z", "2026-10-15T00:00:00.000Z");
    await activity(couple.first.userId, late, "memory_created", "2026-10-14T09:00:00.000Z", "a4");
    await activity(couple.second.userId, late, "memory_created", "2026-10-14T10:00:00.000Z", "b4");
    expect(await streakState(t, couple.coupleId)).toMatchObject({ current_count: 1, restorable_count: 4 });
  });

  test("a day that arrives late from an offline phone gives the freeze back", async () => {
    const ctx = await setup();
    const { t, couple, today, activity } = ctx;
    await threeDayStreak(ctx);
    vi.setSystemTime(new Date("2026-10-11T01:00:00.000Z"));
    await t.run((db) => detectStreakBreak(db, couple.coupleId));
    expect(await streakState(t, couple.coupleId)).toMatchObject({
      freeze_used_at: "2026-10-11T00:00:00.000Z",
      next_activity_deadline_at: "2026-10-12T00:00:00.000Z",
    });
    // Both partners did something on 2026-10-10 in time. Those events only sync now.
    await activity(couple.first.userId, today, "memory_created", "2026-10-10T09:00:00.000Z", "a2");
    await activity(couple.second.userId, today, "memory_created", "2026-10-10T10:00:00.000Z", "b2");
    const state = await streakState(t, couple.coupleId);
    expect(state).toMatchObject({ current_count: 4, next_activity_deadline_at: "2026-10-12T00:00:00.000Z" });
    expect(state!.freeze_used_at).toBeUndefined();
  });

  describe("another activity on a day that already counts", () => {
    async function counted() {
      const ctx = await setup();
      const { t, couple, today, activity } = ctx;
      await activity(couple.first.userId, today, "memory_created", "2026-10-10T09:00:00.000Z", "a1");
      await activity(couple.second.userId, today, "memory_created", "2026-10-10T10:00:00.000Z", "b1");
      vi.setSystemTime(new Date("2026-10-10T13:00:00.000Z"));
      return { ...ctx, before: (await streakState(t, couple.coupleId))! };
    }

    test("leaves the streak row alone, so a chat message reruns nothing that reads it", async () => {
      const { t, couple, today, activity, before } = await counted();
      await activity(couple.first.userId, today, "thread_message_sent", "2026-10-10T13:00:00.000Z", "a2");
      await activity(couple.second.userId, today, "game_turn_completed", "2026-10-10T13:00:00.000Z", "b2");
      expect(await streakState(t, couple.coupleId)).toEqual(before);
    });

    test("still stores a deadline and an evening reminder that moved", async () => {
      const { t, couple, today, activity, before } = await counted();
      // Both phones are in New York now, and nothing has refreshed the streak since.
      const phones = [await addDevice(t, couple.first.userId, { timeZone: "UTC" }), await addDevice(t, couple.second.userId, { timeZone: "UTC" })];
      await t.run(async (ctx) => {
        for (const phone of phones) await ctx.db.patch(phone._id, { time_zone_id: "America/New_York" });
      });
      await activity(couple.first.userId, today, "thread_message_sent", "2026-10-10T13:00:00.000Z", "a2");
      expect(before).toMatchObject({
        next_activity_deadline_at: "2026-10-12T00:00:00.000Z",
        evening_reminder_at: "2026-10-11T19:00:00.000Z",
      });
      expect(await streakState(t, couple.coupleId)).toEqual({
        ...before,
        next_activity_deadline_at: "2026-10-12T04:00:00.000Z",
        evening_reminder_at: "2026-10-11T23:00:00.000Z",
        updated_at: expect.stringMatching(/^2026-10-10T13:/),
      });
    });
  });

  test("the rest of a date after a move west takes over as the last day, though the deadline stays", async () => {
    const { t, couple, today, activity } = await setup();
    await activity(couple.first.userId, today, "memory_created", "2026-10-10T09:00:00.000Z", "a1");
    await activity(couple.second.userId, today, "memory_created", "2026-10-10T10:00:00.000Z", "b1");
    const before = (await streakState(t, couple.coupleId))!;
    const rest = await insertDay(t, couple.coupleId, "2026-10-10", "2026-10-10T18:00:00.000Z", "2026-10-11T00:00:00.000Z");
    await activity(couple.first.userId, rest, "memory_created", "2026-10-10T19:00:00.000Z", "a2");
    await activity(couple.second.userId, rest, "memory_created", "2026-10-10T20:00:00.000Z", "b2");
    expect(await streakState(t, couple.coupleId)).toEqual({
      ...before,
      last_qualified_couple_day_id: rest,
      updated_at: expect.any(String),
    });
  });

  test("dedupe keys make repeats a no-op that returns the first event id", async () => {
    const { t, couple, yesterday, activity } = await setup();
    const first = await activity(couple.first.userId, yesterday, "memory_created", "2026-10-09T10:00:00.000Z", "same");
    const second = await activity(couple.first.userId, yesterday, "memory_created", "2026-10-09T10:05:00.000Z", " same ");
    expect(second).toBe(first);
    expect(await t.run(async (ctx) => (await ctx.db.query("couple_activity_events").collect()).length)).toBe(1);
  });

  test("validates the activity", async () => {
    const { t, couple, yesterday } = await setup();
    const base = {
      couple_id: couple.coupleId,
      user_id: couple.first.userId,
      couple_day_id: yesterday,
      activity_kind: "memory_created",
      dedupe_key: "k",
    };
    await expect(t.run((ctx) => applyCoupleActivity(ctx, { ...base, activity_kind: "nope" }))).rejects.toThrow(
      /23514.*couple activity kind is not supported/,
    );
    await expect(t.run((ctx) => applyCoupleActivity(ctx, { ...base, dedupe_key: "  " }))).rejects.toThrow(
      /couple activity dedupe key is required/,
    );
    await expect(t.run((ctx) => applyCoupleActivity(ctx, { ...base, couple_day_id: newUuid() }))).rejects.toThrow(
      /couple activity day is invalid/,
    );
    await expect(t.run((ctx) => applyCoupleActivity(ctx, { ...base, user_id: newUuid() }))).rejects.toThrow(
      /couple activity user must be an active couple member/,
    );
  });

  test("a restore does not add today when only one partner contributed", async () => {
    const { t, couple, yesterday, today, activity } = await setup();
    await activity(couple.first.userId, yesterday, "memory_created", "2026-10-09T10:00:00.000Z", "a1");
    await activity(couple.second.userId, yesterday, "memory_created", "2026-10-09T11:00:00.000Z", "b1");
    await activity(couple.first.userId, today, "memory_created", "2026-10-10T09:00:00.000Z", "a2");
    const state = await streakState(t, couple.coupleId);
    await t.run((ctx) =>
      ctx.db.patch(state!._id, {
        current_count: 1,
        longest_count: 9,
        next_activity_deadline_at: "2026-10-10T11:00:00.000Z",
        restorable_count: 9,
        restorable_through_date: "2026-10-09",
        save_deadline: "2026-10-10T00:00:00.000Z",
        restore_deadline: "2026-10-10T13:00:00.000Z",
      }),
    );
    const restore = {
      couple_id: couple.coupleId,
      purchaser_user_id: couple.first.userId,
      product_id: newUuid(),
      environment: "sandbox" as const,
      transaction_id: "restore-tx",
      original_transaction_id: "restore-original",
      purchased_at: "2026-10-10T12:00:00.000Z",
    };
    expect(await t.run((ctx) => applyStreakRestore(ctx, restore))).toEqual({ ok: true, restoredCount: 9, replayed: false });
    expect(await streakState(t, couple.coupleId)).toMatchObject({
      current_count: 9,
      longest_count: 9,
      last_qualified_date: "2026-10-09",
      restorable_count: 0,
      last_restore_transaction_id: "restore-tx",
    });
    expect(await t.run((ctx) => applyStreakRestore(ctx, restore))).toEqual({ ok: true, restoredCount: 9, replayed: true });
    expect(
      await t.run((ctx) => applyStreakRestore(ctx, { ...restore, transaction_id: "another-tx" })),
    ).toEqual({ ok: false, error: "No streak is available to restore", status: 409 });
  });

  test("a restore to a day only one partner contributed on keeps the stored deadline", async () => {
    const { t, couple, yesterday, today, activity } = await setup();
    await activity(couple.first.userId, yesterday, "memory_created", "2026-10-09T10:00:00.000Z", "a1");
    await t.run((ctx) =>
      ctx.db.insert("streak_states", {
        couple_id: couple.coupleId,
        current_count: 0,
        longest_count: 9,
        restorable_count: 9,
        restorable_through_date: "2026-10-08",
        save_deadline: "2026-10-10T00:00:00.000Z",
        restore_deadline: "2026-10-10T13:00:00.000Z",
        updated_at: "2026-10-10T00:00:00.000Z",
      }),
    );
    const result = await t.run((ctx) =>
      applyStreakRestore(ctx, {
        couple_id: couple.coupleId,
        purchaser_user_id: couple.first.userId,
        product_id: newUuid(),
        environment: "sandbox",
        transaction_id: "restore-one-partner",
      }),
    );
    expect(result).toEqual({ ok: true, restoredCount: 9, replayed: false });
    // The deadline comes from the start of yesterday: midnight after the next UTC day.
    const restored = {
      current_count: 9,
      last_qualified_date: "2026-10-09",
      last_qualified_couple_day_id: yesterday,
      next_activity_deadline_at: "2026-10-11T00:00:00.000Z",
    };
    expect(await streakState(t, couple.coupleId)).toMatchObject(restored);

    // Reading and recomputing the deadline keep it, and the streak stays whole.
    expect(await t.run((ctx) => getCoupleStreakForCouple(ctx, couple.coupleId))).toMatchObject({ current_count: 9 });
    expect(await streakState(t, couple.coupleId)).toMatchObject(restored);

    // Both partners check in today before that deadline, so the streak carries on.
    await activity(couple.first.userId, today, "memory_created", "2026-10-10T09:00:00.000Z", "a2");
    await activity(couple.second.userId, today, "memory_created", "2026-10-10T10:00:00.000Z", "b2");
    expect(await streakState(t, couple.coupleId)).toMatchObject({ current_count: 10, last_qualified_date: "2026-10-10" });
  });
});

describe("restore around daylight saving", () => {
  // In Oslo 2026-03-29 has 23 hours and 2026-10-25 has 25 hours.
  test.each([
    ["the first hour after the spring change", "2026-03-29T22:30:00.000Z", "2026-03-29", "2026-03-30T22:00:00.000Z"],
    ["the last hour of the autumn change", "2026-10-25T22:30:00.000Z", "2026-10-24", "2026-10-25T23:00:00.000Z"],
  ])("a restore in %s counts yesterday by the calendar", async (_name, now, yesterday, deadline) => {
    vi.setSystemTime(new Date(now));
    const t = newTest();
    const couple = await createCouple(t, { timeZones: ["Europe/Oslo", "Europe/Oslo"] });
    await t.run((ctx) =>
      ctx.db.insert("streak_states", {
        couple_id: couple.coupleId,
        current_count: 0,
        longest_count: 6,
        restorable_count: 6,
        restorable_through_date: "2026-01-01",
        save_deadline: new Date(Date.parse(now) - 3_600_000).toISOString(),
        restore_deadline: new Date(Date.parse(now) + 3_600_000).toISOString(),
        updated_at: now,
      }),
    );
    const result = await t.run((ctx) =>
      applyStreakRestore(ctx, {
        couple_id: couple.coupleId,
        purchaser_user_id: couple.first.userId,
        product_id: newUuid(),
        environment: "sandbox",
        transaction_id: `restore-${now}`,
      }),
    );
    expect(result).toEqual({ ok: true, restoredCount: 6, replayed: false });
    // The couple keeps all of today to check in.
    expect(await streakState(t, couple.coupleId)).toMatchObject({
      current_count: 6,
      last_qualified_date: yesterday,
      next_activity_deadline_at: deadline,
    });
  });
});

describe("save and restore days across time zones", () => {
  /**
   * A three-day streak whose last day qualified at `qualifiedAt`, with its freeze cooling down, so the
   * next missed day breaks it. Returns helpers that act at an instant on the couple day running then.
   */
  async function brokenStreak(timeZones: [string, string], qualifiedAt: string) {
    const t = newTest();
    const couple = await createCouple(t, { timeZones });
    const both = async (at: string, key: string) => {
      const dayId = await t.run((ctx) => getOrCreateCoupleDayAt(ctx, couple.coupleId, at));
      for (const user of [couple.first, couple.second]) {
        await t.run((ctx) =>
          applyCoupleActivity(ctx, {
            couple_id: couple.coupleId,
            user_id: user.userId,
            couple_day_id: dayId,
            activity_kind: "memory_created",
            occurred_at: at,
            dedupe_key: `${key}:${user.userId}`,
          }),
        );
      }
    };
    await both(qualifiedAt, "qualify");
    const state = () => streakState(t, couple.coupleId);
    const row = (await state())!;
    await t.run((ctx) =>
      ctx.db.patch(row._id, { current_count: 3, longest_count: 3, freeze_used_at: qualifiedAt }),
    );
    return { t, couple, both, state };
  }

  // Each case: the partners' zones, when the last day qualified, the end of the free save day, the end of
  // the restore days, and the last minute of the save day by the latest partner's clock.
  test.each([
    // Oslo's 2026-10-25 has 25 hours. It is the save day, so the save runs to 00:00 CET.
    ["a save day that is 25 hours long", ["Europe/Oslo", "Europe/Oslo"], "2026-10-23T10:00:00.000Z", "2026-10-25T23:00:00.000Z", "2026-10-27T23:00:00.000Z", "2026-10-25T22:59:00.000Z"],
    // Oslo's 2026-03-29 has 23 hours. It is the save day, so the save ends at 00:00 CEST.
    ["a save day that is 23 hours long", ["Europe/Oslo", "Europe/Oslo"], "2026-03-27T10:00:00.000Z", "2026-03-29T22:00:00.000Z", "2026-03-31T22:00:00.000Z", "2026-03-29T21:59:00.000Z"],
    // The partner in Los Angeles reaches midnight last, so each window waits for them.
    ["partners in Oslo and Los Angeles", ["Europe/Oslo", "America/Los_Angeles"], "2026-07-13T12:00:00.000Z", "2026-07-16T07:00:00.000Z", "2026-07-18T07:00:00.000Z", "2026-07-16T06:59:00.000Z"],
  ] as const)("%s", async (_name, zones, qualifiedAt, saveDeadline, restoreDeadline, lastSaveMinute) => {
    const saved = await brokenStreak([...zones], qualifiedAt);
    vi.setSystemTime(new Date(lastSaveMinute));
    await saved.t.run((ctx) => detectStreakBreak(ctx, saved.couple.coupleId));
    expect(await saved.state()).toMatchObject({ restorable_count: 3, save_deadline: saveDeadline, restore_deadline: restoreDeadline });
    await saved.both(lastSaveMinute, "save");
    const afterSave = await saved.state();
    expect(afterSave).toMatchObject({ current_count: 4, restorable_count: 0 });
    expect(afterSave!.saved_on).toBe(afterSave!.last_qualified_date);

    // A minute later the save day is over: the same activity starts a new streak and the restore opens.
    const late = await brokenStreak([...zones], qualifiedAt);
    vi.setSystemTime(new Date(saveDeadline));
    await late.both(saveDeadline, "late");
    expect(await late.state()).toMatchObject({ current_count: 1, restorable_count: 3, restore_deadline: restoreDeadline });
    expect(await late.t.run((ctx) => getCoupleStreakForCouple(ctx, late.couple.coupleId))).toMatchObject({
      save_available: false,
      restore_available: true,
    });
  });
});

describe("streak read model", () => {
  async function setup() {
    const t = newTest();
    const couple = await createCouple(t, { timeZones: ["UTC", "UTC"] });
    const dayId = await insertDay(t, couple.coupleId, "2026-10-09", "2026-10-09T00:00:00.000Z", "2026-10-10T00:00:00.000Z");
    await t.run(async (ctx) => {
      await ctx.db.insert("streak_states", {
        couple_id: couple.coupleId,
        current_count: 5,
        longest_count: 8,
        last_qualified_date: "2026-10-09",
        last_qualified_couple_day_id: dayId,
        next_activity_deadline_at: "2026-10-10T13:00:00.000Z",
        updated_at: "2026-10-10T00:00:00.000Z",
        restorable_count: 0,
      });
      for (const [user, key] of [
        [couple.first, "latest-activity"],
        [couple.second, "partner-activity"],
      ] as const) {
        await ctx.db.insert("couple_activity_events", {
          id: newUuid(),
          couple_id: couple.coupleId,
          user_id: user.userId,
          couple_day_id: dayId,
          activity_kind: "widget_drawing_saved",
          occurred_at: "2026-10-10T11:00:00.000Z",
          dedupe_key: `streak-read-model:${key}`,
          metadata: {},
          created_at: "2026-10-10T11:00:00.000Z",
        });
      }
    });
    return { t, couple };
  }

  /** Moves both partners' activity on the last qualified day, which moves the day's qualified time. */
  async function moveActivity(t: TestConvex, occurredAt: string) {
    await t.run(async (ctx) => {
      for (const event of await ctx.db.query("couple_activity_events").collect()) {
        await ctx.db.patch(event._id, { occurred_at: occurredAt });
      }
    });
  }

  test("a streak that broke more than three days ago reads as zero with nothing to win back", async () => {
    const { t, couple } = await setup();
    await moveActivity(t, "2026-10-05T11:00:00.000Z");
    // Latest event 2026-10-05 gives a deadline of 2026-10-07T00:00Z. The freeze could only cover
    // 2026-10-07, which was missed too. The save day was 2026-10-07 and the restore days ended 2026-10-10T00:00Z.
    const state = await streakState(t, couple.coupleId);
    await t.run((ctx) => ctx.db.patch(state!._id, { next_activity_deadline_at: "2026-10-07T00:00:00.000Z" }));
    const broken = await t.run((ctx) => getCoupleStreakForCouple(ctx, couple.coupleId));
    expect(broken).toMatchObject({
      current_count: 0,
      restorable_count: 0,
      save_available: false,
      restore_available: false,
      save_deadline: null,
      restore_deadline: null,
    });
  });

  test("a ready freeze keeps a recently missed streak alive and is stored once", async () => {
    const { t, couple } = await setup();
    await moveActivity(t, "2026-10-08T11:00:00.000Z");
    const streak = await t.run((ctx) => getCoupleStreakForCouple(ctx, couple.coupleId));
    expect(streak).toMatchObject({
      current_count: 5,
      restorable_count: 0,
      restore_available: false,
      freeze_available: false,
      freeze_ready_at: "2026-11-09T00:00:00.000Z",
      freeze_saved_streak: true,
    });
    expect(await streakState(t, couple.coupleId)).toMatchObject({
      freeze_used_at: "2026-10-10T00:00:00.000Z",
      next_activity_deadline_at: "2026-10-11T00:00:00.000Z",
    });
  });

  test("a short streak that misses its deadline reads and stores zero", async () => {
    const { t, couple } = await setup();
    await moveActivity(t, "2026-10-08T11:00:00.000Z");
    await t.run(async (ctx) => {
      const row = await ctx.db.query("streak_states").first();
      await ctx.db.patch(row!._id, { current_count: 2 });
    });
    const streak = await t.run((ctx) => getCoupleStreakForCouple(ctx, couple.coupleId));
    expect(streak).toMatchObject({ current_count: 0, restorable_count: 0, restore_available: false, freeze_saved_streak: false });
    expect(await streakState(t, couple.coupleId)).toMatchObject({ current_count: 0, longest_count: 8 });
  });

  test("new activity after a break exposes the restarted streak despite an old restore snapshot", async () => {
    const { t, couple } = await setup();
    const state = await streakState(t, couple.coupleId);
    await t.run((ctx) =>
      ctx.db.patch(state!._id, {
        current_count: 1,
        last_qualified_date: "2026-10-10",
        next_activity_deadline_at: "2026-10-10T13:00:00.000Z",
        restorable_count: 5,
        restorable_through_date: "2026-10-08",
        restore_deadline: "2026-10-09T00:00:00.000Z",
      }),
    );
    const streak = await t.run((ctx) => getCoupleStreakForCouple(ctx, couple.coupleId));
    expect(streak).toMatchObject({ current_count: 1, restore_available: false });
  });

  test("requires a couple", async () => {
    const t = newTest();
    await expect(t.run((ctx) => getCoupleStreakForCouple(ctx, null))).rejects.toThrow(
      /42501.*active entitled couple access is required/,
    );
  });

  test("detectStreakBreak leaves a healthy streak alone", async () => {
    const { t, couple } = await setup();
    await t.run((ctx) => detectStreakBreak(ctx, couple.coupleId));
    expect(await streakState(t, couple.coupleId)).toMatchObject({ restorable_count: 0, current_count: 5 });
  });
});

describe("what counts", () => {
  const activityOf = (t: TestConvex) =>
    t.run(async (ctx) =>
      (await ctx.db.query("couple_activity_events").collect()).map((event) => [event.activity_kind, event.user_id]),
    );

  test("each partner's answer to the day's question counts, and two answers start the streak", async () => {
    const t = newTest();
    await seedCatalog(t, textQuestions(3));
    const couple = await sealedPair(t);
    await couple.first.as.mutation(api.daily.start_daily_challenge_snapshot, op());
    const instance = (await currentQuestionFor(t, couple.first.userId)).id;
    const answer = async (member: typeof couple.first, text: string) => {
      const operation = op();
      const id = newUuid();
      await member.as.mutation(api.daily.submit_daily_answer, {
        ...operation,
        p_instance_id: instance,
        p_payload: { answer_id: id, text: await member.seal("daily_text", `${id}:${instance}`, operation.p_client_operation_id, text, "g") },
      });
    };
    await answer(couple.second, "first");
    expect(await activityOf(t)).toEqual([["daily_answer_submitted", couple.second.userId]]);
    expect(await streakState(t, couple.coupleId)).toBeNull();
    await answer(couple.first, "second");
    expect(await streakState(t, couple.coupleId)).toMatchObject({ current_count: 1, last_qualified_date: "2026-10-10" });
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("adding a memory counts", async () => {
    const t = newTest();
    const couple = await sealedPair(t);
    await couple.first.as.mutation(api.memories.create_memory, (await sealedMemory(couple.first, { p_media_asset_ids: [] })).args);
    expect(await activityOf(t)).toEqual([["memory_created", couple.first.userId]]);
    await couple.second.as.mutation(api.memories.create_memory, (await sealedMemory(couple.second, { p_media_asset_ids: [] })).args);
    expect(await streakState(t, couple.coupleId)).toMatchObject({ current_count: 1, last_qualified_date: "2026-10-10" });
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("editing a memory counts on a day with nothing else, and a replayed edit counts once", async () => {
    const t = newTest();
    const couple = await sealedPair(t);
    const first = await sealedMemory(couple.first, { p_media_asset_ids: [] });
    await couple.first.as.mutation(api.memories.create_memory, first.args);
    await couple.second.as.mutation(api.memories.create_memory, (await sealedMemory(couple.second, { p_media_asset_ids: [] })).args);
    expect(await streakState(t, couple.coupleId)).toMatchObject({ current_count: 1, last_qualified_date: "2026-10-10" });

    vi.setSystemTime(new Date("2026-10-11T12:00:00.000Z"));
    const memoryId = first.memoryId;
    const editOp = op();
    const edit = {
      ...editOp,
      p_memory_id: memoryId,
      p_expected_revision: 1,
      p_title: await couple.first.seal("memory_title", memoryId, editOp.p_client_operation_id, "Beach weekend in Lisbon"),
      p_memory_date: "2026-10-01",
    };
    await couple.first.as.mutation(api.memories.update_memory, edit);
    await couple.first.as.mutation(api.memories.update_memory, edit);
    const moveOp = op();
    await couple.second.as.mutation(api.memories.set_memory_place, {
      ...moveOp,
      p_memory_id: memoryId,
      p_place: await couple.second.seal(
        "memory_place", memoryId, moveOp.p_client_operation_id,
        JSON.stringify({ name: "Lisbon", latitude: 38.72, longitude: -9.14, city: "Lisbon", country_code: "PT" }),
      ),
    });

    const edits = (await activityOf(t)).filter(([kind]) => kind === "memory_updated");
    expect(edits).toEqual([
      ["memory_updated", couple.first.userId],
      ["memory_updated", couple.second.userId],
    ]);
    expect(await streakState(t, couple.coupleId)).toMatchObject({ current_count: 2, last_qualified_date: "2026-10-11" });
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });
});

/** A UTC couple whose members seal like the app does. */
async function sealedPair(t: TestConvex) {
  const couple = await enrollPair(t, await createCouple(t, { timeZones: ["UTC", "UTC"] }));
  return { ...couple, first: couple.alice, second: couple.bob };
}

describe("evening streak reminder time", () => {
  test.each([
    ["the same zone as the deadline", "2026-10-11T22:00:00.000Z", "Europe/Oslo", "2026-10-11T17:00:00.000Z"],
    // New York midnight is 06:00 in Oslo, so the Oslo partner hears about it the evening before.
    ["a partner whose morning holds the deadline", "2026-10-12T04:00:00.000Z", "Europe/Oslo", "2026-10-11T17:00:00.000Z"],
    ["the partner whose midnight is the deadline", "2026-10-12T04:00:00.000Z", "America/New_York", "2026-10-11T23:00:00.000Z"],
    // A 20:30 deadline leaves less than two hours after 19:00, so the reminder moves to the evening before.
    ["a deadline less than two hours after 19:00", "2026-10-11T18:30:00.000Z", "Europe/Oslo", "2026-10-10T17:00:00.000Z"],
  ])("%s", (_name, deadline, timeZone, expected) => {
    expect(eveningReminderAt(deadline, timeZone)).toBe(expected);
  });
});
