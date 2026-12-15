import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api, internal } from "./_generated/api";
import {
  acceptance, activate, approval, makePeriod, makeVault, paired, replacement, request, signedItem,
} from "./encryptionTrust.testing";
import { sha256Hex } from "./lib/crypto";
import { locationPreference } from "./lib/locationPause";
import { latestPosition, meetingPositions } from "./lib/locationProtection";
import { findMemberStatus } from "./lib/memberStatus";
import { findProfile } from "./lib/profiles";
import { isBusyNow } from "./lib/talkStatus";
import { addMs, nowIso } from "./lib/time";
import { op } from "./media.testing";

type Pair = Awaited<ReturnType<typeof paired>>;
type User = Pair["alice"];
type Period = Pair["period"];
const advance = (ms = 1000) => vi.setSystemTime(Date.now() + ms);
const version = (time?: string | null) => time ? Date.parse(time) : "-";
const location = api.location;
const status = api.memberStatus;

beforeEach(() => {
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2027-02-14T12:00:00Z"));
  vi.stubEnv("INVITE_CODE_PEPPER", "synthetic-location-recovery");
  vi.stubEnv("PAEONIA_LEGACY_UNENROLLED", undefined);
});
afterEach(() => {
  vi.useRealTimers();
  vi.unstubAllEnvs();
});

async function grant(user: User, period: Period, at = nowIso(), pause?: string) {
  const before = await user.as.query(location.get_own_location_sharing, {});
  const args = {
    ...op(), p_couple_id: period.epoch.couple_id, p_is_enabled: true, p_source: "settings_toggle",
    p_consent_version: "location-sharing-v4", p_local_created_at: at, p_expected_choice_at: before?.choice_at,
    p_paused_until: pause,
  };
  const hash = await sha256Hex([
    args.p_client_operation_id, args.p_client_id, args.p_client_sequence, Date.parse(at), version(before?.choice_at),
    version(pause), args.p_source, args.p_consent_version,
  ].join("\n"));
  const p_approval = await signedItem(user, period, "location_consent", user.userId, hash, "", "s");
  return user.as.mutation(location.update_location_sharing_preference, { ...args, p_approval });
}

async function background(user: User, period: Period) {
  const choice = await user.as.query(location.get_own_location_sharing, {});
  const hash = await sha256Hex([Date.now(), version(choice?.choice_at), version(choice?.device_state_at), "always"].join("\n"));
  return user.as.mutation(location.report_location_device_state, {
    p_couple_id: period.epoch.couple_id, p_permission: "always", p_reported_at: nowIso(), p_updates_while_closed: true,
    p_expected_choice_at: choice?.choice_at, p_expected_device_state_at: choice?.device_state_at,
    p_approval: await signedItem(user, period, "location_background", user.userId, hash, "", "s"),
  });
}

async function batteryChoice(user: User, period: Period, expected: string | null) {
  const hash = await sha256Hex([Date.now(), version(expected)].join("\n"));
  return user.as.mutation(status.set_shares_battery, {
    p_shares: true, p_choice_at: nowIso(), p_expected_choice_at: expected,
    p_approval: await signedItem(user, period, "member_battery_consent", user.userId, hash, "", "s"),
  });
}

async function battery(user: User, period: Period, at = nowIso()) {
  return user.as.mutation(status.report_battery, {
    p_device: "phone", p_reported_at: at, p_sealed_battery: await signedItem(
      user, period, "member_battery", user.userId, Date.parse(at) + ":phone",
      '{"level":64,"charging":true}'.padEnd(64), "s",
    ),
  });
}

async function busy(user: User, period: Period, previous?: string) {
  const quiet = addMs(nowIso(), 3_600_000);
  return user.as.mutation(status.set_talk_status, {
    p_set_at: nowIso(), p_quiet_through: quiet, p_expected_set_at: previous,
    p_sealed_talk: await signedItem(
      user, period, "member_talk", user.userId, Date.now() + ":" + Date.parse(quiet),
      JSON.stringify({ busy: true, source: "manual", busy_until: quiet }).padEnd(128), "s",
    ),
  });
}

async function fix(user: User, period: Period, at = nowIso()) {
  const operation = op();
  return {
    ...operation, p_source: "background", p_couple_id: period.epoch.couple_id, p_captured_at: at,
    p_sealed_fix: await signedItem(user, period, "location_fix", user.userId,
      operation.p_client_operation_id + ":" + Date.parse(at),
      '{"latitude":60,"longitude":10,"accuracy_m":7}'.padEnd(192), "s"),
  };
}

function read({ t, coupleId }: Pair, { userId }: User) {
  return t.run(async ctx => ({
    sharing: await locationPreference(ctx, coupleId, userId),
    fix: await latestPosition(ctx, coupleId, userId),
    status: await findMemberStatus(ctx, coupleId, userId),
    profile: await findProfile(ctx, userId),
    quiet: await isBusyNow(ctx, userId, nowIso()),
  }));
}

async function sharing() {
  const p = await paired();
  advance();
  for (const user of [p.bob, p.alice]) {
    expect(await grant(user, p.period)).toMatchObject([{ is_enabled: true }]);
    advance();
    expect(await background(user, p.period)).toEqual({ updates_while_closed: true });
    await batteryChoice(user, p.period, (await user.as.query(status.get_battery_choice, {})).choice_at);
    advance();
    expect(await battery(user, p.period)).toMatchObject({ stored: true });
    await busy(user, p.period);
    await user.as.mutation(location.update_latest_partner_location, await fix(user, p.period));
  }
  advance();
  return p;
}

describe("location and availability after mutual re-verification", () => {
  test.each(["abandon", "rotate"] as const)("%s retires both signed pins, preserving only applicable grants", async kind => {
    const p = await sharing();
    const { t, alice, bob, coupleId, period } = p;
    const previous = await read(p, alice);
    const peer = await read(p, bob);
    expect(previous.quiet && peer.quiet).toBe(true);
    const oldID = previous.fix!.client_operation_id;
    const weather = () => bob.as.mutation(status.weather_position, { p_fix_id: oldID });
    const meeting = () => t.run(ctx => meetingPositions(ctx, coupleId, alice.userId, true));
    expect(await weather()).toMatchObject({ client_operation_id: oldID });
    expect(await meeting()).not.toBeNull();

    const next = await makeVault(alice, alice.account);
    await alice.as.mutation(api.encryption.replace_vault, await replacement(alice, next, kind));
    const change = await makePeriod(bob, next, coupleId, period);
    await bob.as.mutation(api.encryption.propose_epoch, { epoch: change.epoch });
    expect((await read(p, next)).fix).toEqual(previous.fix);
    expect((await read(p, bob)).sharing).toEqual(peer.sharing);
    const stamp = await acceptance(change, next.phone);
    await next.as.mutation(api.encryption.accept_epoch, stamp);

    const own = await read(p, next);
    const other = await read(p, bob);
    expect(own.fix).toBeNull();
    expect(other.fix).toBeNull();
    expect(await weather()).toBeNull();
    expect(await meeting()).toBeNull();
    expect(own.status?.sealed_battery).toBeUndefined();
    expect(other.status?.sealed_battery).toBeUndefined();
    expect(other.status?.sealed_talk).toEqual(peer.status!.sealed_talk);
    expect(other.quiet).toBe(true);
    expect(other.profile?.shares_battery).toBe(true);
    expect(other.sharing).toMatchObject({ is_enabled: true, updates_while_closed: true });
    expect(own.quiet).toBe(kind === "rotate");
    expect(own.sharing).toMatchObject({ is_enabled: kind === "rotate", updates_while_closed: kind === "rotate" });
    expect(own.profile?.shares_battery).toBe(kind === "rotate");

    advance();
    const move = location.update_latest_partner_location;
    await expect(alice.as.mutation(move, await fix(alice, period))).rejects.toThrow(/42501/);
    await expect(bob.as.mutation(move, await fix(bob, period))).rejects.toThrow(/42501/);
    await expect(bob.as.mutation(move, await fix(bob, change, peer.fix!.captured_at))).rejects.toThrow(/23514/);
    expect(await battery(bob, change, peer.status!.sealed_battery!.reported_at)).toMatchObject({ stored: false });
    const prior = (await next.as.query(status.get_own_talk_status, {})).sealed_talk;
    if (kind === "abandon") {
      expect(prior).toBeNull();
      expect(own.sharing?.consent_version).toBeUndefined();
      expect(own.sharing?.location_permission).toBeUndefined();
      expect(own.sharing?.choice_at).not.toEqual(previous.sharing!.choice_at);
      await expect(next.as.mutation(move, await fix(next, change))).rejects.toThrow(/42501/);
      expect(await background(next, change)).toEqual({ updates_while_closed: false });
      expect(await grant(next, change, previous.sharing!.choice_at)).toMatchObject([{ is_enabled: false }]);
      expect(await battery(next, change)).toEqual({ stored: false, shares_battery: false });
      await expect(batteryChoice(next, change, previous.profile!.battery_choice_at!)).rejects.toThrow(/40001/);
      await grant(next, change);
      expect((await read(p, next)).sharing?.updates_while_closed).toBe(false);
      await batteryChoice(next, change, own.profile!.battery_choice_at!);
      advance();
      expect(await background(next, change)).toEqual({ updates_while_closed: true });
    } else {
      expect(prior).toEqual(previous.status!.sealed_talk);
    }
    await expect(next.as.mutation(move, await fix(next, change, previous.fix!.captured_at))).rejects.toThrow(/23514/);
    await busy(next, change, prior?.set_at);
    await busy(bob, change, other.status!.sealed_talk!.set_at);
    expect(await battery(next, change)).toMatchObject({ stored: true });
    await bob.as.mutation(move, await fix(bob, change));
    const fresh = await fix(next, change);
    await next.as.mutation(move, fresh);
    expect(await bob.as.mutation(status.weather_position, { p_fix_id: fresh.p_client_operation_id })).not.toBeNull();
    expect(await meeting()).not.toBeNull();
    expect(await weather()).toBeNull();
    await expect(next.as.mutation(api.encryption.accept_epoch, stamp)).rejects.toThrow(/42501/);
    expect((await read(p, next)).fix?.client_operation_id).toBe(fresh.p_client_operation_id);
  });

  test("partner recovery cancels only the lost owner's pause and its background wake", async () => {
    const p = await sharing();
    const { alice, bob, coupleId, period, t } = p;
    const until = addMs(nowIso(), 60_000);
    for (const user of [alice, bob]) {
      await grant(user, period, nowIso(), until);
      expect((await read(p, user)).sharing).toMatchObject({ paused_until: until, updates_while_closed: true });
    }
    const next = await makeVault(alice, alice.account);
    const r = await request(alice, next.phone, "released");
    await bob.as.mutation(api.encryption.approve_device, await approval(r, bob.phone));
    await alice.as.mutation(api.encryption.replace_vault, await replacement(alice, next, r));
    const change = await makePeriod(next, bob, coupleId, period);
    await activate(next, bob, change);
    const own = await read(p, next);
    expect(own.sharing?.paused_until).toBeUndefined();
    expect(own.sharing).toMatchObject({ is_enabled: false, updates_while_closed: false });
    expect(own.profile?.shares_battery).toBe(false);
    expect(own.status).toBeNull();
    const peer = await read(p, bob);
    expect(peer.sharing).toMatchObject({ is_enabled: true, updates_while_closed: true, paused_until: until });
    expect(peer.fix).toBeNull();
    expect(peer.quiet).toBe(true);
    advance();
    const during = nowIso();
    advance(61_000);
    expect(await t.mutation(internal.location.resume_paused_location_sharing, {})).toBe(1);
    expect((await read(p, next)).sharing?.is_enabled).toBe(false);
    await expect(bob.as.mutation(location.update_latest_partner_location, await fix(bob, change, during)))
      .rejects.toThrow(/23514/);
    await bob.as.mutation(location.update_latest_partner_location, await fix(bob, change));
  });

  test("a rotation preserves a fast pin's exclusion boundary, never an earlier implicit grant", async () => {
    const p = await sharing();
    const { alice, bob, coupleId, period, t } = p;
    const ahead = addMs(nowIso(), 30_000);
    await alice.as.mutation(location.update_latest_partner_location, await fix(alice, period, ahead));
    await t.run(async ctx => {
      await ctx.db.patch((await findProfile(ctx, bob.userId))!._id, { shares_battery: undefined });
      await ctx.db.patch((await locationPreference(ctx, coupleId, bob.userId))!._id, {
        consent_version: "location-sharing-v3",
      });
    });
    const next = await makeVault(alice, alice.account);
    await alice.as.mutation(api.encryption.replace_vault, await replacement(alice, next, "rotate"));
    const change = await makePeriod(next, bob, coupleId, period);
    await activate(next, bob, change);
    const peer = await read(p, bob);
    expect(peer.profile?.shares_battery).toBe(false);
    expect(peer.sharing).toMatchObject({ is_enabled: false, updates_while_closed: false });
    expect((await read(p, next)).sharing?.rejected_through).toBe(ahead);
    await expect(next.as.mutation(location.update_latest_partner_location, await fix(next, change, ahead)))
      .rejects.toThrow(/23514/);
    await next.as.mutation(location.update_latest_partner_location, await fix(next, change, addMs(ahead, 1)));
  });

  test("both start over, including an offline first opt-in, without losing presence or retaining old readings", async () => {
    const p = await sharing();
    const { alice, bob, coupleId, period, t } = p;
    const at = nowIso();
    await t.run(async ctx => {
      await ctx.db.delete((await locationPreference(ctx, coupleId, alice.userId))!._id);
      const old = (await findMemberStatus(ctx, coupleId, alice.userId))!;
      await ctx.db.patch(old._id, {
        left_app_at: at, battery: { level: 55, charging: true, reported_at: at, device: "phone" },
        weather: { temperature_c: 8, condition: "clear", symbol: "sun.max", is_daylight: true, reported_at: at },
      });
    });
    advance();
    const first = await makeVault(alice, alice.account);
    const second = await makeVault(bob, bob.account);
    await alice.as.mutation(api.encryption.replace_vault, await replacement(alice, first, "abandon"));
    await bob.as.mutation(api.encryption.replace_vault, await replacement(bob, second, "abandon"));
    const change = await makePeriod(second, first, coupleId, period);
    await activate(second, first, change);
    advance();
    for (const user of [first, second]) {
      const state = await read(p, user);
      expect(state.sharing).toMatchObject({ is_enabled: false, updates_while_closed: false });
      expect(state.profile?.shares_battery).toBe(false);
      expect(state.quiet).toBe(false);
      expect(state.fix).toBeNull();
      expect(await grant(user, change, at)).toMatchObject([{ is_enabled: false }]);
    }
    const { status: presence } = await read(p, first);
    expect(presence?.left_app_at).toBe(at);
    expect(presence?.weather ?? presence?.battery ?? presence?.sealed_talk ?? presence?.sealed_battery).toBeUndefined();
    expect((await read(p, second)).status).toBeNull();
  });
});
