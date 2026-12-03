import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api, internal } from "./_generated/api";
import { newUuid } from "./lib/ids";
import { endRelationshipForPair } from "./lib/relationshipEnd";
import { parseCurrentWeather } from "./lib/weatherKit";
import { failure } from "./media.testing";
import {
  addDevice,
  createCouple,
  createSignedInUser,
  newTest,
  type TestConvex,
  type TestCouple,
  type TestUser,
} from "./test.setup";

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
/** Weather a lookup found for `user`, as `look_up_weather` stores it. */
const weather = (
  t: TestConvex,
  couple: TestCouple,
  user: TestUser,
  temperature = 12.3,
  reportedAt = "2026-11-21T11:55:00.000Z",
) =>
  t.mutation(internal.memberStatusWeather.store_weather, {
    couple_id: couple.coupleId,
    user_id: user.userId,
    weather: { temperature_c: temperature, condition: "mostlyCloudy", symbol: "cloud", is_daylight: true, reported_at: reportedAt },
  });
const refresh = (user: TestUser) => user.as.mutation(api.memberStatus.refresh_partner_status, {});

/** Stores `user`'s last shared position without the lookup a phone's update would ask for. */
async function position(t: TestConvex, couple: TestCouple, user: TestUser, capturedAt = NOW) {
  await t.run(async (ctx) => {
    await ctx.db.insert("latest_partner_locations", {
      couple_id: couple.coupleId,
      user_id: user.userId,
      latitude: 59.9139,
      longitude: 10.7522,
      captured_at: capturedAt,
      received_at: capturedAt,
      updated_at: capturedAt,
      source: "foreground_open",
      client_operation_id: newUuid(),
      client_id: newUuid(),
      client_sequence: 1,
    });
  });
}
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
  await position(t, couple, couple.first);
  await position(t, couple, couple.second);
  return couple;
}

const scheduledLookups = (t: TestConvex) =>
  t.run(async (ctx) =>
    (await ctx.db.system.query("_scheduled_functions").collect()).filter((job) => job.name.includes("look_up_weather")),
  );

const storedRows = (t: TestConvex) => t.run((ctx) => ctx.db.query("member_status").collect());

describe("access", () => {
  test("someone outside a couple, or without access, is refused by every function", async () => {
    const t = newTest();
    const stranger = await createSignedInUser(t);
    const unpaid = await createCouple(t, { entitled: false });
    for (const user of [stranger, unpaid.first]) {
      expect((await failure(battery(user))).code).toBe("42501");
      expect((await failure(refresh(user))).code).toBe("42501");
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
    expect(await statusOf(other.second)).toEqual({ shares_battery: true, talk_status: { busy: false, busy_until: null, source: null }, partner: { battery: null, weather: null, time_zone_id: null, talk_status: { busy: false, busy_until: null, source: null }, in_app: false, last_in_app_at: null } });
  });
});

describe("battery", () => {
  test("the partner sees the newest report, and an older one changes nothing", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    expect(await statusOf(couple.second)).toEqual({ shares_battery: true, talk_status: { busy: false, busy_until: null, source: null }, partner: { battery: null, weather: null, time_zone_id: null, talk_status: { busy: false, busy_until: null, source: null }, in_app: false, last_in_app_at: null } });

    expect(await battery(couple.first, 80)).toEqual({ stored: true, shares_battery: true });
    expect(await battery(couple.first, 90, "2026-11-21T11:00:00.000Z")).toEqual({ stored: false, shares_battery: true });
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
    expect(await battery(couple.first, 40, "2026-11-20T20:00:00.000Z", false, "pad")).toEqual({ stored: true, shares_battery: true });
    // The phone wins over the iPad at once.
    expect(await battery(couple.first, 70, "2026-11-20T21:00:00.000Z", false, "phone")).toEqual({ stored: true, shares_battery: true });
    expect(await battery(couple.first, 35, "2026-11-21T08:00:00.000Z", false, "pad")).toEqual({ stored: false, shares_battery: true });
    expect((await statusOf(couple.second)).partner?.battery?.level).toBe(70);
    // Twelve hours after the phone's last reading, the iPad's counts again.
    expect(await battery(couple.first, 30, "2026-11-21T09:00:00.000Z", false, "pad")).toEqual({ stored: true, shares_battery: true });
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
    expect(await battery(couple.first, 41, "2026-11-21T11:59:30.000Z")).toEqual({ stored: false, shares_battery: false });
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

  test("a busy set by hand stays through a Focus that starts and ends", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    await setBusy(couple.first, true, null, "2026-11-21T11:00:00.000Z");
    expect(await setBusy(couple.first, true, null, "2026-11-21T11:30:00.000Z", "focus")).toMatchObject({ busy: true, source: "manual" });
    expect(await setBusy(couple.first, false, null, "2026-11-21T11:59:00.000Z", "focus")).toMatchObject({ busy: true, source: "manual" });
    expect((await statusOf(couple.second)).partner?.talk_status.busy).toBe(true);
    // Free by hand ends it, and a Focus decides again.
    expect(await setBusy(couple.first, false, null, "2026-11-21T11:59:30.000Z")).toMatchObject({ busy: false });
    expect(await setBusy(couple.first, true, null, "2026-11-21T11:59:40.000Z", "focus")).toMatchObject({ busy: true, source: "focus" });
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
  test("is stored only while both share, and shows to the partner", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    await setSharing(couple.first, couple.coupleId, true);
    await position(t, couple, couple.first);
    // The partner does not share, so nobody may see it.
    expect(await weather(t, couple, couple.first)).toBe(false);

    await setSharing(couple.second, couple.coupleId, true);
    expect(await weather(t, couple, couple.first)).toBe(true);
    expect((await statusOf(couple.second)).partner?.weather).toEqual({
      temperature_c: 12.3,
      condition: "mostlyCloudy",
      symbol: "cloud",
      is_daylight: true,
      reported_at: "2026-11-21T11:55:00.000Z",
    });
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("is not stored for a position too old to say where the person is", async () => {
    const t = newTest();
    const couple = await sharingCouple(t);
    vi.setSystemTime(new Date("2026-11-21T15:00:00.000Z"));
    expect(await weather(t, couple, couple.first, 9, "2026-11-21T14:59:00.000Z")).toBe(false);

    // A phone that sends moves while Paeonia is closed would have sent a new position.
    await t.run(async (ctx) => {
      const preference = await ctx.db
        .query("location_sharing_preferences")
        .withIndex("by_couple_id_user_id", (q) => q.eq("couple_id", couple.coupleId).eq("user_id", couple.first.userId))
        .unique();
      await ctx.db.patch(preference!._id, { updates_while_closed: true });
    });
    expect(await weather(t, couple, couple.first, 9, "2026-11-21T14:59:00.000Z")).toBe(true);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("a pause deletes it and refuses new weather, and turning sharing off deletes it too", async () => {
    const t = newTest();
    const couple = await sharingCouple(t);
    await weather(t, couple, couple.first);
    await battery(couple.first);

    await setSharing(couple.first, couple.coupleId, true, "2026-11-21T18:00:00.000Z");
    expect((await statusOf(couple.second)).partner).toMatchObject({ weather: null, battery: { level: 80 } });
    // A lookup that was running when the pause began stores nothing.
    expect(await weather(t, couple, couple.first, 13, "2026-11-21T11:58:00.000Z")).toBe(false);
    expect((await storedRows(t))[0].weather).toBeUndefined();

    await setSharing(couple.first, couple.coupleId, true);
    expect(await weather(t, couple, couple.first, 13, "2026-11-21T11:58:00.000Z")).toBe(true);
    await setSharing(couple.first, couple.coupleId, false);
    expect((await storedRows(t))[0].weather).toBeUndefined();
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("a viewer on pause sees no weather of the partner", async () => {
    const t = newTest();
    const couple = await sharingCouple(t);
    await weather(t, couple, couple.first);
    await setSharing(couple.second, couple.coupleId, true, "2026-11-21T18:00:00.000Z");
    expect((await statusOf(couple.second)).partner?.weather).toBeNull();
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("WeatherKit's answer becomes the Swift condition and a symbol for the time of day", () => {
    const answer = (conditionCode: unknown, temperature: unknown = 12.34, daylight: unknown = true) => ({
      currentWeather: { temperature, conditionCode, daylight, asOf: "2026-11-21T11:55:00Z" },
    });
    expect(parseCurrentWeather(answer("PartlyCloudy", 12.34, false))).toEqual({
      temperature_c: 12.3,
      condition: "partlyCloudy",
      symbol: "cloud.moon",
      is_daylight: false,
      reported_at: "2026-11-21T11:55:00.000Z",
    });
    expect(parseCurrentWeather(answer("Fog"))).toMatchObject({ condition: "foggy", symbol: "cloud.fog" });
    // A code the table does not know keeps its name and shows a plain cloud.
    expect(parseCurrentWeather(answer("Volcano"))).toMatchObject({ condition: "volcano", symbol: "cloud" });
    for (const body of [answer("Clear", 61), answer("Clear", "12"), answer("Mostly cloudy"), {}, null]) {
      expect(parseCurrentWeather(body)).toBeNull();
    }
  });
});

describe("refresh", () => {
  test("a battery half an hour old wakes the partner's phone, at most once per half hour", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    await addDevice(t, couple.first.userId);
    await battery(couple.first, 80, "2026-11-21T11:40:00.000Z");
    const wakes = () =>
      t.run((ctx) => ctx.db.query("notification_outbox").collect()).then((rows) => rows.filter((row) => row.kind === "battery_wake"));

    await refresh(couple.second);
    expect(await wakes()).toEqual([]);

    vi.setSystemTime(new Date("2026-11-21T12:10:00.000Z"));
    await refresh(couple.second);
    await refresh(couple.second);
    expect(await wakes()).toMatchObject([
      {
        recipient_user_id: couple.first.userId,
        apns_push_type: "background",
        payload: { type: "battery_wake", couple_id: couple.coupleId, expires_at: "2026-11-21T12:20:00.000Z" },
      },
    ]);

    // Someone who keeps their battery to themselves is never woken for it.
    await setShares(couple.first, false);
    vi.setSystemTime(new Date("2026-11-21T13:30:00.000Z"));
    await refresh(couple.second);
    expect(await wakes()).toHaveLength(1);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("weather half an hour old is looked up once, and only while both share", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    await setSharing(couple.first, couple.coupleId, true);
    await position(t, couple, couple.first);
    await refresh(couple.second);
    expect(await scheduledLookups(t)).toEqual([]);

    await setSharing(couple.second, couple.coupleId, true);
    await refresh(couple.second);
    await refresh(couple.second);
    expect(await scheduledLookups(t)).toMatchObject([{ args: [{ couple_id: couple.coupleId, user_id: couple.first.userId }] }]);
    // Without a WeatherKit key the lookup stores nothing.
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    expect(await storedRows(t)).toEqual([]);
  });

  test("while the partner is in the app with the viewer, weather five minutes old is looked up and no wake goes out", async () => {
    const t = newTest();
    const couple = await sharingCouple(t);
    await addDevice(t, couple.first.userId);
    await battery(couple.first, 80, "2026-11-21T11:00:00.000Z");
    await weather(t, couple, couple.first, 12.3, "2026-11-21T11:54:00.000Z");
    const inApp = (user: TestUser, present: boolean) =>
      user.as.mutation(api.appPresence.set_app_presence, { p_present: present, p_drawing: false, p_memory_photo: null });
    const wakes = () =>
      t.run((ctx) => ctx.db.query("notification_outbox").collect()).then((rows) => rows.filter((row) => row.kind === "battery_wake"));

    await inApp(couple.first, true);
    await refresh(couple.second);
    expect(await wakes()).toEqual([]);
    expect(await scheduledLookups(t)).toMatchObject([{ args: [{ user_id: couple.first.userId }] }]);

    // A viewer who hides their presence learns nothing from how fresh the partner's status is.
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    vi.setSystemTime(new Date("2026-11-21T12:20:00.000Z"));
    await couple.second.as.mutation(api.appPresence.set_shows_presence, { p_shows: false });
    await inApp(couple.first, true);
    await weather(t, couple, couple.first, 12.3, "2026-11-21T12:10:00.000Z");
    await refresh(couple.second);
    expect(await wakes()).toHaveLength(1);
    expect(await scheduledLookups(t)).toHaveLength(1);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });
});

describe("lock screen and cleanup", () => {
  test("the Lock Screen state carries the partner's battery and weather", async () => {
    const t = newTest();
    const couple = await sharingCouple(t);
    await battery(couple.first, 55, "2026-11-21T11:59:00.000Z", true);
    await weather(t, couple, couple.first, -3.1);
    const state = await lockScreenOf(couple.second);
    expect(state?.battery).toEqual({ level: 55, charging: true, reported_at: "2026-11-21T11:59:00.000Z" });
    expect(state?.weather).toMatchObject({ temperature_c: -3.1, symbol: "cloud" });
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
    await weather(t, couple, couple.second);
    expect(await storedRows(t)).toHaveLength(2);
    await t.run((ctx) => endRelationshipForPair(ctx, couple.pairId, couple.first.userId, "user_left"));
    expect(await storedRows(t)).toEqual([]);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });
});
