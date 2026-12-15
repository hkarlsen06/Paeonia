import { afterEach, beforeEach, expect, test, vi } from "vitest";
import { api } from "./_generated/api";
import { encryptedPair } from "./encryption.testHelpers";
import { newUuid } from "./lib/ids";
import { SEALED_TEXT_BYTES } from "./lib/drawAndGuess";
import { op, setMediaEnv, uploadAsset } from "./media.testing";
import { protectedUpload, type ProtectedPair } from "./mediaEncryption.testing";
import type { TestUser } from "./test.setup";
import { WORD_CATALOGS } from "./lib/gameWords";
import appEnglish from "../../ios/PaeoniaApp/Features/Games/DrawAndGuess/Words/draw-and-guess-words-en.json";
import appNorwegian from "../../ios/PaeoniaApp/Features/Games/DrawAndGuess/Words/draw-and-guess-words-nb.json";

beforeEach(() => {
  setMediaEnv();
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-12-13T12:00:00Z"));
});
afterEach(() => vi.useRealTimers());

const marker = "zebracrossing";
const answerTag = "a".repeat(64);
const otherTag = "b".repeat(64);

type Pair = ProtectedPair & { gameId: string };
type Member = ProtectedPair["alice"];

async function start(): Promise<Pair> {
  const pair = await encryptedPair();
  await pair.alice.as.mutation(api.games.set_game_settings, { p_play_style: "against", p_language: "en" });
  const { game_id } = await pair.alice.as.mutation(api.drawAndGuess.ensure_draw_and_guess_game, {});
  return { ...pair, gameId: game_id };
}

const view = (user: TestUser) => user.as.query(api.drawAndGuess.get_draw_and_guess, {});
const padded = (text: string) => text.padEnd(SEALED_TEXT_BYTES);

async function pickArgs(pair: Pair, drawer: Member, options: { roundId?: string; word?: string; tag?: string } = {}) {
  const roundId = options.roundId ?? newUuid();
  return {
    ...op(), p_game_id: pair.gameId, p_round_id: roundId, p_choice: "hard" as const, p_language: "en" as "en" | "nb",
    p_sealed_word: await drawer.seal("draw_guess_word", roundId, roundId, padded(options.word ?? marker)),
    p_word_tag: options.tag ?? answerTag,
    p_sealed_word_history: await drawer.seal("draw_guess_history", pair.gameId, roundId, `{"v":1,"words":{"en":{"hard":["${marker}"]}}}`, "p"),
  };
}

async function sealedGuess(guesser: Member, roundId: string, text: string, tag: string, extra: Record<string, number> = {}) {
  const guessId = newUuid();
  return {
    ...op(), p_round_id: roundId, p_guess_id: guessId, p_guess_tag: tag,
    p_sealed_guess: await guesser.seal("draw_guess_guess", roundId, guessId, padded(text)), ...extra,
  };
}

/** Every stored row a Draw & Guess round touches, to prove no plaintext word or guess reaches the server. */
async function storedRows(pair: Pair) {
  return JSON.stringify(await pair.t.run(async (ctx) => [
    await ctx.db.query("games").collect(), await ctx.db.query("game_moves").collect(),
    await ctx.db.query("game_guesses").collect(), await ctx.db.query("game_used_words").collect(),
    await ctx.db.query("client_operations").collect(),
  ]));
}

test("an enrolled drawer gets no server choices and no used words, only the turn to pick on the phone", async () => {
  const pair = await start();
  const state = await view(pair.alice);
  expect(state.choices).toBeNull();
  expect(state.word_offer).toEqual({ game_id: pair.gameId, turn_number: 1, history: null });
  expect((await view(pair.bob)).word_offer).toBeNull();
  const rows = await pair.t.run(async (ctx) => ({
    used: await ctx.db.query("game_used_words").collect(),
    game: await ctx.db.query("games").first(),
  }));
  expect(rows.used).toEqual([]);
  expect(rows.game?.word_choices).toBeUndefined();
});

test("an enrolled drawer can't pick a plaintext word, an offered id or a mixed request", async () => {
  const pair = await start();
  const base = { ...op(), p_game_id: pair.gameId, p_round_id: newUuid() };
  await expect(pair.alice.as.mutation(api.drawAndGuess.pick_draw_word, { ...base, p_choice: "custom", p_custom_word: marker }))
    .rejects.toThrow(/42501/);
  await expect(pair.alice.as.mutation(api.drawAndGuess.pick_draw_word, { ...base, p_choice: "easy", p_word_id: "cat" }))
    .rejects.toThrow(/42501/);
  const sealed = await pickArgs(pair, pair.alice);
  await expect(pair.alice.as.mutation(api.drawAndGuess.pick_draw_word, { ...sealed, p_custom_word: marker }))
    .rejects.toThrow(/42501/);
  await expect(pair.alice.as.mutation(api.drawAndGuess.pick_draw_word, { ...sealed, p_word_tag: "A".repeat(64) }))
    .rejects.toThrow(/42501/);
  expect(await storedRows(pair)).not.toContain(marker);
});

test("a sealed word must carry this round's binding, the drawer's signature and the fixed padded length", async () => {
  const pair = await start();
  const roundId = newUuid();
  const pick = (args: Awaited<ReturnType<typeof pickArgs>>) => pair.alice.as.mutation(api.drawAndGuess.pick_draw_word, args);
  const good = await pickArgs(pair, pair.alice, { roundId });
  await expect(pick({ ...good, p_sealed_word: await pair.alice.seal("draw_guess_word", roundId, newUuid(), padded(marker)) }))
    .rejects.toThrow(/42501/);
  await expect(pick({ ...good, p_sealed_word: await pair.alice.seal("draw_guess_guess", roundId, roundId, padded(marker)) }))
    .rejects.toThrow(/42501/);
  await expect(pick({ ...good, p_sealed_word: await pair.bob.seal("draw_guess_word", roundId, roundId, padded(marker)) }))
    .rejects.toThrow(/42501/);
  await expect(pick({ ...good, p_sealed_word: await pair.alice.seal("draw_guess_word", roundId, roundId, marker) }))
    .rejects.toThrow(/42501/);
  await expect(pick({ ...good, p_sealed_word: await pair.alice.seal("draw_guess_word", roundId, roundId, padded(marker), "p") }))
    .rejects.toThrow(/42501/);
  await expect(pick({ ...good, p_sealed_word_history: await pair.alice.seal("draw_guess_history", pair.gameId, roundId, "{}", "s") }))
    .rejects.toThrow(/42501/);
  await expect(pick({ ...good, p_language: "nb" })).rejects.toThrow(/out of date/);
  await pick(good);
});

test("a sealed round scores by matching keyed codes and never shows a tag, word or guess in plaintext", async () => {
  const pair = await start();
  const { alice, bob } = pair;
  const args = await pickArgs(pair, alice);
  const roundId = args.p_round_id;
  const picked = await alice.as.mutation(api.drawAndGuess.pick_draw_word, args);
  expect(picked).toMatchObject({ round_id: roundId, difficulty: "hard", word: null, sealed_word: args.p_sealed_word, points: 3 });

  const wrong = await bob.as.mutation(api.drawAndGuess.submit_guess, await sealedGuess(bob, roundId, "zebra", otherTag));
  expect(wrong).toMatchObject({ correct: false, round_state: "drawing" });
  await expect(bob.as.mutation(api.drawAndGuess.submit_guess, { ...op(), p_round_id: roundId, p_guess: marker }))
    .rejects.toThrow(/42501/);
  const reused = await sealedGuess(bob, roundId, "zebra", otherTag);
  await bob.as.mutation(api.drawAndGuess.submit_guess, reused);
  await expect(bob.as.mutation(api.drawAndGuess.submit_guess, { ...reused, ...op() })).rejects.toThrow(/game_guesses_pkey/);

  for (const user of [alice, bob]) {
    const round = (await view(user)).current_round!;
    expect(round.word).toBeNull();
    expect(round.sealed_word).toBe(args.p_sealed_word);
    expect(round.attempts.map((attempt) => [attempt.text, attempt.correct])).toEqual([[null, false], [null, false]]);
    expect(JSON.stringify(await view(user))).not.toContain(answerTag);
  }

  const solved = await bob.as.mutation(api.drawAndGuess.submit_guess,
    await sealedGuess(bob, roundId, marker, answerTag, { p_speed_bonus: 2, p_solve_ms: 9_000, p_hints_used: 0 }));
  expect(solved).toMatchObject({ correct: true, round_state: "solved", points: 3, speed_bonus: 2, first_try_bonus: 0 });
  const game = (await view(alice)).game!;
  expect([game.shared_points, game.my_points, game.partner_points]).toEqual([3, 3, 5]);
  // The next turn is Bob's, on his phone.
  expect((await view(bob)).word_offer).toEqual({ game_id: pair.gameId, turn_number: 2, history: null });

  const rows = await storedRows(pair);
  expect(rows).not.toContain(marker);
  expect(rows).not.toContain(answerTag);
  expect(rows).not.toContain(otherTag);

  const history = await alice.as.query(api.drawAndGuess.get_draw_and_guess_history, { p_starred_only: false, p_limit: 10 });
  expect(history.rounds).toEqual([]);
  const records = await bob.as.query(api.drawAndGuess.get_draw_and_guess_records, {});
  expect(records.partners[0]).toMatchObject({
    solves: 1, fastest_solve_ms: 9_000, fastest_solve_word: null,
    fastest_solve_sealed_word: { round_id: roundId, drawer_user_id: alice.userId, sealed_word: args.p_sealed_word },
  });
});

test("a correct sealed guess with hints keeps the hint rules: no bonuses, and never more hints than a guess has letters", async () => {
  const pair = await start();
  const args = await pickArgs(pair, pair.alice);
  await pair.alice.as.mutation(api.drawAndGuess.pick_draw_word, args);
  await expect(pair.bob.as.mutation(api.drawAndGuess.submit_guess,
    await sealedGuess(pair.bob, args.p_round_id, marker, answerTag, { p_hints_used: 40 }))).rejects.toThrow(/hints used/);
  const solved = await pair.bob.as.mutation(api.drawAndGuess.submit_guess,
    await sealedGuess(pair.bob, args.p_round_id, marker, answerTag, { p_hints_used: 2, p_speed_bonus: 2 }));
  expect(solved).toMatchObject({ correct: true, speed_bonus: 0, first_try_bonus: 0, hints_used: 2 });
});

test("the drawer's own word history goes back only to the drawer, on their next turn", async () => {
  const pair = await start();
  const { alice, bob } = pair;
  const first = await pickArgs(pair, alice);
  await alice.as.mutation(api.drawAndGuess.pick_draw_word, first);
  await bob.as.mutation(api.drawAndGuess.give_up_round, { ...op(), p_round_id: first.p_round_id });
  expect(JSON.stringify(await view(bob))).not.toContain(first.p_sealed_word_history);

  const second = await pickArgs(pair, bob);
  await bob.as.mutation(api.drawAndGuess.pick_draw_word, second);
  await alice.as.mutation(api.drawAndGuess.give_up_round, { ...op(), p_round_id: second.p_round_id });
  const offer = (await view(alice)).word_offer;
  expect(offer).toEqual({
    game_id: pair.gameId, turn_number: 3, history: { revision: first.p_round_id, sealed: first.p_sealed_word_history },
  });
  expect(JSON.stringify(await view(alice))).not.toContain(second.p_sealed_word_history);
  const tags = await pair.t.run(async (ctx) => (await ctx.db.query("game_moves").collect()).map((move) => move.word_tag ?? null));
  expect(tags).toEqual([null, null]);
});

test("an enrolled drawer sends only a protected drawing, and the finished round projects sealed guesses", async () => {
  const pair = await start();
  const { alice, bob, t, coupleId, gameId } = pair;
  const args = await pickArgs(pair, alice);
  const roundId = args.p_round_id;
  await alice.as.mutation(api.drawAndGuess.pick_draw_word, args);

  const plain = await uploadAsset(t, alice, {
    kind: "game_move", purpose: "game_drawing_payload", mediaType: "drawing_payload", extension: "pkdrawing",
    mime: "application/octet-stream", parentId: roundId, coupleId, gameId,
  }).catch(() => null);
  if (plain) {
    await expect(alice.as.mutation(api.drawAndGuess.submit_drawing, { ...op(), p_round_id: roundId, p_media_asset_id: plain.assetId }))
      .rejects.toThrow(/42501/);
  }
  const drawing = await protectedUpload(pair, {
    purpose: "game_drawing_payload", type: "drawing_payload", kind: "game_move", parentId: roundId,
    pathContext: { game_id: gameId }, audience: "s",
  });
  await drawing.finish();
  await alice.as.mutation(api.drawAndGuess.submit_drawing, { ...op(), p_round_id: roundId, p_media_asset_id: drawing.assetId });

  const miss = await sealedGuess(bob, roundId, "zebra", otherTag);
  await bob.as.mutation(api.drawAndGuess.submit_guess, miss);
  await bob.as.mutation(api.drawAndGuess.submit_guess, await sealedGuess(bob, roundId, marker, answerTag));
  const page = await alice.as.query(api.drawAndGuess.get_draw_and_guess_history, { p_starred_only: false, p_limit: 10 });
  expect(page.rounds).toHaveLength(1);
  expect(page.rounds[0]).toMatchObject({ id: roundId, word: null, sealed_word: args.p_sealed_word, guesses: [] });
  expect(page.rounds[0].sealed_guesses?.map((row) => [row.id, row.text, row.sealed_text]))
    .toEqual([[miss.p_guess_id, null, miss.p_sealed_guess], [expect.any(String), null, expect.stringMatching(/^p1\./)]]);
  expect(await bob.as.query(api.drawAndGuess.get_draw_and_guess_history_round, { p_round_id: roundId }))
    .toMatchObject({ word: null, sealed_word: args.p_sealed_word });
  expect(await storedRows(pair)).not.toContain(marker);
  await t.finishAllScheduledFunctions(vi.runAllTimers);
});

test("the app's bundled word lists are the server's, because the drawer's phone now picks the words", () => {
  expect(appEnglish).toEqual(WORD_CATALOGS.en);
  expect(appNorwegian).toEqual(WORD_CATALOGS.nb);
});
