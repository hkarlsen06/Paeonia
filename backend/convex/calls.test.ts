import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
// Voice and video calls: who may do what, every call state in docs/features/calling.md, and what an
// ended call leaves in the couple chat.
import { api, internal } from "./_generated/api";
import type { ApnsSendRequest, ApnsSendResult } from "./lib/apns";
import { currentQuestionFor, seedCatalog, textQuestions } from "./daily.setup";
import { enrollPair, unsealed } from "./encryption.testHelpers";
import { newUuid } from "./lib/ids";
import { cleanupCoupleContent, purgeCoupleContent } from "./lib/relationshipCleanup";
import { endRelationshipForPair } from "./lib/relationshipEnd";
import { failure, sealedMemory, uploadAsset } from "./media.testing";
import { deliverDuePushes } from "./push.testing";
import { sealedSend } from "./sealedChat.testHelpers";
import { sealedAnswerPayload } from "./dailyEncryption.testHelpers";
import { addDevice, createCouple, createSignedInUser, newTest, setLocationSharing, type TestConvex, type TestCouple } from "./test.setup";

const START = Date.parse("2026-10-10T12:00:00.000Z");

beforeEach(() => {
  vi.useFakeTimers();
  vi.setSystemTime(new Date(START));
});
afterEach(() => {
  vi.useRealTimers();
});

// Stands in for APNs, for the one test that rings a phone. Without the APNs settings no push is sent.
const apnsSend = vi.hoisted(() => vi.fn<(request: ApnsSendRequest) => Promise<ApnsSendResult>>());
vi.mock("./lib/apns", async (importOriginal) => ({
  ...(await importOriginal<typeof import("./lib/apns")>()),
  sendWithEnvironmentFallback: (request: ApnsSendRequest) => apnsSend(request),
}));
const APNS_ENV = ["APNS_KEY_ID", "APNS_TEAM_ID", "APNS_PRIVATE_KEY"] as const;

const tick = (seconds: number) => vi.setSystemTime(new Date(Date.now() + seconds * 1000));

const liveCalls = (t: TestConvex) => t.run((ctx) => ctx.db.query("calls").collect());
const callRows = (t: TestConvex) =>
  t.run(async (ctx) => (await ctx.db.query("thread_messages").collect()).filter((row) => row.call !== undefined));
const missedCallPushes = (t: TestConvex) =>
  t.run(async (ctx) => (await ctx.db.query("notification_outbox").collect()).filter((row) => row.kind === "missed_call"));

const op = () => ({
  p_client_operation_id: newUuid(),
  p_client_id: newUuid(),
  p_client_sequence: 1,
  p_local_created_at: new Date().toISOString(),
});

/** The first partner calls the second from `device`. Returns the call id. */
async function call(couple: TestCouple, device = newUuid()): Promise<string> {
  const callId = newUuid();
  const started = await couple.first.as.mutation(api.calls.start_call, { p_call_id: callId, p_device_id: device, p_video: false });
  expect(started).toEqual({ call_id: callId, outcome: "ringing", devices_version: 1 });
  return callId;
}

/** A couple whose members seal like the app: replies, messages, answers and memories are refused otherwise. */
async function setup() {
  const t = newTest();
  const plain = await createCouple(t);
  const pair = await enrollPair(t, plain);
  const couple = { ...plain, first: pair.alice, second: pair.bob };
  await addDevice(t, couple.first.userId);
  await addDevice(t, couple.second.userId);
  return { t, couple };
}
type Member = Awaited<ReturnType<typeof setup>>["couple"]["first"];

/** A message the app would send on `route`, from `user` as the operation `operationId`. */
const sent = new Map<string, ReturnType<typeof sealedSend>>();
const sealed = (user: Member, route: string, text: string, operationId = newUuid(), reply = "") => {
  // A retry of the same operation sends the very envelope the first call did.
  const key = [user.userId, route, text, operationId, reply].join("|");
  if (!sent.has(key)) sent.set(key, sealedSend(user, route, text, reply, { ...op(), p_client_operation_id: operationId }));
  return sent.get(key)!;
};

describe("access", () => {
  test("someone outside the couple can reach none of a call", async () => {
    const { t, couple } = await setup();
    const callId = await call(couple);
    const stranger = await createSignedInUser(t, {});
    const strangerCouple = await createCouple(t);
    for (const outsider of [stranger, strangerCouple.first]) {
      expect((await failure(outsider.as.mutation(api.calls.answer_call, { p_call_id: callId, p_device_id: newUuid() }))).code).toBe("42501");
      expect((await failure(outsider.as.mutation(api.calls.decline_call, { p_call_id: callId }))).code).toBe("42501");
      expect((await failure(outsider.as.mutation(api.calls.end_call, { p_call_id: callId, p_asleep: true }))).code).toBe("42501");
      expect((await failure(outsider.as.mutation(api.calls.call_heartbeat, { p_call_id: callId }))).code).toBe("42501");
      expect((await failure(outsider.as.mutation(api.calls.create_call_live_ticket, { p_call_id: callId }))).code).toBe("42501");
      expect((await failure(outsider.as.action(api.calls.get_call_ice_servers, { p_call_id: callId }))).code).toBe("42501");
    }
    expect(await stranger.as.query(api.calls.get_live_call, {})).toBeNull();
    expect(await strangerCouple.first.as.query(api.calls.get_live_call, {})).toBeNull();
    expect((await failure(stranger.as.query(api.calls.get_call_context, {}))).code).toBe("42501");
    expect((await failure(stranger.as.mutation(api.calls.start_call, { p_call_id: newUuid(), p_device_id: newUuid(), p_video: false }))).code).toBe("42501");
    // Nothing they tried changed the call.
    expect(await liveCalls(t)).toMatchObject([{ id: callId, state: "ringing" }]);
  });

  test("a couple without access cannot start a call", async () => {
    const t = newTest();
    const couple = await createCouple(t, { entitled: false });
    const refused = await failure(couple.first.as.mutation(api.calls.start_call, { p_call_id: newUuid(), p_device_id: newUuid(), p_video: false }));
    expect(refused.code).toBe("42501");
    expect(await liveCalls(t)).toEqual([]);
  });

  test("a signed-out caller is refused", async () => {
    const t = newTest();
    await expect(t.mutation(api.calls.start_call, { p_call_id: newUuid(), p_device_id: newUuid(), p_video: false })).rejects.toThrow();
    await expect(t.query(api.calls.get_live_call, {})).rejects.toThrow();
  });

  test("the ticket joins the couple's call channel, only for a member of the live call", async () => {
    process.env.PAEONIA_LIVE_RELAY_URL = "wss://relay.example.test/canvas";
    process.env.PAEONIA_LIVE_RELAY_SECRET = "relay-secret";
    try {
      const { couple } = await setup();
      const callId = await call(couple);
      const ticket = await couple.second.as.mutation(api.calls.create_call_live_ticket, { p_call_id: callId });
      const claims = JSON.parse(atob(ticket!.ticket.split(".")[0].replace(/-/g, "+").replace(/_/g, "/")));
      expect(claims).toMatchObject({ c: couple.coupleId, u: couple.second.userId, ch: "call" });
      await couple.first.as.mutation(api.calls.end_call, { p_call_id: callId });
      expect((await failure(couple.second.as.mutation(api.calls.create_call_live_ticket, { p_call_id: callId }))).message).toBe("call_not_live");
    } finally {
      delete process.env.PAEONIA_LIVE_RELAY_URL;
      delete process.env.PAEONIA_LIVE_RELAY_SECRET;
    }
  });

  test("ICE servers are empty without a TURN key, and relay only while the viewer has paused location sharing", async () => {
    const { t, couple } = await setup();
    const callId = await call(couple);
    const relayOnly = async () => (await couple.second.as.action(api.calls.get_call_ice_servers, { p_call_id: callId })).relay_only;
    expect(await couple.second.as.action(api.calls.get_call_ice_servers, { p_call_id: callId })).toEqual({ ice_servers: [], relay_only: false });
    await setLocationSharing(t, couple.coupleId, couple.second.userId, "on");
    expect(await relayOnly()).toBe(false);
    await setLocationSharing(t, couple.coupleId, couple.second.userId, "paused");
    expect(await relayOnly()).toBe(true);
    // The partner's choice is theirs alone.
    expect((await couple.first.as.action(api.calls.get_call_ice_servers, { p_call_id: callId })).relay_only).toBe(false);
    await setLocationSharing(t, couple.coupleId, couple.second.userId, "off");
    expect(await relayOnly()).toBe(false);
  });

  test("TURN credentials carry the call id, and the call's end revokes them", async () => {
    process.env.CLOUDFLARE_TURN_KEY_ID = "key-1";
    process.env.CLOUDFLARE_TURN_API_TOKEN = "token-1";
    const requests: { url: string; body: unknown }[] = [];
    const fetchMock = vi.spyOn(globalThis, "fetch").mockImplementation(async (input, init) => {
      const url = String(input);
      requests.push({ url, body: init?.body ? JSON.parse(String(init.body)) : null });
      if (url.endsWith("/generate-ice-servers")) {
        return new Response(JSON.stringify({
          iceServers: [
            { urls: ["stun:stun.cloudflare.com:3478"] },
            { urls: ["turn:turn.cloudflare.com:3478?transport=udp"], username: "turn-user", credential: "secret" },
          ],
        }), { status: 201 });
      }
      return new Response(null, { status: 204 });
    });
    try {
      const { t, couple } = await setup();
      const callId = await call(couple);
      const servers = await couple.first.as.action(api.calls.get_call_ice_servers, { p_call_id: callId });
      expect(servers.ice_servers).toEqual([
        { urls: ["stun:stun.cloudflare.com:3478"] },
        { urls: ["turn:turn.cloudflare.com:3478?transport=udp"], username: "turn-user", credential: "secret" },
      ]);
      expect(requests[0]).toEqual({
        url: "https://rtc.live.cloudflare.com/v1/turn/keys/key-1/credentials/generate-ice-servers",
        body: { ttl: 43_200, customIdentifier: callId },
      });
      await couple.first.as.mutation(api.calls.end_call, { p_call_id: callId });
      await t.finishAllScheduledFunctions(vi.runAllTimers);
      expect(requests.map((request) => request.url)).toContain(
        "https://rtc.live.cloudflare.com/v1/turn/keys/key-1/credentials/turn-user/revoke",
      );
    } finally {
      fetchMock.mockRestore();
      delete process.env.CLOUDFLARE_TURN_KEY_ID;
      delete process.env.CLOUDFLARE_TURN_API_TOKEN;
    }
  });

  test("without TURN from Cloudflare, a viewer who may connect directly gets STUN and one who must relay is refused", async () => {
    process.env.CLOUDFLARE_TURN_KEY_ID = "key-1";
    process.env.CLOUDFLARE_TURN_API_TOKEN = "token-1";
    let cloudflare: () => Promise<Response> = async () => new Response(null, { status: 503 });
    const fetchMock = vi.spyOn(globalThis, "fetch").mockImplementation(() => cloudflare());
    try {
      const { t, couple } = await setup();
      const callId = await call(couple);
      const stunOnly = { ice_servers: [{ urls: ["stun:stun.cloudflare.com:3478"] }], relay_only: false };
      expect(await couple.first.as.action(api.calls.get_call_ice_servers, { p_call_id: callId })).toEqual(stunOnly);
      cloudflare = async () => {
        throw new TypeError("fetch failed");
      };
      expect(await couple.first.as.action(api.calls.get_call_ice_servers, { p_call_id: callId })).toEqual(stunOnly);

      await setLocationSharing(t, couple.coupleId, couple.second.userId, "paused");
      expect(await failure(couple.second.as.action(api.calls.get_call_ice_servers, { p_call_id: callId }))).toEqual({
        code: "P0003",
        message: "turn_unavailable",
      });
    } finally {
      fetchMock.mockRestore();
      delete process.env.CLOUDFLARE_TURN_KEY_ID;
      delete process.env.CLOUDFLARE_TURN_API_TOKEN;
    }
  });

  test("each member gets at most four sets of TURN credentials per call, and the end revokes them all", async () => {
    process.env.CLOUDFLARE_TURN_KEY_ID = "key-1";
    process.env.CLOUDFLARE_TURN_API_TOKEN = "token-1";
    const urls: string[] = [];
    let minted = 0;
    const fetchMock = vi.spyOn(globalThis, "fetch").mockImplementation(async (input) => {
      const url = String(input);
      urls.push(url);
      if (url.endsWith("/generate-ice-servers")) {
        minted += 1;
        return new Response(JSON.stringify({
          iceServers: [{ urls: ["turn:turn.cloudflare.com:3478"], username: `turn-user-${minted}`, credential: "secret" }],
        }), { status: 201 });
      }
      return new Response(null, { status: 204 });
    });
    try {
      const { t, couple } = await setup();
      const callId = await call(couple);
      fetchMock
        .mockRejectedValueOnce(new TypeError("offline"))
        .mockResolvedValueOnce(Response.json({ iceServers: [{ urls: ["turn:relay"], username: "missing-key" }] }))
        .mockResolvedValueOnce(new Response(null, { status: 503 }));
      for (let attempt = 0; attempt < 2; attempt += 1) {
        const result = await couple.first.as.action(api.calls.get_call_ice_servers, { p_call_id: callId });
        expect(result.ice_servers[0].username).toBeUndefined();
      }
      for (let attempt = 0; attempt < 4; attempt += 1) {
        await couple.first.as.action(api.calls.get_call_ice_servers, { p_call_id: callId });
      }
      // Past the limit a member who need not relay connects with STUN alone, and one who must is refused.
      expect(await couple.first.as.action(api.calls.get_call_ice_servers, { p_call_id: callId })).toEqual({
        ice_servers: [{ urls: ["stun:stun.cloudflare.com:3478"] }],
        relay_only: false,
      });
      await setLocationSharing(t, couple.coupleId, couple.first.userId, "paused");
      expect(await failure(couple.first.as.action(api.calls.get_call_ice_servers, { p_call_id: callId }))).toEqual({
        code: "P0003",
        message: "turn_limit_reached",
      });
      await setLocationSharing(t, couple.coupleId, couple.first.userId, "on");
      expect(minted).toBe(4);
      // The partner's own sets are counted apart.
      await couple.second.as.action(api.calls.get_call_ice_servers, { p_call_id: callId });
      expect(minted).toBe(5);

      await couple.first.as.mutation(api.calls.end_call, { p_call_id: callId });
      await t.finishAllScheduledFunctions(vi.runAllTimers);
      const revoked = urls.filter((url) => url.endsWith("/revoke"));
      expect(revoked).toHaveLength(5);
      for (let index = 1; index <= 5; index += 1) {
        expect(revoked).toContain(`https://rtc.live.cloudflare.com/v1/turn/keys/key-1/credentials/turn-user-${index}/revoke`);
      }
    } finally {
      fetchMock.mockRestore();
      delete process.env.CLOUDFLARE_TURN_KEY_ID;
      delete process.env.CLOUDFLARE_TURN_API_TOKEN;
    }
  });

  test("the call context gives the partner's zone only while they share their location", async () => {
    const t = newTest();
    const couple = await createCouple(t, { timeZones: ["Europe/Oslo", "America/New_York"] });
    const context = () => couple.first.as.query(api.calls.get_call_context, {});
    expect(await context()).toEqual({ partner_time_zone_id: null });
    await setLocationSharing(t, couple.coupleId, couple.second.userId, "on");
    expect(await context()).toEqual({ partner_time_zone_id: "America/New_York" });
    await addDevice(t, couple.second.userId, { timeZone: "Asia/Tokyo" });
    expect(await context()).toEqual({ partner_time_zone_id: "Asia/Tokyo" });
    await setLocationSharing(t, couple.coupleId, couple.second.userId, "paused");
    expect(await context()).toEqual({ partner_time_zone_id: null });
    await setLocationSharing(t, couple.coupleId, couple.second.userId, "off");
    expect(await context()).toEqual({ partner_time_zone_id: null });
    // The viewer's own sharing does not show the partner's zone.
    await setLocationSharing(t, couple.coupleId, couple.first.userId, "on");
    expect(await context()).toEqual({ partner_time_zone_id: null });

    const unknown = await createCouple(t);
    await setLocationSharing(t, unknown.coupleId, unknown.second.userId, "on");
    expect(await unknown.first.as.query(api.calls.get_call_context, {})).toEqual({ partner_time_zone_id: null });
  });
});

describe("call states", () => {
  test("start rings the partner, and both see the same live call", async () => {
    const { t, couple } = await setup();
    const device = newUuid();
    const callId = await call(couple, device);
    const createdAt = (await liveCalls(t))[0].created_at;
    const expected = {
      call_id: callId,
      caller_user_id: couple.first.userId,
      callee_user_id: couple.second.userId,
      state: "ringing",
      is_video: false,
      caller_device_id: device,
      callee_device_id: null,
      devices_version: 1,
      ring_expires_at: new Date(Date.parse(createdAt) + 45_000).toISOString(),
      answered_at: null,
      created_at: createdAt,
    };
    expect(await couple.first.as.query(api.calls.get_live_call, {})).toEqual(expected);
    expect(await couple.second.as.query(api.calls.get_live_call, {})).toEqual(expected);
  });

  test("sending the same start again returns the same call", async () => {
    const { t, couple } = await setup();
    const callId = await call(couple);
    const again = await couple.first.as.mutation(api.calls.start_call, { p_call_id: callId.toUpperCase(), p_device_id: newUuid(), p_video: false });
    expect(again).toEqual({ call_id: callId, outcome: "ringing", devices_version: 2 });
    expect(await liveCalls(t)).toHaveLength(1);
  });

  test("calling a partner whose call to you rings answers it", async () => {
    const { t, couple } = await setup();
    const callId = await call(couple);
    const device = newUuid();
    const glare = await couple.second.as.mutation(api.calls.start_call, { p_call_id: newUuid(), p_device_id: device, p_video: false });
    expect(glare).toEqual({ call_id: callId, outcome: "answered", devices_version: 2 });
    expect(await liveCalls(t)).toMatchObject([{ id: callId, state: "active", callee_device_id: device }]);
  });

  test("calling during your own ringing call moves its ring to that phone", async () => {
    const { t, couple } = await setup();
    const callId = await call(couple);
    const ipad = newUuid();
    const again = await couple.first.as.mutation(api.calls.start_call, { p_call_id: newUuid(), p_device_id: ipad, p_video: false });
    expect(again).toEqual({ call_id: callId, outcome: "ringing", devices_version: 2 });
    expect(await liveCalls(t)).toMatchObject([{ id: callId, state: "ringing", caller_device_id: ipad }]);
  });

  test("calling during a running call moves each person's part to the phone that called", async () => {
    const { t, couple } = await setup();
    const callId = await call(couple);
    await couple.second.as.mutation(api.calls.answer_call, { p_call_id: callId, p_device_id: newUuid() });
    const answeredAt = (await liveCalls(t))[0].answered_at;
    const callerPhone = newUuid();
    const caller = await couple.first.as.mutation(api.calls.start_call, { p_call_id: newUuid(), p_device_id: callerPhone, p_video: false });
    expect(caller).toEqual({
      call_id: callId,
      outcome: "rejoined",
      devices_version: 3,
      is_caller: true,
      answered_at: answeredAt,
    });
    const calleePhone = newUuid();
    const callee = await couple.second.as.mutation(api.calls.start_call, { p_call_id: newUuid(), p_device_id: calleePhone, p_video: false });
    expect(callee).toEqual({
      call_id: callId,
      outcome: "rejoined",
      devices_version: 4,
      is_caller: false,
      answered_at: answeredAt,
    });
    expect(await couple.second.as.query(api.calls.get_live_call, {})).toMatchObject({
      call_id: callId,
      state: "active",
      caller_device_id: callerPhone,
      callee_device_id: calleePhone,
      devices_version: 4,
    });
    expect(await liveCalls(t)).toHaveLength(1);
  });

  test("a phone the call moved away from cannot end it, and the phone that has it can", async () => {
    const { t, couple } = await setup();
    const oldPhone = newUuid();
    const callId = await call(couple, oldPhone);
    await couple.second.as.mutation(api.calls.answer_call, { p_call_id: callId, p_device_id: newUuid() });
    const ipad = newUuid();
    await couple.first.as.mutation(api.calls.start_call, { p_call_id: newUuid(), p_device_id: ipad, p_video: false });
    await couple.first.as.mutation(api.calls.end_call, { p_call_id: callId, p_device_id: oldPhone });
    expect(await liveCalls(t)).toMatchObject([{ id: callId, state: "active" }]);
    await couple.first.as.mutation(api.calls.end_call, { p_call_id: callId, p_device_id: ipad });
    expect(await liveCalls(t)).toEqual([]);
  });

  test("a member rejoins a running call after the subscription lapsed, but cannot start a new one", async () => {
    const { t, couple } = await setup();
    const callId = await call(couple);
    await couple.second.as.mutation(api.calls.answer_call, { p_call_id: callId, p_device_id: newUuid() });
    await t.run(async (ctx) => {
      for (const grant of await ctx.db.query("entitlement_grants").collect()) await ctx.db.delete(grant._id);
    });
    const rejoined = await couple.first.as.mutation(api.calls.start_call, { p_call_id: newUuid(), p_device_id: newUuid(), p_video: false });
    expect(rejoined).toMatchObject({ call_id: callId, outcome: "rejoined" });
    await couple.first.as.mutation(api.calls.end_call, { p_call_id: callId });
    const refused = await failure(couple.first.as.mutation(api.calls.start_call, { p_call_id: newUuid(), p_device_id: newUuid(), p_video: false }));
    expect(refused.code).toBe("42501");
  });

  test("a phone that rejoins after its app closed restarts that person's heartbeat clock", async () => {
    const { t, couple } = await setup();
    const callId = await call(couple);
    await couple.second.as.mutation(api.calls.answer_call, { p_call_id: callId, p_device_id: newUuid() });
    // The caller's app closed. Only the callee's phone beats until the caller comes back.
    for (let beat = 0; beat < 3; beat += 1) {
      tick(15);
      await couple.second.as.mutation(api.calls.call_heartbeat, { p_call_id: callId });
    }
    await couple.first.as.mutation(api.calls.start_call, { p_call_id: newUuid(), p_device_id: newUuid(), p_video: false });
    tick(15);
    await couple.second.as.mutation(api.calls.call_heartbeat, { p_call_id: callId });
    await t.mutation(internal.calls.sweep_calls, {});
    expect(await liveCalls(t)).toHaveLength(1);
  });

  test("a late retry of an ended call's start never joins the call that runs now", async () => {
    const { t, couple } = await setup();
    const ended = await call(couple);
    await couple.first.as.mutation(api.calls.end_call, { p_call_id: ended });
    const phone = newUuid();
    const running = await call(couple, phone);
    await couple.second.as.mutation(api.calls.answer_call, { p_call_id: running, p_device_id: newUuid() });
    const retry = await failure(couple.first.as.mutation(api.calls.start_call, { p_call_id: ended, p_device_id: newUuid(), p_video: false }));
    expect(retry).toEqual({ code: "P0002", message: "call_not_ringing" });
    expect(await liveCalls(t)).toMatchObject([{ id: running, caller_device_id: phone }]);
  });

  test("someone outside the couple cannot move its running call to their phone", async () => {
    const { t, couple } = await setup();
    const callerPhone = newUuid();
    const callId = await call(couple, callerPhone);
    await couple.second.as.mutation(api.calls.answer_call, { p_call_id: callId, p_device_id: newUuid() });
    const strangerCouple = await createCouple(t);
    const refused = await failure(strangerCouple.first.as.mutation(api.calls.start_call, { p_call_id: callId, p_device_id: newUuid(), p_video: false }));
    expect(refused).toEqual({ code: "P0002", message: "call_not_ringing" });
    expect(await liveCalls(t)).toMatchObject([{ id: callId, state: "active", caller_device_id: callerPhone }]);
  });

  test("the first phone to answer wins, and the caller cannot answer", async () => {
    const { t, couple } = await setup();
    const callId = await call(couple);
    expect((await failure(couple.first.as.mutation(api.calls.answer_call, { p_call_id: callId, p_device_id: newUuid() }))).message).toBe("call_not_ringing");
    const phone = newUuid();
    await couple.second.as.mutation(api.calls.answer_call, { p_call_id: callId, p_device_id: phone });
    const late = await failure(couple.second.as.mutation(api.calls.answer_call, { p_call_id: callId, p_device_id: newUuid() }));
    expect(late).toEqual({ code: "P0002", message: "call_not_ringing" });
    expect(await couple.first.as.query(api.calls.get_live_call, {})).toMatchObject({
      state: "active",
      callee_device_id: phone,
      answered_at: expect.any(String),
    });
    expect(await liveCalls(t)).toHaveLength(1);
  });

  test("the ring times out after 45 seconds into one missed call, a push, and no answer after", async () => {
    const { t, couple } = await setup();
    const callId = await call(couple);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    expect(await liveCalls(t)).toEqual([]);
    expect(await callRows(t)).toMatchObject([{ id: callId, sender_user_id: couple.first.userId, call: { outcome: "missed" } }]);
    const late = await failure(couple.second.as.mutation(api.calls.answer_call, { p_call_id: callId, p_device_id: newUuid() }));
    expect(late).toEqual({ code: "P0002", message: "call_not_ringing" });
    // The sweep after the timeout finds nothing more to end.
    await t.mutation(internal.calls.sweep_calls, {});
    expect(await callRows(t)).toHaveLength(1);

    const pushes = await missedCallPushes(t);
    expect(pushes).toHaveLength(1);
    expect(pushes[0]).toMatchObject({ recipient_user_id: couple.second.userId, apns_push_type: "alert" });
    expect(pushes[0].payload).toMatchObject({ type: "missed_call", message_id: callId, route: "chat", deeplink: "paeonia://chat" });
    const delivered = await deliverDuePushes(t);
    expect(delivered.find((push) => push.payload.type === "missed_call")).toMatchObject({ title: "Missed call from your partner", badge: 1 });
  });

  test("a late retry of an ended call never rings again", async () => {
    const { t, couple } = await setup();
    const callId = await call(couple);
    await couple.first.as.mutation(api.calls.end_call, { p_call_id: callId });
    const retry = await failure(couple.first.as.mutation(api.calls.start_call, { p_call_id: callId, p_device_id: newUuid(), p_video: false }));
    expect(retry).toEqual({ code: "P0002", message: "call_not_ringing" });
    expect(await liveCalls(t)).toEqual([]);
  });

  test("declining writes a missed call without a push, and only the callee can decline", async () => {
    const { t, couple } = await setup();
    const callId = await call(couple);
    expect((await failure(couple.first.as.mutation(api.calls.decline_call, { p_call_id: callId }))).code).toBe("42501");
    await couple.second.as.mutation(api.calls.decline_call, { p_call_id: callId });
    await couple.second.as.mutation(api.calls.decline_call, { p_call_id: callId });
    expect(await liveCalls(t)).toEqual([]);
    expect(await callRows(t)).toMatchObject([{ id: callId, call: { outcome: "missed" } }]);
    // The ring timeout that was waiting writes nothing more.
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    expect(await callRows(t)).toHaveLength(1);
    expect(await missedCallPushes(t)).toEqual([]);
  });

  describe("declining with a reply", () => {
    const chatRows = (t: TestConvex) =>
      t.run(async (ctx) => (await ctx.db.query("thread_messages").collect())
        .sort((a, b) => a.created_at.localeCompare(b.created_at))
        .map((row) => ({ ...row, body: row.sealed_body === undefined ? undefined : unsealed(row.sealed_body) })));
    const replyPushes = (t: TestConvex) =>
      t.run(async (ctx) => (await ctx.db.query("notification_outbox").collect()).filter((row) => row.kind === "thread_message_sent"));
    const decline = async (user: TestCouple["first"] | Member, callId: string, operationId: string, reply = "I'll call you in 10 min") => {
      // Someone without keys declines with what they have, to see which door refuses them first.
      if (!("seal" in user)) return user.as.mutation(api.calls.decline_call, { p_call_id: callId, p_reply: reply, p_client_operation_id: operationId });
      const { p_body, p_message_auth, p_client_id, p_client_sequence, p_local_created_at } = await sealed(user, `call:${callId}`, reply, operationId);
      return user.as.mutation(api.calls.decline_call, {
        p_call_id: callId, p_reply: p_body, p_message_auth, p_client_operation_id: operationId, p_client_id, p_client_sequence, p_local_created_at,
      });
    };

    test("ends the ring and writes the reply right under the call's row, once", async () => {
      const { t, couple } = await setup();
      const callId = await call(couple);
      const operationId = newUuid();
      const first = await decline(couple.second, callId, operationId);
      expect(await liveCalls(t)).toEqual([]);
      const rows = await chatRows(t);
      expect(first).toEqual({ reply_message_id: operationId, thread_id: rows[0].thread_id });
      expect(rows).toMatchObject([
        { id: callId, sender_user_id: couple.first.userId, call: { outcome: "missed", end: "declined" } },
        { id: operationId, sender_user_id: couple.second.userId, body: "I'll call you in 10 min", reply_to_message_id: callId },
      ]);
      expect(Date.parse(rows[1].created_at) - Date.parse(rows[0].created_at)).toBe(1);
      // Both read it as a reply to the call's row, and the caller's copy of that row still says only that nobody answered.
      for (const user of [couple.first, couple.second]) {
        const page = await user.as.query(api.threads.get_thread_messages, { p_thread_id: rows[0].thread_id, p_limit: 10 });
        expect(page.messages.find((row) => row.message_id === operationId)).toMatchObject({ reply_to_message_id: callId });
      }
      expect(await replyPushes(t)).toMatchObject([{ recipient_user_id: couple.first.userId }]);
      expect(await missedCallPushes(t)).toEqual([]);

      // The outbox sends the same operation again after a lost response.
      tick(30);
      expect(await decline(couple.second, callId, operationId)).toEqual(first);
      expect(await chatRows(t)).toHaveLength(2);
      expect(await replyPushes(t)).toHaveLength(1);
    });

    test("still writes the reply when the call no longer rings", async () => {
      const { t, couple } = await setup();
      const canceled = await call(couple);
      tick(10);
      await couple.first.as.mutation(api.calls.end_call, { p_call_id: canceled });
      tick(3);
      const afterCancel = newUuid();
      expect(await decline(couple.second, canceled, afterCancel, "Can't talk right now, text me")).toMatchObject({ reply_message_id: afterCancel });
      expect(await chatRows(t)).toMatchObject([
        { id: canceled, call: { outcome: "missed", end: "canceled" } },
        { id: afterCancel, body: "Can't talk right now, text me", reply_to_message_id: canceled },
      ]);

      // Answered on another of their devices: the call goes on and the reply is still saved.
      tick(60);
      const answered = await call(couple);
      await couple.second.as.mutation(api.calls.answer_call, { p_call_id: answered, p_device_id: newUuid() });
      const afterAnswer = newUuid();
      expect(await decline(couple.second, answered, afterAnswer)).toMatchObject({ reply_message_id: afterAnswer });
      expect(await liveCalls(t)).toMatchObject([{ id: answered, state: "active" }]);
      expect((await chatRows(t)).at(-1)).toMatchObject({ id: afterAnswer, sender_user_id: couple.second.userId });
    });

    test("starts the couple chat for a reply to a call that left no row yet", async () => {
      const { t, couple } = await setup();
      const callId = await call(couple);
      await couple.second.as.mutation(api.calls.answer_call, { p_call_id: callId, p_device_id: newUuid() });
      const operationId = newUuid();
      await decline(couple.second, callId, operationId);
      const [thread] = await couple.first.as.query(api.threads.get_conversation_threads, {});
      expect(thread).toMatchObject({ kind: "couple" });
      const [reply] = await chatRows(t);
      expect(reply).toMatchObject({ id: operationId, thread_id: thread.thread_id });
      // There is no row to reply to yet.
      expect(reply.reply_to_message_id).toBeUndefined();
    });

    test("ends the ring without the reply once the couple's access has lapsed", async () => {
      const { t, couple } = await setup();
      const callId = await call(couple);
      await t.run(async (ctx) => {
        for (const grant of await ctx.db.query("entitlement_grants").collect()) await ctx.db.delete(grant._id);
      });
      expect(await decline(couple.second, callId, newUuid())).toMatchObject({ reply_message_id: null });
      expect(await liveCalls(t)).toEqual([]);
      expect(await chatRows(t)).toMatchObject([{ id: callId, call: { outcome: "missed", end: "declined" } }]);
    });

    test("refuses the caller, an outsider, and a reply without an operation id, and changes nothing", async () => {
      const { t, couple } = await setup();
      const stranger = await createSignedInUser(t, {});
      const strangerCouple = await createCouple(t);
      const ringing = await call(couple);
      for (const outsider of [stranger, strangerCouple.first, couple.first]) {
        expect((await failure(decline(outsider, ringing, newUuid()))).code).toBe("42501");
      }
      expect((await failure(couple.second.as.mutation(api.calls.decline_call, { p_call_id: ringing, p_reply: "Later" }))).code).toBe("23514");
      expect(await liveCalls(t)).toMatchObject([{ id: ringing, state: "ringing" }]);

      // The same once the call has ended and only its row in the chat is left.
      await couple.second.as.mutation(api.calls.decline_call, { p_call_id: ringing });
      for (const outsider of [stranger, strangerCouple.first, couple.first]) {
        expect((await failure(decline(outsider, ringing, newUuid()))).code).toBe("42501");
      }
      expect((await failure(decline(couple.second, newUuid(), newUuid()))).code).toBe("P0002");
      expect(await chatRows(t)).toHaveLength(1);
    });
  });

  test("only the person called learns that they declined a call, and it never waits for them", async () => {
    const { t, couple } = await setup();
    const stranger = await createSignedInUser(t, {});
    const strangerCouple = await createCouple(t);
    const outcome = (user: TestCouple["first"], callId: string) => user.as.query(api.calls.get_ring_outcome, { p_call_id: callId });

    const declined = await call(couple);
    // A call that still rings has left no row to read.
    expect((await failure(outcome(couple.second, declined))).code).toBe("42501");
    await couple.second.as.mutation(api.calls.decline_call, { p_call_id: declined });
    expect(await callRows(t)).toMatchObject([{ id: declined, call: { outcome: "missed", end: "declined" } }]);
    expect(await outcome(couple.second, declined)).toEqual({ outcome: "declined_elsewhere" });
    // To the caller a decline is a ring nobody answered, everywhere they can read it.
    expect(await outcome(couple.first, declined)).toEqual({ outcome: "missed" });
    for (const outsider of [stranger, strangerCouple.first]) {
      expect((await failure(outcome(outsider, declined))).code).toBe("42501");
    }
    const [forCaller] = await couple.first.as.query(api.threads.get_conversation_threads, {});
    const [forCallee] = await couple.second.as.query(api.threads.get_conversation_threads, {});
    expect(forCaller.last_message_call).toEqual({ outcome: "missed", duration_seconds: null, end: null, is_video: false, asleep: false });
    expect(forCallee.last_message_call).toEqual({ outcome: "missed", duration_seconds: null, end: "declined", is_video: false, asleep: false });
    const page = (user: TestCouple["first"]) => user.as.query(api.threads.get_thread_messages, { p_thread_id: forCaller.thread_id, p_limit: 10 });
    expect((await page(couple.first)).messages[0].call).toEqual(forCaller.last_message_call);
    expect((await page(couple.second)).messages[0].call).toEqual(forCallee.last_message_call);
    // They declined it themselves, so it is not unread and stays off their badge.
    expect(forCallee.has_unread).toBe(false);
    expect(await couple.second.as.query(api.badges.get_badges, {})).toMatchObject({ icon: 0 });

    // A ring that ran out is missed for the person called too.
    tick(1);
    const timedOut = await call(couple);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    expect(await outcome(couple.second, timedOut)).toEqual({ outcome: "missed" });
    expect((await couple.second.as.query(api.threads.get_conversation_threads, {}))[0].has_unread).toBe(true);
  });

  test("a ring the callee's phone could not take tells the caller so, with no missed-call push", async () => {
    const { t, couple } = await setup();
    const callId = await call(couple);
    // Only the person called can say their phone could not take the call.
    expect(
      (await failure(couple.first.as.mutation(api.calls.decline_call, { p_call_id: callId, p_could_not_answer: true }))).code,
    ).toBe("42501");
    await couple.second.as.mutation(api.calls.decline_call, { p_call_id: callId, p_could_not_answer: true });
    expect(await callRows(t)).toMatchObject([{ id: callId, call: { outcome: "missed", end: "could_not_answer" } }]);
    expect(await couple.first.as.query(api.calls.get_ring_outcome, { p_call_id: callId })).toEqual({ outcome: "could_not_answer" });
    expect(await couple.second.as.query(api.calls.get_ring_outcome, { p_call_id: callId })).toEqual({ outcome: "missed" });
    expect(await missedCallPushes(t)).toEqual([]);
  });

  test("the callee ending a ringing call declines it", async () => {
    const { t, couple } = await setup();
    const callId = await call(couple);
    await couple.second.as.mutation(api.calls.end_call, { p_call_id: callId });
    expect(await callRows(t)).toMatchObject([{ call: { outcome: "missed" } }]);
    expect(await missedCallPushes(t)).toEqual([]);
  });

  test("the caller canceling writes a missed call and tells the callee", async () => {
    const { t, couple } = await setup();
    const callId = await call(couple);
    tick(10);
    await couple.first.as.mutation(api.calls.end_call, { p_call_id: callId });
    await couple.first.as.mutation(api.calls.end_call, { p_call_id: callId });
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    expect(await liveCalls(t)).toEqual([]);
    expect(await callRows(t)).toMatchObject([{ id: callId, call: { outcome: "missed" } }]);
    expect(await missedCallPushes(t)).toHaveLength(1);
  });

  test("the caller canceling within five seconds writes a missed call without telling the callee", async () => {
    const { t, couple } = await setup();
    const callId = await call(couple);
    tick(4);
    await couple.first.as.mutation(api.calls.end_call, { p_call_id: callId });
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    expect(await callRows(t)).toMatchObject([{ id: callId, call: { outcome: "missed" } }]);
    expect(await missedCallPushes(t)).toEqual([]);
  });

  test("new rings stop at ten in a row, and a running call can still be answered, moved and rejoined", async () => {
    const { t, couple } = await setup();
    for (let ring = 0; ring < 9; ring += 1) {
      const callId = await call(couple);
      await couple.first.as.mutation(api.calls.end_call, { p_call_id: callId });
    }
    const callId = await call(couple);
    const answered = await couple.second.as.mutation(api.calls.start_call, { p_call_id: newUuid(), p_device_id: newUuid(), p_video: false });
    expect(answered).toMatchObject({ call_id: callId, outcome: "answered" });
    for (let move = 0; move < 5; move += 1) {
      const rejoined = await couple.first.as.mutation(api.calls.start_call, { p_call_id: newUuid(), p_device_id: newUuid(), p_video: false });
      expect(rejoined).toMatchObject({ call_id: callId, outcome: "rejoined" });
    }
    await couple.first.as.mutation(api.calls.end_call, { p_call_id: callId });
    const refused = await failure(couple.first.as.mutation(api.calls.start_call, { p_call_id: newUuid(), p_device_id: newUuid(), p_video: false }));
    expect(refused).toMatchObject({ code: "53300", message: "too many requests: callRing" });
    expect(await liveCalls(t)).toEqual([]);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("ending a running call writes a completed call with its length, in the couple chat", async () => {
    const { t, couple } = await setup();
    const callId = await call(couple);
    tick(5);
    await couple.second.as.mutation(api.calls.answer_call, { p_call_id: callId, p_device_id: newUuid() });
    tick(30);
    await couple.second.as.mutation(api.calls.call_heartbeat, { p_call_id: callId });
    tick(62);
    // Sleep mode's timer ended it, so the row says it ended while they slept.
    await couple.second.as.mutation(api.calls.end_call, { p_call_id: callId, p_asleep: true });
    expect(await couple.first.as.query(api.calls.get_live_call, {})).toBeNull();
    const [row] = await callRows(t);
    expect(row.call?.outcome).toBe("completed");
    expect(row.call?.duration_seconds).toBeGreaterThanOrEqual(92);
    expect(row.call?.duration_seconds).toBeLessThanOrEqual(93);
    expect(await missedCallPushes(t)).toEqual([]);

    const [thread] = await couple.second.as.query(api.threads.get_conversation_threads, {});
    expect(thread).toMatchObject({ kind: "couple", last_message_id: callId, last_message_body: null });
    expect(thread.last_message_call).toEqual({ outcome: "completed", duration_seconds: row.call?.duration_seconds, end: null, is_video: false, asleep: true });
    const page = await couple.first.as.query(api.threads.get_thread_messages, { p_thread_id: thread.thread_id, p_limit: 10 });
    expect(page.messages).toMatchObject([{ message_id: callId, sender_user_id: couple.first.userId, body: null, call: thread.last_message_call }]);
  });

  test("a completed call after an unread message keeps the chat unread for the person who has not read it", async () => {
    const { couple } = await setup();
    await couple.second.as.mutation(api.threads.create_couple_thread_with_message, {
      ...await sealedSend(couple.second, `couple:${couple.coupleId}`, "call me?"), p_couple_id: couple.coupleId,
    });
    tick(5);
    const callId = await call(couple);
    await couple.second.as.mutation(api.calls.answer_call, { p_call_id: callId, p_device_id: newUuid() });
    tick(30);
    await couple.first.as.mutation(api.calls.end_call, { p_call_id: callId });

    const [forFirst] = await couple.first.as.query(api.threads.get_conversation_threads, {});
    expect(forFirst).toMatchObject({ last_message_id: callId, last_message_sender_user_id: couple.first.userId, has_unread: true });
    const [forSecond] = await couple.second.as.query(api.threads.get_conversation_threads, {});
    expect(forSecond.has_unread).toBe(false);

    const page = await couple.first.as.query(api.threads.get_thread_messages, { p_thread_id: forFirst.thread_id, p_limit: 10 });
    const message = page.messages.find((row) => row.message_id !== callId)!;
    await couple.first.as.mutation(api.chatPresence.mark_thread_read, { p_thread_id: forFirst.thread_id, p_message_id: message.message_id });
    expect((await couple.first.as.query(api.threads.get_conversation_threads, {}))[0].has_unread).toBe(false);
  });

  test("only the couple can reply to a call's row", async () => {
    const { t, couple } = await setup();
    const strangerPlain = await createCouple(t);
    const strangerPair = await enrollPair(t, strangerPlain);
    const strangerCouple = { ...strangerPlain, first: strangerPair.alice, second: strangerPair.bob };
    const callId = await call(couple);
    await couple.first.as.mutation(api.calls.end_call, { p_call_id: callId });
    const threadId = (await t.run((ctx) => ctx.db.query("conversation_threads").first()))!.id;
    // The person called answers it from the missed-call push, and the caller with a voice message after no answer.
    for (const user of [couple.second, couple.first]) {
      const [sent] = await user.as.mutation(api.threads.send_thread_message, {
        ...await sealedSend(user, `thread:${threadId}`, "sorry", `message:${callId}`),
        p_thread_id: threadId,
        p_reply_to_message_id: callId,
      });
      const page = await user.as.query(api.threads.get_thread_messages, { p_thread_id: threadId, p_limit: 10 });
      expect(page.messages.find((row) => row.message_id === sent.message_id)).toMatchObject({ reply_to_message_id: callId });
    }
    expect((await failure(strangerCouple.first.as.mutation(api.threads.send_thread_message, {
      ...await sealedSend(strangerCouple.first, `thread:${threadId}`, "hi", `message:${callId}`),
      p_thread_id: threadId,
      p_reply_to_message_id: callId,
    }))).code).toBe("42501");
    // Another couple's chat cannot point at it either.
    await addDevice(t, strangerCouple.second.userId);
    await strangerCouple.first.as.mutation(api.calls.end_call, { p_call_id: await call(strangerCouple) });
    const [strangerThread] = await strangerCouple.first.as.query(api.threads.get_conversation_threads, {});
    expect(await failure(strangerCouple.first.as.mutation(api.threads.send_thread_message, {
      ...await sealedSend(strangerCouple.first, `thread:${strangerThread.thread_id}`, "hi", `message:${callId}`),
      p_thread_id: strangerThread.thread_id,
      p_reply_to_message_id: callId,
    }))).toEqual({ code: "23514", message: "reply target must be in the same thread" });
  });

  test("a call's row cannot be edited, deleted, reacted to or reported", async () => {
    const { t, couple } = await setup();
    const callId = await call(couple);
    await couple.first.as.mutation(api.calls.end_call, { p_call_id: callId });
    expect(await failure(couple.first.as.mutation(api.threads.edit_thread_message, { p_message_id: callId, p_body: "hi" }))).toEqual({
      code: "23514",
      message: "calls cannot be edited",
    });
    expect(await failure(couple.first.as.mutation(api.threads.delete_thread_message, { p_message_id: callId, ...op() }))).toEqual({
      code: "23514",
      message: "calls cannot be deleted",
    });
    // The callee did not send the row, so they are refused as for any message of the partner's.
    expect((await failure(couple.second.as.mutation(api.threads.delete_thread_message, { p_message_id: callId, ...op() }))).code).toBe("42501");
    for (const user of [couple.first, couple.second]) {
      expect(
        await failure(user.as.mutation(api.reactions.set_reaction, { p_kind: "thread_message", p_target_id: callId, p_emoji: "❤️" })),
      ).toEqual({ code: "23514", message: "calls cannot be reacted to" });
    }
    expect(await callRows(t)).toMatchObject([{ id: callId, call: { outcome: "missed" } }]);
    expect((await callRows(t))[0].deleted_at).toBeUndefined();
    expect(await t.run((ctx) => ctx.db.query("reactions").collect())).toEqual([]);
    const report = await failure(
      couple.second.as.mutation(api.reports.submit_leave_and_report, {
        p_target_kind: "thread_message",
        p_target_id: callId,
        p_reason: "harassment",
        ...op(),
      }),
    );
    expect(report).toEqual({ code: "23514", message: "calls cannot be reported" });
  });

  test("the heartbeat sweep ends a call that lost one side, and keeps one that did not", async () => {
    const { t, couple } = await setup();
    const callId = await call(couple);
    await couple.second.as.mutation(api.calls.answer_call, { p_call_id: callId, p_device_id: newUuid() });
    for (let beat = 0; beat < 4; beat += 1) {
      tick(15);
      await couple.first.as.mutation(api.calls.call_heartbeat, { p_call_id: callId });
      await couple.second.as.mutation(api.calls.call_heartbeat, { p_call_id: callId });
    }
    await t.mutation(internal.calls.sweep_calls, {});
    expect(await liveCalls(t)).toHaveLength(1);
    // The callee's phone goes quiet. The caller's keeps beating.
    for (let beat = 0; beat < 4; beat += 1) {
      tick(15);
      await couple.first.as.mutation(api.calls.call_heartbeat, { p_call_id: callId });
    }
    // The link failed 24s after the last beat. Even after 60s of reconnecting,
    // a beat sent on recovery still has time to arrive.
    tick(24);
    await t.mutation(internal.calls.sweep_calls, {});
    expect(await liveCalls(t)).toHaveLength(1);
    tick(6);
    await t.mutation(internal.calls.sweep_calls, {});
    expect(await liveCalls(t)).toEqual([]);
    const [row] = await callRows(t);
    expect(row.call?.outcome).toBe("completed");
    expect(row.call?.duration_seconds).toBeGreaterThanOrEqual(136);
  });

  test("started calls share one chain of sweeps, which ends them when their heartbeats stop and then stops itself", async () => {
    const { t, couple } = await setup();
    const other = await createCouple(t);
    const waitingSweeps = () =>
      t.run(async (ctx) =>
        (await ctx.db.system.query("_scheduled_functions").collect()).filter(
          (job) => job.name.includes("sweep_calls") && job.state.kind === "pending",
        ),
      );
    const pass = async (seconds: number) => {
      for (let passed = 0; passed < seconds; passed += 5) {
        await vi.advanceTimersByTimeAsync(5_000);
        await t.finishInProgressScheduledFunctions();
      }
    };
    const answer = (user: TestCouple["second"], callId: string) =>
      user.as.mutation(api.calls.answer_call, { p_call_id: callId, p_device_id: newUuid() });
    const first = await call(couple);
    const [sweep, ...others] = await waitingSweeps();
    expect(others).toEqual([]);
    expect(sweep.scheduledTime).toBeGreaterThanOrEqual(START + 15_000);
    await couple.second.as.mutation(api.calls.ring_reached, { p_call_id: first, p_device_id: newUuid() });
    await pass(5);
    await answer(couple.second, first);
    const second = await call(other);
    await other.second.as.mutation(api.calls.ring_reached, { p_call_id: second, p_device_id: newUuid() });
    expect(await waitingSweeps()).toHaveLength(1);
    await pass(15);
    await answer(other.second, second);

    // Nobody beats. The first call goes stale at 95 seconds and the second at 110, and sweeps run at 105 and 120.
    await pass(80);
    expect(await liveCalls(t)).toHaveLength(2);
    await pass(10);
    expect(await liveCalls(t)).toMatchObject([{ id: second }]);
    expect(await waitingSweeps()).toHaveLength(1);
    await pass(15);
    expect(await liveCalls(t)).toEqual([]);
    expect((await callRows(t)).map((row) => row.call?.outcome)).toEqual(["completed", "completed"]);
    expect(await waitingSweeps()).toEqual([]);

    // The next call starts a new chain.
    await call(couple);
    expect(await waitingSweeps()).toHaveLength(1);
  });

  test("the sweep ends a call 12 hours after the answer as completed, though both phones still beat", async () => {
    const { t, couple } = await setup();
    const callId = await call(couple);
    await couple.second.as.mutation(api.calls.answer_call, { p_call_id: callId, p_device_id: newUuid() });
    const beatBoth = () =>
      t.run(async (ctx) => {
        const row = (await ctx.db.query("calls").collect())[0];
        const now = new Date().toISOString();
        await ctx.db.patch(row._id, { caller_seen_at: now, callee_seen_at: now });
      });
    tick(12 * 60 * 60 - 1);
    await beatBoth();
    await t.mutation(internal.calls.sweep_calls, {});
    expect(await liveCalls(t)).toHaveLength(1);
    tick(2);
    await beatBoth();
    await t.mutation(internal.calls.sweep_calls, {});
    expect(await liveCalls(t)).toEqual([]);
    expect(await couple.first.as.query(api.calls.get_live_call, {})).toBeNull();
    const [row] = await callRows(t);
    expect(row.call).toEqual({ outcome: "completed", duration_seconds: 12 * 60 * 60 + 1 });
    expect(await missedCallPushes(t)).toEqual([]);
  });

  test("a heartbeat writes the call row at most once every 10 seconds", async () => {
    const { t, couple } = await setup();
    const callId = await call(couple);
    await couple.second.as.mutation(api.calls.answer_call, { p_call_id: callId, p_device_id: newUuid() });
    const seenAt = async () => (await liveCalls(t))[0].caller_seen_at;
    const answeredAt = await seenAt();
    tick(9);
    for (let beat = 0; beat < 5; beat += 1) await couple.first.as.mutation(api.calls.call_heartbeat, { p_call_id: callId });
    expect(await seenAt()).toBe(answeredAt);
    tick(2);
    await couple.first.as.mutation(api.calls.call_heartbeat, { p_call_id: callId });
    expect(await seenAt()).not.toBe(answeredAt);
  });

  test("leaving the relationship ends the call first and leaves its row in the chat", async () => {
    const { t, couple } = await setup();
    const callId = await call(couple);
    await couple.second.as.mutation(api.calls.answer_call, { p_call_id: callId, p_device_id: newUuid() });
    await t.run((ctx) => endRelationshipForPair(ctx, couple.pairId, couple.second.userId, "user_left"));
    expect(await liveCalls(t)).toEqual([]);
    expect(await callRows(t)).toMatchObject([{ id: callId, couple_id: couple.coupleId, call: { outcome: "completed" } }]);
    expect(await couple.first.as.query(api.calls.get_live_call, {})).toBeNull();
    expect(await missedCallPushes(t)).toEqual([]);
  });

  test("signing out ends the person's live call", async () => {
    const { t, couple } = await setup();
    const callId = await call(couple);
    const device = (await t.run((ctx) => ctx.db.query("user_devices").collect())).find((row) => row.user_id === couple.second.userId)!;
    await couple.second.as.mutation(api.identity.disable_user_device, { p_device_id: device.id });
    expect(await liveCalls(t)).toEqual([]);
    expect(await callRows(t)).toMatchObject([{ id: callId, call: { outcome: "missed" } }]);
    expect(await missedCallPushes(t)).toEqual([]);
  });
});

describe("ringing", () => {
  test("register_user_device stores the PushKit token and null clears it", async () => {
    const t = newTest();
    const user = await createSignedInUser(t, {});
    const args = { p_platform: "ios", p_push_token: "ab".padEnd(64, "0"), p_apns_environment: "sandbox" };
    await user.as.mutation(api.identity.register_user_device, { ...args, p_voip_push_token: "cd".padEnd(64, "a") });
    expect((await t.run((ctx) => ctx.db.query("user_devices").first()))?.voip_push_token).toBe("cd".padEnd(64, "a"));
    await user.as.mutation(api.identity.register_user_device, { ...args, p_voip_push_token: null });
    expect((await t.run((ctx) => ctx.db.query("user_devices").first()))?.voip_push_token).toBeUndefined();
    expect((await failure(user.as.mutation(api.identity.register_user_device, { ...args, p_voip_push_token: "short" }))).message).toBe("invalid voip push token");
  });

  test("a reinstall's new push token takes the PushKit token from the old row, which stays on for other pushes", async () => {
    const t = newTest();
    const user = await createSignedInUser(t, {});
    const voip = "cd".padEnd(64, "a");
    const args = { p_platform: "ios", p_apns_environment: "production", p_voip_push_token: voip };
    const oldId = await user.as.mutation(api.identity.register_user_device, { ...args, p_push_token: "ab".padEnd(64, "0") });
    const newId = await user.as.mutation(api.identity.register_user_device, { ...args, p_push_token: "ef".padEnd(64, "0") });
    const devices = await t.run((ctx) => ctx.db.query("user_devices").collect());
    expect(devices.map(({ id, voip_push_token, disabled_at }) => ({ id, voip_push_token, disabled_at }))).toEqual([
      { id: oldId, voip_push_token: undefined, disabled_at: undefined },
      { id: newId, voip_push_token: voip, disabled_at: undefined },
    ]);
  });

  test("phones that share a PushKit token get one ring, from the row seen last", async () => {
    const { t, couple } = await setup();
    const older = await addDevice(t, couple.second.userId, { lastSeenAt: "2026-01-01T00:00:00.000Z" });
    const newer = await addDevice(t, couple.second.userId);
    await t.run(async (ctx) => {
      await ctx.db.patch(older._id, { voip_push_token: "voip-token" });
      await ctx.db.patch(newer._id, { voip_push_token: "voip-token" });
    });
    const callId = await call(couple);
    expect(await t.query(internal.calls.prepare_call_ring, { call_id: callId })).toMatchObject([
      { device_id: newer.id, voip_push_token: "voip-token" },
    ]);
  });

  test("a ring goes to each active phone of the callee with a PushKit token, while the call rings", async () => {
    const { t, couple } = await setup();
    const phone = await addDevice(t, couple.second.userId);
    await t.run((ctx) => ctx.db.patch(phone._id, { voip_push_token: "voip-token" }));
    const callId = await call(couple);
    const rings = await t.query(internal.calls.prepare_call_ring, { call_id: callId });
    expect(rings).toEqual([
      {
        device_id: phone.id,
        voip_push_token: "voip-token",
        apns_environment: "sandbox",
        call_id: callId,
        caller_user_id: couple.first.userId,
        // The server holds no readable name, so the phone shows the callee's own name for the caller.
        caller_name: null,
        ring_expires_at: (await liveCalls(t))[0].ring_expires_at,
        is_video: false,
      },
    ]);
    await couple.second.as.mutation(api.calls.answer_call, { p_call_id: callId, p_device_id: newUuid() });
    expect(await t.query(internal.calls.prepare_call_ring, { call_id: callId })).toEqual([]);
  });

  test("a call started as video rings as video, stays video while the partner joins, and leaves a video row", async () => {
    const { t, couple } = await setup();
    const phone = await addDevice(t, couple.second.userId);
    await t.run((ctx) => ctx.db.patch(phone._id, { voip_push_token: "voip-token" }));
    const missed = newUuid();
    await couple.first.as.mutation(api.calls.start_call, { p_call_id: missed, p_device_id: newUuid(), p_video: true });
    expect(await couple.second.as.query(api.calls.get_live_call, {})).toMatchObject({ call_id: missed, is_video: true });
    expect(await t.query(internal.calls.prepare_call_ring, { call_id: missed })).toMatchObject([{ call_id: missed, is_video: true }]);
    tick(6_000);
    await couple.first.as.mutation(api.calls.end_call, { p_call_id: missed });
    expect(await callRows(t)).toMatchObject([{ id: missed, call: { outcome: "missed", is_video: true } }]);
    // Call back under the missed-call push calls back with video.
    expect((await missedCallPushes(t))[0].payload).toMatchObject({ type: "missed_call", video: true });

    // The partner's voice start answers the video call, which stays a video call.
    tick(1);
    const answered = newUuid();
    await couple.first.as.mutation(api.calls.start_call, { p_call_id: answered, p_device_id: newUuid(), p_video: true });
    await couple.second.as.mutation(api.calls.start_call, { p_call_id: newUuid(), p_device_id: newUuid(), p_video: false });
    expect(await couple.first.as.query(api.calls.get_live_call, {})).toMatchObject({ state: "active", is_video: true });
    await couple.second.as.mutation(api.calls.end_call, { p_call_id: answered });
    const [thread] = await couple.second.as.query(api.threads.get_conversation_threads, {});
    expect(thread.last_message_call).toMatchObject({ outcome: "completed", is_video: true });
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  describe("a ring no phone can show", () => {
    /** Runs the ring's push, then lets `ms` pass, the way the server's scheduler would. */
    async function letTimePass(t: TestConvex, ms: number) {
      for (const step of [0, ms, 0]) {
        vi.advanceTimersByTime(step);
        await t.finishInProgressScheduledFunctions();
      }
    }

    test("ends as unreachable after the grace, tells only the caller, and sends the missed-call push", async () => {
      const { t, couple } = await setup();
      const callId = await call(couple);
      await letTimePass(t, 4_000);
      expect(await liveCalls(t)).toMatchObject([{ id: callId, state: "ringing" }]);
      await letTimePass(t, 2_000);
      expect(await liveCalls(t)).toEqual([]);
      expect(await callRows(t)).toMatchObject([{ id: callId, call: { outcome: "missed", end: "unreachable" } }]);
      expect(await couple.first.as.query(api.calls.get_ring_outcome, { p_call_id: callId })).toEqual({ outcome: "unreachable" });
      expect(await couple.second.as.query(api.calls.get_ring_outcome, { p_call_id: callId })).toEqual({ outcome: "missed" });
      expect(await missedCallPushes(t)).toHaveLength(1);
      await t.finishAllScheduledFunctions(vi.runAllTimers);
    });

    test("keeps ringing once the callee's app shows the ring", async () => {
      const { t, couple } = await setup();
      const callId = await call(couple);
      await letTimePass(t, 1_000);
      await couple.second.as.mutation(api.calls.ring_reached, { p_call_id: callId, p_device_id: newUuid() });
      await letTimePass(t, 10_000);
      expect(await liveCalls(t)).toMatchObject([{ id: callId, state: "ringing", callee_rang_at: expect.any(String) }]);
      await t.finishAllScheduledFunctions(vi.runAllTimers);
    });

    test("a ring a push reached rings for the full time", async () => {
      const { t, couple } = await setup();
      const phone = await addDevice(t, couple.second.userId);
      await t.run((ctx) => ctx.db.patch(phone._id, { voip_push_token: "voip-token" }));
      for (const name of APNS_ENV) process.env[name] = "test-value";
      try {
        apnsSend.mockResolvedValue({ ok: true, providerMessageId: "apns-ok", environment: "sandbox" });
        const callId = await call(couple);
        await letTimePass(t, 10_000);
        expect(apnsSend).toHaveBeenCalledTimes(1);
        expect(await liveCalls(t)).toMatchObject([{ id: callId, state: "ringing" }]);
      } finally {
        for (const name of APNS_ENV) delete process.env[name];
        apnsSend.mockReset();
      }
      await t.finishAllScheduledFunctions(vi.runAllTimers);
    });

    test("only the callee may report a ring", async () => {
      const { t, couple } = await setup();
      const callId = await call(couple);
      const args = { p_call_id: callId, p_device_id: newUuid() };
      expect((await failure(couple.first.as.mutation(api.calls.ring_reached, args))).code).toBe("42501");
      const stranger = await createSignedInUser(t, {});
      expect((await failure(stranger.as.mutation(api.calls.ring_reached, args))).code).toBe("42501");
      expect((await liveCalls(t))[0].callee_rang_at).toBeUndefined();
    });
  });
});

describe("quality reports", () => {
  const report = (changes: Partial<Record<string, unknown>> = {}) => ({
    end_reason: "hung_up" as const,
    answered: true,
    answered_on_locked_phone: true,
    answer_to_audio_activated_ms: 180,
    answer_to_recording_ms: 450,
    answer_to_audio_sent_ms: 460,
    answer_to_audio_received_ms: 430,
    answer_to_audio_played_ms: 520,
    media_connected: true,
    answer_to_connected_ms: 420,
    path: "direct" as const,
    reconnects: 1,
    reconnecting_seconds: 3,
    longest_reconnect_seconds: 2.4,
    network_changes: 1,
    path_switches: 2,
    network_types: ["cellular" as const, "wifi" as const],
    audio_interruptions: 1,
    audio_interruption_ms: 640,
    audio_concealed_percent: 1.5,
    median_rtt_ms: 48,
    audio_loss_percent: 0.4,
    video_loss_percent: 1.2,
    video_received_seconds: 20,
    hottest_thermal_state: "fair" as const,
    thermal_seconds: { nominal: 20, fair: 10, serious: 0, critical: 0 },
    battery_start_percent: 85,
    battery_end_percent: 80,
    unplugged_seconds: 30,
    low_power_mode: false,
    microphone_mode_preferred: "voice_isolation" as const,
    microphone_mode_active: "voice_isolation" as const,
    camera_effects_supported: { portrait: true, center_stage: false, studio_light: true, reactions: true },
    camera_effects_active: { portrait: false, center_stage: false, studio_light: false, reactions: true },
    app_build: "412",
    video_sent: {
      first_camera: {
        seconds: 30,
        fps: 24,
        width: 1_080,
        height: 1_080,
        limits: { cpu: 0, bandwidth: 10, other: 0, none: 90 },
      },
      second_camera: { seconds: 28, fps: 29.5, width: 1_080, height: 1_080, encoder: "VideoToolbox" },
      screen: {
        seconds: 25,
        fps: 3.5,
        source_fps: 4,
        width: 1_080,
        height: 1_920,
        limits: { cpu: 80, bandwidth: 0, other: 0, none: 20 },
        encode_ms: 41.2,
        qp: 34.5,
        key_frames_per_minute: 2.4,
        encoder: "VideoToolbox",
        power_efficient_encoder: true,
      },
    },
    video_received: { screen: { seconds: 12, fps: 2.5, frames_dropped: 40, freezes: 6, decode_ms: 3.1 } },
    screen_captured_fps: 58.5,
    screen_pixel_format: "420f",
    encoder_resets: 0,
    encoder_failed_frames: 2,
    encoder_dropped_frames: 15,
    ...changes,
  });
  const reportCall = (person: TestCouple["first"], callId: string, changes: Partial<Record<string, unknown>> = {}) =>
    person.as.mutation(api.calls.report_call_quality, { p_call_id: callId, p_report: report(changes) as ReturnType<typeof report> });
  const reports = (t: TestConvex) => t.query(internal.calls.recent_call_reports, {});

  test("someone outside the call's couple, or no longer in it, cannot report it", async () => {
    const { t, couple } = await setup();
    const callId = await call(couple);
    const stranger = await createSignedInUser(t, {});
    const strangerCouple = await createCouple(t);
    for (const outsider of [stranger, strangerCouple.first]) {
      expect((await failure(reportCall(outsider, callId))).code).toBe("42501");
    }
    await expect(t.mutation(api.calls.report_call_quality, { p_call_id: callId, p_report: report() as ReturnType<typeof report> })).rejects.toThrow();
    expect((await failure(reportCall(couple.first, newUuid()))).code).toBe("42501");

    await couple.first.as.mutation(api.calls.end_call, { p_call_id: callId });
    await t.run((ctx) => endRelationshipForPair(ctx, couple.pairId, couple.second.userId, "user_left"));
    expect((await failure(reportCall(couple.first, callId))).code).toBe("42501");
    expect(await reports(t)).toEqual([]);
  });

  test("a report names each video stream by its role, so a camera on the second lane counts alone", async () => {
    const { t, couple } = await setup();
    const callId = await call(couple);
    await expect(reportCall(couple.first, callId, { video_sent: { third_camera: { seconds: 5 } } })).rejects.toThrow();
    expect(await reports(t)).toEqual([]);

    await reportCall(couple.first, callId, { video_sent: { second_camera: { seconds: 5, fps: 30 } }, video_received: undefined });
    const [stored] = await reports(t);
    expect(stored.video_sent).toEqual({ second_camera: { seconds: 5, fps: 30 } });
    expect(stored.video_received).toBeUndefined();
  });

  test("each person reports a call once, while it runs or after it ended, with numbers in range", async () => {
    const { t, couple } = await setup();
    const callId = await call(couple);
    await couple.second.as.mutation(api.calls.answer_call, { p_call_id: callId, p_device_id: newUuid() });
    // The phone that hangs up sends its report next to the end, so it can arrive first.
    await reportCall(couple.first, callId);
    await couple.first.as.mutation(api.calls.end_call, { p_call_id: callId });
    tick(1);
    await reportCall(couple.second, callId, { path: "turn", end_reason: "hung_up" });
    await reportCall(couple.second, callId, { app_build: "999" });
    expect(await reports(t)).toMatchObject([
      { call_id: callId, couple_id: couple.coupleId, user_id: couple.second.userId, role: "callee", path: "turn", app_build: "412" },
      { call_id: callId, couple_id: couple.coupleId, user_id: couple.first.userId, role: "caller", path: "direct", video_sent: { second_camera: { fps: 29.5 }, screen: { fps: 3.5, limits: { cpu: 80 }, encoder: "VideoToolbox" } }, video_received: { screen: { freezes: 6 } }, encoder_dropped_frames: 15, answer_to_audio_played_ms: 520, network_types: ["cellular", "wifi"], thermal_seconds: { fair: 10 }, camera_effects_supported: { portrait: true } },
    ]);

    const missed = await call(couple);
    await couple.second.as.mutation(api.calls.decline_call, { p_call_id: missed });
    await reportCall(couple.first, missed, {
      end_reason: "no_answer",
      answered: false,
      media_connected: false,
      path: undefined,
      answer_to_audio_played_ms: undefined,
      network_types: undefined,
    });
    for (const wrong of [
      { median_rtt_ms: -1 },
      { audio_loss_percent: 101 },
      { reconnecting_seconds: Number.NaN },
      { app_build: "9".repeat(33) },
      { video_sent: { second_camera: { seconds: 28, fps: 1_001 } } },
      { video_received: { first_camera: { seconds: 12, frames_dropped: -1, freezes: 0 } } },
      { video_sent: { screen: { seconds: 25, limits: { cpu: 101, bandwidth: 0, other: 0, none: 0 } } } },
      { video_sent: { first_camera: { seconds: 30, limits: { cpu: 0, bandwidth: Number.POSITIVE_INFINITY, other: 0, none: 0 } } } },
      { screen_pixel_format: "x".repeat(9) },
      { video_sent: { screen: { seconds: 25, qp: 256 } } },
      { encoder_dropped_frames: -1 },
      { video_sent: { second_camera: { seconds: 28, encoder: "x".repeat(65) } } },
      { answer_to_audio_played_ms: -5 },
      { answer_to_recording_ms: 3_600_001 },
      { longest_reconnect_seconds: Number.NaN },
      { audio_concealed_percent: 100.5 },
      { battery_end_percent: 101 },
      { thermal_seconds: { nominal: -1, fair: 0, serious: 0, critical: 0 } },
      { network_types: ["wifi", "wifi"] },
    ]) {
      expect((await failure(reportCall(couple.second, missed, wrong))).code).toBe("22023");
    }
    expect((await reports(t)).filter((row) => row.call_id === missed)).toMatchObject([
      { user_id: couple.first.userId, end_reason: "no_answer", media_connected: false },
    ]);
  });

  test("the couple's reports go when the relationship ends or is purged, and every report after 30 days", async () => {
    const { t, couple } = await setup();
    const other = await createCouple(t);
    for (const pair of [couple, other]) {
      const callId = await call(pair);
      await pair.first.as.mutation(api.calls.end_call, { p_call_id: callId });
      await reportCall(pair.first, callId);
      await reportCall(pair.second, callId);
    }
    await couple.first.as.mutation(api.identity.request_account_deletion, {});
    expect((await reports(t)).map((row) => row.couple_id)).toEqual([other.coupleId, other.coupleId]);

    const ended = await t.run(async (ctx) => (await ctx.db.query("couples").collect()).find((row) => row.id === couple.coupleId)!);
    const leftover = { ...report(), call_id: newUuid(), couple_id: couple.coupleId, user_id: couple.second.userId, role: "callee" as const, created_at: new Date().toISOString() };
    await t.run((ctx) => ctx.db.insert("call_reports", leftover));
    await t.run((ctx) => cleanupCoupleContent(ctx, ended, new Date().toISOString()));
    await t.run((ctx) => ctx.db.insert("call_reports", leftover));
    await t.run((ctx) => purgeCoupleContent(ctx, ended));
    expect((await reports(t)).map((row) => row.couple_id)).toEqual([other.coupleId, other.coupleId]);

    tick(29 * 86_400);
    await t.mutation(internal.retention.prune_expired_rows, {});
    expect(await reports(t)).toHaveLength(2);
    tick(2 * 86_400);
    await t.mutation(internal.retention.prune_expired_rows, {});
    expect(await reports(t)).toEqual([]);
  });
});

describe("call streak", () => {
  const callEvents = (t: TestConvex) =>
    t.run(async (ctx) =>
      (await ctx.db.query("couple_activity_events").collect()).filter((event) => event.activity_kind === "call_completed"),
    );

  test("a 30 second call writes nothing, and a call that ended before the job runs writes nothing", async () => {
    const { t, couple } = await setup();
    const callId = await call(couple);
    await couple.second.as.mutation(api.calls.answer_call, { p_call_id: callId, p_device_id: newUuid() });
    await vi.advanceTimersByTimeAsync(30_000);
    await couple.first.as.mutation(api.calls.end_call, { p_call_id: callId });
    await vi.advanceTimersByTimeAsync(60_000);
    await t.finishInProgressScheduledFunctions();
    expect(await callEvents(t)).toEqual([]);
    expect((await couple.first.as.query(api.streaks.get_couple_streak, {}))[0].current_count).toBe(0);
  });

  test("a 61 second call writes the day for both partners, whether answered directly or via glare start_call", async () => {
    const { t, couple } = await setup();
    const callId = await call(couple);
    await couple.second.as.mutation(api.calls.start_call, { p_call_id: newUuid(), p_device_id: newUuid(), p_video: false });
    await vi.advanceTimersByTimeAsync(61_000);
    await t.finishInProgressScheduledFunctions();
    await couple.first.as.mutation(api.calls.end_call, { p_call_id: callId });

    const events = await callEvents(t);
    expect(events).toHaveLength(2);
    expect(events.map((event) => event.user_id).sort()).toEqual([couple.first.userId, couple.second.userId].sort());
    expect((await couple.first.as.query(api.streaks.get_couple_streak, {}))[0]).toMatchObject({
      current_count: 1,
      current_user_contributed_today: true,
      partner_contributed_today: true,
    });
  });

  test("dedupe holds when record_call_streak_day runs twice", async () => {
    const { t, couple } = await setup();
    const callId = await call(couple);
    await couple.second.as.mutation(api.calls.answer_call, { p_call_id: callId, p_device_id: newUuid() });
    await vi.advanceTimersByTimeAsync(61_000);
    await t.finishInProgressScheduledFunctions();
    await t.mutation(internal.calls.record_call_streak_day, { call_id: callId });
    await couple.first.as.mutation(api.calls.end_call, { p_call_id: callId });

    expect(await callEvents(t)).toHaveLength(2);
    expect((await couple.first.as.query(api.streaks.get_couple_streak, {}))[0].current_count).toBe(1);
  });

  test("a call across midnight on the couple's clock writes both days and keeps the streak alive", async () => {
    const t = newTest();
    // Europe/Oslo is UTC+2 on 2026-10-10, so midnight Oslo is 2026-10-10T22:00:00Z.
    const couple = await createCouple(t, { timeZones: ["Europe/Oslo", "Europe/Oslo"] });
    await addDevice(t, couple.first.userId, { timeZone: "Europe/Oslo" });
    await addDevice(t, couple.second.userId, { timeZone: "Europe/Oslo" });
    vi.setSystemTime(new Date("2026-10-10T21:55:00.000Z"));

    const callId = await call(couple);
    await couple.second.as.mutation(api.calls.answer_call, { p_call_id: callId, p_device_id: newUuid() });
    // 21:56:00Z: first day (2026-10-10) recorded.
    await vi.advanceTimersByTimeAsync(60_000);
    await t.finishInProgressScheduledFunctions();
    expect(await callEvents(t)).toHaveLength(2);
    expect((await couple.first.as.query(api.streaks.get_couple_streak, {}))[0]).toMatchObject({
      current_count: 1,
      last_qualified_date: "2026-10-10",
    });

    // Keep heartbeats fresh across midnight (22:00:00Z) until 22:01:00Z (00:01 Oslo on 2026-10-11).
    await couple.first.as.mutation(api.calls.call_heartbeat, { p_call_id: callId });
    await couple.second.as.mutation(api.calls.call_heartbeat, { p_call_id: callId });
    for (let step = 0; step < 5; step += 1) {
      await vi.advanceTimersByTimeAsync(60_000);
      await couple.first.as.mutation(api.calls.call_heartbeat, { p_call_id: callId });
      await couple.second.as.mutation(api.calls.call_heartbeat, { p_call_id: callId });
      await t.finishInProgressScheduledFunctions();
    }
    // The daily break check after midnight sees the deadline already moved.
    await t.mutation(internal.streaks.detect_streak_breaks, {});
    await couple.first.as.mutation(api.calls.end_call, { p_call_id: callId });

    const events = await callEvents(t);
    expect(events).toHaveLength(4);
    const days = await t.run(async (ctx) => {
      const dates = new Set<string>();
      for (const event of events) {
        const day = await ctx.db.query("couple_days").withIndex("by_uuid", (q) => q.eq("id", event.couple_day_id)).unique();
        if (day) dates.add(day.local_date);
      }
      return [...dates].sort();
    });
    expect(days).toEqual(["2026-10-10", "2026-10-11"]);
    expect((await couple.first.as.query(api.streaks.get_couple_streak, {}))[0]).toMatchObject({
      current_count: 2,
      last_qualified_date: "2026-10-11",
    });
  });

  test("a stale heartbeat stops the next couple day from counting", async () => {
    const t = newTest();
    const couple = await createCouple(t, { timeZones: ["UTC", "UTC"] });
    await addDevice(t, couple.first.userId, { timeZone: "UTC" });
    await addDevice(t, couple.second.userId, { timeZone: "UTC" });
    // The sweep then runs at 00:00:52Z and 00:01:07Z, on either side of the next day's job at 00:01Z.
    vi.setSystemTime(new Date("2026-10-10T23:55:52.000Z"));

    const callId = await call(couple);
    await couple.second.as.mutation(api.calls.answer_call, { p_call_id: callId, p_device_id: newUuid() });
    await vi.advanceTimersByTimeAsync(60_000);
    await t.finishInProgressScheduledFunctions();
    expect(await callEvents(t)).toHaveLength(2);

    // The last heartbeats come at 23:59:25Z, so they go stale at 00:00:55Z, between that sweep and the job.
    for (const seconds of [0, 60, 60, 33]) {
      await vi.advanceTimersByTimeAsync(seconds * 1000);
      await t.finishInProgressScheduledFunctions();
      await couple.first.as.mutation(api.calls.call_heartbeat, { p_call_id: callId });
      await couple.second.as.mutation(api.calls.call_heartbeat, { p_call_id: callId });
    }
    await vi.advanceTimersByTimeAsync(97_000);
    await t.finishInProgressScheduledFunctions();
    expect(await liveCalls(t)).toHaveLength(1);
    expect(await callEvents(t)).toHaveLength(2);
    expect((await couple.first.as.query(api.streaks.get_couple_streak, {}))[0].current_count).toBe(1);
  });

  test("forgiving streak free save works through a 1-minute call on the save day", async () => {
    const t = newTest();
    const couple = await createCouple(t, { timeZones: ["UTC", "UTC"] });
    await addDevice(t, couple.first.userId, { timeZone: "UTC" });
    await addDevice(t, couple.second.userId, { timeZone: "UTC" });
    // Build a 3-day streak with its freeze already spent, then let Day 4 pass so Day 5 is the free save day.
    for (const day of ["2026-10-10", "2026-10-11", "2026-10-12"]) {
      vi.setSystemTime(new Date(`${day}T12:00:00.000Z`));
      const c = await call(couple);
      await couple.second.as.mutation(api.calls.answer_call, { p_call_id: c, p_device_id: newUuid() });
      await vi.advanceTimersByTimeAsync(61_000);
      await t.finishInProgressScheduledFunctions();
      await couple.first.as.mutation(api.calls.end_call, { p_call_id: c });
    }
    await t.run(async (ctx) => {
      const state = (await ctx.db.query("streak_states").first())!;
      await ctx.db.patch(state._id, { freeze_used_at: "2026-10-08T00:00:00.000Z" });
    });
    // Day 4 (Oct 13) missed -> break detected at start of Oct 14 (save day).
    vi.setSystemTime(new Date("2026-10-14T00:05:00.000Z"));
    await t.mutation(internal.streaks.detect_streak_breaks, {});
    expect((await couple.first.as.query(api.streaks.get_couple_streak, {}))[0]).toMatchObject({
      current_count: 0,
      save_available: true,
      restorable_count: 3,
    });
    const saveCall = await call(couple);
    await couple.second.as.mutation(api.calls.answer_call, { p_call_id: saveCall, p_device_id: newUuid() });
    await vi.advanceTimersByTimeAsync(61_000);
    await t.finishInProgressScheduledFunctions();
    await couple.first.as.mutation(api.calls.end_call, { p_call_id: saveCall });
    expect((await couple.first.as.query(api.streaks.get_couple_streak, {}))[0]).toMatchObject({
      current_count: 4,
      save_available: false,
      saved_on: "2026-10-14",
    });
  });
});

describe("call card", () => {
  const uploadMemoryPhoto = (t: TestConvex, user: TestCouple["first"], coupleId: string) =>
    uploadAsset(t, user, {
      kind: "memory_media",
      parentId: newUuid(),
      purpose: "memory_photo",
      mediaType: "image",
      extension: "jpg",
      mime: "image/jpeg",
      coupleId,
    });

  const playBoardTurn = async (couple: TestCouple, kind: "connect_four" | "dots_and_boxes" | "ultimate_tic_tac_toe", move: number) => {
    const game = await couple.first.as.mutation(api.boardGames.ensure_board_game, { p_kind: kind });
    const player = game.turn_user_id === couple.first.userId ? couple.first : couple.second;
    await player.as.mutation(api.boardGames.make_move, {
      ...op(),
      p_game_id: game.id,
      p_expected_version: game.version,
      p_move: move,
    });
  };

  test("endCall stores games played and the daily question answered during the call, get_memories sends them with the call's memory, and get_thread_messages adds up to 3 usable photos", async () => {
    const { t, couple } = await setup();
    await seedCatalog(t, textQuestions(2));
    await couple.first.as.mutation(api.daily.start_daily_challenge_snapshot, op());
    await couple.first.as.mutation(api.games.set_game_settings, { p_play_style: "against", p_language: "en" });

    // A game turn BEFORE the call does not belong to it.
    await playBoardTurn(couple, "connect_four", 3);
    tick(10);

    const callId = await call(couple);
    await couple.second.as.mutation(api.calls.answer_call, { p_call_id: callId, p_device_id: newUuid() });
    tick(5);

    // Play a board game twice and answer today's daily question during the call.
    await playBoardTurn(couple, "dots_and_boxes", 0);
    await playBoardTurn(couple, "dots_and_boxes", 1);
    const question = await currentQuestionFor(t, couple.first.userId);
    for (const [user, text] of [[couple.first, "Walking home"], [couple.second, "Dinner together"]] as const) {
      const operation = op();
      await user.as.mutation(api.daily.submit_daily_answer, {
        ...operation,
        p_instance_id: question.id,
        p_payload: await sealedAnswerPayload(user, question.id, { text }, operation.p_client_operation_id),
      });
    }

    // Save 4 photos during the call (first via create_memory, 3 more via attach_memory_media with p_call_id).
    const p1 = await uploadMemoryPhoto(t, couple.first, couple.coupleId);
    const p2 = await uploadMemoryPhoto(t, couple.second, couple.coupleId);
    const p3 = await uploadMemoryPhoto(t, couple.first, couple.coupleId);
    const p4 = await uploadMemoryPhoto(t, couple.second, couple.coupleId);
    const created = await sealedMemory(couple.first, { p_media_asset_ids: [p1.assetId], p_call_id: callId }, "Video call", "2026-10-10");
    const { p_note_body: _note, ...photosOnly } = created.args;
    const memoryId = await couple.first.as.mutation(api.memories.create_memory, photosOnly);
    tick(1);
    await couple.second.as.mutation(api.memories.attach_memory_media, {
      ...op(),
      p_memory_id: memoryId,
      p_media_asset_ids: [p2.assetId],
      p_call_id: callId,
    });
    tick(1);
    await couple.first.as.mutation(api.memories.attach_memory_media, {
      ...op(),
      p_memory_id: memoryId,
      p_media_asset_ids: [p3.assetId],
      p_call_id: callId,
    });
    tick(1);
    await couple.second.as.mutation(api.memories.attach_memory_media, {
      ...op(),
      p_memory_id: memoryId,
      p_media_asset_ids: [p4.assetId],
      p_call_id: callId,
    });

    // The memory says nothing about the call while it runs.
    const [duringCall] = await couple.first.as.query(api.memories.get_memories, {});
    expect(duringCall.call).toBeNull();

    tick(120);
    await couple.first.as.mutation(api.calls.end_call, { p_call_id: callId });

    // The call's end sends the memory again, past the phone's cursor, with what the call left.
    const changed = await couple.first.as.query(api.memories.get_memories, {
      p_updated_after: duringCall.sync_updated_at,
      p_cursor_memory_id: duringCall.memory_id,
    });
    expect(changed.map((row: { memory_id: string }) => row.memory_id)).toEqual([memoryId]);
    expect(changed[0].call).toEqual({
      duration_seconds: 128,
      games: ["dots_and_boxes"],
      daily_question: { short_prompt_en: expect.any(String), short_prompt_nb: expect.any(String) },
    });

    // A game turn AFTER the call does not belong to it.
    tick(5);
    await playBoardTurn(couple, "ultimate_tic_tac_toe", 40);

    // Thread list keeps the bare call summary and never marks the chat unread.
    const [thread] = await couple.second.as.query(api.threads.get_conversation_threads, {});
    expect(thread.has_unread).toBe(false);
    expect(thread.last_message_call).toEqual({
      outcome: "completed",
      duration_seconds: expect.any(Number),
      end: null,
      is_video: false,
      asleep: false,
    });

    // get_thread_messages enriches the completed call with up to 3 photos, memory_id, games, and daily_question.
    const page = await couple.second.as.query(api.threads.get_thread_messages, { p_thread_id: thread.thread_id, p_limit: 10 });
    expect(page.messages[0].call).toEqual({
      outcome: "completed",
      duration_seconds: expect.any(Number),
      end: null,
      is_video: false,
      asleep: false,
      memory_id: memoryId,
      photo_media_asset_ids: [p1.assetId, p2.assetId, p3.assetId],
      games: ["dots_and_boxes"],
      daily_question: {
        instance_id: question.id,
        question_id: question.question_id,
        short_prompt_en: expect.any(String),
        short_prompt_nb: expect.any(String),
        both_answered: true,
      },
    });

    // Moderation or deletion hides a photo from the call card, pulling in the 4th usable one.
    await t.run(async (ctx) => {
      const asset = (await ctx.db.query("media_assets").withIndex("by_uuid", (q) => q.eq("id", p2.assetId)).unique())!;
      await ctx.db.patch(asset._id, { moderation_status: "hidden" });
    });
    const afterModeration = await couple.second.as.query(api.threads.get_thread_messages, {
      p_thread_id: thread.thread_id,
      p_limit: 10,
    });
    expect(afterModeration.messages[0].call?.photo_media_asset_ids).toEqual([p1.assetId, p3.assetId, p4.assetId]);

    // Deleting the memory drops all thumbnails and memory_id from the call card.
    await t.run(async (ctx) => {
      const memory = (await ctx.db.query("memories").withIndex("by_uuid", (q) => q.eq("id", memoryId)).unique())!;
      await ctx.db.patch(memory._id, { deleted_at: new Date().toISOString() });
    });
    const afterDelete = await couple.second.as.query(api.threads.get_thread_messages, {
      p_thread_id: thread.thread_id,
      p_limit: 10,
    });
    expect(afterDelete.messages[0].call?.memory_id).toBeUndefined();
    expect(afterDelete.messages[0].call?.photo_media_asset_ids).toBeUndefined();
  });
});
