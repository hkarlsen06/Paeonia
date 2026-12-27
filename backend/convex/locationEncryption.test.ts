import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api, internal } from "./_generated/api";
import { encryptedPair, signingKey } from "./encryption.testHelpers";
import { sha256Hex } from "./lib/crypto";
import { requireSealed } from "./lib/encryption";
import { newUuid } from "./lib/ids";
import { endRelationshipForPair } from "./lib/relationshipEnd";
import { isBusyNow } from "./lib/talkStatus";
import { addMs, nowIso } from "./lib/time";
import { deliverDuePushes } from "./push.testing";
import schema from "./schema";
import { addDevice, createCouple, createSignedInUser, newTest, setLocationSharing, setSharesBattery, transactionIso, type TestConvex } from "./test.setup";

type Pair = Awaited<ReturnType<typeof encryptedPair>>;
type Member = Pair["alice"];
const now = "2027-01-04T12:00:00.000Z";
const minute = 60_000;
const sample = { latitude: 59.911491, longitude: 10.757933, accuracy_m: 7.25 };
const operation = () => ({
  p_client_operation_id: newUuid(), p_client_id: newUuid(), p_client_sequence: 1, p_local_created_at: nowIso(),
});

beforeEach(() => {
  vi.useFakeTimers();
  vi.setSystemTime(new Date(now));
});
afterEach(() => {
  vi.useRealTimers();
});

async function pair() {
  const p = await encryptedPair();
  for (const member of [p.alice, p.bob]) {
    await setLocationSharing(p.t, p.coupleId, member.userId, "on");
    await setSharesBattery(p.t, member.userId, true);
  }
  return p;
}

async function fix(p: Pair, owner: Member, capturedAt = nowIso()) {
  const op = operation();
  const value = await owner.seal("location_fix", owner.userId,
    `${op.p_client_operation_id}:${Date.parse(capturedAt)}`, JSON.stringify(sample).padEnd(192));
  return { p_couple_id: p.coupleId, p_sealed_fix: value, p_captured_at: capturedAt, ...op };
}

const move = (member: Member, args: Awaited<ReturnType<typeof fix>>) =>
  member.as.mutation(api.location.update_latest_partner_location, args);
const map = (p: Pair, member: Member) =>
  member.as.query(api.location.get_partner_location_visibility, { p_couple_id: p.coupleId });
const status = (member: Member) => member.as.query(api.memberStatus.get_partner_status, {});
const latest = (t: TestConvex) => t.run((ctx) => ctx.db.query("latest_partner_locations").collect());
const statusRows = (t: TestConvex) => t.run((ctx) => ctx.db.query("member_status").collect());

async function allStorage(t: TestConvex) {
  return t.run(async (ctx) => {
    const tables = Object.keys(schema.tables) as (keyof typeof schema.tables)[];
    const rows = await Promise.all(tables.map((table) => ctx.db.query(table).collect()));
    return JSON.stringify([rows, await ctx.db.system.query("_scheduled_functions").collect()]);
  });
}

describe("protected location", () => {
  test("every plaintext write is refused, enrolled or not", async () => {
    const t = newTest();
    const { first, coupleId } = await createCouple(t);
    await setLocationSharing(t, coupleId, first.userId, "on");
    await expect(first.as.mutation(api.location.update_latest_partner_location, {
      p_couple_id: coupleId, p_latitude: sample.latitude, p_longitude: sample.longitude, p_captured_at: now, ...operation(),
    })).rejects.toThrow(/42501/);
    await expect(first.as.mutation(api.location.update_location_sharing_preference, {
      p_couple_id: coupleId, p_is_enabled: true, p_consent_version: "location-sharing-v3", ...operation(),
    })).rejects.toThrow(/42501/);
    await expect(first.as.mutation(api.memberStatus.report_battery, {
      p_level: 47, p_charging: true, p_reported_at: now, p_device: "phone",
    })).rejects.toThrow(/42501/);
    await expect(first.as.mutation(api.memberStatus.set_shares_battery, { p_shares: true })).rejects.toThrow(/42501/);
    expect(await latest(t)).toHaveLength(0);
    expect(await statusRows(t)).toHaveLength(0);
    // Neither keys nor a phone are required to stop sharing.
    await expect(first.as.mutation(api.location.update_location_sharing_preference, {
      p_couple_id: coupleId, p_is_enabled: false, p_expected_owner_id: newUuid(), ...operation(),
    })).rejects.toThrow(/42501/);
    await first.as.mutation(api.location.update_location_sharing_preference, {
      p_couple_id: coupleId, p_is_enabled: false, p_expected_owner_id: first.userId, ...operation(),
    });
    await first.as.mutation(api.memberStatus.set_shares_battery, { p_shares: false });
  });

  test("rejects signed but unpadded payloads before they replace a usable reading", async () => {
    const p = await pair();
    const args = await fix(p, p.alice);
    const user = p.alice.userId;
    const revision = args.p_client_operation_id + ":" + Date.parse(args.p_captured_at);
    const short = await p.alice.seal("location_fix", user, revision, JSON.stringify(sample));
    await expect(move(p.alice, { ...args, p_sealed_fix: short })).rejects.toThrow(/42501/);
    await expect(p.alice.as.mutation(api.memberStatus.report_battery, {
      p_sealed_battery: await p.alice.seal("member_battery", user, Date.now() + ":phone", "{}"),
      p_device: "phone", p_reported_at: now,
    })).rejects.toThrow(/42501/);
    await expect(p.alice.as.mutation(api.memberStatus.set_talk_status, {
      p_sealed_talk: await p.alice.seal("member_talk", user, Date.now() + ":0", "{}"),
      p_set_at: now, p_quiet_through: "1970-01-01T00:00:00.000Z",
    })).rejects.toThrow(/42501/);
    expect(await latest(p.t)).toHaveLength(0);
    expect(await statusRows(p.t)).toHaveLength(0);
  });

  test("refuses legacy, mixed, mistimed, cross-author and revoked writes, including on replay", async () => {
    const p = await pair();
    const { alice, bob } = p;
    const args = await fix(p, alice);
    const clear = { p_latitude: sample.latitude, p_longitude: sample.longitude, p_accuracy_m: sample.accuracy_m };
    const { p_sealed_fix: _, ...meta } = args;
    await expect(alice.as.mutation(api.location.update_latest_partner_location, { ...meta, ...clear })).rejects.toThrow(/42501/);
    await expect(move(alice, { ...args, ...clear })).rejects.toThrow(/42501/);
    await expect(move(alice, { ...args, p_captured_at: addMs(now, minute) })).rejects.toThrow(/42501/);
    await expect(move(alice, { ...args, p_client_operation_id: newUuid() })).rejects.toThrow(/42501/);
    await expect(move(bob, args)).rejects.toThrow(/42501/);
    await expect(move(alice, { ...args, p_sealed_fix: args.p_sealed_fix.slice(0, -7) + "AAAAA==" })).rejects.toThrow(/42501/);
    expect(await latest(p.t)).toHaveLength(0);
    await move(alice, args);
    await p.t.run(async (ctx) => {
      const device = await ctx.db.query("encryption_devices").withIndex("by_uuid", q => q.eq("id", alice.deviceId)).unique();
      await ctx.db.patch(device!._id, { revoked_at: now });
    });
    await expect(move(alice, args)).rejects.toThrow(/42501/);
  });

  test("only the latest signed position survives, including all tables, jobs, later opt-out and retry", async () => {
    const p = await pair();
    const first = await fix(p, p.alice, addMs(now, -minute));
    const last = await fix(p, p.alice);
    await move(p.alice, first);
    const response = await move(p.alice, last);
    expect(await move(p.alice, first)).toEqual(response);
    expect(await move(p.alice, last)).toEqual(response);
    expect(await latest(p.t)).toMatchObject([{ sealed_fix: last.p_sealed_fix }]);
    const storage = await allStorage(p.t);
    expect(storage).not.toContain(first.p_sealed_fix);
    expect(storage.split(last.p_sealed_fix)).toHaveLength(2);
    expect(storage).not.toContain(String(sample.latitude));
    expect(storage).not.toContain(String(sample.longitude));
    expect(storage).not.toContain("look_up_weather");
    expect(await map(p, p.bob)).toMatchObject([{ visibility_state: "visible", partner_location_fix: {
      sealed_fix: last.p_sealed_fix, client_operation_id: last.p_client_operation_id,
    }, partner_location_latitude: null, partner_location_longitude: null, partner_location_accuracy_m: null }]);
    const stranger = await createSignedInUser(p.t);
    await expect(stranger.as.query(api.location.get_partner_location_visibility, { p_couple_id: p.coupleId })).rejects.toThrow(/42501/);
    await p.alice.as.mutation(api.location.update_location_sharing_preference, {
      p_couple_id: p.coupleId, p_is_enabled: false, ...operation(),
    });
    expect(await allStorage(p.t)).not.toContain(last.p_sealed_fix);
    await expect(move(p.alice, last)).rejects.toThrow(/42501/);
    expect(await map(p, p.bob)).toMatchObject([{ visibility_state: "not_sharing" }]);
  });

  test("a pause freezes the partner map, stops updates and weather lookups, and hides the partner from the person who paused", async () => {
    const p = await pair();
    const args = await fix(p, p.alice);
    await move(p.alice, args);
    await move(p.bob, await fix(p, p.bob));
    const lookup = () => p.bob.as.mutation(api.memberStatus.weather_position, { p_fix_id: args.p_client_operation_id });
    expect(await lookup()).toMatchObject({ sealed_fix: args.p_sealed_fix });
    expect((await status(p.bob)).partner).toMatchObject({ weather_fix_id: args.p_client_operation_id });
    const old = await map(p, p.bob);
    await addDevice(p.t, p.alice.userId, { timeZone: "Europe/Oslo" });
    await setLocationSharing(p.t, p.coupleId, p.alice.userId, "paused");
    expect(await map(p, p.bob)).toEqual(old);
    expect(await map(p, p.alice)).toMatchObject([{ visibility_state: "viewer_paused" }]);
    await expect(move(p.alice, args)).rejects.toThrow(/paused/);
    await expect(lookup()).rejects.toThrow(/53300/);
    expect((await status(p.bob)).partner).toMatchObject({ weather_fix_id: args.p_client_operation_id });
    expect((await status(p.alice)).partner).toMatchObject({ weather_fix_id: null });
    expect(await p.bob.as.mutation(api.memberStatus.weather_position, { p_fix_id: newUuid() })).toBeNull();
    vi.setSystemTime(new Date(addMs(now, 3 * 60 * minute)));
    expect(await lookup()).toBeNull();
  });

  test("a newer pin, either opt-out or a revoked source device prevents weather authorization", async () => {
    const p = await pair();
    const first = await fix(p, p.alice, addMs(now, -minute));
    await move(p.alice, first);
    const authorize = (id: string) => p.bob.as.mutation(api.memberStatus.weather_position, { p_fix_id: id });
    expect(await authorize(first.p_client_operation_id)).toMatchObject({ sealed_fix: first.p_sealed_fix });
    const replacement = await fix(p, p.alice);
    await move(p.alice, replacement);
    expect(await authorize(first.p_client_operation_id)).toBeNull();
    for (const viewer of [p.alice, p.bob]) {
      await setLocationSharing(p.t, p.coupleId, viewer.userId, "off");
      expect(await authorize(replacement.p_client_operation_id)).toBeNull();
      await setLocationSharing(p.t, p.coupleId, viewer.userId, "on");
    }
    await p.t.run(async ctx => {
      const device = await ctx.db.query("encryption_devices").withIndex("by_uuid", q => q.eq("id", p.alice.deviceId)).unique();
      await ctx.db.patch(device!._id, { revoked_at: now });
    });
    await expect(authorize(replacement.p_client_operation_id)).rejects.toThrow(/42501/);
  });

  test("the Lock Screen shows no partner, distance, battery or weather from a stored fix or reading", async () => {
    const p = await pair();
    await move(p.alice, await fix(p, p.alice));
    await move(p.bob, await fix(p, p.bob));
    await p.alice.as.mutation(api.memberStatus.report_battery, {
      p_device: "phone", p_reported_at: now,
      p_sealed_battery: await p.alice.seal("member_battery", p.alice.userId, `${Date.parse(now)}:phone`,
        '{"level":47,"charging":true}'.padEnd(64)),
    });
    expect(await p.bob.as.query(api.widget.get_lock_screen_state, { p_now: now })).toMatchObject({
      distance: null, battery: null, weather: null, partner: null,
    });
  });
});

describe("protected status", () => {
  test("the signed battery keeps phone precedence, disappears on opt-out and never reveals device contents", async () => {
    const p = await pair();
    const report = async (device: "phone" | "pad", at: string) => ({
      p_device: device, p_reported_at: at, p_sealed_battery: await p.alice.seal(
        "member_battery", p.alice.userId, `${Date.parse(at)}:${device}`, '{"level":47,"charging":true}'.padEnd(64)),
    });
    const args = await report("phone", now);
    const plain = { p_level: 47, p_charging: true, p_device: "phone" as const, p_reported_at: now };
    await expect(p.alice.as.mutation(api.memberStatus.report_battery, plain)).rejects.toThrow(/42501/);
    await expect(p.alice.as.mutation(api.memberStatus.report_battery, { ...plain, ...args })).rejects.toThrow(/42501/);
    await expect(p.bob.as.mutation(api.memberStatus.report_battery, args)).rejects.toThrow(/42501/);
    await expect(p.alice.as.mutation(api.memberStatus.report_battery, { ...args, p_device: "pad" })).rejects.toThrow(/42501/);
    expect(await p.alice.as.mutation(api.memberStatus.report_battery, args)).toMatchObject({ stored: true });
    expect(await p.alice.as.mutation(api.memberStatus.report_battery, await report("pad", addMs(now, minute))))
      .toMatchObject({ stored: false });
    expect((await status(p.bob)).partner).toMatchObject({
      battery: null, sealed_battery: { value: args.p_sealed_battery }, weather: null,
    });
    expect(JSON.stringify(await status(p.bob))).not.toContain("charging");
    await p.alice.as.mutation(api.memberStatus.set_shares_battery, { p_shares: false });
    expect(await p.alice.as.mutation(api.memberStatus.report_battery, args)).toEqual({ stored: false, shares_battery: false });
    expect(await allStorage(p.t)).not.toContain(args.p_sealed_battery);
    expect(await statusRows(p.t)).toEqual([]);
  });

  test.each([true, false])("the real push queue follows the encrypted recipient's quiet window, busy = %s", async busy => {
    const p = await pair();
    await addDevice(p.t, p.alice.userId, { timeZone: "UTC" });
    const quiet = busy ? addMs(now, 3_600_000) : "1970-01-01T00:00:00.000Z";
    const value = await p.alice.seal("member_talk", p.alice.userId, Date.now() + ":" + Date.parse(quiet),
      JSON.stringify({ busy, busy_until: busy ? quiet : null, source: "manual" }).padEnd(128));
    await p.alice.as.mutation(api.memberStatus.set_talk_status, {
      p_sealed_talk: value, p_set_at: now, p_quiet_through: quiet,
    });
    await p.bob.as.mutation(api.talk.ask_to_talk, { p_message_id: newUuid() });
    const push = (await deliverDuePushes(p.t)).find(item => item.payload.type === "talk_asked");
    expect(push).toMatchObject({ deliver_quietly: busy });
    expect(JSON.stringify(push)).not.toMatch(/quiet_through|manual|focus|sealed_talk|First Partner|Second Partner/);
    expect(JSON.stringify(push)).not.toContain(value);
  });

  test("signed talk status preserves passive alerts and compares the previous change without exposing its source", async () => {
    const p = await pair();
    const until = addMs(now, 3_600_000);
    const report = async (at: string, quiet: string, previous: string | null) => ({
      p_set_at: at, p_quiet_through: quiet, p_expected_set_at: previous,
      p_sealed_talk: await p.alice.seal("member_talk", p.alice.userId, `${Date.parse(at)}:${Date.parse(quiet)}`,
        JSON.stringify({ busy: quiet === until, busy_until: quiet === until ? until : null, source: "manual" }).padEnd(128)),
    });
    const args = await report(now, until, null);
    const busy = (at: string) => p.t.run(ctx => isBusyNow(ctx, p.alice.userId, at));
    await expect(p.alice.as.mutation(api.memberStatus.set_talk_status, { ...args, p_quiet_through: now })).rejects.toThrow(/42501/);
    await p.alice.as.mutation(api.memberStatus.set_talk_status, args);
    expect(await p.alice.as.query(api.memberStatus.get_own_talk_status, {})).toMatchObject({
      user_id: p.alice.userId, couple_id: p.coupleId, sealed_talk: { value: args.p_sealed_talk, quiet_through: until },
    });
    expect(await p.bob.as.query(api.memberStatus.get_own_talk_status, {})).toMatchObject({
      user_id: p.bob.userId, couple_id: p.coupleId, sealed_talk: null,
    });
    expect(await busy(now)).toBe(true);
    expect(await busy(until)).toBe(false);
    expect((await status(p.bob)).partner).toMatchObject({ sealed_talk: { value: args.p_sealed_talk } });
    expect(JSON.stringify(await statusRows(p.t))).not.toMatch(/"busy"|"manual"|"focus"/);
    const next = addMs(now, minute);
    const free = await report(next, "1970-01-01T00:00:00.000Z", null);
    await expect(p.alice.as.mutation(api.memberStatus.set_talk_status, free)).rejects.toThrow(/40001/);
    await p.alice.as.mutation(api.memberStatus.set_talk_status, { ...free, p_expected_set_at: now });
    await p.alice.as.mutation(api.memberStatus.set_talk_status, args);
    expect(await busy(next)).toBe(false);
    expect(await allStorage(p.t)).not.toContain(args.p_sealed_talk);
  });
});

async function waiting(p: Pair, since: string, author = p.alice, recipient = p.bob) {
  const id = newUuid();
  const revision = newUuid();
  const body = await author.seal("letter_body", id, revision, "synthetic", "g");
  const template = await author.seal("letter_template", id, revision, "miss_you".padEnd(16), "g");
  const doc = await p.t.run(ctx => ctx.db.insert("letters", {
    id, couple_id: p.coupleId, author_user_id: author.userId, recipient_user_id: recipient.userId,
    body, sealed_template: template, content_revision: revision, state: "sealed", delivery_kind: "together",
    moderation_status: "visible", waits_since: since, created_at: since,
  }));
  return () => p.t.run(async ctx => (await ctx.db.get(doc))?.state);
}

async function proof(p: Pair, owner: Member, own: string, other: string) {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(own + "\n" + other));
  const hash = Array.from(new Uint8Array(digest), byte => byte.toString(16).padStart(2, "0")).join("");
  const sealed = await owner.seal("location_meeting", owner.userId, `${hash}:${Date.now()}`, "");
  return { p_couple_id: p.coupleId, p_confirmed_at: nowIso(), p_assertion: sealed };
}

async function encounter(partnerAge = minute, authorAge = 0) {
  const p = await pair();
  const state = await waiting(p, addMs(now, -2 * 3_600_000));
  const own = await fix(p, p.alice, addMs(now, -authorAge));
  const other = await fix(p, p.bob, await transactionIso(p.t, -partnerAge));
  await move(p.bob, other);
  const response = await move(p.alice, own);
  const args = await proof(p, p.alice, own.p_sealed_fix, other.p_sealed_fix);
  const confirm = () => p.alice.as.mutation(api.location.confirm_meeting, args);
  return { ...p, own, other, response, args, confirm, state };
}

describe("location-triggered delivery", () => {
  test("the composer gets only both signed positions while its viewer can see the map", async () => {
    const p = await pair();
    const options = () => p.alice.as.query(api.location.get_meeting_positions, {});
    expect(await options()).toBeNull();
    const own = await fix(p, p.alice);
    const other = await fix(p, p.bob);
    await move(p.alice, own);
    expect(await options()).toBeNull();
    await move(p.bob, other);
    const both = await options();
    expect(both).toMatchObject({
      author: { sealed_fix: own.p_sealed_fix }, partner: { sealed_fix: other.p_sealed_fix },
    });
    expect(JSON.stringify(both)).not.toMatch(/latitude|longitude|accuracy_m/);
    await setLocationSharing(p.t, p.coupleId, p.bob.userId, "paused");
    expect(await options()).toEqual(both);
    expect(await p.bob.as.query(api.location.get_meeting_positions, {})).toBeNull();
    await setLocationSharing(p.t, p.coupleId, p.bob.userId, "off");
    expect(await options()).toBeNull();
  });

  test("relationship end erases both positions and statuses and rejects a pending proof", async () => {
    const p = await encounter();
    for (const member of [p.alice, p.bob]) {
      const battery = await member.seal("member_battery", member.userId, Date.now() + ":phone",
        '{"level":50,"charging":false}'.padEnd(64));
      await member.as.mutation(api.memberStatus.report_battery, {
        p_device: "phone", p_reported_at: now, p_sealed_battery: battery,
      });
    }
    expect(await statusRows(p.t)).toHaveLength(2);
    await p.t.run(ctx => endRelationshipForPair(ctx, p.pairId, p.alice.userId, "user_left"));
    expect(await latest(p.t)).toHaveLength(0);
    expect(await statusRows(p.t)).toHaveLength(0);
    await expect(p.confirm()).rejects.toThrow(/42501/);
    await expect(move(p.bob, p.other)).rejects.toThrow(/42501/);
    await expect(p.bob.as.query(api.location.get_meeting_positions, {})).rejects.toThrow(/42501/);
    await expect(p.bob.as.query(api.memberStatus.get_own_talk_status, {})).rejects.toThrow(/42501/);
    expect(await p.state()).toBe("sealed");
  });

  test("the author signs both current fixes, never a recipient action, a new letter or a together-day history", async () => {
    const p = await encounter();
    expect(p.response).toMatchObject([{ meeting_partner: { sealed_fix: p.other.p_sealed_fix } }]);
    expect(await p.state()).toBe("sealed");
    const otherWay = await waiting(p, addMs(now, -minute), p.bob, p.alice);
    await expect(p.bob.as.mutation(api.location.confirm_meeting, p.args)).rejects.toThrow(/42501/);
    await expect(p.alice.as.mutation(api.location.confirm_meeting, { ...p.args, p_assertion: p.own.p_sealed_fix }))
      .rejects.toThrow(/42501/);
    expect(await p.state()).toBe("sealed");
    await p.confirm();
    expect(await p.state()).toBe("delivered");
    expect(await otherWay()).toBe("sealed");
    const later = await waiting(p, now);
    await p.confirm();
    expect(await later()).toBe("sealed");
    expect(await p.t.run(ctx => ctx.db.query("together_days").collect())).toHaveLength(0);
    expect(await allStorage(p.t)).not.toContain(p.args.p_assertion);
  });

  test("a different approved device of the author cannot confirm this phone's meeting", async () => {
    const p = await encounter();
    const { userId, archiveId, root } = p.alice;
    const second = await signingKey();
    const deviceId = newUuid();
    const agreement = (await signingKey()).publicKey;
    const certificate = await root.sign(["device1", userId, archiveId, deviceId, second.publicKey, agreement].join("."));
    await p.t.run(ctx => ctx.db.insert("encryption_devices", {
      id: deviceId, user_id: userId, archive_id: archiveId, signing_key: second.publicKey,
      agreement_key: agreement, certificate, created_at: now,
    }));
    const fields = p.args.p_assertion.split(".").slice(0, -1);
    fields[5] = deviceId;
    const unsigned = fields.join(".");
    const assertion = unsigned + "." + await second.sign(unsigned);
    // First establish that this device's signature alone passes the independent server verifier.
    const valid = await p.t.run(ctx => requireSealed(ctx, assertion, {
      userId, coupleId: p.coupleId, kind: "location_meeting", object: userId, revision: fields[9],
      audience: "s", maxBytes: 0,
    }));
    expect(valid.device).toBe(deviceId);
    await expect(p.alice.as.mutation(api.location.confirm_meeting, { ...p.args, p_assertion: assertion }))
      .rejects.toThrow(/42501/);
    expect(await p.state()).toBe("sealed");
    await p.confirm();
    expect(await p.state()).toBe("delivered");
  });

  test("retrying an old upload cannot pair it with a later recipient move", async () => {
    const p = await encounter();
    vi.setSystemTime(new Date(addMs(now, 10_000)));
    const replacement = await fix(p, p.bob);
    await move(p.bob, replacement);
    const retry = await move(p.alice, p.own);
    expect(retry).toMatchObject([{ meeting_partner: null }]);
    const swapped = await proof(p, p.alice, p.own.p_sealed_fix, replacement.p_sealed_fix);
    await expect(p.alice.as.mutation(api.location.confirm_meeting, swapped)).rejects.toThrow(/42501/);
    expect(await p.state()).toBe("sealed");
    vi.setSystemTime(new Date(addMs(now, 20_000)));
    const fresh = await fix(p, p.alice);
    await move(p.alice, fresh);
    const valid = await proof(p, p.alice, fresh.p_sealed_fix, replacement.p_sealed_fix);
    await p.alice.as.mutation(api.location.confirm_meeting, valid);
    expect(await p.state()).toBe("delivered");
  });

  test("a new conflicting fix invalidates an old assertion", async () => {
    const p = await encounter();
    await move(p.bob, await fix(p, p.bob));
    await expect(p.confirm()).rejects.toThrow(/42501/);
    expect(await p.state()).toBe("sealed");
  });

  test.each(["alice", "bob"] as const)("a pause by %s while confirming prevents delivery", async who => {
    const p = await encounter();
    await setLocationSharing(p.t, p.coupleId, p[who].userId, "paused");
    await p.confirm();
    expect(await p.state()).toBe("sealed");
  });

  test("an offline partner may have a recent fix, but old fixes or delayed assertions cannot deliver", async () => {
    const recent = await encounter(12 * 3_600_000);
    await recent.confirm();
    expect(await recent.state()).toBe("delivered");
    for (const [partnerAge, authorAge] of [[12 * 3_600_000 + 1, 0], [0, 3_600_001]]) {
      const p = await encounter(partnerAge, authorAge);
      await p.confirm();
      expect(await p.state()).toBe("sealed");
    }
    const delayed = await encounter();
    vi.setSystemTime(new Date(addMs(now, 3 * minute)));
    await delayed.confirm();
    expect(await delayed.state()).toBe("sealed");
  });

  test("without a meeting assertion the planned visit still delivers on the recipient's evening", async () => {
    const p = await pair();
    const state = await waiting(p, now);
    await p.t.run(ctx => ctx.db.insert("visits", {
      id: newUuid(), couple_id: p.coupleId, created_by_user_id: p.alice.userId, last_edited_by_user_id: p.alice.userId,
      start_date: "2027-01-07", end_date: "2027-01-08", together_from: "2027-01-04", first_day_set_at: now,
      created_at: now, updated_at: now,
    }));
    vi.setSystemTime(new Date("2027-01-07T19:59:59.999Z"));
    await p.t.mutation(internal.letters.sweep_letters_for_visits, {});
    expect(await state()).toBe("sealed");
    vi.setSystemTime(new Date("2027-01-07T20:00:00.000Z"));
    await p.t.mutation(internal.letters.sweep_letters_for_visits, {});
    expect(await state()).toBe("delivered");
  });
});

function grant(
  p: Pair, at = nowIso(), expected?: string, pause?: string,
  phone: { p_client_id?: string; p_client_sequence?: number } = {},
) {
  const args = {
    ...operation(), ...phone, p_couple_id: p.coupleId, p_is_enabled: true, p_source: "settings_toggle",
    p_consent_version: "location-sharing-v4", p_local_created_at: at, p_expected_choice_at: expected ?? null,
    p_paused_until: pause ?? null,
  };
  const approval = async () => {
    const facts = [
      args.p_client_operation_id, args.p_client_id, String(args.p_client_sequence), Date.parse(at),
      expected ? Date.parse(expected) : "-", pause ? Date.parse(pause) : "-", args.p_source, args.p_consent_version,
    ];
    return p.alice.seal("location_consent", p.alice.userId, await sha256Hex(facts.join("\n")), "");
  };
  return { args, approval };
}

describe("protected consent", () => {
  test("a signed choice from the earlier location notice cannot turn sharing back on", async () => {
    const p = await encryptedPair();
    const old = grant(p);
    old.args.p_consent_version = "location-sharing-v3";
    await expect(p.alice.as.mutation(api.location.update_location_sharing_preference, {
      ...old.args, p_approval: await old.approval(),
    })).rejects.toThrow(/42501/);
  });

  test("a login and a valid signature for another action cannot enable sharing or background updates", async () => {
    const p = await encryptedPair();
    const start = grant(p);
    const save = api.location.update_location_sharing_preference;
    await expect(p.alice.as.mutation(save, start.args)).rejects.toThrow(/42501/);
    const approval = await start.approval();
    const send = { ...start.args, p_approval: approval };
    await expect(p.alice.as.mutation(save, { ...send, p_consent_version: "another" })).rejects.toThrow(/42501/);
    await expect(p.bob.as.mutation(save, send)).rejects.toThrow(/42501/);
    await expect(p.alice.as.mutation(save, { ...send, p_local_created_at: addMs(now, 1) })).rejects.toThrow(/42501/);
    await expect(p.alice.as.mutation(save, { ...send, p_paused_until: addMs(now, minute) })).rejects.toThrow(/42501/);
    expect(await p.alice.as.mutation(save, send)).toMatchObject([{ is_enabled: true }]);
    const choice = (await p.alice.as.query(api.location.get_own_location_sharing, {}))!.choice_at!;
    const background = {
      p_couple_id: p.coupleId, p_updates_while_closed: true, p_reported_at: addMs(choice, 1),
      p_permission: "always" as const, p_expected_choice_at: choice,
    };
    const device = api.location.report_location_device_state;
    await expect(p.alice.as.mutation(device, background)).rejects.toThrow(/42501/);
    await expect(p.alice.as.mutation(device, { ...background, p_approval: approval })).rejects.toThrow(/42501/);
    const key = await sha256Hex([Date.parse(background.p_reported_at), Date.parse(choice), "-", "always"].join("\n"));
    const proof = await p.alice.seal("location_background", p.alice.userId, key, "");
    expect(await p.alice.as.mutation(device, { ...background, p_approval: proof })).toMatchObject({ updates_while_closed: true });
  });

  test("turning background updates off invalidates an old permission without cancelling a concurrent pause", async () => {
    const p = await pair();
    const until = addMs(now, 30 * minute);
    const pause = grant(p, now, undefined, until);
    const pending = { ...pause.args, p_approval: await pause.approval() };
    const at = addMs(now, minute);
    const prior = {
      p_couple_id: p.coupleId, p_reported_at: at, p_permission: "always" as const, p_updates_while_closed: true,
      p_approval: await p.alice.seal("location_background", p.alice.userId,
        await sha256Hex([Date.parse(at), "-", "-", "always"].join("\n")), ""),
    };
    const report = api.location.report_location_device_state;
    await p.alice.as.mutation(report, {
      p_couple_id: p.coupleId, p_updates_while_closed: false, p_reported_at: now, p_permission: "always",
    });
    expect(await p.alice.as.mutation(report, prior)).toMatchObject({ updates_while_closed: false });
    const answer = await p.alice.as.mutation(api.location.update_location_sharing_preference, pending);
    expect(answer).toMatchObject([{ paused_until: until }]);
  });

  test("a late signed grant cannot restart sharing, even from a fast clock, and old positions cannot reappear", async () => {
    const p = await encryptedPair();
    const save = api.location.update_location_sharing_preference;
    const start = grant(p);
    const early = { ...start.args, p_approval: await start.approval() };
    await p.alice.as.mutation(save, early);
    const old = await fix(p, p.alice, addMs(now, minute));
    await move(p.alice, old);
    const original = (await p.alice.as.query(api.location.get_own_location_sharing, {}))!.choice_at!;
    const delayed = grant(p, addMs(now, 2 * minute), original);
    const packet = { ...delayed.args, p_approval: await delayed.approval() };
    vi.setSystemTime(new Date(addMs(now, 1_000)));
    await p.alice.as.mutation(save, { p_couple_id: p.coupleId, p_is_enabled: false, ...operation() });
    expect(await p.alice.as.mutation(save, packet)).toMatchObject([{ is_enabled: false }]);
    expect(await p.alice.as.mutation(save, early)).toMatchObject([{ is_enabled: false }]);
    await expect(p.alice.as.mutation(save, { ...packet, p_expected_choice_at: nowIso() })).rejects.toThrow(/42501/);
    expect(await p.alice.as.query(api.location.get_own_location_sharing, {})).toMatchObject({ is_enabled: false });
    const stopped = (await p.alice.as.query(api.location.get_own_location_sharing, {}))!.choice_at!;
    const current = grant(p, addMs(now, 3 * minute), stopped);
    vi.setSystemTime(new Date(addMs(now, 3 * minute)));
    await p.alice.as.mutation(save, { ...current.args, p_approval: await current.approval() });
    await expect(move(p.alice, old)).rejects.toThrow(/23514/);
    expect(await latest(p.t)).toEqual([]);
    await move(p.alice, await fix(p, p.alice));
    expect(await latest(p.t)).toHaveLength(1);
  });

  test("a phone's own later off or pause wins over an earlier choice still in its queue", async () => {
    const p = await encryptedPair();
    const save = api.location.update_location_sharing_preference;
    const read = async () => (await p.alice.as.query(api.location.get_own_location_sharing, {}))!;
    const phone = newUuid();
    const queued = async (sequence: number, at: string, expected?: string | null, pause?: string) => {
      const choice = grant(p, at, expected ?? undefined, pause, { p_client_id: phone, p_client_sequence: sequence });
      return { ...choice.args, p_approval: await choice.approval() };
    };
    await p.alice.as.mutation(save, await queued(1, now));
    const until = addMs(now, 60 * minute);
    await p.alice.as.mutation(save, await queued(2, now, (await read()).choice_at, until));

    // The clock is three minutes fast. Off goes out from the paywall while the resume still waits,
    // and 1.0 and 1.1 read the version to expect only when they send.
    const off = { p_couple_id: p.coupleId, p_is_enabled: false, ...operation(), p_client_id: phone, p_client_sequence: 4 };
    await p.alice.as.mutation(save, off);
    const resume = await queued(3, addMs(now, 3 * minute), (await read()).choice_at);
    expect(await p.alice.as.mutation(save, resume)).toMatchObject([{ is_enabled: false }]);
    expect(await read()).toMatchObject({ is_enabled: false });

    // The next tap on the same phone still turns sharing on, and a new installation starts over.
    expect(await p.alice.as.mutation(save, await queued(5, addMs(now, 3 * minute), (await read()).choice_at)))
      .toMatchObject([{ is_enabled: true }]);
    await p.alice.as.mutation(save, { ...off, ...operation() });
    const reinstalled = grant(p, addMs(now, minute), (await read()).choice_at!);
    expect(await p.alice.as.mutation(save, { ...reinstalled.args, p_approval: await reinstalled.approval() }))
      .toMatchObject([{ is_enabled: true }]);
  });

  test("the person's own phones learn which choice they are looking at, and the partner's phone doesn't", async () => {
    const p = await encryptedPair();
    const save = api.location.update_location_sharing_preference;
    const seen = async (user: Pair["alice"]) =>
      (await user.as.query(api.location.get_partner_location_visibility, { p_couple_id: p.coupleId }))[0]!;
    expect((await seen(p.alice)).viewer_choice_at).toBe("-");
    const until = addMs(now, 30 * minute);
    const pause = grant(p, now, undefined, until);
    const [answer] = await p.alice.as.mutation(save, { ...pause.args, p_approval: await pause.approval() });
    const own = await p.alice.as.query(api.location.get_own_location_sharing, {});
    expect(own).toMatchObject({ is_enabled: true, paused_until: until });
    expect(answer!.choice_at).toBe(own!.choice_at);
    expect((await seen(p.alice)).viewer_choice_at).toBe(own!.choice_at);
    expect((await seen(p.bob)).viewer_choice_at).toBe("-");
  });

  test("the answer says whether a choice came right after the one the person saw, also when an off is sent again", async () => {
    const p = await encryptedPair();
    const save = api.location.update_location_sharing_preference;
    const on = async (expected?: string) => {
      vi.setSystemTime(new Date(addMs(nowIso(), 1_000)));
      const choice = grant(p, nowIso(), expected);
      return (await p.alice.as.mutation(save, { ...choice.args, p_approval: await choice.approval() }))[0]!;
    };
    const off = (seen?: string) => ({
      p_couple_id: p.coupleId, p_is_enabled: false, ...operation(), ...(seen ? { p_expected_choice_at: seen } : {}),
    });
    const first = await on();
    expect(first).toMatchObject({ follows_expected_choice: true });
    const stop = off(first.choice_at!);
    const [stopped] = await p.alice.as.mutation(save, stop);
    expect(stopped).toMatchObject({ is_enabled: false, follows_expected_choice: true });
    // The answer was lost and nothing has happened since.
    expect(await p.alice.as.mutation(save, stop)).toEqual([stopped]);

    // Another phone's off came first. This one still counts, and says that it did not follow what was seen.
    const second = await on(stopped!.choice_at!);
    await p.alice.as.mutation(save, off());
    const late = off(second.choice_at!);
    expect(await p.alice.as.mutation(save, late)).toMatchObject([{ is_enabled: false, follows_expected_choice: false }]);
    // 1.0 and 1.1 don't say what the person saw, and a choice that has been replaced is nobody's to follow.
    await on((await p.alice.as.query(api.location.get_own_location_sharing, {}))!.choice_at!);
    expect(await p.alice.as.mutation(save, off())).toMatchObject([{ is_enabled: false, follows_expected_choice: false }]);
    expect(await p.alice.as.mutation(save, stop)).toMatchObject([{ is_enabled: false, follows_expected_choice: false }]);
  });

  test("resuming requires a new approval and a fix captured during a pause stays excluded", async () => {
    const p = await pair();
    const save = api.location.update_location_sharing_preference;
    const until = addMs(now, 30 * minute);
    const pause = grant(p, now, undefined, until);
    const paused = { ...pause.args, p_approval: await pause.approval() };
    await p.alice.as.mutation(save, paused);
    await expect(p.alice.as.mutation(save, { ...paused, p_paused_until: null })).rejects.toThrow(/42501/);
    const during = await fix(p, p.alice, addMs(now, minute));
    vi.setSystemTime(new Date(addMs(now, 5 * minute)));
    const previous = (await p.alice.as.query(api.location.get_own_location_sharing, {}))!.choice_at!;
    const resume = grant(p, nowIso(), previous);
    await p.alice.as.mutation(save, { ...resume.args, p_approval: await resume.approval() });
    await expect(move(p.alice, during)).rejects.toThrow(/23514/);
    await move(p.alice, await fix(p, p.alice, addMs(nowIso(), 1_000)));
    expect(await latest(p.t)).toHaveLength(1);
  });

  test("a later battery opt-out wins over a delayed signed opt-in", async () => {
    const p = await pair();
    const toggle = api.memberStatus.set_shares_battery;
    const change = async (previous: string | null) => {
      const rev = await sha256Hex([Date.now(), previous ? Date.parse(previous) : "-"].join("\n"));
      const proof = await p.alice.seal("member_battery_consent", p.alice.userId, rev, "");
      return { p_shares: true, p_choice_at: nowIso(), p_expected_choice_at: previous, p_approval: proof };
    };
    const late = await change(null);
    const old = {
      p_device: "phone" as const, p_reported_at: now,
      p_sealed_battery: await p.alice.seal("member_battery", p.alice.userId, Date.now() + ":phone",
        '{"level":40,"charging":true}'.padEnd(64)),
    };
    await p.alice.as.mutation(api.memberStatus.report_battery, old);
    await p.alice.as.mutation(toggle, { p_shares: false });
    await expect(p.alice.as.mutation(toggle, { p_shares: true })).rejects.toThrow(/42501/);
    await expect(p.alice.as.mutation(toggle, late)).rejects.toThrow(/40001/);
    expect((await status(p.alice)).shares_battery).toBe(false);
    const current = await p.alice.as.query(api.memberStatus.get_battery_choice, {});
    vi.setSystemTime(new Date(addMs(now, minute)));
    expect(await p.alice.as.mutation(toggle, await change(current.choice_at))).toEqual({ shares_battery: true });
    expect(await p.alice.as.mutation(api.memberStatus.report_battery, old)).toMatchObject({ stored: false });
    expect(await statusRows(p.t)).toHaveLength(0);
  });
});
