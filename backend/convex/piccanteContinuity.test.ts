import { afterEach, beforeEach, expect, test, vi } from "vitest";
import { api } from "./_generated/api";
import { activate, makePeriod, makeVault, paired, replacement, request, signedItem } from "./encryptionTrust.testing";
import { newUuid } from "./lib/ids";
import { applyPiccanteAction, newPiccanteState } from "./lib/piccante";
import { piccanteCommitment } from "./lib/piccanteProtection";
import { addHours, nowIso } from "./lib/time";
import { op } from "./media.testing";
import type { TestConvex } from "./test.setup";

beforeEach(() => {
  vi.useFakeTimers();
  vi.stubEnv("INVITE_CODE_PEPPER", "synthetic-piccante-continuity");
  vi.stubEnv("PAEONIA_LEGACY_UNENROLLED", undefined);
});
afterEach(() => {
  vi.useRealTimers();
  vi.unstubAllEnvs();
});

const game = api.piccante;
const note = "Alice's secret 🌶️";
const history = (t: TestConvex) => t.run(async ctx => ({
  hides: await ctx.db.query("piccante_retired_hides").collect(),
  results: await ctx.db.query("piccante_results").collect(),
}));

// The game row is the only surviving copy of this round.
async function legacy(phase: "hiding" | "biting" | "finished") {
  const { t, alice, bob, coupleId, period } = await paired({ accepted: false });
  const id = newUuid();
  const then = addHours(nowIso(), -24);
  let state = newPiccanteState(alice.userId, bob.userId, 1, then);
  state = applyPiccanteAction(state, alice.userId, { kind: "size", size: 3 }, then);
  state = applyPiccanteAction(state, alice.userId, { kind: "hide", tile: 0, note }, then);
  if (phase !== "hiding") {
    state = applyPiccanteAction(state, bob.userId, { kind: "hide", tile: 8 }, then);
    state = applyPiccanteAction(state, bob.userId, { kind: "sniff", tile: 0 }, then);
  }
  if (phase === "finished") state = applyPiccanteAction(state, bob.userId, { kind: "bite", tile: 0 }, then);
  await t.run(ctx => ctx.db.insert("piccante_games", {
    id, couple_id: coupleId, version: 6, state, wins_by_user: phase === "finished" ? { [alice.userId]: 1 } : {},
    games_finished: phase === "finished" ? 1 : 0, turn_started_at: then, created_at: then, updated_at: then,
  }));
  return { t, alice, bob, coupleId, id, state, accept: () => activate(alice, bob, period) };
}

test.each(["hiding", "biting"] as const)("a legacy round retired while %s preserves each hide privately once", async phase => {
  const { t, alice, bob, coupleId, id, state, accept } = await legacy(phase);
  if (phase === "hiding") {
    const early = await bob.as.mutation(game.ensure_piccante_game, {});
    expect(early.game).toMatchObject({ game_number: 2, phase: "choosing", partner_hidden: false });
    expect(JSON.stringify(early)).not.toContain(note);
  } else {
    await accept();
  }
  const saved = await history(t);
  expect(saved.results).toEqual([]);
  expect(saved.hides).toHaveLength(state.chilis.length);
  for (const hide of state.chilis) {
    const own = saved.hides.find(row => row.user_id === hide.user_id);
    expect(own).toMatchObject({ tile: hide.tile, couple_id: coupleId, game_id: id, game_number: 1, size: 3 });
    expect(own?.note).toBe(hide.note);
  }
  if (phase === "hiding") await accept();
  for (const player of [alice, bob]) {
    const view = await player.as.mutation(game.ensure_piccante_game, {});
    expect(view).toMatchObject({
      game: {
        game_number: 2, phase: "choosing", games_finished: 0, chilis: [], my_chili: null, my_note: null, my_sniff: null,
        sealed: { hiders: [], openings: [], results: [], mine: null, sniff: null },
      },
      unseen_result: null,
    });
    expect(JSON.stringify(view)).not.toContain(note);
    expect(await player.as.query(game.get_piccante_result, { p_game_number: 1 })).toBeNull();
  }
  expect(await history(t)).toEqual(saved);
});

test.each(["acceptance", "rematch"])("a finished legacy round missing its result survives %s exactly once", async path => {
  const { t, alice, bob, coupleId, id, state, accept } = await legacy("finished");
  if (path === "rematch") {
    const retry = { ...op(), p_game_id: id, p_expected_version: 6 };
    await bob.as.mutation(game.start_piccante_rematch, retry);
    await bob.as.mutation(game.start_piccante_rematch, retry);
  }
  await accept();
  const saved = await history(t);
  expect(saved.hides).toEqual([]);
  expect(saved.results).toHaveLength(1);
  expect(saved.results[0]).toMatchObject({ game_id: id, couple_id: coupleId, game_number: 1, finished_at: state.finished_at });
  expect(saved.results[0].state).toEqual(state);
  expect((await alice.as.mutation(game.ensure_piccante_game, {})).game).toMatchObject({
    game_number: 2, phase: "choosing", starter_user_id: bob.userId, games_finished: 1, my_wins: 1,
  });
  expect(await bob.as.query(game.get_piccante_result, { p_game_number: 1 })).toBeNull();
  expect(await history(t)).toEqual(saved);
});

test("archive loss preserves a sealed hide without releasing it to the other player", async () => {
  const { t, alice, bob, coupleId, period } = await paired();
  await alice.as.mutation(api.games.set_game_settings, { p_play_style: "against", p_language: "en" });
  const first = (await alice.as.mutation(game.ensure_piccante_game, {})).game!;
  const board = await alice.as.mutation(game.choose_piccante_size, {
    ...op(), p_game_id: first.id, p_expected_version: first.version, p_size: 3,
  });
  const revision = newUuid();
  const object = `${first.id}:1`;
  const cells = Array.from({ length: 9 }, (_, i) => i);
  // Each synthetic salt is sixteen ASCII "s" bytes (0x73).
  const hide = {
    revision,
    chili: await signedItem(alice, period, "piccante_chili", object, revision, "\u0000" + "s".repeat(16), "g"),
    note: await signedItem(alice, period, "piccante_note", object, revision, "Private".padEnd(240), "g"),
    commitments: await Promise.all(cells.map(i => piccanteCommitment(first.id, 1, alice.userId, i, i === 0, "73".repeat(16)))),
    openings: await Promise.all(cells.map(i => signedItem(alice, period, "piccante_tile", `${object}:${i}`, revision,
      String.fromCharCode(Number(i === 0)) + "s".repeat(16), "g"))),
  };
  await alice.as.mutation(game.hide_piccante_chili, {
    ...op(revision), p_game_id: first.id, p_expected_version: board.game!.version, p_game_number: 1, p_size: 3, p_sealed_hide: hide,
  });
  const next = await makeVault(bob, bob.account);
  await bob.as.mutation(api.encryption.replace_vault, await replacement(bob, next, "abandon"));
  expect((await history(t)).hides).toEqual([]);
  const current = await makePeriod(alice, next, coupleId, period);
  await activate(alice, next, current);
  const prefix = ["read1", next.userId, next.account.archive_id, next.phone.device.id,
    coupleId, current.epoch.id, "piccante:get_piccante"].join(".");
  const partner = await next.as.query(game.get_piccante, { p_reader: prefix + "." + await next.phone.sign(prefix) });
  expect(partner).toMatchObject({ game: { game_number: 2, partner_hidden: false }, unseen_result: null });
  const payload = JSON.stringify(partner);
  for (const value of [hide.chili, hide.note, ...hide.openings]) expect(payload).not.toContain(value);

  // The replacement phone cannot recover a retired choice through partner-approved history either.
  const { id } = await request(next, next.phone, "history");
  let cursor: string | undefined;
  do {
    const page = await alice.as.query(api.encryptionHistory.released_page, { id, cursor });
    expect(page.envelopes).toEqual([]);
    cursor = page.cursor ?? undefined;
  } while (cursor);

  const saved = await history(t);
  expect(saved.results).toEqual([]);
  expect(saved.hides).toMatchObject([{
    user_id: alice.userId, game_id: first.id, couple_id: coupleId, game_number: 1, size: 3,
    revision, sealed_chili: hide.chili, sealed_note: hide.note,
  }]);
  const view = await alice.as.mutation(game.ensure_piccante_game, {});
  expect(view.game).toMatchObject({ game_number: 2, phase: "choosing", sealed: { mine: null, results: [], openings: [] } });
  expect(await alice.as.query(game.get_piccante_result, { p_game_number: 1 })).toBeNull();
  expect(await history(t)).toEqual(saved);
});
