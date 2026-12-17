import { afterEach, beforeEach, expect, test, vi } from "vitest";
import { api } from "./_generated/api";
import { activate, makePeriod, makeVault, paired, replacement, signedItem } from "./encryptionTrust.testing";
import { sha256Hex } from "./lib/crypto";
import { gameChatResultId, gameChatSubjectId, type GameChatSource } from "./lib/gameChatSubjects";
import { getByUuid } from "./lib/db";
import { purgeCoupleContent } from "./lib/relationshipCleanup";
import { newUuid } from "./lib/ids";
import { endCouple, failure, op } from "./media.testing";
import { enrollPair } from "./encryption.testHelpers";
import { sealedSend } from "./sealedChat.testHelpers";
import { addDevice, createCouple, newTest, type TestConvex, type TestCouple } from "./test.setup";

const now = "2026-10-27T12:00:00.000Z";
let scheduled: TestConvex | undefined;
beforeEach(() => {
  vi.useFakeTimers();
  vi.setSystemTime(new Date(now));
});
afterEach(async () => {
  await scheduled?.finishAllScheduledFunctions(vi.runAllTimers);
  scheduled = undefined;
  vi.useRealTimers();
});

/** What the server holds of a private value: an opaque envelope. The fixtures are never opened, so they only need to differ. */
const fx = (label: string) => `p1.g.fixture.${[...label].map(c => c.charCodeAt(0).toString(36)).join("")}`;

type Couple = Pick<TestCouple, "first" | "second" | "coupleId"> & { first: Member; second: Member };
type Member = Awaited<ReturnType<typeof enrollPair>>["alice"];

/** A couple whose phones seal their messages, the way the app does. */
async function enrolled(t: TestConvex, options: { entitled?: boolean } = {}): Promise<Couple> {
  const { alice, bob, coupleId } = await enrollPair(t, await createCouple(t, options));
  return { first: alice, second: bob, coupleId };
}

/** The arguments of a sealed game chat send. `reply` is the result the message answers. */
const send = sealedSend;
const replyRoute = (source: GameChatSource) =>
  "id" in source ? `game:${source.kind}:${source.id}` : `game:${source.kind}:${source.couple_id}:${source.game_number}`;

/** Finished history records, including a restarted Mind Meld's unrevealed word. */
async function seedGames(t: TestConvex, couple: Omit<TestCouple, "pairId">): Promise<GameChatSource[]> {
  return await t.run(async ctx => {
    const a = couple.first.userId;
    const b = couple.second.userId;
    const common = { couple_id: couple.coupleId, created_at: now, updated_at: now };
    const sources: GameChatSource[] = [];
    const mind = newUuid();
    await ctx.db.insert("mind_meld_games", {
      ...common, id: mind, game_number: 1, state: "ended", end_reason: "restart", ended_at: now,
      end_seen_by_user: {}, version: 1, created_by_user_id: a,
    });
    for (const [index, pair] of [["Ocean", "Sushi"], ["Fish", "Fish"], ["Secret", ""]].entries()) {
      const id = newUuid();
      await ctx.db.insert("mind_meld_rounds", {
        ...common, id, game_id: mind, round_number: index + 1, state: index === 2 ? "open" : "revealed", outcome: index === 2 ? undefined : "miss",
      });
      for (const [offset, word] of pair.entries()) {
        if (!word) continue;
        await ctx.db.insert("mind_meld_words", {
          couple_id: couple.coupleId, round_id: id, game_id: mind, user_id: offset === 0 ? a : b,
          sealed_word: fx(word), word_revision: newUuid(), locked_at: now,
        });
      }
    }
    sources.push({ kind: "mind_meld", id: mind });
    const draw = newUuid();
    await ctx.db.insert("game_moves", {
      chat_result_available: true,
      ...common, id: draw, game_id: newUuid(), round_number: 1, drawer_user_id: a, guesser_user_id: b,
      state: "solved", difficulty: "easy", sealed_word: fx("umbrella"), word_tag: "a".repeat(64), points: 2,
      drawing_media_asset_id: newUuid(), started_at: now, ended_at: now, speed_bonus: 0, attempt_count: 3,
    });
    for (const [index, text] of ["cat", "hat", "umbrella"].entries()) {
      await ctx.db.insert("game_guesses", {
        id: newUuid(), move_id: draw, couple_id: couple.coupleId, user_id: b, sealed_text: fx(text), correct: index === 2,
        created_at: new Date(Date.parse(now) + index).toISOString(),
      });
    }
    sources.push({ kind: "draw_and_guess", id: draw });
    const consensioGame = newUuid();
    await ctx.db.insert("consensio_games", {
      ...common, id: consensioGame, turn_user_id: a, turn_started_at: now, choices: [],
      shared_points: 4, round_count: 1, version: 1, created_by_user_id: a,
    });
    const consensio = newUuid();
    await ctx.db.insert("consensio_rounds", {
      ...common, id: consensio, game_id: consensioGame, round_number: 1, placer_user_id: a, guesser_user_id: b,
      sealed_topic: fx("Weather"), sealed_spot: fx("70"), content_revision: newUuid(), sealed_guess: fx("65"), guess_revision: newUuid(),
      distance: 5, points: 4, placed_at: now, guessed_at: now,
    });
    sources.push({ kind: "consensio", id: consensio });
    const spotGame = newUuid();
    await ctx.db.insert("guess_my_spot_games", {
      ...common, id: spotGame, turn_user_id: a, turn_started_at: now, shared_points: 100,
      points_by_user: {}, round_count: 1, version: 1, created_by_user_id: a,
    });
    const spot = newUuid();
    await ctx.db.insert("guess_my_spot_rounds", {
      ...common, id: spot, game_id: spotGame, round_number: 1, sender_user_id: a, guesser_user_id: b,
      photo_media_asset_id: newUuid(), sealed_spot: fx("60,10"), spot_revision: newUuid(), sent_at: now,
      sealed_guess: fx("59,10"), guess_revision: newUuid(), distance_m: 111_000, points: 100, guessed_at: now,
      sender_reveal_seen_at: now, guesser_reveal_seen_at: now,
    });
    sources.push({ kind: "guess_my_spot", id: spot });
    const story = newUuid();
    await ctx.db.insert("story_chain_stories", {
      ...common, id: story, game_id: newUuid(), story_number: 1, starter_user_id: a,
      opening_id: fx("quiet"), opening_text: fx("It was a quiet night."), opening_revision: newUuid(),
      state: "finished", title: fx("Our story"), title_revision: newUuid(), titled_by_user_id: a, seen_by: [], finished_at: now,
      lines: [{ id: newUuid(), number: 1, author_user_id: b, text: fx("Then a duck knocked."), revision: newUuid(), created_at: now }],
    });
    sources.push({ kind: "story_chain", id: story });
    const figure = newUuid();
    await ctx.db.insert("exquisite_corpse_figures", {
      ...common, id: figure, game_id: newUuid(), number: 1, starter_user_id: a, finished_at: now,
    });
    for (let part = 0; part < 4; part++) {
      await ctx.db.insert("exquisite_corpse_parts", {
        couple_id: couple.coupleId, created_at: now, id: newUuid(), figure_id: figure, game_id: newUuid(), figure_number: 1,
        part_index: part, drawer_user_id: part % 2 === 1 ? b : a, drawing_media_asset_id: newUuid(),
      });
    }
    sources.push({ kind: "exquisite_corpse", id: figure });
    for (const kind of ["connect_four", "dots_and_boxes", "ultimate_tic_tac_toe", "ludo"] as const) {
      await ctx.db.insert("board_game_history", {
        couple_id: couple.coupleId, kind, game_number: 1, first_user_id: a, moves: [0, 1],
        winner_user_id: a, win_line: [], stake: fx("You pick dinner"), stake_revision: newUuid(), started_at: now, finished_at: now,
      });
      sources.push({ kind, couple_id: couple.coupleId, game_number: 1 });
    }
    const piccanteId = newUuid();
    const hide = (note: string) => ({
      revision: newUuid(), commitments: Array.from({ length: 9 }, (_, i) => `${i}`.repeat(64).slice(0, 64)),
      openings: Array.from({ length: 9 }, (_, i) => fx(`${note}${i}`)), chili: fx(`chili ${note}`), note: fx(note),
    });
    const state = { game_number: 1, starter_user_id: a, partner_user_id: b, phase: "finished" as const, sealed: true,
      size: 3, chilis: [{ user_id: a, sealed: hide("Tea?") }, { user_id: b, sealed: hide("") }], sniffs: [],
      bites: [{ tile: 0, user_id: b, play_at: now }], winner_user_id: a, loser_user_id: b, started_at: now, finished_at: now };
    await ctx.db.insert("piccante_games", { id: piccanteId, couple_id: couple.coupleId, version: 4, state,
      wins_by_user: { [a]: 1 }, games_finished: 1, turn_started_at: now, created_at: now, updated_at: now });
    await ctx.db.insert("piccante_results", { id: newUuid(), game_id: piccanteId, couple_id: couple.coupleId,
      game_number: 1, state, seen_by_user_ids: [], finished_at: now });
    sources.push({ kind: "piccante", couple_id: couple.coupleId, game_number: 1 });
    return sources;
  });
}

type Owner = Awaited<ReturnType<typeof makeVault>>;
type Period = Awaited<ReturnType<typeof makePeriod>>;

async function proof(owner: Owner, period: Period, route: string) {
  const prefix = ["read1", owner.userId, owner.account.archive_id, owner.phone.device.id,
    period.epoch.couple_id, period.epoch.id, route].join(".");
  return { p_reader: prefix + "." + await owner.phone.sign(prefix) };
}

function standaloneRead(owner: Owner, source: GameChatSource, reader: { p_reader: string }): Promise<unknown> {
  switch (source.kind) {
    case "mind_meld": return owner.as.query(api.mindMeld.get_mind_meld_history, { p_limit: 1, ...reader });
    case "draw_and_guess":
      return owner.as.query(api.drawAndGuess.get_draw_and_guess_history_round, { p_round_id: source.id, ...reader });
    case "consensio": return owner.as.query(api.consensio.get_consensio_history, { p_limit: 1, ...reader });
    case "guess_my_spot": return owner.as.query(api.guessMySpot.get_guess_my_spot_history, reader);
    case "story_chain":
      return owner.as.query(api.storyChain.get_story_chain_story, { p_story_id: source.id, ...reader });
    case "exquisite_corpse":
      return owner.as.query(api.exquisiteCorpse.get_exquisite_corpse_figure, { p_figure_id: source.id, ...reader });
    case "piccante":
      return owner.as.query(api.piccante.get_piccante_result, { p_game_number: source.game_number, ...reader });
    default:
      return owner.as.query(api.boardGames.get_board_game_history, { p_kind: source.kind, p_limit: 1, ...reader });
  }
}

/** The fixture's opaque hides can't be opened by a new phone. Use two signed hides
 * for this test so the reader must respect the existing unseen-result rules. */
async function protectPiccante(t: TestConvex, period: Period, a: Owner, b: Owner) {
  const result = await t.run(ctx => ctx.db.query("piccante_results").unique());
  if (!result) throw new Error("missing Piccante result");
  const object = result.game_id + ":1";
  async function hide(owner: Owner, chili: number) {
    const revision = newUuid();
    const tiles = Array.from({ length: 9 }, (_, i) => i);
    const salts = tiles.map(() => newUuid().replaceAll("-", ""));
    const seal = (kind: string, subject: string, text: string) =>
      signedItem(owner, period, kind, subject, revision, text, "g");
    const commitments = await Promise.all(tiles.map(i =>
      sha256Hex(["piccante_tile", object, owner.userId, i, Number(i === chili), salts[i]].join(":"))));
    const openings = await Promise.all(tiles.map(i =>
      seal("piccante_tile", object + ":" + i, Number(i === chili) + salts[i].slice(0, 16))));
    return { user_id: owner.userId, sealed: {
      revision, commitments, openings,
      chili: await seal("piccante_chili", object, String.fromCharCode(65 + chili) + salts[chili].slice(0, 16)),
      note: await seal("piccante_note", object, "Private note".padEnd(240, " ")),
    } };
  }
  const state = { ...result.state, sealed: true, chilis: [await hide(a, 0), await hide(b, 8)] };
  await t.run(async ctx => {
    const game = (await getByUuid(ctx, "piccante_games", result.game_id))!;
    await ctx.db.patch(game._id, { state });
    await ctx.db.patch(result._id, { state });
  });
}

test("a replacement device needs only the conversation proof for every finished game", async () => {
  vi.stubEnv("INVITE_CODE_PEPPER", "synthetic-game-chat-invite");
  const { t, alice, bob, coupleId, period } = await paired().finally(() => vi.unstubAllEnvs());
  const sources = await seedGames(t, { first: alice, second: bob, coupleId });
  await protectPiccante(t, period, alice, bob);
  const next = await makeVault(alice, alice.account);
  await alice.as.mutation(api.encryption.replace_vault, await replacement(alice, next, "rotate"));
  const current = await makePeriod(bob, next, coupleId, period);
  await activate(bob, next, current);
  const query = api.gameConversations.get_game_conversation;
  const route = "gameConversations:get_game_conversation";
  const reader = await proof(next, current, route);
  const args = { p_couple_id: coupleId, p_source: sources[0] };
  const historyReader = await proof(next, current, "mindMeld:get_mind_meld_history");
  for (const input of [args, { ...args, ...await proof(alice, period, route) }, { ...args, ...historyReader }]) {
    expect((await failure(next.as.query(query, input))).code).toBe("42501");
  }
  const direct = await next.as.query(api.mindMeld.get_mind_meld_history, { p_limit: 1, ...historyReader });
  expect(direct.games).toHaveLength(1);
  for (const source of sources) {
    expect((await failure(standaloneRead(next, source, reader))).code).toBe("42501");
    const context = await next.as.query(query, { ...args, p_source: source, ...reader });
    expect(context?.kind).toBe(source.kind);
    // Finished results carry their sealed values, which a replacement phone cannot open. An unrevealed word and a private note stay out.
    for (const secret of ["Secret", "Tea?"]) {
      expect(JSON.stringify(context)).not.toContain(fx(secret));
    }
    if (context?.kind === "mind_meld") expect(context.result).toEqual(direct.games[0]);
    if (context?.kind === "draw_and_guess") expect(context.guesses).toEqual([]);
    if (context?.kind === "piccante") {
      expect(context.result).toMatchObject({
        phase: "biting", winner_user_id: null, sealed: { mine: null, openings: [], results: [] },
      });
    }
  }
});

test("every finished game supports one shared conversation and refuses another couple", async () => {
  const t = newTest(); scheduled = t;
  const couple = await enrolled(t);
  const other = await enrolled(t);
  const sources = await seedGames(t, couple);
  for (const source of sources) {
    const args = { p_couple_id: couple.coupleId, p_game_kind: source.kind };
    const route = `game:${source.kind}`;
    expect((await failure(other.first.as.query(api.gameConversations.get_game_conversation, { p_couple_id: couple.coupleId, p_source: source }))).code).toBe("42501");
    expect((await failure(other.first.as.mutation(api.threads.create_game_thread_with_message, { ...args, ...await send(other.first, route, "no") }))).code).toBe("42501");
    expect((await failure(other.first.as.mutation(api.threads.create_game_thread_with_message, {
      ...args, p_couple_id: other.coupleId, p_reply_to_game_result_source: source, ...await send(other.first, route, "no", replyRoute(source)),
    }))).code).toBe("23514");
    const operation = { ...args, ...await send(couple.first, route, "What was that?") };
    const [first] = await couple.first.as.mutation(api.threads.create_game_thread_with_message, operation);
    expect(await couple.first.as.mutation(api.threads.create_game_thread_with_message, operation)).toEqual([first]);
    const answer = { ...args, ...await send(couple.second, route, "I have no idea") };
    const [reply] = await couple.second.as.mutation(api.threads.create_game_thread_with_message, answer);
    expect(reply.thread_id).toBe(first.thread_id);
    const context = await couple.second.as.query(api.gameConversations.get_game_conversation, { p_couple_id: couple.coupleId, p_source: source });
    expect(context?.kind).toBe(source.kind);
    const messages = await couple.second.as.query(api.threads.get_thread_messages, { p_thread_id: first.thread_id, p_limit: 50 });
    expect(messages.messages.map(message => message.body).sort()).toEqual([operation.p_body, answer.p_body].sort());
  }
  const summaries = await couple.first.as.query(api.threads.get_conversation_threads, {});
  expect(summaries.filter(row => row.kind === "game")).toHaveLength(11);
  expect(summaries.every(row => sources.some(source => source.kind === row.game_kind))).toBe(true);
});

test("the full trail is relative to the reader and never includes unrevealed words", async () => {
  const t = newTest();
  const couple = await enrolled(t);
  const sources = await seedGames(t, couple);
  const args = { p_couple_id: couple.coupleId, p_source: sources[0] };
  const first = await couple.first.as.query(api.gameConversations.get_game_conversation, args);
  const second = await couple.second.as.query(api.gameConversations.get_game_conversation, args);
  expect(first?.kind).toBe("mind_meld"); expect(second?.kind).toBe("mind_meld");
  if (first?.kind !== "mind_meld" || second?.kind !== "mind_meld") throw new Error("wrong game");
  expect(first.result.rounds.map(round => [round.my_word, round.partner_word])).toEqual([[fx("Ocean"), fx("Sushi")], [fx("Fish"), fx("Fish")]]);
  expect(second.result.rounds.map(round => [round.my_word, round.partner_word])).toEqual([[fx("Sushi"), fx("Ocean")], [fx("Fish"), fx("Fish")]]);
  expect(JSON.stringify(first)).not.toContain(fx("Secret"));
  const drawing = await couple.first.as.query(api.gameConversations.get_game_conversation, { ...args, p_source: sources[1] });
  if (drawing?.kind !== "draw_and_guess") throw new Error("wrong game");
  expect(drawing.guesses).toEqual([]);
  expect(drawing.result.sealed_guesses.map(guess => guess.sealed_text)).toEqual(["cat", "hat", "umbrella"].map(fx));
});

test("unfinished results stay private while their chat opens, and revoked access refuses replay", async () => {
  const t = newTest(); scheduled = t;
  const couple = await enrolled(t);
  const source = (await seedGames(t, couple))[0];
  const args = { p_couple_id: couple.coupleId, p_game_kind: source.kind, ...await send(couple.first, `game:${source.kind}`, "hi") };
  if (source.kind !== "mind_meld") throw new Error("expected Mind Meld");
  await t.run(async ctx => {
    const game = await getByUuid(ctx, "mind_meld_games", source.id);
    if (!game) throw new Error("missing game");
    await ctx.db.patch(game._id, { state: "playing" });
  });
  expect((await failure(couple.first.as.query(api.gameConversations.get_game_conversation, {
    p_couple_id: couple.coupleId, p_source: source,
  }))).code).toBe("42501");
  expect((await failure(couple.first.as.mutation(api.threads.create_game_thread_with_message, { ...args, p_reply_to_game_result_source: source, ...await send(couple.first, `game:${source.kind}`, "hi", replyRoute(source)) }))).code).toBe("23514");
  await couple.first.as.mutation(api.threads.create_game_thread_with_message, args);
  await t.run(async ctx => {
    const game = await getByUuid(ctx, "mind_meld_games", source.id);
    if (!game) throw new Error("missing game");
    await ctx.db.patch(game._id, { state: "ended" });
  });
  await couple.first.as.mutation(api.threads.create_game_thread_with_message, args);
  await endCouple(t, couple.coupleId, couple.first.userId);
  expect((await failure(couple.first.as.mutation(api.threads.create_game_thread_with_message, args))).code).toBe("42501");
  expect((await failure(couple.first.as.query(api.gameConversations.get_game_conversation, { p_couple_id: couple.coupleId, p_source: source }))).code).toBe("42501");
  const unpaid = await enrolled(t, { entitled: false });
  const unpaidSource = (await seedGames(t, unpaid))[0];
  expect((await failure(unpaid.first.as.mutation(api.threads.create_game_thread_with_message, {
    p_couple_id: unpaid.coupleId, p_game_kind: unpaidSource.kind, ...await send(unpaid.first, `game:${unpaidSource.kind}`, "no"),
  }))).code).toBe("42501");
});

test("deleting a photo round removes only its result and keeps the chat messages", async () => {
  const t = newTest(); scheduled = t;
  const couple = await enrolled(t);
  const source = (await seedGames(t, couple))[3];
  if (!("id" in source)) throw new Error("expected round");
  const operation = {
    ...await send(couple.first, `game:${source.kind}`, "hi", replyRoute(source)), p_couple_id: couple.coupleId, p_game_kind: source.kind,
    p_reply_to_game_result_source: source,
  };
  const [thread] = await couple.first.as.mutation(api.threads.create_game_thread_with_message, operation);
  await couple.first.as.mutation(api.guessMySpot.delete_guess_my_spot_round, { ...op(), p_round_id: source.id });
  expect(await couple.first.as.mutation(api.threads.create_game_thread_with_message, operation)).toEqual([thread]);
  expect(await couple.second.as.query(api.threads.get_conversation_threads, {})).toHaveLength(1);
  const page = await couple.second.as.query(api.threads.get_thread_messages, { p_thread_id: thread.thread_id, p_limit: 50 });
  expect(page.messages.map(message => message.body)).toEqual([operation.p_body]);
  expect(await couple.second.as.query(api.gameConversations.get_game_chat_timeline, { p_couple_id: couple.coupleId, p_game_kind: source.kind })).toMatchObject({ thread_id: thread.thread_id, results: [] });
  expect(await couple.second.as.query(api.gameConversations.get_game_conversation, { p_couple_id: couple.coupleId, p_source: source })).toBeNull();
  const thread_route = `thread:${thread.thread_id}`;
  expect((await failure(couple.second.as.mutation(api.threads.send_thread_message, { p_thread_id: thread.thread_id, p_reply_to_game_result_source: source, ...await send(couple.second, thread_route, "reply", replyRoute(source)) }))).code).toBe("23514");
  await couple.second.as.mutation(api.threads.send_thread_message, { p_thread_id: thread.thread_id, ...await send(couple.second, thread_route, "still here") });
});

test("a relationship purge removes the game conversation links and messages", async () => {
  const t = newTest(); scheduled = t;
  const couple = await enrolled(t);
  const source = (await seedGames(t, couple))[0];
  await couple.first.as.mutation(api.threads.create_game_thread_with_message, {
    p_couple_id: couple.coupleId, p_game_kind: source.kind, ...await send(couple.first, `game:${source.kind}`, "Private conversation"),
  });
  await endCouple(t, couple.coupleId, couple.first.userId);
  await t.run(async ctx => {
    const row = await getByUuid(ctx, "couples", couple.coupleId);
    if (!row) throw new Error("missing couple");
    await purgeCoupleContent(ctx, row);
  });
  expect(await t.run(ctx => ctx.db.query("game_threads").collect())).toEqual([]);
  expect(await t.run(ctx => ctx.db.query("thread_messages").collect())).toEqual([]);
});

test("board subjects have a stable UUID shared with the iOS decoder", async () => {
  expect(await gameChatResultId({ kind: "ludo", couple_id: "11111111-1111-1111-1111-111111111111", game_number: 7 }))
    .toBe("0a5acf9e-861c-3e27-12da-85c9e7b1ec89");
});

test("a kind-scoped chat opens before any games and shares the client UUID recipe", async () => {
  const t = newTest(); scheduled = t;
  const couple = await enrolled(t);
  const args = { p_couple_id: couple.coupleId, p_game_kind: "connect_four" as const };
  expect(await couple.first.as.query(api.gameConversations.get_game_chat_timeline, args)).toEqual({ thread_id: null, messages: [], results: [], has_more: false, next_before: null });
  const operation = { ...args, ...await send(couple.first, "game:connect_four", "Ready?") };
  const sent = await couple.first.as.mutation(api.threads.create_game_thread_with_message, operation);
  expect(await couple.first.as.mutation(api.threads.create_game_thread_with_message, operation)).toEqual(sent);
  expect(await couple.first.as.query(api.gameConversations.get_game_chat_timeline, args)).toMatchObject({ thread_id: sent[0].thread_id, messages: [{ body: operation.p_body }], results: [], has_more: false });
  expect(await gameChatSubjectId("00000000-0000-0000-0000-000000000001", "connect_four")).toBe("5117096c-484e-52e5-c36f-bb03b8cfaad8");
});

test("timeline refuses outsiders and unpaid members for all kinds, before and after a thread exists", async () => {
  const t = newTest(); scheduled = t;
  const couple = await enrolled(t);
  const outsider = await enrolled(t);
  const unpaid = await enrolled(t, { entitled: false });
  const sources = await seedGames(t, couple);
  await seedGames(t, unpaid);
  for (const source of sources) {
    const args = { p_couple_id: couple.coupleId, p_game_kind: source.kind };
    expect((await failure(outsider.first.as.query(api.gameConversations.get_game_chat_timeline, args))).code).toBe("42501");
    expect((await failure(unpaid.first.as.query(api.gameConversations.get_game_chat_timeline, { ...args, p_couple_id: unpaid.coupleId }))).code).toBe("42501");
    expect((await failure(unpaid.first.as.query(api.gameConversations.get_game_conversation, { p_couple_id: unpaid.coupleId, p_source: source }))).code).toBe("42501");
    const page = await couple.first.as.query(api.gameConversations.get_game_chat_timeline, args);
    expect(page.thread_id).toBeNull();
    expect(page.results).toEqual([{ source, finished_at: now, key: "id" in source ? source.id : "0000000000000001" }]);
    const [sent] = await couple.first.as.mutation(api.threads.create_game_thread_with_message, { ...args, ...await send(couple.first, `game:${source.kind}`, "hello") });
    for (const stranger of [outsider.first, unpaid.first]) {
      expect((await failure(stranger.as.mutation(api.threads.send_thread_message, {
        p_thread_id: sent.thread_id, ...await send(stranger, `thread:${sent.thread_id}`, "no"),
      }))).code).toBe("42501");
    }
  }
});

test("result replies are typed, validated before the first send and included in idempotency", async () => {
  const t = newTest(); scheduled = t;
  const couple = await enrolled(t);
  const other = await enrolled(t);
  const [mind, draw] = await seedGames(t, couple);
  const foreign = (await seedGames(t, other))[0];
  const args = { p_couple_id: couple.coupleId, p_game_kind: mind.kind };
  const route = `game:${mind.kind}`;
  for (const source of [draw, foreign]) {
    expect((await failure(couple.first.as.mutation(api.threads.create_game_thread_with_message, {
      ...args, ...await send(couple.first, route, "That was close", replyRoute(source)), p_reply_to_game_result_source: source,
    }))).code).toBe("23514");
  }
  expect(await t.run(ctx => ctx.db.query("game_threads").collect())).toEqual([]);
  const operation = { ...args, ...await send(couple.first, route, "That was close", replyRoute(mind)), p_reply_to_game_result_source: mind };
  const first = await couple.first.as.mutation(api.threads.create_game_thread_with_message, operation);
  expect(await couple.first.as.mutation(api.threads.create_game_thread_with_message, operation)).toEqual(first);
  if ("id" in mind) {
    expect(await couple.first.as.mutation(api.threads.create_game_thread_with_message, {
      ...operation, p_reply_to_game_result_source: { id: mind.id, kind: mind.kind },
    })).toEqual(first);
  }
  // The same operation without the reply is another request.
  const withoutReply = { ...args, ...await sealedSend(couple.first, route, "That was close", "", op(operation.p_client_operation_id)) };
  expect((await failure(couple.first.as.mutation(api.threads.create_game_thread_with_message, withoutReply))).code).toBe("23505");
  const threadId = first[0].thread_id;
  const reply = async (source: GameChatSource | undefined, text: string, extra: Record<string, string> = {}) =>
    ({ p_thread_id: threadId, ...await send(couple.second, `thread:${threadId}`, text, source ? replyRoute(source) : ""),
      ...(source ? { p_reply_to_game_result_source: source } : {}), ...extra });
  const answer = await reply(mind, "Agreed");
  const second = await couple.second.as.mutation(api.threads.send_thread_message, answer);
  expect(await couple.second.as.mutation(api.threads.send_thread_message, answer)).toEqual(second);
  const unlinkedAnswer = { p_thread_id: threadId, ...await sealedSend(couple.second, `thread:${threadId}`, "Agreed", "", op(answer.p_client_operation_id)) };
  expect((await failure(couple.second.as.mutation(api.threads.send_thread_message, unlinkedAnswer))).code).toBe("23505");
  for (const source of [draw, foreign]) {
    expect((await failure(couple.second.as.mutation(api.threads.send_thread_message, await reply(source, "no")))).code).toBe("23514");
  }
  const both = await reply(mind, "no", { p_reply_to_message_id: first[0].message_id });
  expect((await failure(couple.second.as.mutation(api.threads.send_thread_message, both))).code).toBe("23514");
  const page = await couple.first.as.query(api.gameConversations.get_game_chat_timeline, { p_couple_id: couple.coupleId, p_game_kind: mind.kind });
  expect(page.messages).toHaveLength(2);
  expect(page.messages.every(message => JSON.stringify(message.reply_to_game_result_source) === JSON.stringify(mind))).toBe(true);
  if (!("id" in mind)) throw new Error("expected Mind Meld");
  await t.run(async ctx => {
    const row = await getByUuid(ctx, "mind_meld_games", mind.id);
    if (!row) throw new Error("missing game");
    await ctx.db.patch(row._id, { state: "playing" });
  });
  expect((await failure(couple.second.as.mutation(api.threads.send_thread_message, await reply(mind, "no")))).code).toBe("23514");
  expect((await couple.first.as.query(api.gameConversations.get_game_chat_timeline, { p_couple_id: couple.coupleId, p_game_kind: mind.kind })).results).toEqual([]);
  await endCouple(t, couple.coupleId, couple.first.userId);
  expect((await failure(couple.second.as.mutation(api.threads.send_thread_message, answer))).code).toBe("42501");
});

test("one merged page limit handles unequal streams, timestamp ties and removed messages without gaps", async () => {
  const t = newTest(); scheduled = t;
  const couple = await enrolled(t);
  const [sent] = await couple.first.as.mutation(api.threads.create_game_thread_with_message, { p_couple_id: couple.coupleId, p_game_kind: "mind_meld", ...await send(couple.first, "game:mind_meld", "first") });
  const expected = await t.run(async ctx => {
    const message = await getByUuid(ctx, "thread_messages", sent.message_id);
    if (!message) throw new Error("missing message");
    await ctx.db.delete(message._id);
    const items = [];
    for (let number = 1; number <= 13; number++) {
      const id = `00000000-0000-0000-0000-${String(number).padStart(12, "0")}`;
      const at = new Date(Date.parse(now) + (number < 8 ? 0 : 1)).toISOString();
      if (number % 4 === 0) {
        await ctx.db.insert("mind_meld_games", { id, couple_id: couple.coupleId, game_number: number, state: "ended", ended_at: at, end_seen_by_user: {}, version: 1, created_by_user_id: couple.first.userId, created_at: at, updated_at: at });
        items.push({ at, item_kind: "result", key: id });
      } else {
        await ctx.db.insert("thread_messages", { id, couple_id: couple.coupleId, thread_id: sent.thread_id, sender_user_id: couple.first.userId, sealed_body: fx("hello"), body_revision: newUuid(), moderation_status: "visible", deleted_at: number === 3 ? now : undefined, created_at: at, updated_at: at });
        items.push({ at, item_kind: "message", key: id });
      }
    }
    return items.sort((a, b) => JSON.stringify(b).localeCompare(JSON.stringify(a)));
  });
  const seen = [];
  let before: { at: string; item_kind: "message" | "result"; key: string } | undefined;
  do {
    const page = await couple.first.as.query(api.gameConversations.get_game_chat_timeline, { p_couple_id: couple.coupleId, p_game_kind: "mind_meld", p_limit: 2, p_before: before });
    const items = [...page.messages.map(message => ({ at: message.created_at, item_kind: "message", key: message.message_id })), ...page.results.map(result => ({ at: result.finished_at, item_kind: "result", key: result.key }))].sort((a, b) => JSON.stringify(b).localeCompare(JSON.stringify(a)));
    expect(items.length).toBeLessThanOrEqual(2);
    seen.push(...items);
    const removed = page.messages.find(message => message.deleted_at !== null);
    if (removed) expect(removed).toMatchObject({ body: null, reply_to_game_result_source: null, media: [], reactions: [] });
    if (!page.has_more) { expect(page.next_before).toBeNull(); break; }
    expect(page.next_before).not.toBeNull();
    before = page.next_before ?? undefined;
  } while (seen.length < 30);
  expect(seen).toEqual(expected);
});

test("board results with the same finish timestamp page by their natural game number", async () => {
  const t = newTest();
  const couple = await createCouple(t);
  await t.run(async ctx => {
    for (let game_number = 1; game_number <= 12; game_number++) {
      await ctx.db.insert("board_game_history", { couple_id: couple.coupleId, kind: "ludo", game_number, first_user_id: couple.first.userId, moves: [], win_line: [], started_at: now, finished_at: now });
    }
  });
  const numbers = [];
  let before: { at: string; item_kind: "message" | "result"; key: string } | undefined;
  do {
    const page = await couple.first.as.query(api.gameConversations.get_game_chat_timeline, { p_couple_id: couple.coupleId, p_game_kind: "ludo", p_limit: 3, p_before: before });
    numbers.push(...page.results.map(result => "game_number" in result.source ? result.source.game_number : -1).reverse());
    if (!page.has_more) break;
    before = page.next_before ?? undefined;
  } while (numbers.length < 20);
  expect(numbers).toEqual([12, 11, 10, 9, 8, 7, 6, 5, 4, 3, 2, 1]);
});

test("game chat pushes carry only the stable kind destination", async () => {
  const t = newTest(); scheduled = t;
  const couple = await enrolled(t);
  await addDevice(t, couple.second.userId);
  const message = await send(couple.first, "game:mind_meld", "private");
  await couple.first.as.mutation(api.threads.create_game_thread_with_message, { p_couple_id: couple.coupleId, p_game_kind: "mind_meld", ...message });
  const notifications = await t.run(ctx => ctx.db.query("notification_outbox").collect());
  const push = notifications.find(row => row.kind === "thread_message_sent");
  expect(push?.payload).toMatchObject({ game_kind: "mind_meld", couple_id: couple.coupleId, game_chat_id: await gameChatSubjectId(couple.coupleId, "mind_meld"), deeplink: "paeonia://daily/game-chat?kind=mind_meld" });
  expect(push?.payload).not.toHaveProperty("game_source");
  expect(JSON.stringify(push?.payload)).not.toContain(message.p_body);
});
