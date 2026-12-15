import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api, internal } from "./_generated/api";
import { encryptedPair } from "./encryption.testHelpers";
import { buildAppApsPayload } from "./lib/apns";
import { sha256Hex } from "./lib/crypto";
import { getByUuid } from "./lib/db";
import { TURN_REMINDER_AFTER_MS } from "./lib/games";
import { newUuid } from "./lib/ids";
import { newPiccanteState, piccanteBackend } from "./lib/piccante";
import { nowIso } from "./lib/time";
import { failure, op } from "./media.testing";
import { deliverDuePushes } from "./push.testing";
import schema from "./schema";
import { addDevice } from "./test.setup";

type Pair = Awaited<ReturnType<typeof encryptedPair>>;
type Member = Pair["alice"];
const NOTE = "CANARY-PICCANTE-NOTE";

const hex = (bytes: Uint8Array) => Array.from(bytes, b => b.toString(16).padStart(2, "0")).join("");
const view = (m: Member) => m.as.query(api.piccante.get_piccante, {});

/** An independent writer for the hide format the Swift client sends. */
async function sealedHide(member: Member, gameId: string, gameNumber: number, size: number, chili: number, operation: string, note = "") {
  const salts = Array.from({ length: size * size }, () => hex(crypto.getRandomValues(new Uint8Array(16))));
  const object = `${gameId}:${gameNumber}`;
  // The server only reads envelope sizes, so the fixture's 17 plaintext bytes are ASCII.
  const opening = (tile: number) => `${tile === chili ? 1 : 0}${salts[tile].slice(0, 16)}`;
  const commitments = await Promise.all(salts.map((salt, tile) =>
    sha256Hex(`piccante_tile:${gameId}:${gameNumber}:${member.userId}:${tile}:${tile === chili ? 1 : 0}:${salt}`)));
  const openings = await Promise.all(salts.map((_, tile) => member.seal("piccante_tile", `${object}:${tile}`, operation, opening(tile), "g")));
  return {
    salts,
    hide: {
      revision: operation, commitments, openings,
      chili: await member.seal("piccante_chili", object, operation, `${String.fromCharCode(65 + chili)}${"s".repeat(16)}`, "g"),
      note: await member.seal("piccante_note", object, operation, note.padEnd(240, " "), "g"),
    },
  };
}

async function setup() {
  const p = await encryptedPair();
  await p.alice.as.mutation(api.games.set_game_settings, { p_play_style: "against", p_language: "en" });
  const initial = await p.alice.as.mutation(api.piccante.ensure_piccante_game, {});
  const gameId = initial.game!.id;
  const args = async (m: Member, operation = newUuid()) => ({ ...op(operation), p_game_id: gameId, p_expected_version: (await view(m)).game!.version });
  const hide = async (m: Member, chili: number, note = "") => {
    const operation = newUuid();
    const { hide, salts } = await sealedHide(m, gameId, (await view(m)).game!.game_number, 3, chili, operation, note);
    await m.as.mutation(api.piccante.hide_piccante_chili, { ...await args(m, operation), p_sealed_hide: hide, p_game_number: 1, p_size: 3 });
    return salts;
  };
  return { ...p, gameId, args, hide };
}

async function ready(aliceTile = 0, bobTile = 8) {
  const s = await setup();
  await s.alice.as.mutation(api.piccante.choose_piccante_size, { ...await s.args(s.alice), p_size: 3 });
  const aliceSalts = await s.hide(s.alice, aliceTile, NOTE);
  const bobSalts = await s.hide(s.bob, bobTile, "");
  const openings = (tile: number) => [
    { p_user_id: s.alice.userId, p_chili: tile === aliceTile, p_salt: aliceSalts[tile] },
    { p_user_id: s.bob.userId, p_chili: tile === bobTile, p_salt: bobSalts[tile] },
  ];
  return { ...s, openings };
}

async function storage(p: Pair) {
  return p.t.run(async ctx => {
    const tables = Object.keys(schema.tables) as (keyof typeof schema.tables)[];
    const rows = await Promise.all(tables.map(table => ctx.db.query(table).collect()));
    return JSON.stringify([rows, await ctx.db.system.query("_scheduled_functions").collect()]);
  });
}

describe("encrypted Piccante", () => {
  test("a new couple's round is encrypted and refuses plaintext and misbound hides", async () => {
    const s = await setup();
    await s.alice.as.mutation(api.piccante.choose_piccante_size, { ...await s.args(s.alice), p_size: 3 });
    expect((await failure(s.alice.as.mutation(api.piccante.hide_piccante_chili, { ...await s.args(s.alice), p_tile: 0, p_note: NOTE }))).code).toBe("42501");
    const operation = newUuid();
    const good = (await sealedHide(s.alice, s.gameId, 1, 3, 4, operation)).hide;
    const send = (hide: typeof good, id = operation) => failure(s.alice.as.mutation(api.piccante.hide_piccante_chili,
      { ...op(id), p_game_id: s.gameId, p_expected_version: 2, p_sealed_hide: hide, p_game_number: 1, p_size: 3 }));
    const swapped = [...good.openings];
    [swapped[0], swapped[1]] = [swapped[1], swapped[0]];
    expect((await send({ ...good, openings: swapped })).code).toBe("42501");
    expect((await send({ ...good, commitments: good.commitments.map(() => good.commitments[0]) })).code).toBe("42501");
    expect((await send({ ...good, commitments: good.commitments.slice(1), openings: good.openings.slice(1) })).code).toBe("42501");
    expect((await send(good, newUuid())).code).toBe("42501");
    expect((await send({ ...good, note: await s.alice.seal("piccante_note", `${s.gameId}:1`, operation, "short", "g") })).code).toBe("42501");
    const forged = (await sealedHide(s.bob, s.gameId, 1, 3, 4, operation)).hide;
    expect((await send(forged)).code).toBe("42501");
    expect((await view(s.alice)).game!.my_chili).toBeNull();
    await s.alice.as.mutation(api.piccante.hide_piccante_chili,
      { ...op(operation), p_game_id: s.gameId, p_expected_version: 2, p_sealed_hide: good, p_game_number: 1, p_size: 3 });
    const mine = (await view(s.alice)).game!;
    expect(mine.sealed!.mine).toEqual({ chili: good.chili, note: good.note });
    expect(mine.my_chili).toBeNull();
    const partner = (await view(s.bob)).game!;
    expect(partner.partner_hidden).toBe(true);
    expect(partner.sealed!.mine).toBeNull();
    expect(JSON.stringify(partner)).not.toContain(good.chili);
    expect(JSON.stringify(partner)).not.toContain(good.note);
    for (const opening of good.openings) expect(JSON.stringify(partner)).not.toContain(opening);
  });

  test("a bite waits for both openings, releases only that tile and settles once", async () => {
    const s = await ready(0, 8);
    expect((await view(s.bob)).game!.turn_user_id).toBe(s.bob.userId);
    const bite = await s.bob.as.mutation(api.piccante.bite_piccante_chocolate, { ...await s.args(s.bob), p_tile: 4 });
    expect(await s.t.run(ctx => piccanteBackend.waitingFor!(ctx, s.coupleId, s.bob.userId))).toEqual([]);
    expect(bite.game!.turn_user_id).toBeNull();
    expect(bite.game!.bites).toEqual([]);
    expect(bite.game!.sealed!.pending_bite).toEqual({ tile: 4, user_id: s.bob.userId });
    const released = (await view(s.alice)).game!.sealed!.openings;
    expect(released.map(o => [o.user_id, o.tile])).toEqual([[s.alice.userId, 4], [s.bob.userId, 4]]);
    expect((await failure(s.alice.as.mutation(api.piccante.bite_piccante_chocolate, { ...await s.args(s.alice), p_tile: 5 }))).code).toBe("42501");
    const resolve = (m: Member, tile: number, openings = s.openings(tile)) =>
      m.as.mutation(api.piccante.resolve_piccante_bite, { p_game_id: s.gameId, p_tile: tile, p_openings: openings });
    const lie = s.openings(4).map(o => ({ ...o, p_chili: true }));
    expect((await failure(resolve(s.bob, 4, lie))).code).toBe("42501");
    expect((await failure(resolve(s.bob, 4, s.openings(4).slice(0, 1)))).code).toBe("42501");
    expect((await failure(resolve(s.bob, 5))).code).toBe("40001");
    const settled = await resolve(s.alice, 4);
    expect(settled.game!.bites.map(b => [b.tile, b.user_id])).toEqual([[4, s.bob.userId]]);
    expect(settled.game!.turn_user_id).toBe(s.alice.userId);
    expect((await resolve(s.bob, 4)).game!.version).toBe(settled.game!.version);
    const waits = (m: Member) => s.t.run(ctx => piccanteBackend.waitingFor!(ctx, s.coupleId, m.userId));
    expect(await waits(s.alice)).toHaveLength(1);
    expect(await waits(s.bob)).toEqual([]);
  });

  test("a sniff answers only the sniffer, and a burn reveals both chilis and notes", async () => {
    const s = await ready(0, 8);
    await s.bob.as.mutation(api.piccante.sniff_piccante_chocolate, { ...await s.args(s.bob), p_tile: 0 });
    const sniffer = (await view(s.bob)).game!.sealed!;
    expect(sniffer.sniff).toMatchObject({ tile: 0, user_id: s.alice.userId });
    expect((await view(s.alice)).game!.sealed!.sniff).toBeNull();
    expect(JSON.stringify((await view(s.alice)).game)).not.toContain(sniffer.sniff!.value);
    await s.bob.as.mutation(api.piccante.bite_piccante_chocolate, { ...await s.args(s.bob), p_tile: 8 });
    const done = await s.bob.as.mutation(api.piccante.resolve_piccante_bite, { p_game_id: s.gameId, p_tile: 8, p_openings: s.openings(8) });
    expect(done.game).toMatchObject({ phase: "finished", winner_user_id: s.alice.userId, loser_user_id: s.bob.userId, my_wins: 0, partner_wins: 1 });
    for (const m of [s.alice, s.bob]) {
      const sealed = (await view(m)).game!.sealed!;
      expect(sealed.results.map(r => r.user_id).sort()).toEqual([s.alice.userId, s.bob.userId].sort());
    }
    await s.alice.as.mutation(api.piccante.mark_piccante_result_seen, { ...op(), p_game_id: s.gameId, p_game_number: 1 });
    const result = await s.alice.as.query(api.piccante.get_piccante_result, { p_game_number: 1 });
    expect(result!.sealed!.results).toHaveLength(2);
    const dump = await storage(s);
    expect(dump).not.toContain(NOTE);
    const rematch = await s.alice.as.mutation(api.piccante.start_piccante_rematch, await s.args(s.alice));
    expect(rematch.game!.game_number).toBe(2);
    expect((await s.t.run(ctx => ctx.db.query("piccante_games").first()))!.state.sealed).toBe(true);
  });

  test("an unseen result hides the last bite's tile openings and both chilis", async () => {
    const s = await ready(0, 8);
    await s.bob.as.mutation(api.piccante.bite_piccante_chocolate, { ...await s.args(s.bob), p_tile: 0 });
    await s.bob.as.mutation(api.piccante.resolve_piccante_bite, { p_game_id: s.gameId, p_tile: 0, p_openings: s.openings(0) });
    const hidden = await s.alice.as.query(api.piccante.get_piccante_result, { p_game_number: 1 });
    expect(hidden).toMatchObject({ phase: "biting", bites: [], winner_user_id: null });
    expect(hidden!.sealed).toMatchObject({ openings: [], results: [], mine: null, pending_bite: null });
  });

  test("a legacy round with hidden choices is never shown to an encrypted account and restarts keeping the score", async () => {
    const s = await setup();
    await s.t.run(async ctx => {
      const game = await ctx.db.query("piccante_games").first();
      const state = { ...newPiccanteState(s.alice.userId, s.bob.userId, 3, nowIso()), phase: "biting" as const, size: 3,
        turn_user_id: s.bob.userId, chilis: [{ tile: 2, user_id: s.alice.userId, note: NOTE }, { tile: 6, user_id: s.bob.userId }] };
      await ctx.db.patch(game!._id, { state, wins_by_user: { [s.alice.userId]: 2 }, games_finished: 2 });
    });
    expect((await view(s.bob)).game).toBeNull();
    expect((await failure(s.bob.as.mutation(api.piccante.bite_piccante_chocolate, { ...op(), p_game_id: s.gameId, p_expected_version: 1, p_tile: 0 }))).code).toBe("42501");
    const restarted = await s.bob.as.mutation(api.piccante.ensure_piccante_game, {});
    expect(restarted.game).toMatchObject({ game_number: 4, phase: "choosing", partner_wins: 2 });
    expect(JSON.stringify(restarted)).not.toContain(NOTE);
    expect((await s.t.run(ctx => ctx.db.query("piccante_games").first()))!.state.sealed).toBe(true);
  });
});

describe("interrupted encrypted bites", () => {
  const minute = 60_000;
  const tick = (ms: number) => vi.setSystemTime(Date.now() + ms);
  beforeEach(() => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date("2027-02-15T01:00:00.000Z"));
  });
  afterEach(() => { vi.useRealTimers(); });

  async function game() {
    const s = await ready();
    const device = await addDevice(s.t, s.bob.userId, { timeZone: "UTC", locale: "en" });
    await addDevice(s.t, s.alice.userId, { timeZone: "UTC", locale: "en" });
    const run = () => s.t.mutation(internal.gameHooks.send_game_turn_reminders_of_kind, { kind: "piccante", now: nowIso() });
    const rows = () => s.t.run(async ctx => (await ctx.db.query("notification_outbox").collect())
      .filter(row => row.payload.game_kind === "piccante"));
    const disable = () => s.bob.as.mutation(api.identity.set_notification_preference, { p_column: "games_enabled", p_enabled: false });
    const bite = async (tile = 4) => s.bob.as.mutation(api.piccante.bite_piccante_chocolate, {
      ...await s.args(s.bob), p_tile: tile,
    });
    const settle = (tile: number) => s.alice.as.mutation(api.piccante.resolve_piccante_bite, {
      p_game_id: s.gameId, p_tile: tile, p_openings: s.openings(tile),
    });
    return { ...s, device, run, rows, disable, bite, settle };
  }

  test("a bite gets its own delayed, quiet reminder, even after the original turn's reminder", async () => {
    const s = await game();
    tick(TURN_REMINDER_AFTER_MS + minute);
    expect((await s.run()).sent).toBe(1);
    const [prior] = await s.rows();
    await s.bite();
    expect(await s.rows()).toHaveLength(1);
    expect((await deliverDuePushes(s.t)).some(item => item.outbox_id === prior.id)).toBe(false);
    tick(TURN_REMINDER_AFTER_MS - minute);
    expect((await s.run()).sent).toBe(0);
    tick(2 * minute);
    expect((await s.run()).sent).toBe(1);
    expect((await s.run()).sent).toBe(0);
    const queued = (await s.rows()).filter(item => item.id !== prior.id);
    expect(queued).toHaveLength(1);
    const [row] = queued;
    expect(row).toMatchObject({ kind: "game_turn_reminder", recipient_user_id: s.bob.userId, redaction_level: "generic" });
    expect(row.payload.round_id).not.toBe(prior.payload.round_id);
    expect(row.title ?? row.body).toBeUndefined();
    const deliveries = await deliverDuePushes(s.t);
    const reminder = deliveries.find(item => item.outbox_id === row.id)!;
    expect(reminder).toMatchObject({
      target_device_id: s.device.id, generic: true, deliver_quietly: true, body: "Pick up where you left off.",
    });
    const payload = buildAppApsPayload(reminder);
    expect(payload).toMatchObject({
      type: "game_turn_reminder", deeplink: "paeonia://games/piccante",
      aps: { "interruption-level": "passive" },
    });
    expect(payload.round_id ?? payload.game_id ?? payload.sender_name).toBeUndefined();
    expect(JSON.stringify([row, payload])).not.toMatch(
      /CANARY|chili|sniff|openings|pending_bite|salt|tile|p1\.g\.|First Partner|Second Partner/i,
    );
    expect((payload.aps as Record<string, unknown>).sound).toBeUndefined();
    expect((await view(s.bob)).game).toMatchObject({ turn_user_id: null, bites: [], sealed: { results: [] } });
    expect((await view(s.alice)).game!.sealed!.openings.map(opening => opening.tile)).toEqual([4, 4]);
    expect((await s.settle(4)).game!.turn_user_id).toBe(s.alice.userId);
  });

  test("replaying a bite keeps its deadline and a later bite by the same player invalidates the queued alert", async () => {
    const s = await game();
    tick(TURN_REMINDER_AFTER_MS - minute);
    const request = { ...await s.args(s.bob), p_tile: 4 };
    const bite = () => s.bob.as.mutation(api.piccante.bite_piccante_chocolate, request);
    const original = await bite();
    tick(2 * minute);
    expect((await s.run()).sent).toBe(0);
    expect((await bite()).game!.version).toBe(original.game!.version);
    tick(TURN_REMINDER_AFTER_MS - minute);
    expect((await s.run()).sent).toBe(1);
    const [stale] = await s.rows();
    await s.settle(4);
    await s.alice.as.mutation(api.piccante.bite_piccante_chocolate, { ...await s.args(s.alice), p_tile: 5 });
    await s.settle(5);
    await s.bite(6);
    const previous = await deliverDuePushes(s.t);
    expect(previous.some(item => item.outbox_id === stale.id)).toBe(false);
    tick(TURN_REMINDER_AFTER_MS + minute);
    expect((await s.run()).sent).toBe(1);
    const delivered = (await deliverDuePushes(s.t)).filter(item => item.payload.type === "game_turn_reminder");
    expect(delivered).toHaveLength(1);
    expect(delivered[0].target_device_id).toBe(s.device.id);
    expect(delivered[0].outbox_id).not.toBe(stale.id);
  });

  test.each([0, 4])("resolving tile %i drops the outstanding reminder and sends the normal next alert", async tile => {
    const s = await game();
    await s.bite(tile);
    tick(TURN_REMINDER_AFTER_MS + minute);
    await s.run();
    const result = await s.settle(tile);
    expect(result.game!.phase).toBe(tile === 0 ? "finished" : "biting");
    const records = await s.rows();
    const reminder = records.find(row => row.kind === "game_turn_reminder");
    expect(reminder).toBeDefined();
    const next = records.find(row => row.kind === (tile === 0 ? "game_result" : "game_turn_ready"))!;
    expect(next.recipient_user_id).toBe(s.alice.userId);
    if (tile === 0) {
      const stored = await s.t.run(ctx => ctx.db.query("piccante_results").unique());
      expect(next.payload.round_id).toBe(stored!.id);
    }
    const ids = (await deliverDuePushes(s.t)).map(item => item.outbox_id);
    expect(ids).not.toContain(reminder!.id);
    expect(ids).toContain(next.id);
  });

  test.each(["prior opt-out", "late opt-out", "retired epoch", "revoked phone"])(
    "%s suppresses an unresolved bite's reminder", async reason => {
      const s = await game();
      await s.bite();
      if (reason === "prior opt-out") await s.disable();
      tick(TURN_REMINDER_AFTER_MS + minute);
      const queued = await s.run();
      expect(queued.sent).toBe(reason === "prior opt-out" ? 0 : 1);
      if (reason === "late opt-out") await s.disable();
      if (reason === "retired epoch") await s.t.run(async ctx => {
        const epoch = (await ctx.db.query("encryption_epochs").unique())!;
        await ctx.db.patch(epoch._id, { ended_at: nowIso() });
      });
      if (reason === "revoked phone") await s.t.run(async ctx => {
        const phone = (await getByUuid(ctx, "encryption_devices", s.bob.deviceId))!;
        await ctx.db.patch(phone._id, { revoked_at: nowIso() });
      });
      const sent = await deliverDuePushes(s.t);
      expect(sent.some(push => push.payload.game_kind === "piccante")).toBe(false);
    },
  );
});
