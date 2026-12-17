import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
// Tests for what every game shares: settings, the overview, invites, presence, the relay ticket,
// and the registry that the shared code uses to reach a game. Draw & Guess has its own tests in
// drawAndGuess.test.ts.
import { TransactionMetricsTracker } from "convex-test/dist/transactionMetrics.js";
import { api, components } from "./_generated/api";
import { enrollPair } from "./encryption.testHelpers";
import { hmacSha256Hex } from "./lib/crypto";
import { newUuid } from "./lib/ids";
import { getByUuid } from "./lib/db";
import { gamePushStillWanted } from "./lib/gameRegistry";
import { purgeCoupleContent } from "./lib/relationshipCleanup";
import { gameRoom } from "./lib/presence";
import { endRelationshipForPair } from "./lib/relationshipEnd";
import { GAME_KINDS } from "./lib/validators";
import { endCouple, failure } from "./media.testing";
import { addDevice, createCouple, createSignedInUser, newTest, transactionClock, transactionIso, transactionNow, type TestConvex } from "./test.setup";

const START = Date.parse("2026-10-10T12:00:00.000Z");

beforeEach(() => {
  vi.useFakeTimers();
  vi.setSystemTime(new Date(START));
});
afterEach(() => {
  vi.useRealTimers();
});

const tick = (seconds: number) => vi.setSystemTime(new Date(Date.now() + seconds * 1000));

/** A couple with a push device each. */
async function startCouple() {
  const t = newTest();
  const couple = await createCouple(t);
  await addDevice(t, couple.first.userId);
  await addDevice(t, couple.second.userId);
  return { t, couple, a: couple.first, b: couple.second };
}

const outbox = (t: TestConvex) => t.run((ctx) => ctx.db.query("notification_outbox").collect());

describe("access", () => {
  test("a user without a couple cannot use the shared game functions", async () => {
    const t = newTest();
    const loner = await createSignedInUser(t, { name: "Loner" });
    expect((await failure(loner.as.query(api.games.get_games_overview, {}))).code).toBe("42501");
    expect((await failure(loner.as.mutation(api.games.set_game_settings, { p_play_style: "together", p_language: "en" }))).code).toBe("42501");
    expect((await failure(loner.as.mutation(api.games.mark_game_settings_seen, {}))).code).toBe("42501");
    expect((await failure(loner.as.mutation(api.games.mark_waiting_games_seen, {}))).code).toBe("42501");
    for (const kind of GAME_KINDS) {
      expect((await failure(loner.as.mutation(api.games.send_game_invite, { p_kind: kind }))).code).toBe("42501");
      expect((await failure(loner.as.mutation(api.games.set_game_presence, { p_kind: kind, p_present: true }))).code).toBe("42501");
      expect((await failure(loner.as.mutation(api.games.create_game_live_ticket, { p_kind: kind }))).code).toBe("42501");
      expect((await failure(loner.as.mutation(api.games.hide_waiting_game, { p_kind: kind }))).code).toBe("42501");
    }
  });

  test("a couple without a subscription cannot use them either", async () => {
    const t = newTest();
    const couple = await createCouple(t, { entitled: false });
    expect((await failure(couple.first.as.query(api.games.get_games_overview, {}))).code).toBe("42501");
    expect((await failure(couple.first.as.mutation(api.games.send_game_invite, { p_kind: "mind_meld" }))).code).toBe("42501");
    expect((await failure(couple.first.as.mutation(api.games.mark_game_settings_seen, {}))).code).toBe("42501");
    expect((await failure(couple.first.as.mutation(api.games.set_game_presence, { p_kind: "mind_meld", p_present: true }))).code).toBe("42501");
    expect((await failure(couple.first.as.mutation(api.games.hide_waiting_game, { p_kind: "mind_meld" }))).code).toBe("42501");
    expect((await failure(couple.first.as.mutation(api.games.mark_waiting_games_seen, {}))).code).toBe("42501");
  });

});

describe("settings", () => {
  test("either partner writes them and the last write wins", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    expect((await couple.first.as.query(api.games.get_games_overview, {})).settings).toBeNull();
    await couple.first.as.mutation(api.games.set_game_settings, { p_play_style: "together", p_language: "en" });
    const changed = await couple.second.as.mutation(api.games.set_game_settings, { p_play_style: "against", p_language: "nb" });
    expect(changed).toMatchObject({ play_style: "against", language: "nb", updated_by_user_id: couple.second.userId, couple_id: couple.coupleId });
    expect((await couple.first.as.query(api.games.get_games_overview, {})).settings).toMatchObject({ play_style: "against", language: "nb" });
    expect(await t.run((ctx) => ctx.db.query("game_settings").collect())).toHaveLength(1);
  });

  test("whoever sets them has seen them, and the partner is seen once they say so", async () => {
    const s = await startCouple();
    expect((await failure(s.b.as.mutation(api.games.mark_game_settings_seen, {}))).code).toBe("23514");
    const set = await s.a.as.mutation(api.games.set_game_settings, { p_play_style: "together", p_language: "en" });
    expect(set.seen_by_user_ids).toEqual([s.a.userId]);
    expect((await s.b.as.mutation(api.games.mark_game_settings_seen, {})).seen_by_user_ids).toEqual([s.a.userId, s.b.userId]);
    expect((await s.b.as.mutation(api.games.mark_game_settings_seen, {})).seen_by_user_ids).toEqual([s.a.userId, s.b.userId]);
    const changed = await s.b.as.mutation(api.games.set_game_settings, { p_play_style: "against", p_language: "nb" });
    expect(changed.seen_by_user_ids).toEqual([s.a.userId, s.b.userId]);
  });

  // Any write to the settings reruns the partner's games overview, and a phone may send this often.
  test("marking settings the caller has already seen writes no row", async () => {
    const s = await startCouple();
    await s.a.as.mutation(api.games.set_game_settings, { p_play_style: "together", p_language: "en" });
    const writes = vi.spyOn(TransactionMetricsTracker.prototype, "trackWrite");
    const writesOfMark = async () => {
      writes.mockClear();
      await s.b.as.mutation(api.games.mark_game_settings_seen, {});
      return writes.mock.calls.length;
    };
    const first = await writesOfMark();
    expect(await writesOfMark()).toBe(first - 1);
    writes.mockRestore();
  });

  test("a repeat of the caller's own settings writes nothing, and changes stop at the hourly limit", async () => {
    const s = await startCouple();
    const set = await s.a.as.mutation(api.games.set_game_settings, { p_play_style: "together", p_language: "en" });
    tick(60);
    expect(await s.a.as.mutation(api.games.set_game_settings, { p_play_style: "together", p_language: "en" })).toEqual(set);
    for (let index = 1; index < 30; index += 1) {
      await s.a.as.mutation(api.games.set_game_settings, { p_play_style: "together", p_language: index % 2 === 0 ? "en" : "nb" });
    }
    const refused = await failure(s.a.as.mutation(api.games.set_game_settings, { p_play_style: "against", p_language: "nb" }));
    expect(refused.code).toBe("53300");
    expect(await s.a.as.mutation(api.games.set_game_settings, { p_play_style: "together", p_language: "nb" })).toMatchObject({ language: "nb" });
  });

});

describe("get_games_overview", () => {
  test("names the caller, the partner, and the couple, and has no settings or presence at first", async () => {
    const s = await startCouple();
    expect(await s.a.as.query(api.games.get_games_overview, {})).toEqual({
      user_id: s.a.userId,
      partner_user_id: s.b.userId,
      couple_id: s.couple.coupleId,
      settings: null,
      presence: [],
      hidden_kinds: [],
      play_days: { streak: 0, total: 0, today: "2026-10-10" },
    });
    expect((await s.b.as.query(api.games.get_games_overview, {})).partner_user_id).toBe(s.a.userId);
  });

  test("counts the couple days both partners had a game open, in a row and in total", async () => {
    const s = await startCouple();
    const open = (user: typeof s.a, kind: "ludo" | "mind_meld") =>
      user.as.mutation(api.games.set_game_presence, { p_kind: kind, p_present: true });
    const playDays = async () => (await s.b.as.query(api.games.get_games_overview, {})).play_days;
    const day = 86_400_000;

    // Day 1 both play, in different games. Day 2 only one partner plays, with many heartbeats.
    await open(s.a, "ludo");
    await open(s.b, "mind_meld");
    expect(await playDays()).toEqual({ streak: 1, total: 1, today: "2026-10-10" });
    vi.setSystemTime(new Date(START + day));
    await open(s.a, "ludo");
    tick(30);
    await open(s.a, "ludo");
    expect(await playDays()).toEqual({ streak: 1, total: 1, today: "2026-10-11" });
    // Day 3 both play, so the streak starts again at 1. On day 4 it holds until someone misses the day.
    vi.setSystemTime(new Date(START + 2 * day));
    await open(s.b, "ludo");
    await open(s.a, "mind_meld");
    vi.setSystemTime(new Date(START + 3 * day));
    expect(await playDays()).toEqual({ streak: 1, total: 2, today: "2026-10-13" });
    vi.setSystemTime(new Date(START + 4 * day));
    expect(await playDays()).toEqual({ streak: 0, total: 2, today: "2026-10-14" });
    await s.t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("a play day is the couple day, which follows the partner whose clock is furthest behind", async () => {
    const t = newTest();
    const couple = await createCouple(t, { timeZones: ["Europe/Oslo", "America/Los_Angeles"] });
    // 01:00 on 2026-10-11 in Oslo is still 16:00 on 2026-10-10 in Los Angeles.
    vi.setSystemTime(new Date("2026-10-10T23:00:00.000Z"));
    await couple.first.as.mutation(api.games.set_game_presence, { p_kind: "ludo", p_present: true });
    // 23:30 in Los Angeles, the same couple day, though Oslo's date moved on long ago.
    vi.setSystemTime(new Date("2026-10-11T06:30:00.000Z"));
    await couple.second.as.mutation(api.games.set_game_presence, { p_kind: "ludo", p_present: true });
    expect((await couple.first.as.query(api.games.get_games_overview, {})).play_days).toEqual({
      streak: 1,
      total: 1,
      today: "2026-10-10",
    });
    // At midnight in Los Angeles a new couple day starts, and the streak waits for it.
    vi.setSystemTime(new Date("2026-10-11T07:30:00.000Z"));
    expect((await couple.first.as.query(api.games.get_games_overview, {})).play_days).toEqual({
      streak: 1,
      total: 1,
      today: "2026-10-11",
    });
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("returns the couple's settings once set", async () => {
    const s = await startCouple();
    const set = await s.a.as.mutation(api.games.set_game_settings, { p_play_style: "against", p_language: "nb" });
    expect((await s.b.as.query(api.games.get_games_overview, {})).settings).toEqual(set);
  });

  test("lists a kind while either partner has it open, once either partner opened it, or with an invite from the caller", async () => {
    const s = await startCouple();
    const opened = await transactionIso(s.t);
    await s.a.as.mutation(api.games.set_game_presence, { p_kind: "mind_meld", p_present: true });
    await s.b.as.mutation(api.games.set_game_presence, { p_kind: "connect_four", p_present: true });
    const invited = await s.a.as.mutation(api.games.send_game_invite, { p_kind: "story_chain" });
    // A kind that was opened and closed again keeps its entry for the time it was played.
    await s.a.as.mutation(api.games.set_game_presence, { p_kind: "dots_and_boxes", p_present: true });
    tick(90);
    const closed = new Date(Date.now()).toISOString();
    await s.a.as.mutation(api.games.set_game_presence, { p_kind: "dots_and_boxes", p_present: false });

    // Entries follow the order of GAME_KINDS: mind_meld, story_chain, connect_four, dots_and_boxes.
    expect((await s.a.as.query(api.games.get_games_overview, {})).presence).toEqual([
      { kind: "mind_meld", my_present: true, partner_present: false, last_invite_at: null, last_played_at: opened },
      { kind: "story_chain", my_present: false, partner_present: false, last_invite_at: invited.sent_at, last_played_at: null },
      { kind: "connect_four", my_present: false, partner_present: true, last_invite_at: null, last_played_at: opened },
      { kind: "dots_and_boxes", my_present: false, partner_present: false, last_invite_at: null, last_played_at: closed },
    ]);
    // The partner's view swaps the two sides, the invite belongs to the sender only, and play times are shared.
    expect((await s.b.as.query(api.games.get_games_overview, {})).presence).toEqual([
      { kind: "mind_meld", my_present: false, partner_present: true, last_invite_at: null, last_played_at: opened },
      { kind: "connect_four", my_present: true, partner_present: false, last_invite_at: null, last_played_at: opened },
      { kind: "dots_and_boxes", my_present: false, partner_present: false, last_invite_at: null, last_played_at: closed },
    ]);
    await s.t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("an open screen moves the play time forward every 5 minutes, and closing it moves it at once", async () => {
    const s = await startCouple();
    const playedAt = async () => (await s.b.as.query(api.games.get_games_overview, {})).presence[0]?.last_played_at;
    const heartbeat = () => s.a.as.mutation(api.games.set_game_presence, { p_kind: "ludo", p_present: true });
    await heartbeat();
    const timestamp = await transactionClock(s.t);
    expect(await playedAt()).toBe(timestamp(new Date(START).toISOString()));

    tick(4 * 60 + 59);
    await heartbeat();
    expect(await playedAt()).toBe(timestamp(new Date(START).toISOString()));
    vi.setSystemTime(new Date(Date.parse(timestamp(START)) + 5 * 60_000));
    await heartbeat();
    expect(await playedAt()).toBe(new Date(Date.parse(timestamp(START)) + 5 * 60_000).toISOString());

    tick(30);
    await s.a.as.mutation(api.games.set_game_presence, { p_kind: "ludo", p_present: false });
    expect(await playedAt()).toBe(new Date(Date.parse(timestamp(START)) + 5 * 60_000 + 30_000).toISOString());
    await s.t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("closing a screen that is not open writes nothing", async () => {
    const s = await startCouple();
    await s.a.as.mutation(api.games.set_game_presence, { p_kind: "ludo", p_present: true });
    await s.a.as.mutation(api.games.set_game_presence, { p_kind: "ludo", p_present: false });
    const before = await s.b.as.query(api.games.get_games_overview, {});
    tick(30);
    for (let index = 0; index < 5; index += 1) {
      await s.a.as.mutation(api.games.set_game_presence, { p_kind: "ludo", p_present: false });
    }
    expect(await s.b.as.query(api.games.get_games_overview, {})).toEqual(before);
    await s.t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("a stranger's rows stay out", async () => {
    const s = await startCouple();
    const other = await createCouple(s.t);
    await other.first.as.mutation(api.games.set_game_presence, { p_kind: "mind_meld", p_present: true });
    await other.first.as.mutation(api.games.set_game_settings, { p_play_style: "together", p_language: "nb" });
    expect(await s.a.as.query(api.games.get_games_overview, {})).toMatchObject({ settings: null, presence: [] });
  });
});

describe("presence and invites for every kind", () => {
  test("each kind has its own presence, and a screen goes offline 60 seconds after its last heartbeat", async () => {
    // The presence component times sessions out with scheduled functions, so fake every timer.
    vi.useFakeTimers();
    const s = await startCouple();
    const partnerSees = async () =>
      (await s.b.as.query(api.games.get_games_overview, {})).presence.filter((entry) => entry.partner_present).map((entry) => entry.kind);
    await s.a.as.mutation(api.games.set_game_presence, { p_kind: "mind_meld", p_present: true });
    await s.a.as.mutation(api.games.set_game_presence, { p_kind: "draw_and_guess", p_present: true });
    expect(await partnerSees()).toEqual(["draw_and_guess", "mind_meld"]);

    // Closing a screen ends it at once.
    await s.a.as.mutation(api.games.set_game_presence, { p_kind: "draw_and_guess", p_present: false });
    expect(await partnerSees()).toEqual(["mind_meld"]);

    // An app that stops sending heartbeats goes offline without a cron.
    const lastHeartbeat = Date.now();
    await s.t.finishAllScheduledFunctions(vi.runAllTimers);
    expect(Date.now() - lastHeartbeat).toBeGreaterThanOrEqual(60_000);
    expect(await partnerSees()).toEqual([]);
  });

  test("ending the relationship removes both partners' presence, and a former partner can no longer send or read it", async () => {
    const s = await startCouple();
    const other = await createCouple(s.t);
    for (const user of [s.a, s.b]) await user.as.mutation(api.games.set_game_presence, { p_kind: "mind_meld", p_present: true });
    await other.first.as.mutation(api.games.set_game_presence, { p_kind: "mind_meld", p_present: true });
    const room = (coupleId: string) =>
      s.t.run((ctx) => ctx.runQuery(components.presence.public.listRoom, { roomId: gameRoom(coupleId, "mind_meld") }));
    expect(await room(s.couple.coupleId)).toHaveLength(2);

    await s.t.run((ctx) => endRelationshipForPair(ctx, s.couple.pairId, s.a.userId, "user_left"));
    expect(await room(s.couple.coupleId)).toEqual([]);
    expect((await room(other.coupleId)).map((row) => row.userId)).toEqual([other.first.userId]);
    for (const user of [s.a, s.b]) {
      expect((await failure(user.as.mutation(api.games.set_game_presence, { p_kind: "mind_meld", p_present: true }))).code).toBe("42501");
      expect((await failure(user.as.query(api.games.get_games_overview, {}))).code).toBe("42501");
    }
    await s.t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("an open game screen does not silence an invite", async () => {
    const s = await startCouple();
    await s.b.as.mutation(api.games.set_game_presence, { p_kind: "mind_meld", p_present: true });
    await s.a.as.mutation(api.games.send_game_invite, { p_kind: "mind_meld" });
    expect(await outbox(s.t)).toHaveLength(1);
    await s.t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("an invite for another kind is stored per kind and limited to one every 15 minutes", async () => {
    const s = await startCouple();
    const kind = "ultimate_tic_tac_toe";
    const sent = await s.a.as.mutation(api.games.send_game_invite, { p_kind: kind });
    const timestamp = await transactionClock(s.t);
    expect(sent.sent_at).toBe(timestamp(new Date(START).toISOString()));
    const [row] = await outbox(s.t);
    expect(row).toMatchObject({
      recipient_user_id: s.b.userId,
      payload: { type: "game_invite", game_kind: kind, couple_id: s.couple.coupleId, route: "games", deeplink: "paeonia://games/ultimate-tic-tac-toe" },
    });
    expect(row.payload).not.toHaveProperty("game_id");

    tick(14 * 60 + 59);
    expect((await failure(s.a.as.mutation(api.games.send_game_invite, { p_kind: kind }))).code).toBe("53300");
    // The limit is per sender and per kind.
    await s.b.as.mutation(api.games.send_game_invite, { p_kind: kind });
    await s.a.as.mutation(api.games.send_game_invite, { p_kind: "story_chain" });
    vi.setSystemTime(new Date(Date.parse(sent.sent_at) + 15 * 60_000));
    expect((await s.a.as.mutation(api.games.send_game_invite, { p_kind: kind })).sent_at > sent.sent_at).toBe(true);
    expect((await s.t.run((ctx) => ctx.db.query("game_invites").collect())).map((invite) => invite.kind).sort()).toEqual([
      kind,
      kind,
      "story_chain",
    ].sort());
    await s.t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("invites across games push four in a row and about six an hour, and the rest are saved without a push", async () => {
    const s = await startCouple();
    const kinds = GAME_KINDS.slice(0, 5);
    for (const kind of kinds) await s.a.as.mutation(api.games.send_game_invite, { p_kind: kind });
    const invited = (await s.a.as.query(api.games.get_games_overview, {})).presence.filter((entry) => entry.last_invite_at !== null);
    expect(invited.map((entry) => entry.kind).sort()).toEqual([...kinds].sort());
    expect(await outbox(s.t)).toHaveLength(4);
    tick(11 * 60);
    await s.a.as.mutation(api.games.send_game_invite, { p_kind: GAME_KINDS[5] });
    expect(await outbox(s.t)).toHaveLength(5);
    await s.t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("the push payload carries the deep link of its kind", async () => {
    const s = await startCouple();
    for (const kind of GAME_KINDS) {
      await s.a.as.mutation(api.games.send_game_invite, { p_kind: kind });
      // Invites across games push about six times an hour.
      tick(11 * 60);
    }
    const links = Object.fromEntries(
      (await outbox(s.t)).map((row) => [(row.payload as { game_kind: string }).game_kind, (row.payload as { deeplink: string }).deeplink]),
    );
    expect(links).toEqual({
      draw_and_guess: "paeonia://games/draw-and-guess",
      mind_meld: "paeonia://games/mind-meld",
      exquisite_corpse: "paeonia://games/exquisite-corpse",
      story_chain: "paeonia://games/story-chain",
      connect_four: "paeonia://games/connect-four",
      dots_and_boxes: "paeonia://games/dots-and-boxes",
      ultimate_tic_tac_toe: "paeonia://games/ultimate-tic-tac-toe",
      ludo: "paeonia://games/ludo",
      consensio: "paeonia://games/consensio",
      piccante: "paeonia://games/piccante",
      guess_my_spot: "paeonia://games/guess-my-spot",
    });
    await s.t.finishAllScheduledFunctions(vi.runAllTimers);
  });
});

describe("live ticket", () => {
  const decode = (ticket: string) => JSON.parse(atob(ticket.split(".")[0].replace(/-/g, "+").replace(/_/g, "/")));

  test("carries the game channel and is signed for the relay", async () => {
    process.env.PAEONIA_LIVE_RELAY_URL = "wss://relay.example.test/canvas";
    process.env.PAEONIA_LIVE_RELAY_SECRET = "relay-secret";
    try {
      const s = await startCouple();
      await enrollPair(s.t, s.couple);
      const ticket = await s.a.as.mutation(api.games.create_game_live_ticket, { p_kind: "draw_and_guess" });
      expect(ticket!.url).toBe("wss://relay.example.test/canvas");
      expect(decode(ticket!.ticket)).toMatchObject({ c: s.couple.coupleId, u: s.a.userId, ch: "draw_and_guess" });
      const [payload, signature] = ticket!.ticket.split(".");
      expect(signature).toBe(await hmacSha256Hex("relay-secret", payload));
      expect(Date.parse(ticket!.expires_at)).toBe(await transactionNow(s.t) + 60_000);

      // The widget canvas ticket keeps working without a channel.
      const widget = await s.a.as.mutation(api.widget.create_widget_live_ticket, {});
      expect(decode(widget!.ticket)).not.toHaveProperty("ch");
    } finally {
      delete process.env.PAEONIA_LIVE_RELAY_URL;
      delete process.env.PAEONIA_LIVE_RELAY_SECRET;
    }
  });

  test("the channel is the game kind, for every kind", async () => {
    process.env.PAEONIA_LIVE_RELAY_URL = "wss://relay.example.test/canvas";
    process.env.PAEONIA_LIVE_RELAY_SECRET = "relay-secret";
    try {
      const s = await startCouple();
      await enrollPair(s.t, s.couple);
      for (const kind of GAME_KINDS) {
        const ticket = await s.a.as.mutation(api.games.create_game_live_ticket, { p_kind: kind });
        expect(decode(ticket!.ticket)).toMatchObject({ c: s.couple.coupleId, u: s.a.userId, ch: kind });
      }
    } finally {
      delete process.env.PAEONIA_LIVE_RELAY_URL;
      delete process.env.PAEONIA_LIVE_RELAY_SECRET;
    }
  });

  test("tickets for the canvas, the games and calls share one limit", async () => {
    const s = await startCouple();
    for (let index = 0; index < 60; index += 1) {
      await s.a.as.mutation(api.games.create_game_live_ticket, { p_kind: "ludo" });
      await s.a.as.mutation(api.widget.create_widget_live_ticket, {});
    }
    expect((await failure(s.a.as.mutation(api.games.create_game_live_ticket, { p_kind: "ludo" }))).code).toBe("53300");
    expect((await failure(s.a.as.mutation(api.widget.create_widget_live_ticket, {}))).code).toBe("53300");
    // The partner has a limit of their own.
    expect(await s.b.as.mutation(api.widget.create_widget_live_ticket, {})).toBeNull();
    tick(60);
    expect(await s.a.as.mutation(api.games.create_game_live_ticket, { p_kind: "ludo" })).toBeNull();
  });

  test("is null while the relay is not configured", async () => {
    const s = await startCouple();
    expect(await s.a.as.mutation(api.games.create_game_live_ticket, { p_kind: "draw_and_guess" })).toBeNull();
    expect(await s.a.as.mutation(api.games.create_game_live_ticket, { p_kind: "mind_meld" })).toBeNull();
  });
});

describe("registry", () => {
  const payload = (coupleId: string, kind: string) => ({ couple_id: coupleId, game_kind: kind, round_id: newUuid(), game_id: newUuid() });

  test("a game push for a round that does not exist or an unknown game is out of date, and only open invites stay wanted", async () => {
    const s = await startCouple();
    const wanted = (kind: Parameters<typeof gamePushStillWanted>[1], data: Record<string, unknown>) =>
      s.t.run((ctx) => gamePushStillWanted(ctx, kind, data, s.b.userId));
    const mindMeld = payload(s.couple.coupleId, "mind_meld");
    for (const kind of ["game_turn_ready", "game_result", "game_turn_reminder"] as const) {
      expect(await wanted(kind, mindMeld)).toEqual({ wanted: false, reason: "out_of_date" });
    }
    expect(await wanted("game_invite", mindMeld)).toEqual({ wanted: false, reason: "out_of_date" });
    const invite = await s.a.as.mutation(api.games.send_game_invite, { p_kind: "mind_meld" });
    expect(await wanted("game_invite", {
      ...mindMeld, actor_user_id: s.a.userId, invite_sent_at: invite.sent_at,
    })).toEqual({ wanted: true });
    // A push that names no known game has nothing to wait for either.
    expect(await wanted("game_turn_ready", { ...mindMeld, game_kind: "chess" })).toEqual({ wanted: false, reason: "out_of_date" });
    expect(await wanted("game_turn_ready", { couple_id: s.couple.coupleId })).toEqual({ wanted: false, reason: "out_of_date" });
    await s.t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("a push without a couple, or for a couple the recipient lost, is ineligible", async () => {
    const s = await startCouple();
    expect(await s.t.run((ctx) => gamePushStillWanted(ctx, "game_turn_ready", { game_kind: "mind_meld" }, s.b.userId))).toEqual({
      wanted: false,
      reason: "ineligible",
    });
    await endCouple(s.t, s.couple.coupleId, s.a.userId);
    expect(await s.t.run((ctx) => gamePushStillWanted(ctx, "game_invite", payload(s.couple.coupleId, "mind_meld"), s.a.userId))).toEqual({
      wanted: false,
      reason: "ineligible",
    });
  });

  test("cleanup deletes the couple's shared game rows and keeps another couple's", async () => {
    const s = await startCouple();
    const other = await createCouple(s.t);
    await s.a.as.mutation(api.games.set_game_settings, { p_play_style: "together", p_language: "en" });
    await other.first.as.mutation(api.games.set_game_settings, { p_play_style: "together", p_language: "en" });
    await s.a.as.mutation(api.games.send_game_invite, { p_kind: "connect_four" });
    await s.b.as.mutation(api.games.send_game_invite, { p_kind: "story_chain" });
    await s.a.as.mutation(api.games.set_game_presence, { p_kind: "ludo", p_present: true });
    await other.first.as.mutation(api.games.set_game_presence, { p_kind: "ludo", p_present: true });
    await s.a.as.mutation(api.drawAndGuess.ensure_draw_and_guess_game, {});
    await other.first.as.mutation(api.drawAndGuess.ensure_draw_and_guess_game, {});
    await s.t.run(async (ctx) => purgeCoupleContent(ctx, (await getByUuid(ctx, "couples", s.couple.coupleId))!));

    const left = await s.t.run(async (ctx) => ({
      settings: (await ctx.db.query("game_settings").collect()).map((row) => row.couple_id),
      invites: (await ctx.db.query("game_invites").collect()).map((row) => row.couple_id),
      plays: (await ctx.db.query("game_plays").collect()).map((row) => row.couple_id),
      playDays: (await ctx.db.query("game_play_days").collect()).map((row) => row.couple_id),
      games: (await ctx.db.query("games").collect()).map((row) => row.couple_id),
    }));
    // The other couple keeps everything.
    expect(left).toEqual({
      settings: [other.coupleId],
      invites: [],
      plays: [other.coupleId],
      playDays: [other.coupleId],
      games: [other.coupleId],
    });
    await s.t.finishAllScheduledFunctions(vi.runAllTimers);
  });
});
