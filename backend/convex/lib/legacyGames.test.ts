import { afterEach, beforeEach, expect, test, vi } from "vitest";
import { encryptedPair } from "../encryption.testHelpers";
import { createSignedInUser, type TestConvex } from "../test.setup";
import { sha256Hex } from "./crypto";
import { getByUuid } from "./db";
import { requireSealed } from "./encryption";
import { newUuid } from "./ids";
import { gameSources, retireLegacyGameRounds } from "./legacyGames";
import { unsupportedImport, type ImportField, type ImportScope, type LegacySource } from "./legacySource";
import { nowIso } from "./time";

type Source = LegacySource;

beforeEach(() => {
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-12-14T12:00:00.000Z"));
});
afterEach(() => { vi.useRealTimers(); });

async function setup() {
  const pair = await encryptedPair();
  const alice = { userId: pair.alice.userId, partnerId: pair.bob.userId, coupleId: pair.coupleId };
  const bob = { userId: pair.bob.userId, partnerId: pair.alice.userId, coupleId: pair.coupleId };
  return { ...pair, scopes: { alice, bob }, now: nowIso() };
}
type Fixture = Awaited<ReturnType<typeof setup>>;

const ENTROPY = "ab".repeat(32);

function read(t: TestConvex, source: Source, scope: ImportScope, id: string, revision = newUuid(), entropy?: string) {
  return t.run(async ctx => {
    const result = await source.read(ctx, scope, id, revision, entropy);
    return result && "fields" in result ? result.fields : result;
  });
}

/** Seal each field as the owner, verify it as commit_page does, apply, and confirm nothing repeats. */
async function migrate(f: Fixture, source: Source, id: string, who: "alice" | "bob" = "alice", entropy?: string) {
  const scope = f.scopes[who];
  const revision = newUuid();
  const fields = await read(f.t, source, scope, id, revision, entropy);
  if (!Array.isArray(fields)) throw new Error(`Expected an eligible row, got ${JSON.stringify(fields)}`);
  const wires = await Promise.all(fields.map(x => f[who].seal(x.kind, x.object, x.revision, x.value, x.audience, true)));
  await f.t.run(async ctx => {
    const edit = await source.read(ctx, scope, id, revision, entropy);
    if (!edit || !("fields" in edit)) throw new Error("Source changed");
    expect(edit.fields).toEqual(fields);
    for (const [i, x] of edit.fields.entries()) {
      // The fixture seals the wire text, so a base64 field is four thirds larger here.
      await requireSealed(ctx, wires[i]!, {
        userId: scope.userId, coupleId: x.audience === "p" ? null : scope.coupleId, kind: x.kind, object: x.object,
        revision: x.revision, audience: x.audience, maxBytes: x.encoding ? x.maxBytes * 2 : x.maxBytes, imported: true,
      });
    }
    await edit.apply(ctx, wires);
  });
  expect(await read(f.t, source, scope, id, newUuid(), entropy)).toBeNull();
  return { fields, wires, revision };
}

const bytes = (x: ImportField) => new TextEncoder().encode(x.value).length;

// --- Board games ---------------------------------------------------------------

async function boardGame(f: Fixture, patch: Record<string, unknown> = {}) {
  const id = newUuid();
  const key = await f.t.run(ctx => ctx.db.insert("board_games", {
    id, couple_id: f.coupleId, kind: "connect_four", game_number: 3, status: "playing", first_user_id: f.alice.userId,
    moves: [3], turn_user_id: f.bob.userId, win_line: [], wins_by_user: {}, draws: 0, games_finished: 2,
    started_at: f.now, turn_started_at: f.now, version: 4, created_by_user_id: f.alice.userId, created_at: f.now, updated_at: f.now,
    stake: "  Dinner 🍝\n", stake_by_user_id: f.alice.userId,
    previous: { game_number: 2, first_user_id: f.bob.userId, moves: [1, 2], win_line: [], stake: "Bob's dishes", finished_at: f.now },
    ...patch,
  }));
  return { id, key };
}

test("board stakes import only for the starter of each game number, and history gets its game row", async () => {
  const f = await setup();
  const { id, key } = await boardGame(f);
  // Bob did not write the current stake, and Alice did not write the previous one.
  expect(await read(f.t, gameSources.board_games, f.scopes.bob, key)).toBeNull();
  expect(await read(f.t, gameSources.board_games_previous, f.scopes.alice, key)).toBeNull();

  const current = await migrate(f, gameSources.board_games, key);
  expect(current.fields).toMatchObject([{ kind: "board_stake", object: `${id}:3`, value: "Dinner 🍝", audience: "s", maxBytes: 240 }]);
  const previous = await migrate(f, gameSources.board_games_previous, key, "bob");
  expect(previous.fields).toMatchObject([{ object: `${id}:2`, value: "Bob's dishes" }]);
  const row = await f.t.run(ctx => ctx.db.get(key));
  expect(row).toMatchObject({
    stake: current.wires[0], stake_revision: current.revision, stake_by_user_id: f.alice.userId, version: 4, updated_at: f.now,
    previous: { stake: previous.wires[0], stake_revision: previous.revision, game_number: 2, moves: [1, 2] },
  });

  const history = await f.t.run(ctx => ctx.db.insert("board_game_history", {
    couple_id: f.coupleId, kind: "connect_four", game_number: 1, first_user_id: f.alice.userId, moves: [0],
    win_line: [], stake: "A walk", started_at: f.now, finished_at: f.now,
  }));
  const later = await f.t.run(ctx => ctx.db.insert("board_game_history", {
    couple_id: f.coupleId, kind: "connect_four", game_number: 9, first_user_id: f.alice.userId, moves: [0],
    win_line: [], stake: "From nowhere", started_at: f.now, finished_at: f.now,
  }));
  const done = await migrate(f, gameSources.board_game_history, history);
  expect(done.fields[0]!.object).toBe(`${id}:1`);
  expect(await f.t.run(ctx => ctx.db.get(history))).toMatchObject({ game_id: id, stake_revision: done.revision });
  // A game number the row never reached has no game to bind to.
  expect(await read(f.t, gameSources.board_game_history, f.scopes.alice, later)).toEqual(unsupportedImport);
});

test("a stake that the phone would refuse stays legacy and is counted", async () => {
  const f = await setup();
  const { key } = await boardGame(f, { stake: "two\u2028lines", previous: undefined });
  expect(await read(f.t, gameSources.board_games, f.scopes.alice, key)).toEqual(unsupportedImport);
});

test("a mark is the owner's own, shared when paired and personal in a couple of one", async () => {
  const f = await setup();
  const drawing = btoa("pkdrawing-bytes");
  const mine = await f.t.run(ctx => ctx.db.insert("board_game_marks", {
    couple_id: f.coupleId, user_id: f.alice.userId, drawing: drawing.slice(0, 8) + "\n" + drawing.slice(8), created_at: f.now, updated_at: f.now,
  }));
  expect(await read(f.t, gameSources.board_game_marks, f.scopes.bob, mine)).toBeNull();
  const shared = await migrate(f, gameSources.board_game_marks, mine);
  expect(shared.fields).toEqual([{
    kind: "board_mark", object: f.alice.userId, revision: shared.revision, value: drawing, maxBytes: 49_152,
    audience: "s", encoding: "base64",
  }]);

  const solo = await createSignedInUser(f.t, { name: "Solo" });
  const soloCouple = newUuid();
  const soloMark = await f.t.run(async ctx => {
    await ctx.db.insert("couples", { id: soloCouple, pair_id: newUuid(), status: "active", created_by_user_id: solo.userId, created_at: f.now, updated_at: f.now });
    await ctx.db.insert("couple_members", {
      couple_id: soloCouple, user_id: solo.userId, role: "creator", status: "active", joined_at: f.now, updated_at: f.now,
    });
    return ctx.db.insert("board_game_marks", { couple_id: soloCouple, user_id: solo.userId, drawing, created_at: f.now, updated_at: f.now });
  });
  const personal = { userId: solo.userId, partnerId: null, coupleId: null };
  expect((await f.t.run(ctx => gameSources.board_game_marks.scan(ctx, personal, null))).ids).toEqual([soloMark]);
  expect(await read(f.t, gameSources.board_game_marks, personal, soloMark)).toMatchObject([{ audience: "p", object: solo.userId }]);
  // Alice's paired scope can't reach another couple's mark.
  expect(await read(f.t, gameSources.board_game_marks, f.scopes.alice, soloMark)).toBeNull();
});

// --- Draw & Guess --------------------------------------------------------------

async function drawRound(f: Fixture, state: "drawing" | "solved" = "solved") {
  const gameId = newUuid(), roundId = newUuid(), guessId = newUuid();
  const keys = await f.t.run(async ctx => {
    await ctx.db.insert("games", {
      id: gameId, couple_id: f.coupleId, kind: "draw_and_guess", state: state === "solved" ? "choosing_word" : "drawing",
      turn_user_id: f.alice.userId, turn_number: 4, current_round_id: roundId, shared_points: 7,
      points_by_user: { [f.bob.userId]: 7 }, turn_started_at: f.now, version: 9, created_by_user_id: f.alice.userId,
      created_at: f.now, updated_at: f.now,
    });
    const move = await ctx.db.insert("game_moves", {
      id: roundId, game_id: gameId, couple_id: f.coupleId, round_number: 4, drawer_user_id: f.alice.userId,
      guesser_user_id: f.bob.userId, state, chat_result_available: state === "solved", difficulty: "easy",
      word_id: "en-easy-17", word: "ice cream", points: state === "solved" ? 3 : 0, started_at: f.now,
      speed_bonus: 0, attempt_count: 1, created_at: f.now, updated_at: f.now,
    });
    const guess = await ctx.db.insert("game_guesses", {
      id: guessId, move_id: roundId, couple_id: f.coupleId, user_id: f.bob.userId, text: "ice cream", correct: true, created_at: f.now,
    });
    return { move, guess };
  });
  return { gameId, roundId, guessId, ...keys };
}

test("the drawer imports the word bound to the round, the guesser their guesses", async () => {
  const f = await setup();
  const r = await drawRound(f);
  expect(await read(f.t, gameSources.game_moves, f.scopes.bob, r.move)).toBeNull();
  expect(await read(f.t, gameSources.game_guesses, f.scopes.alice, r.guess)).toBeNull();
  const word = await migrate(f, gameSources.game_moves, r.move);
  expect(word.fields).toMatchObject([{ kind: "draw_guess_word", object: r.roundId, revision: r.roundId, audience: "s" }]);
  expect(word.fields[0]!.value.trimEnd()).toBe("ice cream");
  expect(bytes(word.fields[0]!)).toBe(160);
  expect(await f.t.run(ctx => ctx.db.get(r.move))).toMatchObject({ sealed_word: word.wires[0], points: 3, state: "solved" });
  expect(await f.t.run(ctx => ctx.db.get(r.move))).not.toHaveProperty("word_id");

  const guess = await migrate(f, gameSources.game_guesses, r.guess, "bob");
  expect(guess.fields).toMatchObject([{ kind: "draw_guess_guess", object: r.roundId, revision: r.guessId }]);
  expect(await f.t.run(ctx => ctx.db.get(r.guess))).toMatchObject({ sealed_text: guess.wires[0], correct: true });
});

test("an open legacy round is counted until retirement ends it, then it imports", async () => {
  const f = await setup();
  const r = await drawRound(f, "drawing");
  expect(await read(f.t, gameSources.game_moves, f.scopes.alice, r.move)).toEqual(unsupportedImport);
  expect(await f.t.run(ctx => retireLegacyGameRounds(ctx, f.coupleId))).toMatchObject({ drawAndGuess: true });
  expect(await f.t.run(ctx => retireLegacyGameRounds(ctx, f.coupleId))).toMatchObject({ drawAndGuess: false });
  expect(await f.t.run(ctx => ctx.db.get(r.move))).toMatchObject({ state: "missed", points: 0, word: "ice cream" });
  expect(await f.t.run(ctx => getByUuid(ctx, "games", r.gameId))).toMatchObject({ state: "choosing_word", turn_number: 5 });
  await migrate(f, gameSources.game_moves, r.move);
});

// --- Mind Meld -----------------------------------------------------------------

async function meldRound(f: Fixture, state: "open" | "revealed") {
  const gameId = newUuid(), roundId = newUuid();
  const words = await f.t.run(async ctx => {
    await ctx.db.insert("mind_meld_games", {
      id: gameId, couple_id: f.coupleId, game_number: 1, state: "playing", end_seen_by_user: {}, version: 2,
      created_by_user_id: f.alice.userId, created_at: f.now, updated_at: f.now,
    });
    await ctx.db.insert("mind_meld_rounds", {
      id: roundId, game_id: gameId, couple_id: f.coupleId, round_number: 1, state, created_at: f.now, updated_at: f.now,
      ...(state === "revealed" ? { outcome: "near" as const, revealed_at: f.now } : { waiting_since: f.now }),
    });
    const word = { round_id: roundId, game_id: gameId, couple_id: f.coupleId, locked_at: f.now };
    return [
      await ctx.db.insert("mind_meld_words", { ...word, user_id: f.alice.userId, word: " Blåbær \t pai ", match_key: "blaabaerpai" }),
      ...(state === "revealed"
        ? [await ctx.db.insert("mind_meld_words", { ...word, user_id: f.bob.userId, word: "blueberry", match_key: "blueberry" })]
        : []),
    ];
  });
  return { gameId, roundId, words };
}

test("a revealed word imports gated under its round; a word in play waits for retirement, which keeps it", async () => {
  const f = await setup();
  const revealed = await meldRound(f, "revealed");
  expect(await read(f.t, gameSources.mind_meld_words, f.scopes.bob, revealed.words[0]!)).toBeNull();
  const word = await migrate(f, gameSources.mind_meld_words, revealed.words[0]!);
  expect(word.fields).toMatchObject([{ kind: "mind_meld_word", object: revealed.roundId, audience: "g", maxBytes: 128 }]);
  expect(word.fields[0]!.value.trimEnd()).toBe("Blåbær pai");
  expect(bytes(word.fields[0]!)).toBe(128);
  expect(await f.t.run(ctx => ctx.db.get(revealed.words[0]!))).toMatchObject({ sealed_word: word.wires[0], word_revision: word.revision });
  expect(await f.t.run(ctx => ctx.db.get(revealed.words[0]!))).not.toHaveProperty("match_key");

  const f2 = await setup();
  const open = await meldRound(f2, "open");
  expect(await read(f2.t, gameSources.mind_meld_words, f2.scopes.alice, open.words[0]!)).toEqual(unsupportedImport);
  expect(await f2.t.run(ctx => retireLegacyGameRounds(ctx, f2.coupleId))).toMatchObject({ mindMeld: true });
  expect(await f2.t.run(ctx => getByUuid(ctx, "mind_meld_games", open.gameId))).toMatchObject({ state: "ended", end_reason: "restart" });
  expect(await f2.t.run(ctx => ctx.db.get(open.words[0]!))).toMatchObject({ word: " Blåbær \t pai " });
  await migrate(f2, gameSources.mind_meld_words, open.words[0]!);
});

// --- Consensio -----------------------------------------------------------------

async function consensio(f: Fixture, guessed: boolean) {
  const gameId = newUuid(), roundId = newUuid();
  const key = await f.t.run(async ctx => {
    await ctx.db.insert("consensio_games", {
      id: gameId, couple_id: f.coupleId, turn_user_id: f.bob.userId, turn_started_at: f.now, choices: [], shared_points: 0,
      round_count: 1, version: 3, created_by_user_id: f.alice.userId, created_at: f.now, updated_at: f.now,
    });
    return ctx.db.insert("consensio_rounds", {
      id: roundId, game_id: gameId, couple_id: f.coupleId, round_number: 1, placer_user_id: f.alice.userId,
      guesser_user_id: f.bob.userId, topic_id: "en-12", language: "en", subject: "Coffee", left_end: "Cold", right_end: "Hot",
      spot: 7, placed_at: f.now, created_at: f.now, updated_at: f.now,
      ...(guessed ? { guess: 12, distance: 5, points: 4, guessed_at: f.now } : {}),
    });
  });
  return { gameId, roundId, key };
}

test("the placer seals topic and spot, the guesser the guess, and scores stay", async () => {
  const f = await setup();
  const r = await consensio(f, true);
  const placed = await migrate(f, gameSources.consensio_rounds, r.key);
  expect(placed.fields.map(x => [x.kind, x.audience, x.value.trimEnd()])).toEqual([
    ["consensio_topic", "s", '{"language":"en","left_end":"Cold","right_end":"Hot","subject":"Coffee","topic_id":"en-12"}'],
    ["consensio_spot", "g", "007"],
  ]);
  expect(bytes(placed.fields[0]!)).toBe(768);
  const guess = await migrate(f, gameSources.consensio_rounds, r.key, "bob");
  expect(guess.fields).toMatchObject([{ kind: "consensio_guess", audience: "s", value: "012" }]);
  const row = await f.t.run(ctx => ctx.db.get(r.key));
  expect(row).toMatchObject({ content_revision: placed.revision, guess_revision: guess.revision, distance: 5, points: 4 });
  for (const legacy of ["subject", "left_end", "right_end", "topic_id", "language", "spot", "guess"]) expect(row).not.toHaveProperty(legacy);
});

test("an unguessed legacy round is retired, never deleted, and then only its placer imports it", async () => {
  const f = await setup();
  const r = await consensio(f, false);
  expect(await read(f.t, gameSources.consensio_rounds, f.scopes.alice, r.key)).toEqual(unsupportedImport);
  expect(await f.t.run(ctx => retireLegacyGameRounds(ctx, f.coupleId))).toMatchObject({ consensio: true });
  expect(await f.t.run(ctx => retireLegacyGameRounds(ctx, f.coupleId))).toMatchObject({ consensio: false });
  expect(await f.t.run(ctx => ctx.db.get(r.key))).toMatchObject({ retired_at: expect.any(String), spot: 7 });
  expect(await f.t.run(ctx => getByUuid(ctx, "consensio_games", r.gameId))).toMatchObject({ turn_user_id: f.alice.userId });
  expect(await read(f.t, gameSources.consensio_rounds, f.scopes.bob, r.key)).toBeNull();
  await migrate(f, gameSources.consensio_rounds, r.key);
});

// --- Guess my spot -------------------------------------------------------------

async function spotRound(f: Fixture, patch: Record<string, unknown> = {}) {
  const gameId = newUuid(), roundId = newUuid();
  const key = await f.t.run(async ctx => {
    await ctx.db.insert("guess_my_spot_games", {
      id: gameId, couple_id: f.coupleId, turn_user_id: f.bob.userId, turn_started_at: f.now, shared_points: 0,
      points_by_user: {}, round_count: 1, version: 2, created_by_user_id: f.alice.userId, created_at: f.now, updated_at: f.now,
    });
    return ctx.db.insert("guess_my_spot_rounds", {
      id: roundId, game_id: gameId, couple_id: f.coupleId, round_number: 1, sender_user_id: f.alice.userId,
      guesser_user_id: f.bob.userId, photo_media_asset_id: newUuid(), spot_latitude: 59.9138688, spot_longitude: 10.7522454,
      place_name: " Oslo  Opera ", place_country_code: "NO", taken_on: "2026-06-01", sent_at: f.now,
      guess_latitude: 60.1, guess_longitude: 10.2, distance_m: 21_000, points: 3100, guessed_at: f.now,
      created_at: f.now, updated_at: f.now, ...patch,
    });
  });
  return { gameId, roundId, key };
}

test("the sender seals the spot JSON and the guesser the pin, while a deleted round stays out", async () => {
  const f = await setup();
  const r = await spotRound(f);
  const spot = await migrate(f, gameSources.guess_my_spot_rounds, r.key);
  expect(JSON.parse(spot.fields[0]!.value)).toEqual({
    latitude: 59.913869, longitude: 10.752245, place_city: null, place_country_code: "NO", place_name: "Oslo Opera", taken_on: "2026-06-01",
  });
  expect(spot.fields[0]).toMatchObject({ kind: "guess_spot", audience: "g", object: r.roundId });
  expect(bytes(spot.fields[0]!)).toBe(1_024);
  const pin = await migrate(f, gameSources.guess_my_spot_rounds, r.key, "bob");
  expect(pin.fields[0]!.value.trimEnd()).toBe('{"latitude":60.1,"longitude":10.2}');
  expect(await f.t.run(ctx => ctx.db.get(r.key))).toMatchObject({ distance_m: 21_000, points: 3100, spot_revision: spot.revision });

  const deleted = await spotRound(f, { deleted_at: f.now });
  expect(await read(f.t, gameSources.guess_my_spot_rounds, f.scopes.alice, deleted.key)).toBeNull();
});

test("an unguessed spot round is retired for its sender", async () => {
  const f = await setup();
  const r = await spotRound(f, { guess_latitude: undefined, guess_longitude: undefined, distance_m: undefined, points: undefined, guessed_at: undefined });
  expect(await read(f.t, gameSources.guess_my_spot_rounds, f.scopes.alice, r.key)).toEqual(unsupportedImport);
  expect(await f.t.run(ctx => retireLegacyGameRounds(ctx, f.coupleId))).toMatchObject({ guessMySpot: true });
  expect(await f.t.run(ctx => ctx.db.get(r.key))).toMatchObject({ retired_at: expect.any(String), spot_latitude: 59.9138688 });
  await migrate(f, gameSources.guess_my_spot_rounds, r.key);
});

// --- Piccante ------------------------------------------------------------------

async function piccante(f: Fixture, phase: "finished" | "biting" = "finished") {
  const gameId = newUuid();
  const state = {
    game_number: 2, starter_user_id: f.alice.userId, partner_user_id: f.bob.userId, phase, size: 5,
    chilis: [{ tile: 4, user_id: f.alice.userId, note: " Spicy! " }, { tile: 20, user_id: f.bob.userId }],
    sniffs: [{ tile: 4, user_id: f.bob.userId, has_chili: true }, { tile: 9, user_id: f.alice.userId, has_chili: false }],
    bites: [{ tile: 4, user_id: f.bob.userId, play_at: f.now }], started_at: f.now,
    ...(phase === "finished" ? { winner_user_id: f.alice.userId, loser_user_id: f.bob.userId, finished_at: f.now } : {}),
  };
  const key = await f.t.run(ctx => ctx.db.insert("piccante_results", {
    id: newUuid(), game_id: gameId, couple_id: f.coupleId, game_number: 2, state, seen_by_user_ids: [f.alice.userId], finished_at: f.now,
  }));
  return { gameId, key };
}

test("a finished Piccante hide imports with fresh salts, valid commitments and a sealed round only when both are in", async () => {
  const f = await setup();
  const r = await piccante(f);
  const source = gameSources.piccante_results;
  expect(await read(f.t, source, f.scopes.alice, r.key)).toEqual(unsupportedImport);
  const hide = await migrate(f, source, r.key, "alice", ENTROPY);
  expect(hide.fields).toHaveLength(27);
  expect(hide.fields.slice(0, 25).every(x => x.kind === "piccante_tile" && x.encoding === "base64" && x.audience === "g")).toBe(true);
  expect(hide.fields[25]).toMatchObject({ kind: "piccante_chili", object: `${r.gameId}:2`, encoding: "base64" });
  expect(hide.fields[26]).toMatchObject({ kind: "piccante_note", value: "Spicy!".padEnd(240, " ") });

  const opening = (i: number) => Uint8Array.from(atob(hide.fields[i]!.value), c => c.charCodeAt(0));
  const hex = (b: Uint8Array) => Array.from(b, x => x.toString(16).padStart(2, "0")).join("");
  const row = await f.t.run(ctx => ctx.db.get(r.key));
  const mine = row!.state.chilis[0]!;
  expect(mine).not.toHaveProperty("tile");
  expect(mine).not.toHaveProperty("note");
  for (const cell of [0, 4, 24]) {
    const bytes = opening(cell);
    expect(bytes.length).toBe(17);
    expect(bytes[0]).toBe(cell === 4 ? 1 : 0);
    expect(mine.sealed!.commitments[cell]).toBe(await sha256Hex(
      `piccante_tile:${r.gameId}:2:${f.alice.userId}:${cell}:${bytes[0]}:${hex(bytes.slice(1))}`,
    ));
  }
  // Salts depend on the page's entropy, never on the stored revision alone.
  const [again, fresh] = await Promise.all([ENTROPY, "cd".repeat(32)].map(entropy =>
    read(f.t, source, f.scopes.bob, r.key, hide.revision, entropy)));
  if (!Array.isArray(again) || !Array.isArray(fresh)) throw new Error("Expected Bob's hide");
  expect(fresh.map(x => x.value)).not.toEqual(again.map(x => x.value));
  expect(again).toEqual(await read(f.t, source, f.scopes.bob, r.key, hide.revision, ENTROPY));
  expect(row!.state.sealed).toBeUndefined();
  expect(row!.state.sniffs).toEqual([{ tile: 4, user_id: f.bob.userId }, { tile: 9, user_id: f.alice.userId, has_chili: false }]);
  expect(row!.state.chilis[1]).toEqual({ tile: 20, user_id: f.bob.userId });

  await migrate(f, source, r.key, "bob", ENTROPY);
  const both = await f.t.run(ctx => ctx.db.get(r.key));
  expect(both!.state.sealed).toBe(true);
  expect(both!.state.sniffs.every(s => s.has_chili === undefined)).toBe(true);
  expect(both).toMatchObject({ seen_by_user_ids: [f.alice.userId], state: { winner_user_id: f.alice.userId, bites: row!.state.bites } });
});

test("an unfinished Piccante hide is counted, never imported", async () => {
  const f = await setup();
  const r = await piccante(f, "biting");
  expect(await read(f.t, gameSources.piccante_results, f.scopes.alice, r.key, newUuid(), ENTROPY)).toEqual(unsupportedImport);
});

// --- Story Chain and Exquisite corpse ------------------------------------------

test("each partner seals only their own opening, lines and title", async () => {
  const f = await setup();
  const storyId = newUuid(), [l1, l2, l3] = [newUuid(), newUuid(), newUuid()];
  const key = await f.t.run(ctx => ctx.db.insert("story_chain_stories", {
    id: storyId, game_id: newUuid(), couple_id: f.coupleId, story_number: 1, starter_user_id: f.alice.userId,
    opening_id: "en-open-3", opening_text: "It was raining.", state: "finished", seen_by: [],
    lines: [
      { id: l1, number: 1, author_user_id: f.alice.userId, text: "A cat knocked.", dare_word: "moon", dare_word_id: "en-moon", created_at: f.now },
      { id: l2, number: 2, author_user_id: f.bob.userId, text: "The moon answered.", created_at: f.now },
      { id: l3, number: 3, author_user_id: f.alice.userId, text: "Fin.", created_at: f.now },
    ],
    title: "Rain cat", titled_by_user_id: f.bob.userId, finished_at: f.now, created_at: f.now, updated_at: f.now,
  }));
  const alice = await migrate(f, gameSources.story_chain_stories, key);
  expect(alice.fields.map(x => [x.kind, x.object, bytes(x)])).toEqual([
    ["story_opening_id", storyId, 64], ["story_opening", storyId, 256],
    ["story_line", `${storyId}:${l1}`, 14], ["story_dare", `${storyId}:${l1}`, 80], ["story_dare_id", `${storyId}:${l1}`, 64],
    ["story_line", `${storyId}:${l3}`, 4],
  ]);
  const bob = await migrate(f, gameSources.story_chain_stories, key, "bob");
  expect(bob.fields.map(x => x.kind)).toEqual(["story_line", "story_title"]);
  const story = await f.t.run(ctx => ctx.db.get(key));
  expect(story).toMatchObject({ opening_revision: alice.revision, title_revision: bob.revision, title: bob.wires[1] });
  expect(story!.lines.map(line => line.revision)).toEqual([alice.revision, bob.revision, alice.revision]);
  expect(story!.lines[0]).toMatchObject({ text: alice.wires[2], dare_word: alice.wires[3], dare_word_id: alice.wires[4] });
});

test("the feet drawer seals a creature's name bound to the figure, each drawer their idea", async () => {
  const f = await setup();
  const figureId = newUuid(), partId = newUuid();
  const { figure, head } = await f.t.run(async ctx => {
    const figure = await ctx.db.insert("exquisite_corpse_figures", {
      id: figureId, couple_id: f.coupleId, game_id: newUuid(), number: 1, starter_user_id: f.alice.userId,
      created_at: f.now, finished_at: f.now, name: "Sir Wobble", updated_at: f.now,
    });
    const part = { couple_id: f.coupleId, game_id: newUuid(), figure_id: figureId, figure_number: 1, created_at: f.now };
    const head = await ctx.db.insert("exquisite_corpse_parts", {
      ...part, id: partId, part_index: 0, drawer_user_id: f.alice.userId, drawing_media_asset_id: newUuid(),
      idea_id: "head-7", idea_text: "A teapot head",
    });
    await ctx.db.insert("exquisite_corpse_parts", {
      ...part, id: newUuid(), part_index: 3, drawer_user_id: f.bob.userId, drawing_media_asset_id: newUuid(),
    });
    return { figure, head };
  });
  expect(await read(f.t, gameSources.exquisite_corpse_figures, f.scopes.alice, figure)).toBeNull();
  const name = await migrate(f, gameSources.exquisite_corpse_figures, figure, "bob");
  expect(name.fields).toMatchObject([{ kind: "creature_name", object: figureId, revision: figureId, value: "Sir Wobble" }]);
  expect(await f.t.run(ctx => ctx.db.get(figure))).toMatchObject({ name: name.wires[0], named_by_user_id: f.bob.userId });

  expect(await read(f.t, gameSources.exquisite_corpse_parts, f.scopes.bob, head)).toBeNull();
  const idea = await migrate(f, gameSources.exquisite_corpse_parts, head);
  expect(idea.fields.map(x => [x.kind, x.object, x.audience, bytes(x)])).toEqual([
    ["creature_idea_id", `${figureId}:${partId}:0`, "g", 64], ["creature_idea", `${figureId}:${partId}:0`, "g", 128],
  ]);
});

// --- Scope ---------------------------------------------------------------------

test("a separated or unpaired scope reaches no shared game row", async () => {
  const f = await setup();
  const r = await consensio(f, true);
  const unpaired = { userId: f.alice.userId, partnerId: null, coupleId: null };
  expect((await f.t.run(ctx => gameSources.consensio_rounds.scan(ctx, unpaired, null))).ids).toEqual([]);
  expect(await read(f.t, gameSources.consensio_rounds, unpaired, r.key)).toBeNull();
  await f.t.run(async ctx => {
    const member = await ctx.db.query("couple_members")
      .withIndex("by_user_id_status_couple_id", q => q.eq("user_id", f.bob.userId).eq("status", "active")).unique();
    await ctx.db.patch(member!._id, { status: "left", left_at: f.now });
  });
  expect(await read(f.t, gameSources.consensio_rounds, f.scopes.alice, r.key)).toBeNull();
});

test("a retired hide belongs only to its hider and becomes a personal choice, never a result", async () => {
  const f = await setup();
  const source = gameSources.piccante_retired_hides;
  const owner = f.scopes.alice;
  const game = newUuid();
  const retired = await f.t.run(ctx => ctx.db.insert("piccante_retired_hides", {
    id: newUuid(), game_id: game, couple_id: f.coupleId, user_id: owner.userId, size: 3, game_number: 27,
    tile: 3, note: "Only my choice 🫐", retired_at: nowIso(),
  }));
  expect(await f.t.run(ctx => source.scan(ctx, f.scopes.bob, null))).toEqual({ ids: [], cursor: null });
  expect(await read(f.t, source, f.scopes.bob, retired, newUuid())).toBeNull();
  expect(await read(f.t, source, { ...owner, coupleId: newUuid() }, retired, newUuid())).toBeNull();
  expect((await f.t.run(ctx => source.scan(ctx, owner, null))).ids).toEqual([retired]);
  const { fields, wires, revision } = await migrate(f, source, retired);
  expect(fields).toMatchObject([{ kind: "piccante_interrupted", object: game + ":27", audience: "p" }]);
  expect(bytes(fields[0]!)).toBe(512);
  expect(JSON.parse(fields[0]!.value)).toEqual({ tile: 3, note: "Only my choice 🫐" });
  const saved = await f.t.run(ctx => ctx.db.get(retired));
  expect(saved).toMatchObject({ sealed_choice: wires[0], revision });
  expect(saved).not.toHaveProperty("tile");
  expect(saved).not.toHaveProperty("note");
  expect(await f.t.run(ctx => ctx.db.query("piccante_results").collect())).toEqual([]);
});
