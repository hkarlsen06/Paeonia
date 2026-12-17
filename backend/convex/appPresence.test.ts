import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api, components } from "./_generated/api";
import { gameChatSubjectId } from "./lib/gameChatSubjects";
import { newUuid } from "./lib/ids";
import { appRoom, drawingRoom, type MemoryPhotoPlace, onlineUserIds } from "./lib/presence";
import { endRelationshipForPair } from "./lib/relationshipEnd";
import { encryptedPair } from "./encryption.testHelpers";
import { failure } from "./media.testing";
import { createCouple, createSignedInUser, newTest, type TestConvex, type TestUser } from "./test.setup";

beforeEach(() => {
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-11-15T12:00:00.000Z"));
});
afterEach(() => {
  vi.useRealTimers();
});

const setInApp = (user: TestUser, present: boolean, drawing = false, memoryPhoto: MemoryPhotoPlace | null = null) =>
  user.as.mutation(api.appPresence.set_app_presence, {
    p_present: present, p_drawing: drawing, p_memory_photo: memoryPhoto,
  });
const enterApp = (user: TestUser, drawing = false) => setInApp(user, true, drawing);
const setShows = (user: TestUser, shows: boolean) =>
  user.as.mutation(api.appPresence.set_shows_presence, { p_shows: shows });
const partnerOf = (user: TestUser) => user.as.query(api.appPresence.get_partner_presence, {});
const presenceTicketOf = (user: TestUser) => user.as.mutation(api.appPresence.create_presence_live_ticket, {});
const lastInAppOf = async (user: TestUser) => {
  const partner = (await user.as.query(api.memberStatus.get_partner_status, {})).partner;
  return { in_app: partner?.in_app, last_in_app_at: partner?.last_in_app_at };
};
const inAppRoom = (t: TestConvex, coupleId: string) =>
  t.run((ctx) => ctx.runQuery(components.presence.public.listRoom, { roomId: appRoom(coupleId) }));

describe("access", () => {
  test("a user without a couple, or without access, is refused by every function", async () => {
    const t = newTest();
    const stranger = await createSignedInUser(t);
    const unpaid = await createCouple(t, { entitled: false });
    for (const user of [stranger, unpaid.first]) {
      expect((await failure(enterApp(user))).code).toBe("42501");
      expect((await failure(setShows(user, false))).code).toBe("42501");
      expect((await failure(partnerOf(user))).code).toBe("42501");
      expect((await failure(presenceTicketOf(user))).code).toBe("42501");
    }
    expect(await inAppRoom(t, unpaid.coupleId)).toEqual([]);
  });
});

describe("presence room ticket", () => {
  beforeEach(() => {
    process.env.PAEONIA_LIVE_RELAY_URL = "wss://relay.example.test/canvas";
    process.env.PAEONIA_LIVE_RELAY_SECRET = "relay-secret";
    vi.stubGlobal("fetch", vi.fn(async () => new Response(null, { status: 204 })));
  });
  afterEach(() => {
    delete process.env.PAEONIA_LIVE_RELAY_URL;
    delete process.env.PAEONIA_LIVE_RELAY_SECRET;
    vi.unstubAllGlobals();
  });

  test("is signed for the presence room only while both partners show their presence", async () => {
    const { t, ...pair } = await encryptedPair();
    const couple = { first: pair.alice, second: pair.bob, coupleId: pair.coupleId };
    const ticket = await presenceTicketOf(couple.first);
    const claims = JSON.parse(atob(ticket!.ticket.split(".")[0].replace(/-/g, "+").replace(/_/g, "/")));
    expect(claims).toMatchObject({ c: couple.coupleId, u: couple.first.userId, ch: "presence" });

    await setShows(couple.second, false);
    expect(await presenceTicketOf(couple.first)).toBeNull();
    expect(await presenceTicketOf(couple.second)).toBeNull();
    expect(await partnerOf(couple.first)).toMatchObject({ shows_presence: true, partner_shows_presence: false });
    expect(await partnerOf(couple.second)).toMatchObject({ shows_presence: false, partner_shows_presence: true });

    await setShows(couple.second, true);
    expect(await presenceTicketOf(couple.second)).not.toBeNull();
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });
});

describe("partner presence", () => {
  test("shows the partner only while they are in the app", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    expect(await partnerOf(couple.second)).toEqual({ shows_presence: true, partner_shows_presence: true, partner: null });

    await enterApp(couple.first);
    expect(await partnerOf(couple.second)).toEqual({
      shows_presence: true,
      partner_shows_presence: true,
      partner: { games: [], drawing: false, memory_photo: null, chat: null, typing: null },
    });
    expect((await partnerOf(couple.first)).partner).toBeNull();

    await setInApp(couple.first, false);
    expect((await partnerOf(couple.second)).partner).toBeNull();
  });

  test("says when the partner opens the drawing and leaves it, and leaving the app leaves it too", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    await enterApp(couple.first, true);
    expect((await partnerOf(couple.second)).partner?.drawing).toBe(true);

    await enterApp(couple.first, false);
    expect((await partnerOf(couple.second)).partner?.drawing).toBe(false);

    await enterApp(couple.first, true);
    await setInApp(couple.first, false, true);
    expect((await partnerOf(couple.second)).partner).toBeNull();
    await enterApp(couple.first, false);
    expect((await partnerOf(couple.second)).partner?.drawing).toBe(false);

    // Hiding takes the person out of the drawing room as well.
    await enterApp(couple.first, true);
    await setShows(couple.first, false);
    expect(await t.run((ctx) => onlineUserIds(ctx, drawingRoom(couple.coupleId)))).toEqual([]);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("hiding works both ways, and turning it off leaves the app room at once", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    await enterApp(couple.first);
    await enterApp(couple.second);
    expect(await inAppRoom(t, couple.coupleId)).toHaveLength(2);

    expect(await setShows(couple.first, false)).toEqual({ shows_presence: false });
    expect((await inAppRoom(t, couple.coupleId)).map((row) => row.userId)).toEqual([couple.second.userId]);
    expect(await partnerOf(couple.first)).toEqual({ shows_presence: false, partner_shows_presence: true, partner: null });
    expect(await partnerOf(couple.second)).toEqual({ shows_presence: true, partner_shows_presence: false, partner: null });

    // A heartbeat from a phone that has not heard of the change yet shows nothing.
    await enterApp(couple.first);
    expect((await inAppRoom(t, couple.coupleId)).map((row) => row.userId)).toEqual([couple.second.userId]);

    await setShows(couple.first, true);
    await enterApp(couple.first);
    await setShows(couple.second, false);
    expect(await partnerOf(couple.second)).toEqual({ shows_presence: false, partner_shows_presence: true, partner: null });
    expect(await partnerOf(couple.first)).toEqual({ shows_presence: true, partner_shows_presence: false, partner: null });
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("the partner sees when this person was last in the app, while both show their presence", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    expect(await lastInAppOf(couple.second)).toEqual({ in_app: false, last_in_app_at: null });

    await enterApp(couple.first);
    expect(await lastInAppOf(couple.second)).toEqual({ in_app: true, last_in_app_at: null });
    vi.setSystemTime(new Date("2026-11-15T12:05:00.000Z"));
    await setInApp(couple.first, false);
    expect(await lastInAppOf(couple.second)).toEqual({ in_app: false, last_in_app_at: "2026-11-15T12:05:00.000Z" });

    // An app that stops without saying so is out once its heartbeats time out.
    vi.setSystemTime(new Date("2026-11-15T12:10:00.000Z"));
    await enterApp(couple.first);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    const timedOut = await lastInAppOf(couple.second);
    expect(timedOut.in_app).toBe(false);
    expect(timedOut.last_in_app_at! > "2026-11-15T12:10:00.000Z").toBe(true);

    // Coming back deletes the earlier time, so only the latest is kept.
    await enterApp(couple.first);
    expect((await t.run((ctx) => ctx.db.query("member_status").collect())).map((row) => row.left_app_at)).toEqual([]);
    await t.finishAllScheduledFunctions(vi.runAllTimers);

    // Hiding works both ways, and turning it off deletes both kinds of stored time.
    await setShows(couple.second, false);
    expect(await lastInAppOf(couple.second)).toEqual({ in_app: false, last_in_app_at: null });
    await setShows(couple.second, true);
    await setShows(couple.first, false);
    expect(await lastInAppOf(couple.second)).toEqual({ in_app: false, last_in_app_at: null });
    await setShows(couple.first, true);
    expect(await lastInAppOf(couple.second)).toEqual({ in_app: false, last_in_app_at: null });
    const stored = await t.run((ctx) => ctx.db.query("member_status").collect());
    expect(stored.map((row) => row.left_app_at)).toEqual([]);
  });

  test("a time from while one of the two hid stays hidden after they show again", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    const storedTimes = async () =>
      (await t.run((ctx) => ctx.db.query("member_status").collect())).map((row) => row.left_app_at);

    // The partner leaves the app and says so.
    await setShows(couple.first, false);
    await enterApp(couple.second);
    await setInApp(couple.second, false);
    expect(await storedTimes()).toEqual([expect.any(String)]);
    await setShows(couple.first, true);
    expect(await storedTimes()).toEqual([]);
    expect(await lastInAppOf(couple.first)).toEqual({ in_app: false, last_in_app_at: null });

    // The partner's app stops without saying so.
    await setShows(couple.first, false);
    await enterApp(couple.second);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    await setShows(couple.first, true);
    expect(await lastInAppOf(couple.first)).toEqual({ in_app: false, last_in_app_at: null });
  });

  test("says which games and chat the partner has open, and where they type", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    const gameChat = await gameChatSubjectId(couple.coupleId, "mind_meld");
    await enterApp(couple.first);
    await couple.first.as.mutation(api.games.set_game_presence, { p_kind: "ludo", p_present: true });
    await couple.first.as.mutation(api.games.set_game_presence, { p_kind: "mind_meld", p_present: true });
    await couple.first.as.mutation(api.chatPresence.set_chat_open, {
      p_couple_id: couple.coupleId, p_subject_kind: "couple", p_is_open: true,
    });
    await couple.first.as.mutation(api.chatPresence.set_chat_typing, {
      p_couple_id: couple.coupleId, p_subject_kind: "game", p_subject_id: gameChat, p_is_typing: true,
    });

    expect((await partnerOf(couple.second)).partner).toEqual({
      games: ["mind_meld", "ludo"],
      drawing: false,
      memory_photo: null,
      chat: { kind: "couple" },
      typing: { kind: "game", game_kind: "mind_meld" },
    });
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("says which memory photo the partner looks at, one at a time, until they leave it", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    const memoryId = newUuid();
    const first = { memory_id: memoryId.toUpperCase(), media_id: newUuid().toUpperCase() };
    const second = { memory_id: memoryId, media_id: newUuid() };
    const memoryPhoto = async () => (await partnerOf(couple.second)).partner?.memory_photo;

    await setInApp(couple.first, true, false, first);
    expect(await memoryPhoto()).toEqual({ memory_id: memoryId, media_id: first.media_id.toLowerCase() });

    await setInApp(couple.first, true, false, second);
    expect(await memoryPhoto()).toEqual(second);
    const openRooms = await t.run((ctx) =>
      ctx.runQuery(components.presence.public.listUser, { userId: couple.first.userId, onlineOnly: true }));
    expect(openRooms.filter(({ roomId }) => roomId.includes(":memory-photo:"))).toHaveLength(1);

    await setInApp(couple.first, true, false, null);
    expect(await memoryPhoto()).toBeNull();

    await setInApp(couple.first, true, false, second);
    await setInApp(couple.first, false, false, second);
    expect((await partnerOf(couple.second)).partner).toBeNull();
    await enterApp(couple.first);
    expect(await memoryPhoto()).toBeNull();

    expect((await failure(setInApp(couple.first, true, false, { memory_id: "memory", media_id: second.media_id }))).code)
      .toBe("22P02");
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("ending the relationship clears the app room", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    await enterApp(couple.first);
    await enterApp(couple.second);
    expect(await inAppRoom(t, couple.coupleId)).toHaveLength(2);

    await t.run((ctx) => endRelationshipForPair(ctx, couple.pairId, couple.first.userId, "user_left"));
    expect(await inAppRoom(t, couple.coupleId)).toEqual([]);
    expect((await failure(enterApp(couple.second))).code).toBe("42501");
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });
});
