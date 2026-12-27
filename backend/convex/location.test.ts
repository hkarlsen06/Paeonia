import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api, internal } from "./_generated/api";
import { encryptedPair } from "./encryption.testHelpers";
import { sha256Hex } from "./lib/crypto";
import { newUuid } from "./lib/ids";
import { sealedFix, sealedSharingChoice } from "./media.testing";
import {
  addDevice, createCouple, createSignedInUser, newTest, setLocationSharing, transactionClock, type TestConvex, type TestCouple,
} from "./test.setup";

type Pair = Awaited<ReturnType<typeof encryptedPair>>;
type Member = Pair["alice"];

beforeEach(() => {
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-06-28T12:30:00.000Z"));
});
afterEach(() => {
  vi.useRealTimers();
});

let nextSequence = 100;
function operation(sequence = ++nextSequence) {
  return {
    p_client_operation_id: newUuid(),
    p_client_id: "00000000-0000-0000-0000-00000000d101",
    p_client_sequence: sequence,
    p_local_created_at: "2026-06-28T12:29:00.000Z",
  };
}

const storedPreference = (t: TestConvex, coupleId: string, userId: string) =>
  t.run((ctx) =>
    ctx.db
      .query("location_sharing_preferences")
      .withIndex("by_couple_id_user_id", (q) => q.eq("couple_id", coupleId).eq("user_id", userId))
      .unique(),
  );

const choose = (
  p: { t: TestConvex; coupleId: string },
  user: Member,
  options: { enabled?: boolean; pause?: string | null; overrides?: Record<string, unknown> } = {},
) => sealedSharingChoice(p, user, options);

const fixArgs = (p: Pair, owner: Member, capturedAt = "2026-06-28T11:59:00.000Z", overrides: Record<string, unknown> = {}) =>
  sealedFix(p.coupleId, owner, capturedAt, overrides);

const send = (owner: Member, args: Awaited<ReturnType<typeof fixArgs>>) =>
  owner.as.mutation(api.location.update_latest_partner_location, args);

/** An enrolled couple whose members both already share. */
async function setup() {
  const p = await encryptedPair();
  for (const member of [p.alice, p.bob]) await setLocationSharing(p.t, p.coupleId, member.userId, "on");
  return { t: p.t, p, couple: { coupleId: p.coupleId, first: p.alice, second: p.bob } };
}

async function seedLocation(t: TestConvex, couple: { coupleId: string; first: { userId: string } }, capturedAt: string) {
  await t.run((ctx) =>
    ctx.db.insert("latest_partner_locations", {
      couple_id: couple.coupleId,
      user_id: couple.first.userId,
      sealed_fix: "fixture",
      captured_at: capturedAt,
      received_at: "2026-06-28T12:00:05.000Z",
      updated_at: "2026-06-28T12:00:05.000Z",
      source: "foreground_open",
      client_operation_id: newUuid(),
      client_id: newUuid(),
      client_sequence: 1,
    }),
  );
}

/** The first partner's sharing as it stays on after the couple's access ran out. */
async function shareWithoutAccess(t: TestConvex, couple: TestCouple) {
  await setLocationSharing(t, couple.coupleId, couple.first.userId, "on");
}

const latest = (t: TestConvex) => t.run((ctx) => ctx.db.query("latest_partner_locations").collect());

describe("update_latest_partner_location", () => {
  test("a stale update returns the stored newer row and changes nothing", async () => {
    const { t, p, couple } = await setup();
    await seedLocation(t, couple, "2026-06-28T12:00:00.000Z");
    const rows = await send(couple.first, await fixArgs(p, couple.first));
    expect(rows).toHaveLength(1);
    expect(rows[0]).toMatchObject({ captured_at: "2026-06-28T12:00:00.000Z", sealed_fix: "fixture" });

    const stored = await latest(t);
    expect(stored).toHaveLength(1);
    expect(stored[0]).toMatchObject({ captured_at: "2026-06-28T12:00:00.000Z", sealed_fix: "fixture" });

    const outbox = await t.run((ctx) => ctx.db.query("notification_outbox").collect());
    expect(outbox.filter((row) => row.kind === "location_updated")).toHaveLength(0);
  });

  test("stores a newer location and sends the partner no push", async () => {
    const { t, p, couple } = await setup();
    await addDevice(t, couple.second.userId);

    const args = await fixArgs(p, couple.first, "2026-06-28T12:29:00+00:00");
    const rows = await send(couple.first, args);
    const timestamp = await transactionClock(t);
    expect(rows[0]).toMatchObject({
      couple_id: couple.coupleId,
      user_id: couple.first.userId,
      sealed_fix: args.p_sealed_fix,
      latitude: null,
      longitude: null,
      accuracy_m: null,
      captured_at: "2026-06-28T12:29:00.000Z",
      received_at: timestamp("2026-06-28T12:30:00.000Z"),
    });

    // The partner's open app sees the fix through its live query, and an open app sends one for
    // every 25 m move, so a push for each would only wake the partner's phone.
    expect(await t.run((ctx) => ctx.db.query("notification_outbox").collect())).toHaveLength(0);

    // A second, newer update overwrites the row instead of inserting another.
    const newer = await fixArgs(p, couple.first, "2026-06-28T12:29:30.000Z");
    await send(couple.first, newer);
    const stored = await latest(t);
    expect(stored).toHaveLength(1);
    expect(stored[0].sealed_fix).toBe(newer.p_sealed_fix);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("a retry of the stored update answers the same and writes nothing", async () => {
    const { t, p, couple } = await setup();
    const args = await fixArgs(p, couple.first);
    const first = await send(couple.first, args);
    const stored = await latest(t);
    vi.setSystemTime(new Date("2026-06-28T12:31:00.000Z"));
    expect(await send(couple.first, args)).toEqual(first);
    expect(await latest(t)).toEqual(stored);
  });

  test("accepts a location sent while the app was closed", async () => {
    const { t, p, couple } = await setup();
    await send(couple.first, await fixArgs(p, couple.first, undefined, { p_source: "background" }));
    const stored = await latest(t);
    expect(stored).toHaveLength(1);
    expect(stored[0].source).toBe("background");
  });

  test("validates the request", async () => {
    const { t, p, couple } = await setup();
    const call = async (overrides: Record<string, unknown>, user: Member = couple.first, capturedAt?: string) =>
      send(user, await fixArgs(p, user, capturedAt, overrides));
    await expect(call({ p_source: "geofence" })).rejects.toThrow(/23514.*location source is not supported/);
    await expect(call({}, couple.first, "2026-06-28T12:36:00.000Z")).rejects.toThrow(/location payload is out of range/);
    await expect(call({ p_captured_at: null })).rejects.toThrow(/location payload is out of range/);

    const outsider = (await createCouple(t, { entitled: true })).first;
    await expect(send(outsider as unknown as Member, await fixArgs(p, couple.first))).rejects.toThrow(
      /42501.*active entitled couple access is required/,
    );

    await choose(p, couple.first, { enabled: false });
    await expect(call({})).rejects.toThrow(/42501.*location sharing must be enabled before updating location/);
  });

  test("rejects a user whose account is being deleted", async () => {
    const { t, p, couple } = await setup();
    await t.run((ctx) =>
      ctx.db.insert("account_deletion_jobs", {
        id: newUuid(),
        request_id: newUuid(),
        user_id: couple.first.userId,
        auth_provider: "apple",
        status: "ready_for_auth_delete",
        provider_revocation_status: "not_required",
        created_at: "2026-06-28T12:00:00.000Z",
        updated_at: "2026-06-28T12:00:00.000Z",
      }),
    );
    await expect(send(couple.first, await fixArgs(p, couple.first))).rejects.toThrow(/42501.*account deletion is in progress/);
  });
});

describe("update_location_sharing_preference", () => {
  test("turning sharing on tells the partner, and staying on or pausing does not", async () => {
    const p = await encryptedPair();
    const device = await addDevice(p.t, p.bob.userId);
    const startPushes = () =>
      p.t.run(async (ctx) =>
        (await ctx.db.query("notification_outbox").collect()).filter((row) => row.kind === "location_sharing_started"),
      );

    await choose(p, p.alice);
    const pushes = await startPushes();
    expect(pushes).toHaveLength(1);
    expect(pushes[0]).toMatchObject({
      recipient_user_id: p.bob.userId,
      target_device_id: device.id,
      apns_push_type: "alert",
      payload: {
        type: "location_sharing_started",
        couple_id: p.coupleId,
        actor_user_id: p.alice.userId,
        route: "us",
        deeplink: "paeonia://us",
      },
    });

    await choose(p, p.alice);
    await choose(p, p.alice, { pause: "2026-06-28T13:30:00.000Z" });
    expect(await startPushes()).toHaveLength(1);
    await p.t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("enabling stores the consent version and disabling removes the stored location", async () => {
    const { t, p, couple } = await setup();
    await seedLocation(t, couple, "2026-06-28T12:00:00.000Z");

    const [enabled] = await choose(p, couple.first);
    expect(enabled).toMatchObject({ is_enabled: true, disabled_at: null });
    const timestamp = await transactionClock(t);
    expect(enabled.enabled_at).toBe(timestamp("2026-06-28T12:30:00.000Z"));

    const [disabled] = await choose(p, couple.first, { enabled: false });
    expect(disabled).toMatchObject({ is_enabled: false, disabled_at: timestamp("2026-06-28T12:30:00.000Z") });
    expect(await latest(t)).toHaveLength(0);
    expect((await storedPreference(t, couple.coupleId, couple.first.userId))?.consent_version).toBe("location-sharing-v4");
  });

  test("turning sharing on needs this notice's signed approval", async () => {
    const { t, p, couple } = await setup();
    const unsigned = { ...operation(), p_couple_id: couple.coupleId, p_is_enabled: true, p_consent_version: "location-sharing-v4" };
    const enable = api.location.update_location_sharing_preference;
    await expect(couple.first.as.mutation(enable, unsigned)).rejects.toThrow(/42501/);
    await expect(couple.first.as.mutation(enable, { ...unsigned, p_consent_version: "location-sharing-v3" })).rejects.toThrow(/42501/);
    await expect(choose(p, couple.first, { overrides: { p_consent_version: "test-v1" } })).rejects.toThrow(/42501/);
    expect((await storedPreference(t, couple.coupleId, couple.first.userId))?.consent_version).toBeUndefined();
  });

  test("validates the request", async () => {
    const { couple } = await setup();
    const call = (overrides: Record<string, unknown>) =>
      couple.first.as.mutation(api.location.update_location_sharing_preference, {
        p_couple_id: couple.coupleId,
        p_is_enabled: true,
        p_consent_version: "v1",
        p_source: "settings_toggle",
        ...operation(),
        ...overrides,
      });
    await expect(call({ p_is_enabled: null })).rejects.toThrow(/23514.*location sharing state is required/);
    await expect(call({ p_consent_version: "  " })).rejects.toThrow(/location sharing consent version is required/);
    await expect(call({ p_consent_version: "x".repeat(81) })).rejects.toThrow(/location sharing consent version is required/);
    await expect(call({ p_source: "nope" })).rejects.toThrow(/location source is not supported/);
    await expect(call({ p_couple_id: newUuid() })).rejects.toThrow(/42501.*active entitled couple access is required/);
    await expect(call({ p_couple_id: "not-a-uuid" })).rejects.toThrow(/22P02/);
  });

  // Turning sharing off takes back a consent, so the paywall offers it to a couple without access.
  test("turning off needs only membership, and turning on needs access", async () => {
    const t = newTest();
    const couple = await createCouple(t, { entitled: false });
    await shareWithoutAccess(t, couple);
    await seedLocation(t, couple, "2026-06-28T12:00:00.000Z");
    const set = (user: TestCouple["first"], isEnabled: boolean) =>
      user.as.mutation(api.location.update_location_sharing_preference, {
        p_couple_id: couple.coupleId,
        p_is_enabled: isEnabled,
        p_consent_version: isEnabled ? "location-sharing-v4" : null,
        p_source: "settings_toggle",
        ...operation(),
      });

    const outsider = (await createCouple(t)).first;
    await expect(set(outsider, false)).rejects.toThrow(/42501.*active couple membership is required/);
    await expect(set(couple.first, true)).rejects.toThrow(/42501.*active entitled couple access is required/);
    expect(await latest(t)).toHaveLength(1);

    const [off] = await set(couple.first, false);
    expect(off).toMatchObject({ is_enabled: false });
    expect(await latest(t)).toHaveLength(0);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });
});

describe("get_own_location_sharing", () => {
  test("tells a member without access about their own sharing, and nobody else", async () => {
    const t = newTest();
    const couple = await createCouple(t, { entitled: false });
    await shareWithoutAccess(t, couple);
    const read = (user: TestCouple["first"]) => user.as.query(api.location.get_own_location_sharing, {});

    expect(await read(couple.first)).toEqual({
      couple_id: couple.coupleId, is_enabled: true, paused_until: null, choice_at: null, device_state_at: null,
    });
    expect(await read(couple.second)).toEqual({
      couple_id: couple.coupleId, is_enabled: false, paused_until: null, choice_at: null, device_state_at: null,
    });
    expect(await read(await createSignedInUser(t))).toBeNull();
    await expect(t.query(api.location.get_own_location_sharing, {})).rejects.toThrow(
      /42501.*authenticated user required/,
    );
  });
});

describe("report_location_device_state", () => {
  const report = (user: TestCouple["first"] | Member, coupleId: string, overrides: Record<string, unknown> = {}) =>
    user.as.mutation(api.location.report_location_device_state, {
      p_couple_id: coupleId,
      p_updates_while_closed: false,
      p_permission: "always",
      p_reported_at: "2026-06-28T12:29:00.000Z",
      ...overrides,
    });
  /** Turning background updates on is signed over the choice and device state the phone last saw. */
  async function turnOn(p: Pair, user: Member, overrides: Record<string, unknown> = {}) {
    const stored = await storedPreference(p.t, p.coupleId, user.userId);
    const args = {
      p_updates_while_closed: true,
      p_permission: "always" as const,
      p_reported_at: "2026-06-28T12:29:00.000Z",
      p_expected_choice_at: stored?.choice_at ?? null,
      p_expected_device_state_at: stored?.device_state_reported_at ?? null,
      ...overrides,
    };
    const facts = [
      Date.parse(args.p_reported_at as string),
      stored?.choice_at ? Date.parse(stored.choice_at) : "-",
      stored?.device_state_reported_at ? Date.parse(stored.device_state_reported_at) : "-",
      args.p_permission,
    ];
    const p_approval = await user.seal("location_background", user.userId, await sha256Hex(facts.join("\n")), "");
    return report(user, p.coupleId, { ...args, p_approval });
  }

  test("keeps the choice for a new sign-in, ignores older reports, and ends with sharing", async () => {
    const { t, p, couple } = await setup();
    const stored = () => storedPreference(t, couple.coupleId, couple.first.userId);

    expect(await turnOn(p, couple.first)).toMatchObject({ updates_while_closed: true });
    expect(await stored()).toMatchObject({
      updates_while_closed: true,
      location_permission: "always",
      device_state_reported_at: "2026-06-28T12:29:00.000Z",
    });

    // An older report arriving late changes nothing.
    expect(
      await turnOn(p, couple.first, { p_permission: "when_in_use", p_reported_at: "2026-06-28T12:28:00.000Z" }),
    ).toMatchObject({ updates_while_closed: true });
    expect((await stored())?.location_permission).toBe("always");

    // A phone after a new sign-in asks for the stored choice.
    expect(
      await report(couple.first, couple.coupleId, {
        p_updates_while_closed: null,
        p_permission: "when_in_use",
        p_reported_at: "2026-06-28T12:29:30.000Z",
      }),
    ).toMatchObject({ updates_while_closed: true });
    expect((await stored())?.location_permission).toBe("when_in_use");

    await choose(p, couple.first, { enabled: false });
    expect((await stored())?.updates_while_closed).toBe(false);

    // Turning sharing back on does not bring it back, and it cannot be on while sharing is off.
    await choose(p, couple.first);
    expect((await stored())?.updates_while_closed).toBe(false);
    await choose(p, couple.first, { enabled: false });
    expect(await turnOn(p, couple.first, { p_reported_at: "2026-06-28T12:34:00.000Z" })).toMatchObject({ updates_while_closed: false });
  });

  test("tells a phone when sharing was turned on, so an off on another phone also ends its own choice", async () => {
    const { p, couple } = await setup();
    const ask = async () =>
      (await report(couple.first, couple.coupleId, { p_updates_while_closed: null })).sharing_since;
    await choose(p, couple.first, { enabled: false });
    await choose(p, couple.first);
    const since = await ask();
    expect(since).toEqual(expect.any(String));
    vi.advanceTimersByTime(1000);
    await choose(p, couple.first, { pause: "2026-06-28T13:00:00.000Z" });
    expect(await ask()).toBe(since);
    await choose(p, couple.first, { enabled: false });
    expect(await ask()).toBeNull();
    await choose(p, couple.first);
    expect(await ask()).not.toBe(since);
  });

  test("turning background updates on needs a signed approval, and turning them off needs none", async () => {
    const { t, p, couple } = await setup();
    await expect(report(couple.first, couple.coupleId, { p_updates_while_closed: true })).rejects.toThrow(/42501/);
    expect((await storedPreference(t, couple.coupleId, couple.first.userId))?.updates_while_closed).toBe(false);
    await expect(report(couple.first, couple.coupleId, { p_approval: "p1.not-signed" })).rejects.toThrow(/42501/);
    expect(await turnOn(p, couple.first)).toMatchObject({ updates_while_closed: true });
    expect(await report(couple.first, couple.coupleId, { p_reported_at: "2026-06-28T12:29:30.000Z" })).toMatchObject({
      updates_while_closed: false,
    });
  });

  test("refuses people outside the couple and bad requests", async () => {
    const { t, couple } = await setup();
    const outsider = (await createCouple(t)).first;
    await expect(report(outsider, couple.coupleId)).rejects.toThrow(/42501.*active entitled couple access is required/);
    await expect(t.mutation(api.location.report_location_device_state, {
      p_couple_id: couple.coupleId,
      p_updates_while_closed: true,
      p_permission: "always",
      p_reported_at: "2026-06-28T12:29:00.000Z",
    })).rejects.toThrow(/42501.*authenticated user required/);
    await expect(report(couple.first, couple.coupleId, { p_reported_at: "2026-06-28T12:40:00.000Z" })).rejects.toThrow(
      /23514.*location device report time is out of range/,
    );
    expect((await storedPreference(t, couple.coupleId, couple.first.userId))?.location_permission).toBeUndefined();
  });

  test("refuses a couple without access", async () => {
    const t = newTest();
    const couple = await createCouple(t, { entitled: false });
    await expect(report(couple.first, couple.coupleId)).rejects.toThrow(/42501.*active entitled couple access is required/);
  });
});

describe("get_partner_location_visibility", () => {
  test("reports each state from disabled to visible and flags old locations as stale", async () => {
    const p = await encryptedPair();
    const { t, alice, bob, coupleId } = p;
    const read = (user: Member = alice, args: Record<string, unknown> = {}) =>
      user.as.query(api.location.get_partner_location_visibility, args);

    let [row] = await read();
    expect(row).toMatchObject({
      couple_id: coupleId,
      viewer_user_id: alice.userId,
      partner_user_id: bob.userId,
      visibility_state: "disabled",
      viewer_sharing_enabled: false,
      partner_sharing_enabled: false,
      partner_location_latitude: null,
    });

    await choose(p, alice);
    [row] = await read(alice, { p_couple_id: coupleId });
    expect(row).toMatchObject({ visibility_state: "not_sharing", viewer_sharing_enabled: true, partner_sharing_enabled: false });
    // Without a location, updated_at comes from stored rows, so it does not move with the clock.
    vi.setSystemTime(new Date("2026-06-28T13:30:00.000Z"));
    expect((await read(alice))[0].updated_at).toBe(row.updated_at);
    vi.setSystemTime(new Date("2026-06-28T12:30:00.000Z"));

    await choose(p, bob);
    [row] = await read();
    expect(row).toMatchObject({ visibility_state: "not_sharing", partner_sharing_enabled: true });

    const shown = await fixArgs(p, bob, "2026-06-28T12:00:00.000Z", { p_source: "manual_refresh" });
    await bob.as.mutation(api.location.update_latest_partner_location, shown);
    [row] = await read();
    expect(row).toMatchObject({
      visibility_state: "visible",
      partner_location_fix: { sealed_fix: shown.p_sealed_fix, user_id: bob.userId },
      partner_location_latitude: null,
      partner_location_longitude: null,
      partner_location_accuracy_m: null,
      partner_location_captured_at: "2026-06-28T12:00:00.000Z",
      partner_location_is_stale: false,
    });

    vi.setSystemTime(new Date("2026-06-29T12:00:01.000Z"));
    [row] = await read();
    expect(row.partner_location_is_stale).toBe(true);
  });

  test("returns relationship_ended after a break up and hides the relationship from outsiders", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    const outsider = (await createCouple(t)).first;
    await expect(outsider.as.query(api.location.get_partner_location_visibility, { p_couple_id: couple.coupleId })).rejects.toThrow(
      /42501.*relationship was not found/,
    );
    await t.run(async (ctx) => {
      const row = await ctx.db
        .query("couples")
        .withIndex("by_uuid", (q) => q.eq("id", couple.coupleId))
        .unique();
      await ctx.db.patch(row!._id, { status: "ended", ended_at: "2026-06-28T12:00:00.000Z" });
    });
    const [row] = await couple.first.as.query(api.location.get_partner_location_visibility, { p_couple_id: couple.coupleId });
    const timestamp = await transactionClock(t);
    expect(row).toMatchObject({
      visibility_state: "relationship_ended",
      viewer_sharing_enabled: false,
      partner_sharing_enabled: false,
      updated_at: timestamp("2026-06-28T12:30:00.000Z"),
    });
  });

  test("requires a signed-in user", async () => {
    const t = newTest();
    await expect(t.query(api.location.get_partner_location_visibility, {})).rejects.toThrow(/42501.*authenticated user required/);
  });
});

describe("pausing location sharing", () => {
  const PAUSE_END = "2026-06-28T13:30:00.000Z";

  const readVisibility = (user: Member, coupleId: string) =>
    user.as.query(api.location.get_partner_location_visibility, { p_couple_id: coupleId });
  /** Sends a position captured shortly after the last sharing choice, so it counts as part of this period. */
  const sendLocation = async (p: Pair, user: Member, capturedAt: string) => send(user, await fixArgs(p, user, capturedAt));

  test("a pause keeps sharing on, keeps the stored location, and refuses updates", async () => {
    const { t, p, couple } = await setup();
    await seedLocation(t, couple, "2026-06-28T12:00:00.000Z");

    const [paused] = await choose(p, couple.first, { pause: PAUSE_END });
    expect(paused).toMatchObject({ is_enabled: true, paused_until: PAUSE_END });
    expect(await latest(t)).toHaveLength(1);
    // Pausing is not turning sharing on again.
    const timestamp = await transactionClock(t);
    expect(paused.enabled_at).toBe(timestamp("2026-06-28T12:30:00.000Z"));

    await expect(sendLocation(p, couple.first, "2026-06-28T12:29:00.000Z")).rejects.toThrow(/42501.*location sharing is paused/);
    const [kept] = await latest(t);
    expect(kept.captured_at).toBe("2026-06-28T12:00:00.000Z");
  });

  test("the partner sees the last position and when it was taken, and nothing about the pause", async () => {
    const { t, p, couple } = await setup();
    await sendLocation(p, couple.second, "2026-06-28T12:20:00.000Z");
    await seedLocation(t, couple, "2026-06-28T12:00:00.000Z");
    await choose(p, couple.first, { pause: PAUSE_END });

    const [own] = await readVisibility(couple.first, couple.coupleId);
    expect(own).toMatchObject({
      visibility_state: "viewer_paused",
      viewer_sharing_enabled: true,
      viewer_paused_until: PAUSE_END,
      partner_location_latitude: null,
    });
    expect(own).not.toHaveProperty("partner_location_fix");
    const [seenByPartner] = await readVisibility(couple.second, couple.coupleId);
    expect(seenByPartner).toMatchObject({
      visibility_state: "visible",
      partner_sharing_enabled: true,
      viewer_paused_until: null,
      partner_location_fix: { sealed_fix: "fixture", user_id: couple.first.userId },
      partner_location_captured_at: "2026-06-28T12:00:00.000Z",
    });
    expect(JSON.stringify(seenByPartner)).not.toContain(PAUSE_END);
  });

  test("the map, status, clocks and morning letters read the same for a pause as for a phone without signal", async () => {
    // Two couples alike. In one, the phone loses its signal after the last position. In the other, the
    // person pauses and travels. The partner's phone then asks for the same. Three things differ and are
    // not here: a pause refuses the weather lookup, and the streak and a letter for the next meeting
    // follow the person's own clock.
    const partnerReads = async (pauses: boolean) => {
      vi.setSystemTime(new Date("2026-06-28T12:30:00.000Z"));
      const { t, p, couple } = await setup();
      const { first: away, second: partner } = couple;
      await addDevice(t, away.userId, { timeZone: "Europe/Oslo" });
      await addDevice(t, partner.userId, { timeZone: "America/New_York" });
      await sendLocation(p, partner, "2026-06-28T12:29:00.000Z");
      const fix = await fixArgs(p, away, "2026-06-28T12:29:30.000Z");
      await send(away, fix);
      const reads = async () => ({
        map: await readVisibility(partner, couple.coupleId),
        status: await partner.as.query(api.memberStatus.get_partner_status, {}),
        call: await partner.as.query(api.calls.get_call_context, {}),
        plans: (await partner.as.query(api.callPlans.get_call_plans, {})).partner_time_zone_id,
        letter: await partner.as.query(api.letters.get_letter_delivery_options, { p_now: "2026-06-28T12:30:00.000Z" }),
        lockScreen: await partner.as.query(api.widget.get_lock_screen_state, { p_now: "2026-06-28T12:30:00.000Z" }),
      });
      const before = await reads();
      vi.setSystemTime(new Date("2026-06-28T12:31:00.000Z"));
      if (pauses) {
        await choose(p, away, { pause: "2026-06-28T18:30:00.000Z" });
        await addDevice(t, away.userId, { timeZone: "Asia/Tokyo", lastSeenAt: "2026-06-28T12:31:00.000Z" });
      }
      const atOnce = await reads();
      vi.setSystemTime(new Date("2026-06-28T16:00:00.000Z"));
      return { before, atOnce, hoursLater: await reads() };
    };
    // Ids and sealed values differ between any two couples.
    const comparable = (value: unknown) => {
      const ids: string[] = [];
      return JSON.parse(JSON.stringify(value)
        .replace(/"p1\.[^"]+"/g, '"sealed"')
        .replace(/[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}/g, (id) => {
          if (!ids.includes(id)) ids.push(id);
          return `id-${ids.indexOf(id)}`;
        }));
    };

    const noSignal = comparable(await partnerReads(false));
    expect(noSignal.atOnce).toMatchObject({
      map: [{ visibility_state: "visible" }], call: { partner_time_zone_id: "Europe/Oslo" }, plans: "Europe/Oslo",
      status: { partner: { time_zone_id: "Europe/Oslo" } }, letter: { partner_time_zone_id: "Europe/Oslo" },
    });
    expect(comparable(await partnerReads(true))).toEqual(noSignal);
  });

  test("a pause changes nothing on the screen of a partner who doesn't share", async () => {
    const { p, couple } = await setup();
    await choose(p, couple.first);
    await choose(p, couple.second, { enabled: false });
    const before = await readVisibility(couple.second, couple.coupleId);
    vi.setSystemTime(new Date("2026-06-28T12:40:00.000Z"));
    await choose(p, couple.first, { pause: PAUSE_END });
    expect(await readVisibility(couple.second, couple.coupleId)).toEqual(before);
    await choose(p, couple.first, { enabled: false });
    expect(await readVisibility(couple.second, couple.coupleId)).not.toEqual(before);
  });

  test("a longer pause keeps the first time zone, and the end of a pause lets it go", async () => {
    const { t, p, couple } = await setup();
    const keptZone = async () => (await storedPreference(t, couple.coupleId, couple.first.userId))?.paused_time_zone_id;
    await addDevice(t, couple.first.userId, { timeZone: "Europe/Oslo" });
    await choose(p, couple.first, { pause: PAUSE_END });
    await addDevice(t, couple.first.userId, { timeZone: "Asia/Tokyo", lastSeenAt: "2026-06-28T12:31:00.000Z" });
    await choose(p, couple.first, { pause: "2026-06-28T18:30:00.000Z" });
    expect(await keptZone()).toBe("Europe/Oslo");
    await choose(p, couple.first);
    expect(await keptZone()).toBeUndefined();
    await choose(p, couple.first, { pause: PAUSE_END });
    expect(await keptZone()).toBe("Asia/Tokyo");
    vi.setSystemTime(new Date("2026-06-28T13:30:30.000Z"));
    await t.mutation(internal.location.resume_paused_location_sharing, {});
    expect(await keptZone()).toBeUndefined();
  });

  test("a pause needs sharing on and has a limit, and a pause that is already over does nothing", async () => {
    const { p, couple } = await setup();
    await expect(choose(p, couple.first, { enabled: false, pause: PAUSE_END })).rejects.toThrow(
      /23514.*can only be paused while it is on/,
    );
    await expect(choose(p, couple.first, { pause: "2026-07-01T12:31:00.000Z" })).rejects.toThrow(/23514.*pause is too long/);
    const [stale] = await choose(p, couple.first, { pause: "2026-06-28T12:00:00.000Z" });
    expect(stale.paused_until).toBeNull();
  });

  test("resuming early, turning sharing off, or turning it on again ends the pause", async () => {
    const { t, p, couple } = await setup();
    await choose(p, couple.first, { pause: PAUSE_END });
    const [resumed] = await choose(p, couple.first);
    expect(resumed).toMatchObject({ is_enabled: true, paused_until: null });
    expect((await storedPreference(t, couple.coupleId, couple.first.userId))?.paused_until).toBeUndefined();
    await sendLocation(p, couple.first, "2026-06-28T12:31:00.000Z");

    await choose(p, couple.first, { pause: PAUSE_END });
    const [off] = await choose(p, couple.first, { enabled: false });
    expect(off).toMatchObject({ is_enabled: false, paused_until: null });
    const [row] = await readVisibility(couple.first, couple.coupleId);
    expect(row.visibility_state).toBe("disabled");
  });

  test("the cron ends a pause that is over and wakes a phone that sends moves while closed", async () => {
    const { t, p, couple } = await setup();
    await addDevice(t, couple.first.userId);
    const preference = await storedPreference(t, couple.coupleId, couple.first.userId);
    await t.run((ctx) => ctx.db.patch(preference!._id, { updates_while_closed: true }));
    await choose(p, couple.first, { pause: PAUSE_END });

    // Still paused one minute before the end.
    vi.setSystemTime(new Date("2026-06-28T13:29:00.000Z"));
    expect(await t.mutation(internal.location.resume_paused_location_sharing, {})).toBe(0);
    expect((await storedPreference(t, couple.coupleId, couple.first.userId))?.paused_until).toBe(PAUSE_END);

    vi.setSystemTime(new Date("2026-06-28T13:30:30.000Z"));
    expect(await t.mutation(internal.location.resume_paused_location_sharing, {})).toBe(1);
    expect((await storedPreference(t, couple.coupleId, couple.first.userId))?.paused_until).toBeUndefined();
    const [row] = await readVisibility(couple.second, couple.coupleId);
    expect(row.visibility_state).toBe("not_sharing");

    const wake = (await t.run((ctx) => ctx.db.query("notification_outbox").collect())).filter(
      (outbox) => outbox.kind === "location_pause_ended",
    );
    expect(wake).toHaveLength(1);
    expect(wake[0]).toMatchObject({
      recipient_user_id: couple.first.userId,
      apns_push_type: "background",
      payload: { type: "location_pause_ended", couple_id: couple.coupleId },
    });
    expect(JSON.stringify(wake[0].payload)).not.toMatch(/latitude|longitude/);

    // A second run finds nothing, and no second push goes out.
    expect(await t.mutation(internal.location.resume_paused_location_sharing, {})).toBe(0);
    await sendLocation(p, couple.first, "2026-06-28T13:30:20.000Z");
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("a pause ends on time through its scheduled job and wakes the phone, without the cron", async () => {
    const { t, p, couple } = await setup();
    await addDevice(t, couple.first.userId);
    const preference = await storedPreference(t, couple.coupleId, couple.first.userId);
    await t.run((ctx) => ctx.db.patch(preference!._id, { updates_while_closed: true }));
    await choose(p, couple.first, { pause: "2026-06-28T13:00:00.000Z" });
    await choose(p, couple.first, { pause: PAUSE_END });
    const runUntil = async (time: string) => {
      await vi.advanceTimersByTimeAsync(Date.parse(time) - Date.now());
      await t.finishInProgressScheduledFunctions();
    };

    // The job of the first, shorter pause leaves the longer one alone.
    await runUntil("2026-06-28T13:29:59.999Z");
    expect((await storedPreference(t, couple.coupleId, couple.first.userId))?.paused_until).toBe(PAUSE_END);

    await runUntil(PAUSE_END);
    expect((await storedPreference(t, couple.coupleId, couple.first.userId))?.paused_until).toBeUndefined();
    const wake = (await t.run((ctx) => ctx.db.query("notification_outbox").collect())).filter(
      (outbox) => outbox.kind === "location_pause_ended",
    );
    expect(wake).toMatchObject([{ recipient_user_id: couple.first.userId, apns_push_type: "background" }]);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("the cron does not wake a phone that only sends while the app is open", async () => {
    const { t, p, couple } = await setup();
    await addDevice(t, couple.first.userId);
    await choose(p, couple.first, { pause: PAUSE_END });
    vi.setSystemTime(new Date("2026-06-28T13:31:00.000Z"));
    await t.mutation(internal.location.resume_paused_location_sharing, {});
    const wake = (await t.run((ctx) => ctx.db.query("notification_outbox").collect())).filter(
      (outbox) => outbox.kind === "location_pause_ended",
    );
    expect(wake).toHaveLength(0);
    expect((await storedPreference(t, couple.coupleId, couple.first.userId))?.paused_until).toBeUndefined();
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("the first update after the pause's time ends the pause without waiting for the cron", async () => {
    const { t, p, couple } = await setup();
    await choose(p, couple.first, { pause: PAUSE_END });
    vi.setSystemTime(new Date("2026-06-28T13:30:05.000Z"));
    const [stored] = await sendLocation(p, couple.first, "2026-06-28T13:30:02.000Z");
    expect(stored.user_id).toBe(couple.first.userId);
    expect((await storedPreference(t, couple.coupleId, couple.first.userId))?.paused_until).toBeUndefined();
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("people outside the couple and couples without access cannot pause or resume", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    const outsider = (await createCouple(t)).first;
    const setPause = (user: TestCouple["first"], coupleId: string, pausedUntil: string | null) =>
      user.as.mutation(api.location.update_location_sharing_preference, {
        p_couple_id: coupleId,
        p_is_enabled: true,
        p_consent_version: "location-sharing-v4",
        p_source: "settings_toggle",
        p_paused_until: pausedUntil,
        ...operation(),
      });
    await expect(setPause(outsider, couple.coupleId, PAUSE_END)).rejects.toThrow(
      /42501.*active entitled couple access is required/,
    );
    await expect(setPause(outsider, couple.coupleId, null)).rejects.toThrow(/42501/);
    const unentitled = await createCouple(t, { entitled: false });
    await expect(setPause(unentitled.first, unentitled.coupleId, PAUSE_END)).rejects.toThrow(
      /42501.*active entitled couple access is required/,
    );
    await expect(
      t.mutation(api.location.update_location_sharing_preference, {
        p_couple_id: couple.coupleId,
        p_is_enabled: true,
        p_consent_version: "v1",
        p_paused_until: PAUSE_END,
        ...operation(),
      }),
    ).rejects.toThrow(/42501.*authenticated user required/);
  });
});
