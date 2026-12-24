import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api } from "./_generated/api";
import { encryptedPair } from "./encryption.testHelpers";
import { sha256Hex } from "./lib/crypto";
import { newUuid } from "./lib/ids";
import { endRelationshipForPair } from "./lib/relationshipEnd";
import { MAX_BUSY_MS, isBusyNow } from "./lib/talkStatus";
import { failure } from "./media.testing";
import {
  addDevice,
  createCouple,
  createSignedInUser,
  newTest,
  setLocationSharing,
  setSharesBattery,
  type TestConvex,
} from "./test.setup";

type Pair = Awaited<ReturnType<typeof encryptedPair>>;
type Member = Pair["alice"];

const NOW = "2026-11-21T12:00:00.000Z";
const FOREVER = "9999-12-31T23:59:59.999Z";
const FREE = "1970-01-01T00:00:00.000Z";

beforeEach(() => {
  vi.useFakeTimers({ toFake: ["Date"] });
  vi.setSystemTime(new Date(NOW));
});
afterEach(() => {
  vi.useRealTimers();
});

/** Two enrolled members. Both keep their battery private until `shareBattery` says otherwise, as a new profile does. */
const pair = () => encryptedPair();

/** What the phone sends for its battery: the level and charging state sealed to the couple, padded to 64 bytes. */
async function batteryArgs(
  user: Member, level = 80, reportedAt = "2026-11-21T11:59:00.000Z", charging = false, device: "phone" | "pad" = "phone",
) {
  return {
    p_device: device,
    p_reported_at: reportedAt,
    p_sealed_battery: await user.seal(
      "member_battery", user.userId, `${Date.parse(reportedAt)}:${device}`, JSON.stringify({ level, charging }).padEnd(64),
    ),
  };
}
const battery = async (user: Member, ...rest: Parameters<typeof batteryArgs> extends [unknown, ...infer R] ? R : never) =>
  user.as.mutation(api.memberStatus.report_battery, await batteryArgs(user, ...rest));
const refresh = (user: { as: Member["as"] }) => user.as.mutation(api.memberStatus.refresh_partner_status, {});
const statusOf = (user: { as: Member["as"] }) => user.as.query(api.memberStatus.get_partner_status, {});
const lockScreenOf = (user: Member) => user.as.query(api.widget.get_lock_screen_state, { p_now: NOW });
const storedRows = (t: TestConvex) => t.run((ctx) => ctx.db.query("member_status").collect());
const setShares = (user: Member, shares: boolean) =>
  user.as.mutation(api.memberStatus.set_shares_battery, { p_shares: shares });

/** Turning "Share my battery" on is signed over the choice time and the version the person saw. */
async function shareBattery(user: Member) {
  const { choice_at } = await user.as.query(api.memberStatus.get_battery_choice, {});
  const choiceAt = new Date().toISOString();
  const hash = await sha256Hex([Date.parse(choiceAt), choice_at ? Date.parse(choice_at) : "-"].join("\n"));
  return user.as.mutation(api.memberStatus.set_shares_battery, {
    p_shares: true, p_choice_at: choiceAt, p_expected_choice_at: choice_at,
    p_approval: await user.seal("member_battery_consent", user.userId, hash, ""),
  });
}

/**
 * The phone's busy or free, sealed with the time it was set. A busy with no end lasts until the
 * far end of time, and free is the earliest instant, which is how the server tells them apart.
 */
async function setBusy(user: Member, busy: boolean, until: string | null = null, setAt = NOW, previous: string | null = null) {
  const quiet = busy ? (until ?? FOREVER) : FREE;
  return user.as.mutation(api.memberStatus.set_talk_status, {
    p_set_at: setAt, p_quiet_through: quiet, p_expected_set_at: previous,
    p_sealed_talk: await user.seal(
      "member_talk", user.userId, `${Date.parse(setAt)}:${Date.parse(quiet)}`,
      JSON.stringify({ busy, busy_until: busy ? until : null, source: "manual" }).padEnd(128),
    ),
  });
}

let sequence = 0;
/** A sealed position the way the phone sends it. */
async function sendFix(p: Pair, owner: Member, capturedAt: string) {
  const operation = newUuid();
  sequence += 1;
  const args = {
    p_couple_id: p.coupleId,
    p_captured_at: capturedAt,
    p_client_operation_id: operation,
    p_client_id: newUuid(),
    p_client_sequence: sequence,
    p_local_created_at: NOW,
    p_sealed_fix: await owner.seal(
      "location_fix", owner.userId, `${operation}:${Date.parse(capturedAt)}`,
      JSON.stringify({ latitude: 59.9139, longitude: 10.7522, accuracy_m: 20 }).padEnd(192),
    ),
  };
  await owner.as.mutation(api.location.update_latest_partner_location, args);
  return args;
}

const share = (p: Pair, user: Member, state: "off" | "on" | "paused") => setLocationSharing(p.t, p.coupleId, user.userId, state);

/** Both share their location and each has sent a fresh position, as the weather lookup on the viewer's phone needs. */
async function sharingPair() {
  const p = await pair();
  await share(p, p.alice, "on");
  await share(p, p.bob, "on");
  const aliceFix = await sendFix(p, p.alice, "2026-11-21T11:59:00.000Z");
  await sendFix(p, p.bob, "2026-11-21T11:59:00.000Z");
  return { ...p, aliceFix };
}

describe("access", () => {
  test("someone outside a couple, or without access, is refused by every function", async () => {
    const t = newTest();
    const stranger = await createSignedInUser(t);
    const unpaid = await createCouple(t, { entitled: false });
    for (const user of [stranger, unpaid.first]) {
      const unsealed = { p_device: "phone" as const, p_reported_at: NOW, p_sealed_battery: "p1.not-a-seal" };
      expect((await failure(user.as.mutation(api.memberStatus.report_battery, unsealed))).code).toBe("42501");
      expect((await failure(refresh(user))).code).toBe("42501");
      expect((await failure(user.as.mutation(api.memberStatus.set_shares_battery, { p_shares: false }))).code).toBe("42501");
      expect((await failure(statusOf(user))).code).toBe("42501");
      expect((await failure(user.as.mutation(api.memberStatus.set_talk_status, {
        p_sealed_talk: "p1.not-a-seal", p_quiet_through: FOREVER, p_set_at: NOW,
      }))).code).toBe("42501");
    }
    expect(await storedRows(t)).toEqual([]);
  });

  test("a partner in another couple never sees this couple's status", async () => {
    const p = await pair();
    await setSharesBattery(p.t, p.alice.userId, true);
    const reading = await batteryArgs(p.alice);
    await p.alice.as.mutation(api.memberStatus.report_battery, reading);
    const other = await createCouple(p.t);
    const seen = await statusOf(other.second);
    expect(seen.partner).toMatchObject({ sealed_battery: null, sealed_talk: null });
    expect(JSON.stringify(seen)).not.toContain(reading.p_sealed_battery);
  });
});

describe("battery", () => {
  test("a plaintext reading is refused, and so is a sealed one with a plaintext level beside it", async () => {
    const p = await pair();
    await setSharesBattery(p.t, p.alice.userId, true);
    const sealed = await batteryArgs(p.alice);
    const report = api.memberStatus.report_battery;
    expect((await failure(p.alice.as.mutation(report, { p_level: 80, p_charging: false, p_reported_at: NOW, p_device: "phone" }))).code).toBe("42501");
    expect((await failure(p.alice.as.mutation(report, { ...sealed, p_level: 80 }))).code).toBe("42501");
    expect((await failure(p.alice.as.mutation(report, await batteryArgs(p.alice, 50, "2026-11-21T12:10:00.000Z")))).code).toBe("23514");
    expect(await storedRows(p.t)).toEqual([]);
  });

  test("the partner sees the newest report, and an older one changes nothing", async () => {
    const p = await pair();
    await setSharesBattery(p.t, p.alice.userId, true);
    expect((await statusOf(p.bob)).partner).toMatchObject({ sealed_battery: null, battery: null });

    const newest = await batteryArgs(p.alice, 80);
    expect(await p.alice.as.mutation(api.memberStatus.report_battery, newest)).toEqual({ stored: true, shares_battery: true });
    expect(await battery(p.alice, 90, "2026-11-21T11:00:00.000Z")).toEqual({ stored: false, shares_battery: true });
    expect((await statusOf(p.bob)).partner).toMatchObject({
      battery: null,
      sealed_battery: { value: newest.p_sealed_battery, reported_at: "2026-11-21T11:59:00.000Z", device: "phone" },
    });
    // The caller never sees their own battery as the partner's.
    expect((await statusOf(p.alice)).partner?.sealed_battery).toBeNull();
  });

  test("a missing choice keeps the battery private, as a new profile does", async () => {
    const p = await pair();
    expect(await battery(p.alice)).toEqual({ stored: false, shares_battery: false });
    expect((await statusOf(p.alice)).shares_battery).toBe(false);
    expect(await storedRows(p.t)).toEqual([]);
  });

  test("an iPad's reading waits while the phone's is from the last 12 hours", async () => {
    const p = await pair();
    await setSharesBattery(p.t, p.alice.userId, true);
    const level = async (user: Member) => {
      const sealed = (await statusOf(user)).partner?.sealed_battery;
      return sealed ? { device: sealed.device, reported_at: sealed.reported_at } : null;
    };

    // Someone with only an iPad shares its battery.
    expect(await battery(p.alice, 40, "2026-11-20T20:00:00.000Z", false, "pad")).toEqual({ stored: true, shares_battery: true });
    // The phone wins over the iPad at once.
    expect(await battery(p.alice, 70, "2026-11-20T21:00:00.000Z", false, "phone")).toEqual({ stored: true, shares_battery: true });
    expect(await battery(p.alice, 35, "2026-11-21T08:00:00.000Z", false, "pad")).toEqual({ stored: false, shares_battery: true });
    expect(await level(p.bob)).toEqual({ device: "phone", reported_at: "2026-11-20T21:00:00.000Z" });
    // Twelve hours after the phone's last reading, the iPad's counts again.
    expect(await battery(p.alice, 30, "2026-11-21T09:00:00.000Z", false, "pad")).toEqual({ stored: true, shares_battery: true });
    expect(await level(p.bob)).toEqual({ device: "pad", reported_at: "2026-11-21T09:00:00.000Z" });
  });

  test("is hidden while the partner keeps it to themselves, and turning it off deletes it", async () => {
    const p = await pair();
    await setSharesBattery(p.t, p.alice.userId, true);
    await battery(p.alice, 40);

    expect(await setShares(p.alice, false)).toEqual({ shares_battery: false });
    expect(await storedRows(p.t)).toEqual([]);
    expect(await statusOf(p.alice)).toMatchObject({ shares_battery: false });
    expect((await statusOf(p.bob)).partner?.sealed_battery).toBeNull();
    // A phone that has not heard of the change yet stores nothing.
    expect(await battery(p.alice, 41, "2026-11-21T11:59:30.000Z")).toEqual({ stored: false, shares_battery: false });
    expect(await storedRows(p.t)).toEqual([]);

    vi.setSystemTime(new Date("2026-11-21T12:01:00.000Z"));
    expect(await shareBattery(p.alice)).toEqual({ shares_battery: true });
    const again = await batteryArgs(p.alice, 42, "2026-11-21T12:02:00.000Z");
    await p.alice.as.mutation(api.memberStatus.report_battery, again);
    expect((await statusOf(p.bob)).partner?.sealed_battery).toMatchObject({ value: again.p_sealed_battery });
  });

  test("turning it on needs this choice's signed approval", async () => {
    const p = await pair();
    const toggle = api.memberStatus.set_shares_battery;
    expect((await failure(p.alice.as.mutation(toggle, { p_shares: true }))).code).toBe("42501");
    expect((await failure(p.alice.as.mutation(toggle, { p_shares: true, p_choice_at: NOW }))).code).toBe("42501");
    expect((await failure(p.alice.as.mutation(toggle, { p_shares: false, p_approval: "p1.unneeded" }))).code).toBe("42501");
    expect((await statusOf(p.alice)).shares_battery).toBe(false);
  });
});

describe("free or busy", () => {
  test("the partner holds the sealed status and its end, and the time it ends clears it", async () => {
    const p = await pair();
    const until = "2026-11-21T13:00:00.000Z";
    const stored = await setBusy(p.alice, true, until);
    expect(stored).toMatchObject({ user_id: p.alice.userId, sealed_talk: { set_at: NOW, quiet_through: until } });
    expect((await statusOf(p.bob)).partner).toMatchObject({ talk_status: { busy: null }, sealed_talk: { quiet_through: until } });
    expect(await p.t.run((ctx) => isBusyNow(ctx, p.alice.userId, "2026-11-21T12:30:00.000Z"))).toBe(true);
    expect(await p.t.run((ctx) => isBusyNow(ctx, p.alice.userId, until))).toBe(false);
    expect(await p.t.run((ctx) => isBusyNow(ctx, p.bob.userId, "2026-11-21T12:30:00.000Z"))).toBe(false);
  });

  test("a change made earlier on the phone than the stored one changes nothing", async () => {
    const p = await pair();
    const first = await setBusy(p.alice, true, null, "2026-11-21T11:58:00.000Z");
    // The Focus ended at 11:50 but the phone sent it only now.
    expect(await setBusy(p.alice, false, null, "2026-11-21T11:50:00.000Z", "2026-11-21T11:58:00.000Z")).toEqual(first);
    expect(await p.t.run((ctx) => isBusyNow(ctx, p.alice.userId, NOW))).toBe(true);
    // A later change has to name the one it replaces.
    expect((await failure(setBusy(p.alice, false, null, "2026-11-21T11:59:00.000Z", null))).code).toBe("40001");
    await setBusy(p.alice, false, null, "2026-11-21T11:59:00.000Z", "2026-11-21T11:58:00.000Z");
    expect(await p.t.run((ctx) => isBusyNow(ctx, p.alice.userId, NOW))).toBe(false);
  });

  test("refuses an end that is already past or more than a day and two hours away, and a plain status", async () => {
    const p = await pair();
    expect((await failure(setBusy(p.alice, true, "2026-11-21T11:00:00.000Z"))).code).toBe("23514");
    expect((await failure(setBusy(p.alice, true, new Date(Date.parse(NOW) + MAX_BUSY_MS + 1).toISOString()))).code).toBe("23514");
    const plain = { p_sealed_talk: "busy", p_quiet_through: FOREVER, p_set_at: NOW };
    expect((await failure(p.alice.as.mutation(api.memberStatus.set_talk_status, plain))).code).toBe("42501");
    expect(await storedRows(p.t)).toEqual([]);
  });
});

describe("time zone", () => {
  test("gives the partner's zone only while they share their location, as the call screen does", async () => {
    const t = newTest();
    const couple = await createCouple(t, { timeZones: ["Europe/Oslo", "America/New_York"] });
    const zone = async () => (await statusOf(couple.first)).partner?.time_zone_id;
    expect(await zone()).toBeNull();
    await setLocationSharing(t, couple.coupleId, couple.second.userId, "on");
    expect(await zone()).toBe("America/New_York");
    // A pause keeps the clock the partner already sees, also after the person travels.
    await setLocationSharing(t, couple.coupleId, couple.second.userId, "paused");
    await addDevice(t, couple.second.userId, { timeZone: "Asia/Tokyo" });
    expect(await zone()).toBe("America/New_York");
    await setLocationSharing(t, couple.coupleId, couple.second.userId, "on");
    expect(await zone()).toBe("Asia/Tokyo");
    await setLocationSharing(t, couple.coupleId, couple.second.userId, "off");
    expect(await zone()).toBeNull();
  });
});

describe("weather", () => {
  const fixId = async (p: Pair, viewer: Member) => (await statusOf(viewer)).partner?.weather_fix_id;

  test("the partner gets the position to look up only while both share, and no weather is ever stored", async () => {
    const p = await pair();
    await share(p, p.alice, "on");
    const sent = await sendFix(p, p.alice, "2026-11-21T11:59:00.000Z");
    // The partner does not share, so nobody may see it.
    expect(await fixId(p, p.bob)).toBeNull();

    await share(p, p.bob, "on");
    expect(await fixId(p, p.bob)).toBe(sent.p_client_operation_id);
    expect((await statusOf(p.bob)).partner).toMatchObject({ weather: null, battery: null });
    expect(await storedRows(p.t)).toEqual([]);
  });

  test("the viewer's phone is handed the signed position, and a stranger or a stale id gets nothing", async () => {
    const p = await sharingPair();
    const lookup = (viewer: Member, id: string) => viewer.as.mutation(api.memberStatus.weather_position, { p_fix_id: id });
    expect(await lookup(p.bob, p.aliceFix.p_client_operation_id)).toMatchObject({ sealed_fix: p.aliceFix.p_sealed_fix });
    expect(await lookup(p.bob, newUuid())).toBeNull();
    // Another couple's member asks about their own partner, whose position is not this one.
    const other = await createCouple(p.t);
    expect(await other.second.as.mutation(api.memberStatus.weather_position, { p_fix_id: p.aliceFix.p_client_operation_id })).toBeNull();
  });

  test("is not offered for a position too old to say where the person is", async () => {
    const p = await sharingPair();
    const lookup = () => p.bob.as.mutation(api.memberStatus.weather_position, { p_fix_id: p.aliceFix.p_client_operation_id });
    expect(await lookup()).not.toBeNull();
    vi.setSystemTime(new Date("2026-11-21T15:00:00.000Z"));
    expect(await lookup()).toBeNull();

    // A phone that sends moves while Paeonia is closed would have sent a new position.
    await p.t.run(async (ctx) => {
      const preference = await ctx.db
        .query("location_sharing_preferences")
        .withIndex("by_couple_id_user_id", (q) => q.eq("couple_id", p.coupleId).eq("user_id", p.alice.userId))
        .unique();
      await ctx.db.patch(preference!._id, { updates_while_closed: true });
    });
    expect(await lookup()).toMatchObject({ sealed_fix: p.aliceFix.p_sealed_fix });
  });

  test("a pause refuses a new lookup until the position is too old, turning sharing off withdraws it, and the battery stays", async () => {
    const p = await sharingPair();
    await setSharesBattery(p.t, p.alice.userId, true);
    await battery(p.alice);
    await addDevice(p.t, p.alice.userId, { timeZone: "Europe/Oslo" });
    const lookup = () => p.bob.as.mutation(api.memberStatus.weather_position, { p_fix_id: p.aliceFix.p_client_operation_id });

    await share(p, p.alice, "paused");
    // The phone keeps the weather it has while the position is named and the lookup fails.
    expect(await fixId(p, p.bob)).toBe(p.aliceFix.p_client_operation_id);
    await expect(lookup()).rejects.toThrow(/53300.*too many requests/);
    expect((await statusOf(p.bob)).partner?.sealed_battery).not.toBeNull();
    vi.setSystemTime(new Date("2026-11-21T15:00:00.000Z"));
    expect(await lookup()).toBeNull();
    await share(p, p.alice, "off");
    expect(await fixId(p, p.bob)).toBeNull();
    expect(await lookup()).toBeNull();
  });

  test("a pause from before the server kept the time zone hides the weather until it ends", async () => {
    const p = await sharingPair();
    await addDevice(p.t, p.alice.userId, { timeZone: "Europe/Oslo" });
    await share(p, p.alice, "paused");
    await p.t.run(async (ctx) => {
      const preference = await ctx.db
        .query("location_sharing_preferences")
        .withIndex("by_couple_id_user_id", (q) => q.eq("couple_id", p.coupleId).eq("user_id", p.alice.userId))
        .unique();
      await ctx.db.patch(preference!._id, { paused_time_zone_id: undefined });
    });
    expect((await statusOf(p.bob)).partner).toMatchObject({ weather_fix_id: null, time_zone_id: null });
    expect(await p.bob.as.mutation(api.memberStatus.weather_position, { p_fix_id: p.aliceFix.p_client_operation_id })).toBeNull();
  });

  test("a viewer on pause is offered no position of the partner", async () => {
    const p = await sharingPair();
    await share(p, p.bob, "paused");
    expect(await fixId(p, p.bob)).toBeNull();
    expect(await p.bob.as.mutation(api.memberStatus.weather_position, { p_fix_id: p.aliceFix.p_client_operation_id })).toBeNull();
  });
});

describe("refresh", () => {
  const wakes = (t: TestConvex) =>
    t.run((ctx) => ctx.db.query("notification_outbox").collect()).then((rows) => rows.filter((row) => row.kind === "battery_wake"));

  test("a battery half an hour old wakes the partner's phone, at most once per half hour", async () => {
    const p = await pair();
    await setSharesBattery(p.t, p.alice.userId, true);
    await addDevice(p.t, p.alice.userId);
    await battery(p.alice, 80, "2026-11-21T11:40:00.000Z");

    await refresh(p.bob);
    expect(await wakes(p.t)).toEqual([]);

    vi.setSystemTime(new Date("2026-11-21T12:10:00.000Z"));
    await refresh(p.bob);
    await refresh(p.bob);
    expect(await wakes(p.t)).toMatchObject([
      {
        recipient_user_id: p.alice.userId,
        apns_push_type: "background",
        payload: { type: "battery_wake", couple_id: p.coupleId, expires_at: "2026-11-21T12:20:00.000Z" },
      },
    ]);

    // Someone who keeps their battery to themselves is never woken for it.
    await setShares(p.alice, false);
    vi.setSystemTime(new Date("2026-11-21T13:30:00.000Z"));
    await refresh(p.bob);
    expect(await wakes(p.t)).toHaveLength(1);
  });

  test("while the partner is in the app with the viewer no wake goes out, and a viewer who hides their presence learns nothing from it", async () => {
    const p = await pair();
    await setSharesBattery(p.t, p.alice.userId, true);
    await addDevice(p.t, p.alice.userId);
    await battery(p.alice, 80, "2026-11-21T11:00:00.000Z");
    const inApp = (user: Member, present: boolean) =>
      user.as.mutation(api.appPresence.set_app_presence, { p_present: present, p_drawing: false, p_memory_photo: null });

    await inApp(p.alice, true);
    await refresh(p.bob);
    expect(await wakes(p.t)).toEqual([]);

    vi.setSystemTime(new Date("2026-11-21T12:20:00.000Z"));
    await p.bob.as.mutation(api.appPresence.set_shows_presence, { p_shows: false });
    await inApp(p.alice, true);
    await refresh(p.bob);
    expect(await wakes(p.t)).toHaveLength(1);
  });
});

describe("lock screen and cleanup", () => {
  test("the Lock Screen state carries nothing of the partner's battery or weather", async () => {
    const p = await sharingPair();
    await setSharesBattery(p.t, p.alice.userId, true);
    await battery(p.alice, 55, "2026-11-21T11:59:00.000Z", true);
    expect(await lockScreenOf(p.bob)).toMatchObject({ battery: null, weather: null, distance: null, partner: null });
  });

  test("the rows end with the relationship", async () => {
    const p = await pair();
    for (const user of [p.alice, p.bob]) {
      await setSharesBattery(p.t, user.userId, true);
      await battery(user);
    }
    expect(await storedRows(p.t)).toHaveLength(2);
    await p.t.run((ctx) => endRelationshipForPair(ctx, p.pairId, p.alice.userId, "user_left"));
    expect(await storedRows(p.t)).toEqual([]);
  });
});
