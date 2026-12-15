import { expect, test } from "vitest";
import { api } from "./_generated/api";
import { encryptedPair } from "./encryption.testHelpers";
import { SEALED_TEXT_BYTES } from "./lib/drawAndGuess";
import { newUuid } from "./lib/ids";
import { withholdLegacyGameContent as withhold } from "./lib/legacyGameFeeds";
import { nowIso } from "./lib/time";

const old = "PRE-ENROLLMENT " + newUuid();
const at = "2026-12-01T10:00:00.000Z";

/** Every pass must leave a withheld or current item as it is. */
function read(path: string, value: unknown) {
  const once = withhold(path, value);
  expect(withhold(path, once)).toEqual(once);
  expect(JSON.stringify(once)).not.toContain(old);
  return once as any;
}

test("Draw & Guess history withholds unimported and partly imported rounds and keeps scores and the cursor", async () => {
  const { t, alice, bob, coupleId } = await encryptedPair();
  await alice.as.mutation(api.games.set_game_settings, { p_play_style: "against", p_language: "en" });
  const { game_id: gameId } = await alice.as.mutation(api.drawAndGuess.ensure_draw_and_guess_game, {});
  const [legacy, partial, current] = [newUuid(), newUuid(), newUuid()];
  const word = (id: string) => alice.seal("draw_guess_word", id, id, "cat".padEnd(SEALED_TEXT_BYTES));
  const sealedGuess = await bob.seal("draw_guess_guess", current, current, "cat".padEnd(SEALED_TEXT_BYTES));
  const rounds: [string, number, Record<string, string>, Record<string, string>][] = [
    [legacy, 1, { word: old }, { text: old }],
    // Alice imported her word. Bob has not imported his guess yet.
    [partial, 2, { sealed_word: await word(partial) }, { text: old }],
    [current, 3, { sealed_word: await word(current) }, { sealed_text: sealedGuess }],
  ];
  await t.run(async ctx => {
    for (const [id, number, content, guess] of rounds) {
      await ctx.db.insert("game_moves", {
        ...content, id, game_id: gameId, couple_id: coupleId, round_number: number, drawer_user_id: alice.userId,
        guesser_user_id: bob.userId, state: "solved", chat_result_available: true, difficulty: "easy", points: 3,
        drawing_media_asset_id: newUuid(), started_at: at, ended_at: at, solve_ms: 1000 * number, speed_bonus: 1,
        first_try_bonus: 1, hints_used: 0, attempt_count: 1, created_at: at, updated_at: nowIso(),
      });
      await ctx.db.insert("game_guesses", {
        ...guess, id: newUuid(), move_id: id, couple_id: coupleId, user_id: bob.userId, correct: true, created_at: at,
      });
    }
  });
  const page = (before: number | null) => bob.as.query(api.drawAndGuess.get_draw_and_guess_history, {
    p_starred_only: false, p_before_round_number: before, p_limit: 2,
  });
  const first = await page(null);
  const second = await page(first.next_before_round_number);
  const single = await bob.as.query(api.drawAndGuess.get_draw_and_guess_history_round, { p_round_id: legacy });
  const records = await bob.as.query(api.drawAndGuess.get_draw_and_guess_records, {});
  expect(JSON.stringify([first, second, single, records])).not.toContain(old);

  expect(first.next_before_round_number).toBe(2);
  expect(first.rounds[0]).toMatchObject({ id: current, sealed_word: rounds[2]![2].sealed_word });
  expect(first.rounds[0]).not.toHaveProperty("legacy_withheld");
  expect((first.rounds[0] as any).sealed_guesses).toMatchObject([{ text: null, sealed_text: sealedGuess }]);
  for (const round of [first.rounds[1], second.rounds[0], single]) {
    expect(round).toMatchObject({ legacy_withheld: true, word: null, guesses: [], points: 3, attempt_count: 1,
      drawing_media_asset_id: null });
    expect(round).not.toHaveProperty("sealed_word");
    expect(round).not.toHaveProperty("sealed_guesses");
  }
  expect([first.rounds[1]!.id, second.rounds[0]!.id, single!.id]).toEqual([partial, legacy, legacy]);
  expect(second.next_before_round_number).toBeNull();
  // Bob's fastest solve is the legacy round. The time stays, its word does not.
  expect(records.partners.find(row => row.user_id === bob.userId)).toMatchObject({
    solves: 3, fastest_solve_ms: 1000, fastest_solve_word: null,
  });
});

test("word games withhold a whole round or game while any part is legacy", () => {
  const sealedMeld = { id: "g2", game_number: 2, rounds: [{ id: "r", my_word: "p1.x", my_word_revision: "v", partner_word: null }] };
  const meld = read("mindMeld:get_mind_meld_history", {
    games: [
      { id: "g1", game_number: 1, state: "ended", meld_number: null, rounds: [
        { id: "r1", round_number: 1, outcome: "near", my_word: "p1.y", my_word_revision: "v", partner_word: old },
      ] },
      sealedMeld,
    ],
    next_before_game_number: 1,
  });
  expect(meld.games[0]).toMatchObject({ legacy_withheld: true, game_number: 1, rounds: [
    { id: "r1", outcome: "near", my_word: null, partner_word: null },
  ] });
  expect(meld.games[0].rounds[0]).not.toHaveProperty("my_word_revision");
  expect(meld.games[1]).toEqual(sealedMeld);
  expect(meld.next_before_game_number).toBe(1);

  // A guesser who has not guessed sees a sealed round with no spot. That stays as it is.
  const hidden = { id: "c2", subject: null, spot: null, guess: null, topic_id: null, sealed_topic: "p1.t", sealed_spot: null };
  const topic = read("consensio:get_consensio", {
    current_round: hidden,
    previous_round: { id: "c1", round_number: 1, subject: old, left_end: old, right_end: old, spot: 40, guess: 45,
      distance: 5, points: 3, guessed_at: at },
  });
  expect(topic.current_round).toEqual(hidden);
  expect(topic.previous_round).toMatchObject({ legacy_withheld: true, spot: null, guess: null, distance: 5, points: 3 });
});

test("secret games keep scores and public moves and drop every legacy place, choice and note", () => {
  const spots = read("guessMySpot:get_guess_my_spot_history", {
    rounds: [
      { id: "s1", round_number: 1, photo_media_asset_id: "m", photo_width: 300, photo_accessibility_text: old,
        sealed_spot: "p1.s", spot_revision: "v", spot_latitude: null, distance_m: 400, points: 4 },
      { id: "s2", round_number: 2, place_name: old, spot_latitude: 59.9, guess_latitude: 60, distance_m: 9, points: 5 },
    ],
    records: { shared_points: 9 },
  });
  for (const round of spots.rounds) {
    expect(round).toMatchObject({ legacy_withheld: true, spot_latitude: null });
    expect(round).not.toHaveProperty("sealed_spot");
  }
  // A plain description of a sealed round is still legacy. The photo it describes goes with it.
  expect(spots.rounds[0]).toMatchObject({ photo_media_asset_id: null, photo_width: null, photo_accessibility_text: null, points: 4 });
  expect(spots.rounds[1]).toMatchObject({ guess_latitude: null, distance_m: 9, points: 5 });
  expect(spots.records).toEqual({ shared_points: 9 });

  const scores = { my_wins: 3, partner_wins: 2, games_finished: 5, bites: [{ tile: 6, user_id: "b", play_at: at }] };
  const finished = { ...scores, phase: "finished", my_chili: 4, my_note: old, partner_hidden: true, my_sniff: null,
    chilis: [{ tile: 4, user_id: "a", note: old }], finished_at: at, winner_user_id: "a" };
  // A result the reader has not seen comes masked as still biting.
  const masked = { ...scores, phase: "biting", my_chili: null, my_note: null, my_sniff: null, partner_hidden: true,
    chilis: [], finished_at: at };
  const sealed = { ...scores, phase: "hiding", my_chili: null, partner_hidden: true, chilis: [], finished_at: null, sealed: {} };
  const fresh = { ...scores, phase: "choosing", my_chili: null, my_note: null, my_sniff: null, partner_hidden: false,
    chilis: [], finished_at: null };
  const envelope = read("piccante:get_piccante", { game: sealed, unseen_result: finished });
  expect(envelope.game).toEqual(sealed);
  expect(envelope.unseen_result).toMatchObject({ ...scores, legacy_withheld: true, my_chili: null, chilis: [], winner_user_id: "a" });
  expect(read("piccante:get_piccante_result", masked)).toMatchObject({ ...scores, legacy_withheld: true });
  expect(read("piccante:get_piccante_result", fresh)).toEqual(fresh);
});

test("stories, creatures, boards, favorites and game chat results withhold legacy text", async () => {
  const { alice } = await encryptedPair();
  const line = (id: string, text: string, revision?: string) =>
    ({ id, number: Number(id.slice(1)), author_user_id: "a", text, dare_word: null, created_at: at, ...(revision && { revision }) });
  const story = read("storyChain:get_story_chain", {
    current_story: { id: "st", story_number: 4, opening_id: "p1.o", opening_text: "p1.t", opening_revision: "v",
      state: "writing", lines: [line("l1", "p1.l", "v"), line("l2", old)], last_line_user_id: "a", title: null },
    previous_story: null,
  });
  expect(story.current_story).toMatchObject({ legacy_withheld: true, story_number: 4, opening_text: null, last_line_user_id: "a",
    lines: [{ id: "l1", number: 1, text: null }, { id: "l2", number: 2, author_user_id: "a", text: null }] });
  expect(story.current_story.lines[0]).not.toHaveProperty("revision");

  const history = read("storyChain:get_story_chain_history", { stories: [
    { id: "h1", story_number: 2, title: "p1.t", title_revision: "v", titled_by_user_id: "a", first_line: old,
      first_line_author_id: "a", first_line_id: "l", line_count: 12 },
    { id: "h2", story_number: 1, title: "", first_line: "", line_count: 0 },
  ], next_before_story_number: 1 });
  expect(history.stories[0]).toEqual({ id: "h1", story_number: 2, title: null, first_line: null, line_count: 12, legacy_withheld: true });
  expect(history.stories[1]).toMatchObject({ legacy_withheld: true, title: null, first_line: null });

  const name = await alice.seal("creature_name", "f1", "f1", "Bob");
  const idea = { id: "p1", part_index: 0, idea: { id: "p1.i", text: "p1.t" }, idea_revision: "v", drawing_media_asset_id: "m" };
  const creature = { id: "f1", number: 1, name, parts: [idea] };
  const figures = read("exquisiteCorpse:get_exquisite_corpse_history", {
    figures: [creature, { id: "f2", number: 2, name: old, parts: [idea] }],
  });
  expect(figures.figures[0]).toEqual(creature);
  expect(figures.figures[1]).toMatchObject({ legacy_withheld: true, name: null, parts: [{ id: "p1", idea: null, drawing_media_asset_id: null }] });
  expect(read("exquisiteCorpse:mark_exquisite_corpse_reveal_seen", { figure_id: "f2", name: old }))
    .toEqual({ figure_id: "f2", name: null, legacy_withheld: true });

  const boards = read("boardGames:get_board_games", { games: [
    { id: "b", game_number: 3, my_wins: 2, stake: old, stake_revision: null, previous: { game_number: 2, stake: old } },
    { id: "c", game_number: 1, stake: "p1.s", stake_revision: "v", previous: null },
  ] });
  expect(boards.games[0]).toMatchObject({ my_wins: 2, stake: null, previous: { game_number: 2, stake: null } });
  expect(boards.games[1]).toMatchObject({ stake: "p1.s", stake_revision: "v" });
  expect(read("boardGames:get_board_game_marks", {
    user_id: "a", mine: { drawing: old, drawing_revision: null }, partner: { drawing: "p1.m", drawing_revision: "v" },
  })).toEqual({ user_id: "a", mine: null, partner: { drawing: "p1.m", drawing_revision: "v" } });

  const favorites = read("favorites:get_favorite_summaries", [
    { kind: "game_round", target_id: "r", summary: { number: 7, title: old, title_author: null, title_round_id: null } },
    { kind: "game_round", target_id: "s", summary: { number: 8, title: null, sealed_title: "p1.w", title_round_id: "s" } },
    { kind: "story_chain_story", target_id: "h", summary: { number: 2, title: old } },
    { kind: "corpse_figure", target_id: "f1", summary: { number: 1, title: name } },
  ]);
  expect(favorites[0].summary).toEqual({ number: 7, title: null, legacy_withheld: true });
  expect(favorites[1].summary).toMatchObject({ sealed_title: "p1.w" });
  expect(favorites[2].summary).toMatchObject({ legacy_withheld: true });
  expect(favorites[3].summary).toEqual({ number: 1, title: name });

  const chat = read("gameConversations:get_game_conversation", {
    kind: "draw_and_guess", result: { id: "r", word: old, guesses: [old], points: 2 }, guesses: [old],
  });
  expect(chat).toEqual({ kind: "draw_and_guess", guesses: [],
    result: { id: "r", word: null, guesses: [], points: 2, legacy_withheld: true } });
  expect(read("gameConversations:get_game_conversation", { kind: "ludo", result: { game_number: 4, stake: old } }))
    .toEqual({ kind: "ludo", result: { game_number: 4, stake: null, stake_revision: null } });
});
