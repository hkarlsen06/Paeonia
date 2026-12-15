import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api, internal } from "./_generated/api";
import { getOrCreateCoupleDayAt } from "./lib/coupleDays";
import { newUuid } from "./lib/ids";
import { addDaysToDate } from "./lib/time";
import { enqueueNotificationForUser, insertNotificationOutbox } from "./lib/notifications";
import { cleanupCoupleContent } from "./lib/relationshipCleanup";
import { applyCoupleActivity, applyStreakRestore, refreshStreakAfterProfileTimeZoneChange } from "./lib/streaks";
import { endCouple } from "./media.testing";
import { deliverDuePushes } from "./push.testing";
import { addDevice, createCouple, newTest, setTimeZone, type TestConvex, type TestCouple, type TestUser } from "./test.setup";
import { prepareNotification } from "./pushQueue";

// Together days through the public functions: visits, location updates, the streak read, the
// streak crons and the push queue. The couple lives in UTC, so a couple day is a UTC date.
// The historical fixtures straddle a rollout in December. Late rollouts below start with no row.
const retiredOn = "2026-12-16";

beforeEach(() => {
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-10-09T12:00:00.000Z"));
});
afterEach(() => {
  vi.useRealTimers();
});

const at = (iso: string) => vi.setSystemTime(new Date(iso));

let sequence = 0;
const op = () => ({
  p_client_operation_id: newUuid(),
  p_client_id: "00000000-0000-0000-0000-00000000e201",
  p_client_sequence: ++sequence,
  p_local_created_at: new Date().toISOString(),
});

const saveVisit = (user: TestUser, id: string, start: string, end: string) =>
  user.as.mutation(api.visits.save_visit, { p_visit_id: id, p_start_date: start, p_end_date: end, p_place: null, ...op() });
const deleteVisit = (user: TestUser, id: string) => user.as.mutation(api.visits.delete_visit, { p_visit_id: id, ...op() });
const streak = async (user: TestUser) =>
  (await user.as.query(api.streaks.get_couple_streak, { p_day_key: new Date().toISOString() }))[0];
const stored = (t: TestConvex, coupleId: string) =>
  t.run((ctx) => ctx.db.query("streak_states").withIndex("by_couple_id", (q) => q.eq("couple_id", coupleId)).unique());
/** Every date the couple's together_days rows hold. */
const togetherDates = async (t: TestConvex) => {
  const dates = new Set<string>();
  for (const row of await t.run((ctx) => ctx.db.query("together_days").collect())) {
    for (let date = row.start_date; date <= row.end_date; date = addDaysToDate(date, 1)) dates.add(date);
  }
  return [...dates].sort();
};
const breakCron = (t: TestConvex) =>
  t.mutation(internal.streaks.detect_streak_breaks, { p_now: new Date().toISOString() });

/** Both partners do something at noon UTC on `date`, or at `instant` when given. */
async function bothAct(t: TestConvex, couple: TestCouple, date: string, instant = `${date}T12:00:00.000Z`) {
  const noon = instant;
  await t.run(async (ctx) => {
    const dayId = await getOrCreateCoupleDayAt(ctx, couple.coupleId, noon);
    for (const user of [couple.first, couple.second]) {
      await applyCoupleActivity(ctx, {
        couple_id: couple.coupleId,
        user_id: user.userId,
        couple_day_id: dayId,
        activity_kind: "memory_created",
        occurred_at: noon,
        dedupe_key: `${user.userId}:${date}`,
      });
    }
  });
}

/** A streak of `count` days through `date`, with the free freeze spent on `freezeUsedAt` when given. */
async function streakThrough(t: TestConvex, couple: TestCouple, date: string, count: number, freezeUsedAt?: string) {
  await bothAct(t, couple, date);
  const state = await stored(t, couple.coupleId);
  await t.run((ctx) =>
    ctx.db.patch(state!._id, { current_count: count, longest_count: count, freeze_used_at: freezeUsedAt }),
  );
}

async function newCouple(timeZones: [string, string] = ["UTC", "UTC"]) {
  const t = newTest();
  await t.run((ctx) => ctx.db.insert("streak_rest_retirement", { retired_on: retiredOn }));
  return { t, couple: await createCouple(t, { timeZones }) };
}

/** Profiles in New York and Oslo, which set the couple's date. Both phones in Oslo, which set the streak's deadline. */
async function movedEast() {
  const s = await newCouple(["America/New_York", "Europe/Oslo"]);
  await addDevice(s.t, s.couple.first.userId, { timeZone: "Europe/Oslo" });
  await addDevice(s.t, s.couple.second.userId, { timeZone: "Europe/Oslo" });
  return s;
}

async function shareLocation(couple: TestCouple) {
  for (const user of [couple.first, couple.second]) {
    await user.as.mutation(api.location.update_location_sharing_preference, {
      p_couple_id: couple.coupleId,
      p_is_enabled: true,
      p_consent_version: "test-v1",
      p_source: "settings_toggle",
      ...op(),
    });
  }
}

async function sharing(timeZones: [string, string] = ["UTC", "UTC"]) {
  const s = await newCouple(timeZones);
  await shareLocation(s.couple);
  return s;
}

const oslo = { latitude: 59.9139, longitude: 10.7522 };
/** About 300 m north of `oslo`. */
const nearby = { latitude: 59.9166, longitude: 10.7522 };
/** About 5 km north of `oslo`. */
const away = { latitude: 59.9589, longitude: 10.7522 };

const send = (
  user: TestUser,
  coupleId: string,
  where: { latitude: number; longitude: number },
  capturedAt: string,
  accuracy: number | null = 20,
) =>
  user.as.mutation(api.location.update_latest_partner_location, {
    p_couple_id: coupleId,
    p_latitude: where.latitude,
    p_longitude: where.longitude,
    p_accuracy_m: accuracy,
    p_captured_at: capturedAt,
    p_source: "foreground_open",
    ...op(),
  });

const visitRow = (t: TestConvex, id: string) =>
  t.run((ctx) => ctx.db.query("visits").withIndex("by_uuid", (q) => q.eq("id", id)).unique());

describe("a day that ended stays what it was (I1)", () => {
  /** A 30-day streak through 2026-10-09, and a visit from 2026-10-10 to 2026-10-13 planned that evening. */
  async function visiting() {
    const s = await newCouple();
    await streakThrough(s.t, s.couple, "2026-10-09", 30);
    at("2026-10-09T20:00:00.000Z");
    const visitId = newUuid();
    await saveVisit(s.couple.first, visitId, "2026-10-10", "2026-10-13");
    return { ...s, visitId };
  }

  test("deleting a visit the day after it ended keeps the streak", async () => {
    const { t, couple, visitId } = await visiting();
    at("2026-10-14T12:00:00.000Z");
    expect(await streak(couple.first)).toMatchObject({ current_count: 30, next_activity_deadline_at: "2026-10-15T00:00:00.000Z" });
    await deleteVisit(couple.second, visitId);
    expect(await streak(couple.first)).toMatchObject({
      current_count: 30,
      next_activity_deadline_at: "2026-10-15T00:00:00.000Z",
      save_available: false,
      restore_available: false,
    });
    expect(await togetherDates(t)).toEqual(["2026-10-10", "2026-10-11", "2026-10-12", "2026-10-13"]);
    await breakCron(t);
    expect(await stored(t, couple.coupleId)).toMatchObject({ current_count: 30, restorable_count: 0 });
  });

  test("deleting a visit on its third day keeps the days that passed, and today needs both", async () => {
    const { t, couple, visitId } = await visiting();
    at("2026-10-12T12:00:00.000Z");
    await deleteVisit(couple.second, visitId);
    expect(await streak(couple.first)).toMatchObject({
      current_count: 30,
      next_activity_deadline_at: "2026-10-13T00:00:00.000Z",
      freeze_available: true,
      freeze_saved_streak: false,
      save_available: false,
      restore_available: false,
    });
    expect((await stored(t, couple.coupleId))?.freeze_used_at).toBeUndefined();
  });

  test("shortening or moving a visit while it runs changes only today and later", async () => {
    const { t, couple, visitId } = await visiting();
    at("2026-10-12T12:00:00.000Z");
    await saveVisit(couple.first, visitId, "2026-10-10", "2026-10-11");
    expect(await streak(couple.first)).toMatchObject({ current_count: 30, next_activity_deadline_at: "2026-10-13T00:00:00.000Z" });
    await saveVisit(couple.first, visitId, "2026-10-20", "2026-10-23");
    expect(await streak(couple.first)).toMatchObject({ current_count: 30, next_activity_deadline_at: "2026-10-13T00:00:00.000Z" });
    expect(await togetherDates(t)).toEqual(["2026-10-10", "2026-10-11"]);
  });

  test("lengthening a visit while it runs moves the deadline to the day after its new end", async () => {
    const { couple, visitId } = await visiting();
    at("2026-10-12T12:00:00.000Z");
    await saveVisit(couple.first, visitId, "2026-10-10", "2026-10-15");
    expect(await streak(couple.first)).toMatchObject({ current_count: 30, next_activity_deadline_at: "2026-10-17T00:00:00.000Z" });
  });
});

describe("a stored break stays final (I2)", () => {
  /** A 30-day streak through 2026-10-09 broke on 2026-10-10, with the free freeze spent recently. */
  async function broken() {
    const s = await newCouple();
    await streakThrough(s.t, s.couple, "2026-10-09", 30, "2026-10-01T00:00:00.000Z");
    at("2026-10-11T00:30:00.000Z");
    await breakCron(s.t);
    expect(await stored(s.t, s.couple.coupleId)).toMatchObject({
      restorable_count: 30,
      save_deadline: "2026-10-12T00:00:00.000Z",
      restore_deadline: "2026-10-14T00:00:00.000Z",
    });
    return s;
  }

  test("a visit saved later over the missed day does not bring the streak back", async () => {
    const { t, couple } = await broken();
    at("2026-10-12T09:00:00.000Z");
    await saveVisit(couple.first, newUuid(), "2026-10-10", "2026-10-12");
    await bothAct(t, couple, "2026-10-12");
    expect(await streak(couple.first)).toMatchObject({ current_count: 1, restorable_count: 30, restore_available: true });
  });

  test("months later, a backdated visit does not bring it back either", async () => {
    const { t, couple } = await broken();
    at("2026-12-12T09:00:00.000Z");
    await saveVisit(couple.first, newUuid(), "2026-10-10", "2026-12-12");
    await bothAct(t, couple, "2026-12-12");
    expect(await streak(couple.first)).toMatchObject({ current_count: 1, restorable_count: 0 });
  });
});

describe("a together day needs nothing and costs nothing (I3)", () => {
  test("the free save day and the paid restore days skip a planned visit", async () => {
    const { t, couple } = await newCouple();
    await streakThrough(t, couple, "2026-10-09", 30, "2026-10-01T00:00:00.000Z");
    at("2026-10-09T20:00:00.000Z");
    await saveVisit(couple.first, newUuid(), "2026-10-11", "2026-10-13");
    at("2026-10-11T00:30:00.000Z");
    await breakCron(t);
    expect(await streak(couple.first)).toMatchObject({
      restorable_count: 30,
      save_deadline: "2026-10-15T00:00:00.000Z",
      restore_deadline: "2026-10-17T00:00:00.000Z",
    });
  });

  test("activity on a together day counts, and the visit's days still need nothing after it", async () => {
    const { t, couple } = await newCouple();
    await streakThrough(t, couple, "2026-10-09", 5);
    at("2026-10-09T20:00:00.000Z");
    await saveVisit(couple.first, newUuid(), "2026-10-10", "2026-10-13");
    at("2026-10-11T12:00:00.000Z");
    await bothAct(t, couple, "2026-10-11");
    expect(await streak(couple.first)).toMatchObject({
      current_count: 6,
      last_qualified_date: "2026-10-11",
      next_activity_deadline_at: "2026-10-15T00:00:00.000Z",
    });
  });
});

describe("the pause lasts at most 14 days in a row (I4)", () => {
  test("a 20-day visit rests the streak for its first 14 days", async () => {
    const { t, couple } = await newCouple();
    await streakThrough(t, couple, "2026-10-09", 30);
    at("2026-10-09T20:00:00.000Z");
    await saveVisit(couple.first, newUuid(), "2026-10-10", "2026-10-29");
    expect(await streak(couple.first)).toMatchObject({
      next_activity_deadline_at: "2026-10-25T00:00:00.000Z",
      rest_starts_at: "2026-10-10T00:00:00.000Z",
      rest_ends_at: "2026-10-24T00:00:00.000Z",
    });
  });

  test("back-to-back visits count as one run", async () => {
    const { t, couple } = await newCouple();
    await streakThrough(t, couple, "2026-10-09", 30);
    at("2026-10-09T20:00:00.000Z");
    await saveVisit(couple.first, newUuid(), "2026-10-10", "2026-10-19");
    await saveVisit(couple.second, newUuid(), "2026-10-20", "2026-10-29");
    expect(await streak(couple.first)).toMatchObject({ next_activity_deadline_at: "2026-10-25T00:00:00.000Z" });
  });
});

describe("a couple with no together days keeps main's rules (I6)", () => {
  test("a paid restore, a freeze on the next missed day, then both act: the streak goes on, with no save", async () => {
    // Five days through 2026-10-07. The freeze from 2026-09-10 is ready again on 2026-10-10.
    at("2026-10-07T12:00:00.000Z");
    const { t, couple } = await newCouple();
    await streakThrough(t, couple, "2026-10-07", 5, "2026-09-10T00:00:00.000Z");
    at("2026-10-09T00:30:00.000Z");
    await breakCron(t);
    at("2026-10-10T09:00:00.000Z");
    const restored = await t.run((ctx) =>
      applyStreakRestore(ctx, {
        couple_id: couple.coupleId,
        purchaser_user_id: couple.first.userId,
        product_id: "streak_restore",
        environment: "xcode",
        transaction_id: "restore-1",
      }),
    );
    expect(restored).toMatchObject({ ok: true, restoredCount: 5 });
    // 2026-10-10 is missed, and the freeze covers it.
    at("2026-10-11T00:30:00.000Z");
    await breakCron(t);
    expect(await stored(t, couple.coupleId)).toMatchObject({ freeze_used_at: "2026-10-11T00:00:00.000Z" });
    await bothAct(t, couple, "2026-10-11");
    const state = await stored(t, couple.coupleId);
    expect(state).toMatchObject({ current_count: 6, last_qualified_date: "2026-10-11", freeze_used_at: "2026-10-11T00:00:00.000Z" });
    expect(state?.saved_on).toBeUndefined();
  });
});

describe("location (R2)", () => {
  test("a visitor reaching a phone that sat still for hours rests the streak on that day only", async () => {
    const { t, couple } = await sharing();
    await addDevice(t, couple.first.userId);
    await addDevice(t, couple.second.userId);
    await streakThrough(t, couple, "2026-10-09", 10);
    at("2026-10-10T01:00:00.000Z");
    await send(couple.second, couple.coupleId, oslo, "2026-10-10T01:00:00.000Z");
    at("2026-10-10T12:30:00.000Z");
    await send(couple.first, couple.coupleId, nearby, "2026-10-10T12:29:00.000Z");
    expect(await togetherDates(t)).toEqual(["2026-10-10"]);
    expect(await streak(couple.first)).toMatchObject({
      current_count: 10,
      next_activity_deadline_at: "2026-10-12T00:00:00.000Z",
      rest_starts_at: "2026-10-10T00:00:00.000Z",
      rest_ends_at: "2026-10-11T00:00:00.000Z",
    });
    // The match stores only the day. The evening reminder finds the deadline it moved, stores it, and stays quiet.
    expect(await t.mutation(internal.streaks.enqueue_evening_streak_reminders, { p_now: "2026-10-10T19:05:00.000Z" })).toBe(0);
    expect((await stored(t, couple.coupleId))?.next_activity_deadline_at).toBe("2026-10-12T00:00:00.000Z");
    // The next day needs both of them again, with no new match.
    at("2026-10-11T19:05:00.000Z");
    expect(await t.mutation(internal.streaks.enqueue_evening_streak_reminders, { p_now: "2026-10-11T19:05:00.000Z" })).toBe(2);
  });

  test("a fix apart, a pause or turning sharing off changes no stored day", async () => {
    const { t, couple } = await sharing();
    await streakThrough(t, couple, "2026-10-09", 10);
    at("2026-10-10T12:00:00.000Z");
    await send(couple.second, couple.coupleId, oslo, "2026-10-10T11:00:00.000Z");
    await send(couple.first, couple.coupleId, nearby, "2026-10-10T11:59:00.000Z");
    at("2026-10-10T15:00:00.000Z");
    await send(couple.first, couple.coupleId, away, "2026-10-10T14:59:00.000Z");
    await couple.second.as.mutation(api.location.update_location_sharing_preference, {
      p_couple_id: couple.coupleId,
      p_is_enabled: true,
      p_consent_version: "test-v1",
      p_source: "settings_toggle",
      p_paused_until: "2026-10-11T06:00:00.000Z",
      ...op(),
    });
    await couple.first.as.mutation(api.location.update_location_sharing_preference, {
      p_couple_id: couple.coupleId,
      p_is_enabled: false,
      p_consent_version: "test-v1",
      p_source: "settings_toggle",
      ...op(),
    });
    expect(await togetherDates(t)).toEqual(["2026-10-10"]);
    expect(await streak(couple.first)).toMatchObject({ current_count: 10, next_activity_deadline_at: "2026-10-12T00:00:00.000Z" });
  });

  test("a fix captured before midnight and sent after it marks no day", async () => {
    const { t, couple } = await sharing();
    at("2026-10-10T23:30:00.000Z");
    await send(couple.second, couple.coupleId, oslo, "2026-10-10T23:30:00.000Z");
    at("2026-10-11T00:10:00.000Z");
    await send(couple.first, couple.coupleId, nearby, "2026-10-10T23:40:00.000Z");
    expect(await togetherDates(t)).toEqual([]);
  });
});

describe("reminders while together", () => {
  test("the streak reminder comes on the first day apart after a visit, though one came before it", async () => {
    const { t, couple } = await newCouple();
    await addDevice(t, couple.first.userId);
    await addDevice(t, couple.second.userId);
    await streakThrough(t, couple, "2026-10-09", 5);
    const evening = (now: string) => t.mutation(internal.streaks.enqueue_evening_streak_reminders, { p_now: now });
    const lastHour = (now: string) => t.mutation(internal.streaks.enqueue_due_streak_reminders, { p_now: now });
    at("2026-10-10T19:05:00.000Z");
    expect(await evening("2026-10-10T19:05:00.000Z")).toBe(2);
    at("2026-10-10T21:00:00.000Z");
    await saveVisit(couple.first, newUuid(), "2026-10-10", "2026-10-12");
    expect(await streak(couple.first)).toMatchObject({ next_activity_deadline_at: "2026-10-14T00:00:00.000Z" });
    expect(await evening("2026-10-11T19:05:00.000Z")).toBe(0);
    at("2026-10-13T19:05:00.000Z");
    expect(await evening("2026-10-13T19:05:00.000Z")).toBe(2);
    expect(await lastHour("2026-10-13T23:30:00.000Z")).toBe(0);
  });

  test("new answers in a topic still reach the partner during a visit", async () => {
    const { t, couple } = await newCouple();
    await addDevice(t, couple.first.userId);
    at("2026-10-09T20:00:00.000Z");
    await saveVisit(couple.second, newUuid(), "2026-10-10", "2026-10-12");
    at("2026-10-11T09:00:00.000Z");
    expect(
      await t.run((ctx) =>
        enqueueNotificationForUser(ctx, {
          recipient_user_id: couple.first.userId,
          kind: "topics_waiting",
          payload: { type: "topics_waiting", couple_id: couple.coupleId },
          dedupe_key: "topics_waiting",
        }),
      ),
    ).toBe(1);
  });

  test("a game turn reminder that comes due during a visit goes out", async () => {
    const { t, couple } = await newCouple();
    await addDevice(t, couple.first.userId);
    await addDevice(t, couple.second.userId);
    await couple.first.as.mutation(api.games.set_game_settings, { p_play_style: "against", p_language: "en" });
    await couple.first.as.mutation(api.boardGames.ensure_board_game, { p_kind: "connect_four" });
    at("2026-10-09T20:00:00.000Z");
    await saveVisit(couple.second, newUuid(), "2026-10-10", "2026-10-13");
    at("2026-10-12T13:00:00.000Z");
    expect(await t.mutation(internal.gameHooks.send_due_game_turn_reminders, {})).toBe(1);
    const sent = await deliverDuePushes(t);
    expect(sent.map((push) => push.payload.type)).toEqual(["game_turn_reminder"]);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("a queued reminder for a couple that ended is dropped, not thrown", async () => {
    const { t, couple } = await newCouple();
    const device = await addDevice(t, couple.second.userId);
    await t.run((ctx) =>
      insertNotificationOutbox(ctx, {
        recipient_user_id: couple.second.userId,
        target_device_id: device.id,
        push_token_hash: device.push_token_hash,
        apns_environment: "sandbox",
        kind: "streak_reminder",
        payload: { type: "streak_reminder", couple_id: couple.coupleId, next_activity_deadline_at: "2026-10-11T00:00:00.000Z" },
        dedupe_key: "ended",
      }),
    );
    const row = (await t.run((ctx) => ctx.db.query("notification_outbox").first()))!;
    await endCouple(t, couple.coupleId, couple.first.userId);
    expect(
      await couple.second.as.query(api.notificationState.get_obsolete_notifications, {
        p_notification_ids: [row.id],
        p_now: new Date().toISOString(),
      }),
    ).toEqual([row.id]);
    expect(await t.run((ctx) => prepareNotification(ctx, row.id))).toBeNull();
  });
});

describe("what together days keep", () => {
  test("rows older than 45 days go, and the couple's cleanup removes the rest", async () => {
    at("2026-08-20T20:00:00.000Z");
    const { t, couple } = await newCouple();
    const visitId = newUuid();
    await saveVisit(couple.first, visitId, "2026-08-21", "2026-08-30");
    at("2026-09-05T12:00:00.000Z");
    await deleteVisit(couple.first, visitId);
    expect(await togetherDates(t)).toHaveLength(10);
    at("2026-10-09T12:00:00.000Z");
    await t.mutation(internal.retention.prune_expired_rows, {});
    expect(await togetherDates(t)).toEqual(["2026-08-25", "2026-08-26", "2026-08-27", "2026-08-28", "2026-08-29", "2026-08-30"]);
    const row = await t.run(async (ctx) => (await ctx.db.query("couples").collect()).find((c) => c.id === couple.coupleId)!);
    await t.run((ctx) => cleanupCoupleContent(ctx, row, new Date().toISOString()));
    expect(await togetherDates(t)).toEqual([]);
  });
});

describe("what together days keep when the relationship ends", () => {
  test.each(["leaving", "account deletion"])("the noted dates go at once on %s", async (how) => {
    const { t, couple } = await sharing();
    at("2026-10-10T12:00:00.000Z");
    await send(couple.second, couple.coupleId, oslo, "2026-10-10T11:00:00.000Z");
    await send(couple.first, couple.coupleId, nearby, "2026-10-10T11:59:00.000Z");
    expect(await togetherDates(t)).toEqual(["2026-10-10"]);

    if (how === "leaving") await couple.first.as.mutation(api.relationship.leave_relationship, op());
    else await couple.first.as.mutation(api.identity.request_account_deletion, {});

    expect(await togetherDates(t)).toEqual([]);
  });
});

describe("one clock: the streak deadline's zones say which day an instant is on and when it ended (R1)", () => {
  test("a visit deleted an hour after Oslo midnight keeps the together day that just ended", async () => {
    const { t, couple } = await movedEast();
    await streakThrough(t, couple, "2026-10-09", 30);
    at("2026-10-09T20:00:00.000Z");
    const visitId = newUuid();
    await saveVisit(couple.first, visitId, "2026-10-10", "2026-10-12");
    expect(await streak(couple.first)).toMatchObject({ next_activity_deadline_at: "2026-10-13T22:00:00.000Z" });
    // 01:00 on 2026-10-11 in Oslo, where both phones are, and still 2026-10-10 in New York.
    at("2026-10-10T23:00:00.000Z");
    await deleteVisit(couple.second, visitId);
    expect(await togetherDates(t)).toEqual(["2026-10-10"]);
    expect(await streak(couple.first)).toMatchObject({
      current_count: 30,
      next_activity_deadline_at: "2026-10-11T22:00:00.000Z",
    });
    expect((await stored(t, couple.coupleId))?.freeze_used_at).toBeUndefined();
  });

  test("a visit saved an hour after the break cannot reach the day that broke it, and only gives time to save it", async () => {
    const { t, couple } = await movedEast();
    await streakThrough(t, couple, "2026-10-09", 30, "2026-10-01T00:00:00.000Z");
    at("2026-10-10T22:30:00.000Z");
    await breakCron(t);
    expect(await stored(t, couple.coupleId)).toMatchObject({
      restorable_count: 30,
      save_deadline: "2026-10-11T22:00:00.000Z",
      restore_deadline: "2026-10-13T22:00:00.000Z",
    });
    at("2026-10-10T23:00:00.000Z");
    const visitId = newUuid();
    await saveVisit(couple.first, visitId, "2026-10-10", "2026-10-23");
    expect((await visitRow(t, visitId))?.together_from).toBe("2026-10-11");
    // The break stays. The free save day moves to the first day apart.
    expect(await streak(couple.first)).toMatchObject({
      current_count: 0,
      restorable_count: 30,
      save_available: true,
      save_deadline: "2026-10-24T22:00:00.000Z",
    });
    at("2026-10-24T12:00:00.000Z");
    await bothAct(t, couple, "2026-10-24");
    expect(await stored(t, couple.coupleId)).toMatchObject({ current_count: 31, saved_on: "2026-10-24" });
  });

  test("location fixes an hour after Oslo midnight mark the Oslo date, and the stored break stays", async () => {
    const { t, couple } = await movedEast();
    await shareLocation(couple);
    await streakThrough(t, couple, "2026-10-09", 30, "2026-10-01T00:00:00.000Z");
    at("2026-10-10T22:30:00.000Z");
    await breakCron(t);
    at("2026-10-10T23:00:00.000Z");
    await send(couple.second, couple.coupleId, oslo, "2026-10-10T20:00:00.000Z");
    await send(couple.first, couple.coupleId, nearby, "2026-10-10T23:00:00.000Z");
    expect(await togetherDates(t)).toEqual(["2026-10-11"]);
    at("2026-10-24T12:00:00.000Z");
    await bothAct(t, couple, "2026-10-24");
    expect(await stored(t, couple.coupleId)).toMatchObject({ current_count: 1, restorable_count: 0 });
  });
});

describe("the save day and the restore days are worked out when read (R3)", () => {
  test("a visit saved on the save day moves it to the first day apart, and the break stays until both act", async () => {
    const { t, couple } = await newCouple();
    await streakThrough(t, couple, "2026-10-09", 30, "2026-10-01T00:00:00.000Z");
    at("2026-10-11T00:30:00.000Z");
    await breakCron(t);
    at("2026-10-11T08:00:00.000Z");
    await saveVisit(couple.first, newUuid(), "2026-10-11", "2026-10-15");
    expect(await streak(couple.first)).toMatchObject({
      current_count: 0,
      save_available: true,
      save_deadline: "2026-10-17T00:00:00.000Z",
      restore_deadline: "2026-10-19T00:00:00.000Z",
      rest_starts_at: null,
      rest_ends_at: null,
    });
    at("2026-10-16T12:00:00.000Z");
    expect(await streak(couple.first)).toMatchObject({ current_count: 0, save_available: true });
    await bothAct(t, couple, "2026-10-16");
    expect(await stored(t, couple.coupleId)).toMatchObject({ current_count: 31, saved_on: "2026-10-16", restorable_count: 0 });
  });

  test("a visit saved after the save day ended moves the restore days past it", async () => {
    const { t, couple } = await newCouple();
    await streakThrough(t, couple, "2026-10-09", 30, "2026-10-01T00:00:00.000Z");
    at("2026-10-11T00:30:00.000Z");
    await breakCron(t);
    at("2026-10-12T08:00:00.000Z");
    await saveVisit(couple.first, newUuid(), "2026-10-11", "2026-10-15");
    expect(await streak(couple.first)).toMatchObject({
      save_available: false,
      restore_available: true,
      restore_deadline: "2026-10-18T00:00:00.000Z",
    });
  });
});

describe("the rest is two instants on the streak's clock (R4)", () => {
  test("Los Angeles and Oslo: on the first visit day in Oslo the streak needs both until Los Angeles midnight, and the rest starts then", async () => {
    at("2026-10-08T20:00:00.000Z");
    const { t, couple } = await newCouple(["America/Los_Angeles", "Europe/Oslo"]);
    await addDevice(t, couple.first.userId, { timeZone: "America/Los_Angeles" });
    await addDevice(t, couple.second.userId, { timeZone: "Europe/Oslo" });
    await bothAct(t, couple, "2026-10-08", "2026-10-08T20:00:00.000Z");
    const state = await stored(t, couple.coupleId);
    await t.run((ctx) => ctx.db.patch(state!._id, { current_count: 20, longest_count: 20 }));
    await saveVisit(couple.second, newUuid(), "2026-10-10", "2026-10-13");
    // 08:05 on 2026-10-10 in Oslo, the visit's first day there. 23:05 on 2026-10-09 in Los Angeles.
    at("2026-10-10T06:05:00.000Z");
    expect(
      await t.mutation(internal.streaks.enqueue_due_streak_reminders, { p_now: "2026-10-10T06:05:00.000Z" }),
    ).toBe(2);
    expect(await streak(couple.second)).toMatchObject({
      current_count: 20,
      next_activity_deadline_at: "2026-10-10T07:00:00.000Z",
      rest_starts_at: "2026-10-10T07:00:00.000Z",
      rest_ends_at: "2026-10-14T07:00:00.000Z",
    });
  });
});

describe("no input a person can reach makes a streak read or write throw (R7)", () => {
  test("a profile zone moves from +14 to -11 an hour after a day of a long visit qualified", async () => {
    at("2026-10-01T10:00:00.000Z");
    const { t, couple } = await newCouple(["Pacific/Kiritimati", "Pacific/Kiritimati"]);
    await saveVisit(couple.first, newUuid(), "2026-10-02", "2026-11-30");
    // 10:30Z on 2026-10-20 is 00:30 on 2026-10-21 in Kiritimati.
    at("2026-10-20T10:30:00.000Z");
    await bothAct(t, couple, "2026-10-21", "2026-10-20T10:30:00.000Z");
    at("2026-10-20T10:40:00.000Z");
    await setTimeZone(t, couple.first.userId, "Pacific/Pago_Pago");
    await t.run((ctx) =>
      refreshStreakAfterProfileTimeZoneChange(ctx, couple.first.userId, "Pacific/Kiritimati", "Pacific/Pago_Pago"),
    );
    expect(await streak(couple.first)).toMatchObject({ current_count: 1 });
  });
});

describe("the first break scan retires rest after every date already in progress", () => {
  test.each([
    ["Pacific/Kiritimati", "2030-01-11T22:00:00.000Z", "2030-01-17T10:00:00.000Z", "2030-01-18T10:00:00.000Z"],
    ["Etc/GMT+12", "2030-01-13T00:00:00.000Z", "2030-01-18T12:00:00.000Z", "2030-01-19T12:00:00.000Z"],
  ])("a visit edited before the scan and deleted afterwards keeps all earned days in %s", async (zone, noon, end, deadline) => {
    at(noon);
    const t = newTest({ enforceLimits: true });
    const couple = await createCouple(t, { timeZones: [zone, zone] });
    await bothAct(t, couple, "2030-01-12", noon);
    const id = newUuid();
    await saveVisit(couple.first, id, "2030-01-13", "2030-01-23");

    // Already January 17 in UTC+14, still January 15 in UTC-12. Neither day can lose its rest.
    at("2030-01-16T10:05:00.000Z");
    await saveVisit(couple.second, id, "2030-01-15", "2030-01-24");
    expect(await togetherDates(t)).toContain("2030-01-14");
    expect(await streak(couple.first)).toMatchObject({ current_count: 1 });
    // A replayed scan time cannot backdate the rule.
    await t.mutation(internal.streaks.detect_streak_breaks, { p_now: "2026-12-16T00:00:00.000Z" });
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    expect(await streak(couple.first)).toMatchObject({ current_count: 1, rest_ends_at: end, next_activity_deadline_at: deadline });
    expect(await stored(t, couple.coupleId)).toMatchObject({ next_activity_deadline_at: deadline });

    at(end);
    await breakCron(t);
    expect(await streak(couple.first)).toMatchObject({ current_count: 1, rest_ends_at: null, next_activity_deadline_at: deadline });
    await deleteVisit(couple.second, id);
    expect(await togetherDates(t)).toEqual(["2030-01-13", "2030-01-14", "2030-01-15", "2030-01-16", "2030-01-17"]);
    expect(await streak(couple.first)).toMatchObject({ current_count: 1, next_activity_deadline_at: deadline });
    at(deadline);
    await breakCron(t);
    expect(await stored(t, couple.coupleId)).toMatchObject({ current_count: 0 });
  });

  async function refreshWithDuplicate() {
    at("2030-01-11T12:00:00.000Z");
    const t = newTest({ enforceLimits: true });
    const first = await createCouple(t, { timeZones: ["UTC", "UTC"] });
    const next = await createCouple(t, { timeZones: ["UTC", "UTC"] });
    await bothAct(t, first, "2030-01-11");
    await bothAct(t, next, "2030-01-11");
    await saveVisit(first.first, newUuid(), "2030-01-12", "2030-01-24");
    await saveVisit(next.first, newUuid(), "2030-01-12", "2030-01-25");
    const firstBefore = await stored(t, first.coupleId);
    expect(firstBefore?.next_activity_deadline_at).toBe("2030-01-26T00:00:00.000Z");
    expect((await stored(t, next.coupleId))?.next_activity_deadline_at).toBe("2030-01-27T00:00:00.000Z");
    // A duplicate makes this couple's unique lookup fail until it is repaired.
    const duplicate = await t.run(async (ctx) => {
      const original = await ctx.db.query("couples").withIndex("by_uuid", (q) => q.eq("id", first.coupleId)).unique();
      const { _id: _, _creationTime: __, ...copy } = original!;
      return await ctx.db.insert("couples", copy);
    });
    at("2030-01-16T10:05:00.000Z");
    await breakCron(t);
    at("2030-01-18T12:00:00.000Z");
    const errors = vi.spyOn(console, "error").mockImplementation(() => {});
    try {
      await t.mutation(internal.streaks.refresh_streak_rest_deadlines, { cursor: null });
      expect(errors).toHaveBeenCalledWith("streak_breaks failed", expect.objectContaining({ item_id: first.coupleId }));
    } finally {
      errors.mockRestore();
    }
    const refreshed = {
      current_count: 1,
      next_activity_deadline_at: "2030-01-19T00:00:00.000Z",
      evening_reminder_at: "2030-01-18T19:00:00.000Z",
    };
    expect(await stored(t, next.coupleId)).toMatchObject(refreshed);
    expect(await stored(t, first.coupleId)).toEqual(firstBefore);
    const retirement = () => t.run((ctx) => ctx.db.query("streak_rest_retirement").unique());
    const row = await retirement();
    expect(row?.retired_on).toBe("2030-01-18");
    expect(row?.pending_refresh).toBeUndefined();
    return { t, first, next, duplicate, refreshed, retirement };
  }

  test("one failing couple cannot delay the other deadlines and gets an independent retry", async () => {
    const { t, first, duplicate, refreshed, retirement } = await refreshWithDuplicate();
    await t.run((ctx) => ctx.db.delete(duplicate));
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    expect(await stored(t, first.coupleId)).toMatchObject(refreshed);
    expect((await retirement())?.failed_refresh_pass).toBe(1);
  });

  async function addInactiveDeadlines(t: TestConvex, deadline: string) {
    await t.run(async (ctx) => {
      for (let i = 0; i < 100; i++) {
        await ctx.db.insert("streak_states", {
          couple_id: newUuid(),
          current_count: 0,
          longest_count: 1,
          restorable_count: 0,
          next_activity_deadline_at: deadline,
          updated_at: "2030-01-11T12:00:00.000Z",
        });
      }
    });
  }

  async function cancelRefreshJobs(t: TestConvex) {
    await t.run(async (ctx) => {
      for (const job of await ctx.db.system.query("_scheduled_functions").collect()) {
        if (job.state.kind === "pending" && job.name.includes("refresh_streak_rest_deadlines")) await ctx.scheduler.cancel(job._id);
      }
    });
  }

  test("a failed retry stays visible until a complete clean pass, even across stale jobs and later pages", async () => {
    const { t, first, next, duplicate, refreshed, retirement } = await refreshWithDuplicate();
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    const failed = await retirement();
    expect(failed?.failed_refresh_pass).toBe(1);
    expect(failed?.pending_refresh).toBeUndefined();
    await t.mutation(internal.streaks.detect_streak_breaks, { p_now: "2026-12-16T00:00:00.000Z" });
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    expect(await retirement()).toEqual(failed);

    // The first page still fails. The following clean pages must carry that failure forward.
    await addInactiveDeadlines(t, "2030-01-28T00:00:00.000Z");
    const retry = (pass: number) => t.mutation(internal.streaks.retry_streak_rest_deadlines, { failed_refresh_pass: pass });
    expect(await retry(1)).toBe(true);
    expect(await retry(1)).toBe(false);
    const running = await retirement();
    await t.mutation(internal.streaks.refresh_streak_rest_deadlines, { cursor: null });
    expect(await retirement()).toEqual(running);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    expect((await retirement())?.failed_refresh_pass).toBe(2);
    expect(await retry(1)).toBe(false);

    // The other couple gets its reminder before the repair. Rerunning must leave it handled.
    await addDevice(t, next.first.userId);
    at("2030-01-18T19:05:00.000Z");
    expect(await t.mutation(internal.streaks.enqueue_evening_streak_reminders, {})).toBe(1);
    const outbox = () => t.run((ctx) => ctx.db.query("notification_outbox").collect());
    const queued = await outbox();
    const other = await stored(t, next.coupleId);
    await t.run((ctx) => ctx.db.delete(duplicate));
    expect(await retry(2)).toBe(true);
    const lastPass = await retirement();
    expect(lastPass?.failed_refresh_pass).toBe(2);
    await t.mutation(internal.streaks.refresh_streak_rest_deadlines, { cursor: null, failed_refresh_pass: 1 });
    expect(await retirement()).toEqual(lastPass);
    await cancelRefreshJobs(t);
    await breakCron(t);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    expect(await stored(t, first.coupleId)).toMatchObject(refreshed);
    expect(await stored(t, next.coupleId)).toEqual(other);
    expect(await outbox()).toEqual(queued);
    const complete = await retirement();
    expect(complete?.retired_on).toBe("2030-01-18");
    expect(complete?.failed_refresh_pass).toBeUndefined();
    expect(complete?.pending_refresh).toBeUndefined();
    expect(await retry(2)).toBe(false);
  });

  test("a later scan resumes interrupted deadline and reminder updates without moving the cutoff", async () => {
    at("2030-01-11T12:00:00.000Z");
    const t = newTest({ enforceLimits: true });
    const couple = await createCouple(t, { timeZones: ["UTC", "UTC"] });
    await bothAct(t, couple, "2030-01-11");
    await saveVisit(couple.first, newUuid(), "2030-01-12", "2030-01-25");
    const original = { next_activity_deadline_at: "2030-01-27T00:00:00.000Z" };
    expect(await stored(t, couple.coupleId)).toMatchObject(original);
    // Enough earlier deadlines to put ours on a later page.
    await addInactiveDeadlines(t, "2030-01-21T00:00:00.000Z");
    at("2030-01-16T10:05:00.000Z");
    await t.mutation(internal.streaks.detect_streak_breaks, {});
    const retirement = () => t.run((ctx) => ctx.db.query("streak_rest_retirement").unique());
    expect((await retirement())?.pending_refresh).toEqual({});
    await t.mutation(internal.streaks.refresh_streak_rest_deadlines, { cursor: null });
    const afterFirst = await retirement();
    expect(afterFirst?.pending_refresh?.cursor).toEqual(expect.any(String));
    // A duplicate job from the first scan can't move the cursor twice.
    await t.mutation(internal.streaks.refresh_streak_rest_deadlines, { cursor: null });
    expect(await retirement()).toEqual(afterFirst);
    await cancelRefreshJobs(t);
    expect(await stored(t, couple.coupleId)).toMatchObject(original);
    at("2030-01-18T12:00:00.000Z");
    await breakCron(t);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    expect(await stored(t, couple.coupleId)).toMatchObject({
      current_count: 1,
      next_activity_deadline_at: "2030-01-19T00:00:00.000Z",
      evening_reminder_at: "2030-01-18T19:00:00.000Z",
    });
    const complete = await retirement();
    expect(complete?.retired_on).toBe("2030-01-18");
    expect(complete?.failed_refresh_pass).toBeUndefined();
    expect(complete?.pending_refresh).toBeUndefined();
    await t.mutation(internal.streaks.refresh_streak_rest_deadlines, { cursor: null });
    expect(await retirement()).toEqual(complete);
  });

  test("an open save keeps the rest it earned before a late rollout", async () => {
    at("2027-01-11T12:00:00.000Z");
    const t = newTest();
    const couple = await createCouple(t, { timeZones: ["UTC", "UTC"] });
    await streakThrough(t, couple, "2027-01-11", 30, "2027-01-05T00:00:00.000Z");
    at("2027-01-13T00:05:00.000Z");
    const id = newUuid();
    await saveVisit(couple.first, id, "2027-01-13", "2027-01-24");
    expect(await stored(t, couple.coupleId)).toMatchObject({ restorable_count: 30 });
    at("2027-01-16T09:55:00.000Z");
    await t.mutation(internal.streaks.detect_streak_breaks, {});
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    expect(await streak(couple.first)).toMatchObject({
      save_available: true,
      save_deadline: "2027-01-18T00:00:00.000Z",
      restore_deadline: "2027-01-20T00:00:00.000Z",
    });
    at("2027-01-17T12:00:00.000Z");
    await deleteVisit(couple.first, id);
    await bothAct(t, couple, "2027-01-17");
    expect(await stored(t, couple.coupleId)).toMatchObject({ current_count: 31, saved_on: "2027-01-17", restorable_count: 0 });
  });
});

describe("together days after rest retires", () => {
  const day = (offset: number) => addDaysToDate(retiredOn, offset);
  const midnightAfter = (date: string) => `${addDaysToDate(date, 1)}T00:00:00.000Z`;
  /** The streak's last qualified day. Today is the day after it. */
  const last = day(10);
  const today = day(11);

  /** A 30-day streak through `last` with the free freeze spent, so a missed day breaks it, and both phones. */
  async function streakCouple(timeZones: [string, string] = ["UTC", "UTC"]) {
    at(`${last}T12:00:00.000Z`);
    const s = await newCouple(timeZones);
    await addDevice(s.t, s.couple.first.userId, { timeZone: timeZones[0] });
    await addDevice(s.t, s.couple.second.userId, { timeZone: timeZones[1] });
    await shareLocation(s.couple);
    await streakThrough(s.t, s.couple, last, 30, `${day(5)}T00:00:00.000Z`);
    return s;
  }

  /** Each sets up what the couple did around today, and leaves the clock at 09:00 today. */
  const inputs: Record<string, (s: { t: TestConvex; couple: TestCouple }) => Promise<void>> = {
    "nothing": async () => {
      at(`${today}T09:00:00.000Z`);
    },
    "phones nearby": async ({ t, couple }) => {
      at(`${today}T09:00:00.000Z`);
      await send(couple.second, couple.coupleId, oslo, `${today}T08:58:00.000Z`);
      await send(couple.first, couple.coupleId, nearby, `${today}T08:59:00.000Z`);
      expect(await togetherDates(t)).toEqual([today]);
    },
    "phones far apart": async ({ couple }) => {
      at(`${today}T09:00:00.000Z`);
      await send(couple.second, couple.coupleId, oslo, `${today}T08:58:00.000Z`);
      await send(couple.first, couple.coupleId, away, `${today}T08:59:00.000Z`);
    },
    "a visit planned for today and the next days": async ({ couple }) => {
      at(`${last}T20:00:00.000Z`);
      await saveVisit(couple.first, newUuid(), today, day(16));
      at(`${today}T09:00:00.000Z`);
    },
    "a visit moved onto today": async ({ couple }) => {
      at(`${last}T20:00:00.000Z`);
      const visitId = newUuid();
      await saveVisit(couple.first, visitId, day(20), day(23));
      at(`${today}T09:00:00.000Z`);
      await saveVisit(couple.second, visitId, last, day(16));
    },
    "a visit deleted while it runs": async ({ t, couple }) => {
      at(`${day(8)}T20:00:00.000Z`);
      const visitId = newUuid();
      await saveVisit(couple.first, visitId, day(9), day(16));
      at(`${today}T09:00:00.000Z`);
      await deleteVisit(couple.second, visitId);
      expect(await togetherDates(t)).toEqual([]);
    },
    "location sharing off": async ({ couple }) => {
      at(`${today}T09:00:00.000Z`);
      await send(couple.second, couple.coupleId, oslo, `${today}T08:58:00.000Z`);
      await couple.second.as.mutation(api.location.update_location_sharing_preference, {
        p_couple_id: couple.coupleId,
        p_is_enabled: false,
        p_consent_version: "test-v1",
        p_source: "settings_toggle",
        ...op(),
      });
      await send(couple.first, couple.coupleId, nearby, `${today}T08:59:00.000Z`);
    },
  };
  const cases = Object.entries(inputs);

  test.each(cases)("with %s, today needs both partners, and the evening reminder goes out", async (_, input) => {
    const s = await streakCouple();
    await input(s);
    expect(await streak(s.couple.first)).toMatchObject({
      current_count: 30,
      next_activity_deadline_at: midnightAfter(today),
      rest_starts_at: null,
      rest_ends_at: null,
    });
    at(`${today}T19:05:00.000Z`);
    expect(await s.t.mutation(internal.streaks.enqueue_evening_streak_reminders, { p_now: `${today}T19:05:00.000Z` })).toBe(2);
  });

  test.each(cases)("with %s, a check-in today keeps the streak going to tomorrow", async (_, input) => {
    const s = await streakCouple();
    await input(s);
    await bothAct(s.t, s.couple, today);
    expect(await streak(s.couple.first)).toMatchObject({
      current_count: 31,
      last_qualified_date: today,
      next_activity_deadline_at: midnightAfter(day(12)),
    });
    at(`${day(12)}T09:00:00.000Z`);
    expect(await streak(s.couple.first)).toMatchObject({ current_count: 31, next_activity_deadline_at: midnightAfter(day(12)) });
  });

  test.each(cases)("with %s, a missed day breaks the streak, and tomorrow saves it", async (_, input) => {
    const s = await streakCouple();
    await input(s);
    at(`${day(12)}T00:30:00.000Z`);
    await breakCron(s.t);
    expect(await stored(s.t, s.couple.coupleId)).toMatchObject({
      restorable_count: 30,
      save_deadline: midnightAfter(day(12)),
      restore_deadline: midnightAfter(day(14)),
    });
    expect(await streak(s.couple.first)).toMatchObject({ current_count: 0, save_available: true, save_deadline: midnightAfter(day(12)) });
    at(`${day(12)}T12:00:00.000Z`);
    await bothAct(s.t, s.couple, day(12));
    expect(await stored(s.t, s.couple.coupleId)).toMatchObject({ current_count: 31, saved_on: day(12), restorable_count: 0 });
  });

  test.each(cases)("with %s, a broken streak can be bought back on the days after the save day", async (_, input) => {
    const s = await streakCouple();
    await input(s);
    at(`${day(13)}T09:00:00.000Z`);
    expect(await streak(s.couple.first)).toMatchObject({ restore_available: true, restore_deadline: midnightAfter(day(14)) });
    const restored = await s.t.run((ctx) =>
      applyStreakRestore(ctx, {
        couple_id: s.couple.coupleId,
        purchaser_user_id: s.couple.first.userId,
        product_id: "streak_restore",
        environment: "xcode",
        transaction_id: `restore-${newUuid()}`,
      }),
    );
    expect(restored).toMatchObject({ ok: true, restoredCount: 30 });
    expect(await streak(s.couple.first)).toMatchObject({
      current_count: 30,
      next_activity_deadline_at: midnightAfter(day(13)),
      rest_starts_at: null,
      rest_ends_at: null,
    });
  });

  test("Los Angeles and Oslo: a visit and nearby phones leave every read the same as for a couple apart", async () => {
    const zones: [string, string] = ["America/Los_Angeles", "Europe/Oslo"];
    const apart = await streakCouple(zones);
    const together = await streakCouple(zones);
    const readsMatch = async (instants: string[]) => {
      for (const instant of instants) {
        at(instant);
        await breakCron(apart.t);
        await breakCron(together.t);
        expect(await streak(together.couple.second)).toEqual(await streak(apart.couple.second));
      }
    };
    at(`${last}T20:00:00.000Z`);
    await saveVisit(together.couple.first, newUuid(), today, day(16));
    // 08:05 on the visit's first day in Oslo, and still the day before in Los Angeles.
    await readsMatch([`${today}T06:05:00.000Z`, `${today}T07:30:00.000Z`]);
    at(`${today}T09:00:00.000Z`);
    await send(together.couple.second, together.couple.coupleId, oslo, `${today}T08:58:00.000Z`);
    await send(together.couple.first, together.couple.coupleId, nearby, `${today}T08:59:00.000Z`);
    expect(await togetherDates(together.t)).toEqual([today]);
    await readsMatch([`${today}T09:30:00.000Z`, `${today}T22:30:00.000Z`, `${day(12)}T07:30:00.000Z`, `${day(12)}T09:00:00.000Z`]);
    expect(await streak(together.couple.second)).toMatchObject({ current_count: 0, restorable_count: 30 });
  });

  test("day 15 of a long visit needs both partners, and so does day 14", async () => {
    at(`${day(0)}T20:00:00.000Z`);
    const { t, couple } = await newCouple();
    await saveVisit(couple.first, newUuid(), day(1), day(20));
    at(`${day(13)}T12:00:00.000Z`);
    await streakThrough(t, couple, day(13), 30);
    expect(await streak(couple.first)).toMatchObject({ next_activity_deadline_at: midnightAfter(day(14)) });
    at(`${day(14)}T12:00:00.000Z`);
    await bothAct(t, couple, day(14));
    expect(await streak(couple.first)).toMatchObject({ current_count: 31, next_activity_deadline_at: midnightAfter(day(15)) });
  });

  test("no together day after retirement is kept for a visit that changes", async () => {
    at(`${day(-3)}T20:00:00.000Z`);
    const { t, couple } = await newCouple();
    const visitId = newUuid();
    await saveVisit(couple.first, visitId, day(-2), day(6));
    at(`${day(4)}T12:00:00.000Z`);
    await deleteVisit(couple.first, visitId);
    expect(await togetherDates(t)).toEqual([day(-2), day(-1)]);
  });
});

describe("retiring rest breaks no streak after the fact", () => {
  const day = (offset: number) => addDaysToDate(retiredOn, offset);
  const midnightAfter = (date: string) => `${addDaysToDate(date, 1)}T00:00:00.000Z`;

  test("a profile already on the cutoff date still gets the rest earned on the phones' earlier date", async () => {
    // December 16 in UTC+14, December 14 in UTC-12. December 15 still rests the streak.
    const now = "2026-12-15T10:30:00.000Z";
    at(now);
    const { t, couple } = await newCouple(["Pacific/Kiritimati", "Pacific/Kiritimati"]);
    for (const user of [couple.first, couple.second]) await addDevice(t, user.userId, { timeZone: "Etc/GMT+12" });
    await bothAct(t, couple, day(0), now);
    await saveVisit(couple.first, newUuid(), day(-1), day(3));
    expect(await streak(couple.first)).toMatchObject({
      last_qualified_date: day(0),
      rest_ends_at: "2026-12-16T12:00:00.000Z",
      next_activity_deadline_at: "2026-12-17T12:00:00.000Z",
    });
  });

  /** A 30-day streak through day -3, and a visit from day -2 to day 5 planned that evening. */
  async function visitAcross() {
    at(`${day(-3)}T12:00:00.000Z`);
    const s = await newCouple();
    await addDevice(s.t, s.couple.first.userId);
    await addDevice(s.t, s.couple.second.userId);
    await streakThrough(s.t, s.couple, day(-3), 30, `${day(-10)}T00:00:00.000Z`);
    at(`${day(-3)}T20:00:00.000Z`);
    await saveVisit(s.couple.first, newUuid(), day(-2), day(5));
    return s;
  }

  test("the visit's days before it rest the streak, and the first day from it on needs both", async () => {
    const { t, couple } = await visitAcross();
    at(`${day(-1)}T19:05:00.000Z`);
    expect(await streak(couple.first)).toMatchObject({
      current_count: 30,
      next_activity_deadline_at: midnightAfter(day(0)),
      rest_starts_at: `${day(-2)}T00:00:00.000Z`,
      rest_ends_at: `${day(0)}T00:00:00.000Z`,
    });
    expect(await t.mutation(internal.streaks.enqueue_evening_streak_reminders, { p_now: `${day(-1)}T19:05:00.000Z` })).toBe(0);
    at(`${day(0)}T19:05:00.000Z`);
    expect(await streak(couple.first)).toMatchObject({ current_count: 30, rest_starts_at: null, rest_ends_at: null });
    expect(await t.mutation(internal.streaks.enqueue_evening_streak_reminders, { p_now: `${day(0)}T19:05:00.000Z` })).toBe(2);
    await bothAct(t, couple, day(0));
    expect(await streak(couple.first)).toMatchObject({ current_count: 31, next_activity_deadline_at: midnightAfter(day(1)) });
  });

  test("a missed first day from it on breaks the streak on that day, and the next day saves it", async () => {
    const { t, couple } = await visitAcross();
    at(`${day(1)}T00:30:00.000Z`);
    await breakCron(t);
    expect(await stored(t, couple.coupleId)).toMatchObject({
      restorable_count: 30,
      save_deadline: midnightAfter(day(1)),
      restore_deadline: midnightAfter(day(3)),
    });
    at(`${day(1)}T12:00:00.000Z`);
    await bothAct(t, couple, day(1));
    expect(await stored(t, couple.coupleId)).toMatchObject({ current_count: 31, saved_on: day(1) });
  });
});
