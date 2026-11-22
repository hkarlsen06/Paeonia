import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api } from "./_generated/api";
import { newUuid } from "./lib/ids";
import { endRelationshipForPair } from "./lib/relationshipEnd";
import { failure } from "./media.testing";
import { createCouple, createSignedInUser, newTest, type TestConvex, type TestUser } from "./test.setup";

const NOW = "2026-11-21T12:00:00.000Z";

beforeEach(() => {
  vi.useFakeTimers({ toFake: ["Date"] });
  vi.setSystemTime(new Date(NOW));
});
afterEach(() => {
  vi.useRealTimers();
});

const battery = (
  user: TestUser,
  level = 80,
  reportedAt = "2026-11-21T11:59:00.000Z",
  charging = false,
  device: "phone" | "pad" = "phone",
) =>
  user.as.mutation(api.memberStatus.report_battery, {
    p_level: level,
    p_charging: charging,
    p_reported_at: reportedAt,
    p_device: device,
  });
const weather = (user: TestUser, temperature = 12.34, reportedAt = "2026-11-21T11:55:00.000Z") =>
  user.as.mutation(api.memberStatus.report_weather, {
    p_temperature_c: temperature,
    p_condition: "mostlyCloudy",
    p_symbol: "cloud.sun.fill",
    p_is_daylight: true,
    p_reported_at: reportedAt,
  });
const setShares = (user: TestUser, shares: boolean) =>
  user.as.mutation(api.memberStatus.set_shares_battery, { p_shares: shares });
const setBusy = (user: TestUser, busy: boolean, until: string | null = null, setAt = NOW, source: "manual" | "focus" = "manual") =>
  user.as.mutation(api.memberStatus.set_talk_status, { p_busy: busy, p_until: until, p_source: source, p_set_at: setAt });
const statusOf = (user: TestUser) => user.as.query(api.memberStatus.get_partner_status, {});
const lockScreenOf = (user: TestUser) => user.as.query(api.widget.get_lock_screen_state, { p_now: NOW });

let sequence = 0;
async function setSharing(user: TestUser, coupleId: string, enabled: boolean, pausedUntil?: string) {
  sequence += 1;
  await user.as.mutation(api.location.update_location_sharing_preference, {
    p_couple_id: coupleId,
    p_is_enabled: enabled,
    p_consent_version: "test-v1",
    p_source: "settings_toggle",
    p_paused_until: pausedUntil ?? null,
    p_client_operation_id: newUuid(),
    p_client_id: newUuid(),
    p_client_sequence: sequence,
    p_local_created_at: NOW,
  });
}

async function sharingCouple(t: TestConvex) {
  const couple = await createCouple(t);
  await setSharing(couple.first, couple.coupleId, true);
  await setSharing(couple.second, couple.coupleId, true);
  return couple;
}

const storedRows = (t: TestConvex) => t.run((ctx) => ctx.db.query("member_status").collect());

describe("access", () => {
  test("someone outside a couple, or without access, is refused by every function", async () => {
    const t = newTest();
    const stranger = await createSignedInUser(t);
    const unpaid = await createCouple(t, { entitled: false });
    for (const user of [stranger, unpaid.first]) {
      expect((await failure(battery(user))).code).toBe("42501");
      expect((await failure(weather(user))).code).toBe("42501");
      expect((await failure(setShares(user, false))).code).toBe("42501");
      expect((await failure(statusOf(user))).code).toBe("42501");
      expect((await failure(setBusy(user, true, "2026-11-21T13:00:00.000Z"))).code).toBe("42501");
    }
    expect(await storedRows(t)).toEqual([]);
  });

  test("a partner in another couple never sees this couple's status", async () => {
    const t = newTest();
    const couple = await sharingCouple(t);
    const other = await createCouple(t);
    await battery(couple.first);
    expect(await statusOf(other.second)).toEqual({ shares_battery: true, talk_status: { busy: false, busy_until: null, source: null }, partner: { battery: null, weather: null, time_zone_id: null, talk_status: { busy: false, busy_until: null, source: null } } });
  });
});

describe("battery", () => {
  test("the partner sees the newest report, and an older one changes nothing", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    expect(await statusOf(couple.second)).toEqual({ shares_battery: true, talk_status: { busy: false, busy_until: null, source: null }, partner: { battery: null, weather: null, time_zone_id: null, talk_status: { busy: false, busy_until: null, source: null } } });

    expect(await battery(couple.first, 80)).toEqual({ stored: true });
    expect(await battery(couple.first, 90, "2026-11-21T11:00:00.000Z")).toEqual({ stored: false });
    expect((await statusOf(couple.second)).partner?.battery).toEqual({
      level: 80,
      charging: false,
      reported_at: "2026-11-21T11:59:00.000Z",
    });
    // The caller never sees their own battery as the partner's.
    expect((await statusOf(couple.first)).partner?.battery).toBeNull();
  });

  test("an iPad's reading waits while the phone's is from the last 12 hours", async () => {
    const t = newTest();
    const couple = await createCouple(t);

    // Someone with only an iPad shares its battery.
    expect(await battery(couple.first, 40, "2026-11-20T20:00:00.000Z", false, "pad")).toEqual({ stored: true });
    // The phone wins over the iPad at once.
    expect(await battery(couple.first, 70, "2026-11-20T21:00:00.000Z", false, "phone")).toEqual({ stored: true });
    expect(await battery(couple.first, 35, "2026-11-21T08:00:00.000Z", false, "pad")).toEqual({ stored: false });
    expect((await statusOf(couple.second)).partner?.battery?.level).toBe(70);
    // Twelve hours after the phone's last reading, the iPad's counts again.
    expect(await battery(couple.first, 30, "2026-11-21T09:00:00.000Z", false, "pad")).toEqual({ stored: true });
    expect((await statusOf(couple.second)).partner?.battery).toEqual({
      level: 30,
      charging: false,
      reported_at: "2026-11-21T09:00:00.000Z",
    });
  });

  test("refuses a level outside 0 to 100, a fraction, and a time far ahead", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    for (const level of [-1, 101, 50.5]) {
      expect((await failure(battery(couple.first, level))).code).toBe("23514");
    }
    expect((await failure(battery(couple.first, 50, "2026-11-21T12:10:00.000Z"))).code).toBe("23514");
    expect(await storedRows(t)).toEqual([]);
  });

  test("is hidden while the partner keeps it to themselves, and turning it off deletes it", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    await battery(couple.first, 40);

    expect(await setShares(couple.first, false)).toEqual({ shares_battery: false });
    expect(await storedRows(t)).toEqual([]);
    expect(await statusOf(couple.first)).toMatchObject({ shares_battery: false });
    expect((await statusOf(couple.second)).partner?.battery).toBeNull();
    // A phone that has not heard of the change yet stores nothing.
    expect(await battery(couple.first, 41, "2026-11-21T11:59:30.000Z")).toEqual({ stored: false });
    expect(await storedRows(t)).toEqual([]);

    await setShares(couple.first, true);
    await battery(couple.first, 42, "2026-11-21T11:59:40.000Z");
    expect((await statusOf(couple.second)).partner?.battery?.level).toBe(42);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });
});

describe("free or busy", () => {
  test("the partner sees busy until it ends, and the time it ends clears it", async () => {
    // The end is a scheduled job, which waits on every faked timer.
    vi.useFakeTimers();
    vi.setSystemTime(new Date(NOW));
    const t = newTest();
    const couple = await createCouple(t);
    expect(await setBusy(couple.first, true, "2026-11-21T13:00:00.000Z")).toEqual({
      busy: true,
      busy_until: "2026-11-21T13:00:00.000Z",
      source: "manual",
    });
    expect((await statusOf(couple.second)).partner?.talk_status).toMatchObject({ busy: true, busy_until: "2026-11-21T13:00:00.000Z" });
    expect((await statusOf(couple.first)).talk_status.busy).toBe(true);
    vi.setSystemTime(new Date("2026-11-21T13:00:00.000Z"));
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    expect((await statusOf(couple.second)).partner?.talk_status.busy).toBe(false);
    // A change made before the busy time that ended arrives late.
    expect(await setBusy(couple.first, true, null, "2026-11-21T11:30:00.000Z", "focus")).toMatchObject({ busy: false });
  });

  test("a change made earlier on the phone than the stored one changes nothing", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    await setBusy(couple.first, true, null, "2026-11-21T11:58:00.000Z", "focus");
    // The Focus ended at 11:50 but the phone sent it only now.
    expect(await setBusy(couple.first, false, null, "2026-11-21T11:50:00.000Z", "focus")).toMatchObject({ busy: true });
    expect(await setBusy(couple.first, false, null, "2026-11-21T11:59:00.000Z", "focus")).toMatchObject({ busy: false });
    expect((await statusOf(couple.second)).partner?.talk_status.busy).toBe(false);
    // The Focus started at 11:58 and ended at 11:59, and the end arrived first.
    const other = await createCouple(t);
    expect(await setBusy(other.first, false, null, "2026-11-21T11:59:00.000Z", "focus")).toMatchObject({ busy: false });
    expect(await setBusy(other.first, true, null, "2026-11-21T11:58:00.000Z", "focus")).toMatchObject({ busy: false });
    expect((await statusOf(other.second)).partner?.talk_status.busy).toBe(false);
    expect((await failure(setBusy(couple.first, true, "2026-11-21T11:00:00.000Z"))).code).toBe("23514");
    expect((await failure(setBusy(couple.first, true, "2026-11-24T11:00:00.000Z"))).code).toBe("23514");
  });
});

describe("time zone", () => {
  test("gives the partner's zone only while they share their location, as the call screen does", async () => {
    const t = newTest();
    const couple = await createCouple(t, { timeZones: ["Europe/Oslo", "America/New_York"] });
    const zone = async () => (await statusOf(couple.first)).partner?.time_zone_id;
    expect(await zone()).toBeNull();
    await setSharing(couple.second, couple.coupleId, true);
    expect(await zone()).toBe("America/New_York");
    await setSharing(couple.second, couple.coupleId, true, "2026-11-21T13:00:00.000Z");
    expect(await zone()).toBeNull();
    await setSharing(couple.second, couple.coupleId, false);
    expect(await zone()).toBeNull();
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });
});

describe("weather", () => {
  test("is refused while location sharing is off, and shows only while both share", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    expect(await weather(couple.first)).toEqual({ stored: false });

    await setSharing(couple.first, couple.coupleId, true);
    expect(await weather(couple.first)).toEqual({ stored: true });
    // The partner does not share, so they see no weather.
    expect((await statusOf(couple.second)).partner?.weather).toBeNull();

    await setSharing(couple.second, couple.coupleId, true);
    expect((await statusOf(couple.second)).partner?.weather).toEqual({
      temperature_c: 12.3,
      condition: "mostlyCloudy",
      symbol: "cloud.sun.fill",
      is_daylight: true,
      reported_at: "2026-11-21T11:55:00.000Z",
    });
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("refuses a temperature out of range and a condition or symbol that is not a name", async () => {
    const t = newTest();
    const couple = await sharingCouple(t);
    expect((await failure(weather(couple.first, 61))).code).toBe("23514");
    for (const [condition, symbol] of [
      ["mostly cloudy", "cloud.fill"],
      ["clear", "Cloud.Fill"],
      ["clear", "cloud/fill"],
    ]) {
      const report = couple.first.as.mutation(api.memberStatus.report_weather, {
        p_temperature_c: 10,
        p_condition: condition,
        p_symbol: symbol,
        p_is_daylight: false,
        p_reported_at: NOW,
      });
      expect((await failure(report)).code).toBe("23514");
    }
    expect(await storedRows(t)).toEqual([]);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("a pause deletes it and refuses new reports, and turning sharing off deletes it too", async () => {
    const t = newTest();
    const couple = await sharingCouple(t);
    await weather(couple.first);
    await battery(couple.first);

    await setSharing(couple.first, couple.coupleId, true, "2026-11-21T18:00:00.000Z");
    expect((await statusOf(couple.second)).partner).toMatchObject({ weather: null, battery: { level: 80 } });
    expect(await weather(couple.first, 13, "2026-11-21T11:58:00.000Z")).toEqual({ stored: false });
    expect((await storedRows(t))[0].weather).toBeUndefined();

    await setSharing(couple.first, couple.coupleId, true);
    expect(await weather(couple.first, 13, "2026-11-21T11:58:00.000Z")).toEqual({ stored: true });
    await setSharing(couple.first, couple.coupleId, false);
    expect((await storedRows(t))[0].weather).toBeUndefined();
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("a viewer on pause sees no weather of the partner", async () => {
    const t = newTest();
    const couple = await sharingCouple(t);
    await weather(couple.first);
    await setSharing(couple.second, couple.coupleId, true, "2026-11-21T18:00:00.000Z");
    expect((await statusOf(couple.second)).partner?.weather).toBeNull();
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });
});

describe("lock screen and cleanup", () => {
  test("the Lock Screen state carries the partner's battery and weather", async () => {
    const t = newTest();
    const couple = await sharingCouple(t);
    await battery(couple.first, 55, "2026-11-21T11:59:00.000Z", true);
    await weather(couple.first, -3.06);
    const state = await lockScreenOf(couple.second);
    expect(state?.battery).toEqual({ level: 55, charging: true, reported_at: "2026-11-21T11:59:00.000Z" });
    expect(state?.weather).toMatchObject({ temperature_c: -3.1, symbol: "cloud.sun.fill" });
    expect((await lockScreenOf(couple.first))?.battery).toBeNull();
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("a report the partner would see queues one refresh of their widgets on the status lane", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    await t.run((ctx) =>
      ctx.db.insert("widget_push_devices", {
        id: newUuid(),
        user_id: couple.second.userId,
        widget_kind: "PaeoniaWidget",
        widget_push_token: "ab".repeat(32),
        widget_push_token_hash: "cd".repeat(32),
        apns_environment: "sandbox",
        created_at: NOW,
        updated_at: NOW,
        last_seen_at: NOW,
        revision: 1,
      }),
    );
    await battery(couple.first, 80, "2026-11-21T11:50:00.000Z");
    await battery(couple.first, 72, "2026-11-21T11:51:00.000Z");
    const pushes = await t.run((ctx) => ctx.db.query("widget_push_outbox").collect());
    expect(pushes.map((push) => push.dedupe_key)).toEqual([`lockscreen:${couple.second.userId}:status`]);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("the rows end with the relationship", async () => {
    const t = newTest();
    const couple = await sharingCouple(t);
    await battery(couple.first);
    await battery(couple.second);
    await weather(couple.second);
    expect(await storedRows(t)).toHaveLength(2);
    await t.run((ctx) => endRelationshipForPair(ctx, couple.pairId, couple.first.userId, "user_left"));
    expect(await storedRows(t)).toEqual([]);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });
});
