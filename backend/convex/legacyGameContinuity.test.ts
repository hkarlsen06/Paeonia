import { afterEach, beforeEach, expect, test, vi } from "vitest";
import { api } from "./_generated/api";
import { activate, paired, signedItem } from "./encryptionTrust.testing";
import { getByUuid } from "./lib/db";
import { newUuid } from "./lib/ids";
import { gameSources, retireLegacyGameRounds } from "./lib/legacyGames";
import { piccanteBackend } from "./lib/piccante";
import { nowIso } from "./lib/time";
import { op } from "./media.testing";

// Legacy rows are written as an older build stored them. The couple then enrolls and accepts its
// first epoch through the public mutations, which retire what can't continue encrypted.

beforeEach(() => {
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-12-14T12:00:00.000Z"));
  vi.stubEnv("INVITE_CODE_PEPPER", "synthetic-legacy-continuity");
  vi.stubEnv("PAEONIA_LEGACY_UNENROLLED", undefined);
});
afterEach(() => {
  vi.useRealTimers();
  vi.unstubAllEnvs();
});

const ENTROPY = "ab".repeat(32);

async function enrolled() {
  const pair = await paired({ accepted: false });
  await pair.alice.as.mutation(api.games.set_game_settings, { p_play_style: "together", p_language: "en" });
  const { t, alice, bob, coupleId } = pair;
  const scope = (who: typeof alice) => ({ userId: who.userId, partnerId: who === alice ? bob.userId : alice.userId, coupleId });
  const importable = (source: keyof typeof gameSources, who: typeof alice, id: string, entropy?: string) => t.run(async ctx => {
    const edit = await gameSources[source].read(ctx, scope(who), id, newUuid(), entropy);
    return edit && "fields" in edit ? edit.fields.map(x => x.kind) : edit;
  });
  const accept = () => activate(alice, bob, pair.period);
  const replay = () => t.run(ctx => retireLegacyGameRounds(ctx, coupleId));
  return { ...pair, now: nowIso(), importable, accept, replay };
}
type Pair = Awaited<ReturnType<typeof enrolled>>;

const unchanged = {
  drawAndGuess: false, mindMeld: false, consensio: false, guessMySpot: false, storyChain: false, exquisiteCorpse: false, piccante: false,
};

// --- Story Chain ---------------------------------------------------------------

async function legacyStories({ t, alice, bob, coupleId, now }: Pair) {
  const gameId = newUuid(), finished = newUuid(), draft = newUuid();
  const line = (author: string, number: number, text: string) => ({ id: newUuid(), number, author_user_id: author, text, created_at: now });
  await t.run(async ctx => {
    await ctx.db.insert("story_chain_games", {
      id: gameId, couple_id: coupleId, state: "writing", turn_user_id: bob.userId, turn_number: 12, current_story_id: draft,
      story_count: 2, finished_count: 1, turn_started_at: now, version: 30, created_by_user_id: alice.userId,
      created_at: now, updated_at: now,
    });
    const story = { game_id: gameId, couple_id: coupleId, starter_user_id: alice.userId, seen_by: [], created_at: now, updated_at: now };
    await ctx.db.insert("story_chain_stories", {
      ...story, id: finished, story_number: 1, opening_id: "en-open-1", opening_text: "Once.", state: "finished",
      lines: Array.from({ length: 8 }, (_, i) => line(i % 2 ? bob.userId : alice.userId, i + 1, `Line ${i + 1}.`)),
      title: "Old tale", titled_by_user_id: bob.userId, finished_at: now, seen_by: [alice.userId, bob.userId],
    });
    await ctx.db.insert("story_chain_stories", {
      ...story, id: draft, story_number: 2, opening_id: "en-open-2", opening_text: "It rained.", state: "writing",
      lines: [line(alice.userId, 1, "A cat knocked.")],
    });
  });
  return { gameId, finished, draft };
}

test("a legacy story in progress is set aside unfinished with its ordinal, and finished stories stay", async () => {
  const pair = await enrolled();
  const { t, alice, bob, accept, replay, importable } = pair;
  const r = await legacyStories(pair);
  const rows = () => t.run(async ctx => [await getByUuid(ctx, "story_chain_stories", r.finished), await getByUuid(ctx, "story_chain_stories", r.draft)]);
  const before = await rows();
  expect((await bob.as.query(api.storyChain.get_story_chain, {})).game).toMatchObject({ state: "writing", current_story_id: r.draft });

  await accept();
  const screen = await bob.as.query(api.storyChain.get_story_chain, {});
  expect(screen.game).toMatchObject({
    state: "choosing_opening", current_story_id: null, turn_user_id: bob.userId, turn_number: 13,
    story_count: 2, finished_count: 1, version: 31,
  });
  expect(screen.current_story).toBeNull();
  expect(screen.previous_story?.id).toBe(r.finished);
  expect(await bob.as.query(api.storyChain.get_story_chain_story, { p_story_id: r.draft })).toBeNull();
  // Neither row changes: the draft is not finished and keeps story number 2 for dedup and export.
  expect(await rows()).toEqual(before);
  expect(await importable("story_chain_stories", alice, before[1]!._id)).toEqual(["story_opening_id", "story_opening", "story_line"]);
  expect(await importable("story_chain_stories", bob, before[0]!._id)).toEqual(["story_line", "story_line", "story_line", "story_line", "story_title"]);

  expect(await replay()).toEqual(unchanged);
  // A new story gets the next number, and a replay leaves its sealed line in play.
  const story = newUuid(), lineId = newUuid();
  await bob.as.mutation(api.storyChain.start_story, { ...op(), p_game_id: r.gameId, p_story_id: story, p_opening_id: null, p_opening_text: null });
  const move = op();
  await bob.as.mutation(api.storyChain.add_story_line, {
    ...move, p_story_id: story, p_line_id: lineId, p_previous_line_id: null, p_is_last: false, p_dare_word: null, p_dare_word_id: null,
    p_text: await signedItem(bob, pair.period, "story_line", `${story}:${lineId}`, move.p_client_operation_id, "A sealed line", "s"),
  });
  expect(await replay()).toEqual(unchanged);
  expect((await alice.as.query(api.storyChain.get_story_chain, {})).current_story).toMatchObject({ id: story, story_number: 3 });
});

// --- Exquisite corpse ----------------------------------------------------------

test("a legacy figure in progress is set aside without a reveal, and finished figures stay", async () => {
  const pair = await enrolled();
  const { t, alice, bob, coupleId, now, accept, replay, importable } = pair;
  const gameId = newUuid(), done = newUuid(), folded = newUuid();
  const keys = await t.run(async ctx => {
    await ctx.db.insert("exquisite_corpse_games", {
      id: gameId, couple_id: coupleId, created_by_user_id: alice.userId, turn_user_id: bob.userId, turn_started_at: now,
      figure_id: folded, figure_number: 2, part_index: 1, figures_finished: 1, version: 9, created_at: now, updated_at: now,
    });
    const figure = { couple_id: coupleId, game_id: gameId, starter_user_id: alice.userId, created_at: now, updated_at: now };
    await ctx.db.insert("exquisite_corpse_figures", { ...figure, id: done, number: 1, finished_at: now, name: "Sir Wobble" });
    await ctx.db.insert("exquisite_corpse_figures", { ...figure, id: folded, number: 2 });
    const part = (figureId: string, number: number, index: number) => ctx.db.insert("exquisite_corpse_parts", {
      id: newUuid(), couple_id: coupleId, game_id: gameId, figure_id: figureId, figure_number: number, part_index: index,
      drawer_user_id: index % 2 ? bob.userId : alice.userId, drawing_media_asset_id: newUuid(),
      ...(index < 3 && { strip_media_asset_id: newUuid() }), created_at: now,
    });
    for (const index of [0, 1, 2, 3]) await part(done, 1, index);
    const head = await part(folded, 2, 0);
    await ctx.db.patch(head, { idea_id: "head-7", idea_text: "A teapot head" });
    return { head };
  });
  const rows = () => t.run(async ctx => ({
    figures: await ctx.db.query("exquisite_corpse_figures").collect(),
    parts: await ctx.db.query("exquisite_corpse_parts").collect(),
  }));
  const before = await rows();

  await accept();
  const screen = await bob.as.query(api.exquisiteCorpse.get_exquisite_corpse, {});
  expect(screen.game).toMatchObject({ figure_id: null, figure_number: 3, part_index: 0, figures_finished: 1, version: 10 });
  expect(screen.current_figure).toBeNull();
  expect(screen.recent_figures.map(figure => figure.id)).toEqual([done]);
  expect(await rows()).toEqual(before);
  expect(before.figures.find(figure => figure.id === folded)?.finished_at).toBeUndefined();
  expect(await importable("exquisite_corpse_parts", alice, keys.head)).toEqual(["creature_idea_id", "creature_idea"]);
  expect(await replay()).toEqual(unchanged);
});

// --- Mind Meld -----------------------------------------------------------------

test("a game in play restarts when only an earlier revealed round holds legacy words", async () => {
  const pair = await enrolled();
  const { t, alice, bob, coupleId, now, accept, replay, importable } = pair;
  const gameId = newUuid(), revealed = newUuid(), open = newUuid();
  const words = await t.run(async ctx => {
    await ctx.db.insert("mind_meld_games", {
      id: gameId, couple_id: coupleId, game_number: 1, state: "playing", end_seen_by_user: {}, version: 5,
      created_by_user_id: alice.userId, created_at: now, updated_at: now,
    });
    const round = { game_id: gameId, couple_id: coupleId, created_at: now, updated_at: now };
    await ctx.db.insert("mind_meld_rounds", { ...round, id: revealed, round_number: 1, state: "revealed", outcome: "near", revealed_at: now });
    await ctx.db.insert("mind_meld_rounds", { ...round, id: open, round_number: 2, state: "open" });
    const word = { round_id: revealed, game_id: gameId, couple_id: coupleId, locked_at: now };
    return [
      await ctx.db.insert("mind_meld_words", { ...word, user_id: alice.userId, word: "tide", match_key: "tide" }),
      await ctx.db.insert("mind_meld_words", { ...word, user_id: bob.userId, word: "wave", match_key: "wave" }),
    ];
  });
  expect((await alice.as.query(api.mindMeld.get_mind_meld, {})).current).toMatchObject({ id: gameId, state: "playing" });
  const kept = () => t.run(async ctx => Promise.all([...words.map(id => ctx.db.get(id)), getByUuid(ctx, "mind_meld_rounds", revealed)]));
  const before = await kept();

  await accept();
  expect(await t.run(ctx => getByUuid(ctx, "mind_meld_games", gameId))).toMatchObject({ state: "ended", end_reason: "restart" });
  expect(await kept()).toEqual(before);
  expect(await importable("mind_meld_words", alice, words[0]!)).toEqual(["mind_meld_word"]);
  const next = await bob.as.mutation(api.mindMeld.start_mind_meld_game, {});
  expect(next.created).toBe(true);
  // The new game has nothing legacy, so a replay leaves it in play.
  expect(await replay()).toEqual(unchanged);
  expect((await alice.as.query(api.mindMeld.get_mind_meld, {})).current).toMatchObject({ id: next.game_id, state: "playing" });
});

// --- Piccante ------------------------------------------------------------------

async function legacyPiccante(pair: Pair, phase: "finished" | "biting" | "hiding") {
  const { t, alice, bob, coupleId, now } = pair;
  const gameId = newUuid();
  const hidden = phase !== "hiding";
  const state = {
    game_number: 4, starter_user_id: alice.userId, partner_user_id: bob.userId, phase, size: 5, started_at: now,
    turn_user_id: phase === "finished" ? undefined : bob.userId,
    chilis: hidden ? [{ tile: 4, user_id: alice.userId, note: "Spicy!" }, { tile: 20, user_id: bob.userId }] : [],
    sniffs: hidden ? [{ tile: 4, user_id: bob.userId, has_chili: true }] : [],
    bites: phase === "finished" ? [{ tile: 20, user_id: alice.userId, play_at: now }] : [],
    ...(phase === "finished" && { winner_user_id: bob.userId, loser_user_id: alice.userId, finished_at: now }),
  };
  const result = (number: number, seen: string[]) => ({
    id: newUuid(), game_id: gameId, couple_id: coupleId, game_number: number, finished_at: now, seen_by_user_ids: seen,
    state: { ...state, game_number: number, phase: "finished" as const, turn_user_id: undefined,
      chilis: [{ tile: 1, user_id: alice.userId, note: `Note ${number}` }, { tile: 2, user_id: bob.userId }],
      bites: [{ tile: 2, user_id: alice.userId, play_at: now }], winner_user_id: bob.userId, loser_user_id: alice.userId, finished_at: now },
  });
  const keys = await t.run(async ctx => {
    const game = await ctx.db.insert("piccante_games", {
      id: gameId, couple_id: coupleId, version: 12, state, wins_by_user: { [alice.userId]: 1, [bob.userId]: 2 },
      games_finished: phase === "finished" ? 4 : 3, turn_started_at: now, created_at: now, updated_at: now,
    });
    const older = [await ctx.db.insert("piccante_results", result(1, [alice.userId, bob.userId])),
      await ctx.db.insert("piccante_results", result(2, [alice.userId, bob.userId]))];
    const latest = phase === "finished"
      ? await ctx.db.insert("piccante_results", { ...result(4, []), state })
      : await ctx.db.insert("piccante_results", result(3, [alice.userId]));
    return { game, results: [...older, latest] };
  });
  const results = () => t.run(async ctx => Promise.all(keys.results.map(id => ctx.db.get(id))));
  const waits = () => t.run(ctx => Promise.all([alice, bob].map(who => piccanteBackend.waitingFor!(ctx, coupleId, who.userId))));
  return { gameId, keys, results, waits };
}

test("a finished legacy round leaves the game row for a clean rematch and stays importable on its result", async () => {
  const pair = await enrolled();
  const { alice, bob, accept, replay, importable } = pair;
  const r = await legacyPiccante(pair, "finished");
  // An encrypted phone can't open the legacy round, so it neither shows nor can be dismissed.
  const blocked = await bob.as.query(api.piccante.get_piccante, {});
  expect(blocked).toMatchObject({ game: null, unseen_result: null });
  expect((await r.waits()).flat().map(wait => wait.key.split(":")[0])).toEqual(["result", "result"]);
  const before = await r.results();

  await accept();
  const view = await bob.as.query(api.piccante.get_piccante, {});
  expect(view.unseen_result).toBeNull();
  expect(view.game).toMatchObject({
    id: r.gameId, game_number: 5, phase: "choosing", starter_user_id: bob.userId, version: 13,
    my_wins: 2, partner_wins: 1, games_finished: 4, chilis: [], sealed: { hiders: [], results: [] },
  });
  expect(await r.waits()).toEqual([[], []]);
  // Only the seen marks change. Every result keeps its outcome and both hides for their authors.
  const after = await r.results();
  expect(after.map(row => row && { ...row, seen_by_user_ids: [] })).toEqual(before.map(row => row && { ...row, seen_by_user_ids: [] }));
  expect(after[2]!.seen_by_user_ids).toEqual([alice.userId, bob.userId]);
  // A note field is always sealed, even for a hide without one.
  for (const who of [alice, bob]) expect((await importable("piccante_results", who, r.keys.results[2]!, ENTROPY)) as string[]).toHaveLength(27);
  expect(await importable("piccante_games", alice, r.keys.game, ENTROPY)).toBeNull();

  const played = await alice.as.mutation(api.piccante.choose_piccante_size, {
    ...op(), p_game_id: r.gameId, p_expected_version: view.game!.version, p_size: 4,
  });
  expect(played.game).toMatchObject({ phase: "hiding", size: 4, sealed: expect.any(Object) });
  expect(await replay()).toEqual(unchanged);
  expect((await alice.as.query(api.piccante.get_piccante, {})).game).toEqual(played.game);
});

test("an unfinished legacy hide restarts without a result, keeping scores", async () => {
  const pair = await enrolled();
  const { t, alice, bob, coupleId, accept, replay } = pair;
  const r = await legacyPiccante(pair, "biting");
  expect(await alice.as.query(api.piccante.get_piccante, {})).toMatchObject({ game: null, unseen_result: null });
  const before = await r.results();

  await accept();
  expect((await alice.as.query(api.piccante.get_piccante, {})).game).toMatchObject({
    game_number: 5, phase: "choosing", starter_user_id: alice.userId, my_wins: 1, partner_wins: 2, games_finished: 3,
    my_chili: null, my_note: null, bites: [], sealed: { hiders: [] },
  });
  // A stopped game has no result. Each player can import only their own interrupted choice.
  const rows = await t.run(ctx => ctx.db.query("piccante_results").withIndex("by_couple_id", q => q.eq("couple_id", coupleId)).collect());
  expect(rows.map(row => row.game_number).sort()).toEqual([1, 2, 3]);
  expect(await bob.as.query(api.piccante.get_piccante_result, { p_game_number: 4 })).toBeNull();
  const after = await r.results();
  expect(after.slice(0, 2)).toEqual(before.slice(0, 2));
  expect(after[2]).toEqual({ ...before[2], seen_by_user_ids: [alice.userId, bob.userId] });
  expect(await r.waits()).toEqual([[], []]);
  expect(await replay()).toEqual(unchanged);
});

test("a legacy round with nothing hidden yet turns encrypted in place", async () => {
  const pair = await enrolled();
  const { t, alice, bob, accept, replay } = pair;
  const r = await legacyPiccante(pair, "hiding");
  const before = await t.run(ctx => ctx.db.get(r.keys.game));
  expect((await bob.as.query(api.piccante.get_piccante, {})).game).toMatchObject({ phase: "hiding", turn_user_id: bob.userId });

  await accept();
  const after = await t.run(ctx => ctx.db.get(r.keys.game));
  expect(after).toEqual({ ...before, version: 13, updated_at: expect.any(String), state: { ...before!.state, sealed: true } });
  expect((await bob.as.query(api.piccante.get_piccante, {})).game).toMatchObject({
    game_number: 4, phase: "hiding", size: 5, turn_user_id: bob.userId, sealed: { hiders: [] },
  });
  expect(await replay()).toEqual(unchanged);
});
