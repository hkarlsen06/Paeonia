import { afterEach, beforeEach, expect, test, vi } from "vitest";
import { api } from "./_generated/api";
import { encryptedPair } from "./encryption.testHelpers";
import { newUuid } from "./lib/ids";
import { op, setMediaEnv } from "./media.testing";
import { createCouple, newTest, type TestUser } from "./test.setup";

beforeEach(() => {
  setMediaEnv();
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-12-14T12:00:00Z"));
});
afterEach(() => vi.useRealTimers());

const marker = "private-board-8675309";
/** Alice wins Four in a Row down column 0 while Bob stacks column 1. */
const ALICE_WINS = [0, 1, 0, 1, 0, 1, 0];

async function pair() {
  const p = await encryptedPair();
  await p.alice.as.mutation(api.games.set_game_settings, { p_play_style: "against", p_language: "en" });
  const game = await p.alice.as.mutation(api.boardGames.ensure_board_game, { p_kind: "connect_four" });
  return { ...p, game };
}

type Game = { id: string; version: number; game_number: number };

function move(user: TestUser, game: Pick<Game, "id" | "version">, cell: number, extra: Record<string, unknown> = {}, operation = op()) {
  return user.as.mutation(api.boardGames.make_move, {
    ...operation, p_game_id: game.id, p_expected_version: game.version, p_move: cell, ...extra,
  });
}

async function sealedStake(user: { seal: (k: string, o: string, r: string, p: string) => Promise<string> }, game: Game, revision: string, text = marker) {
  return await user.seal("board_stake", `${game.id}:${game.game_number}`, revision, text);
}

async function rawRows(t: Awaited<ReturnType<typeof encryptedPair>>["t"]) {
  return await t.run(async (ctx) => JSON.stringify([
    await ctx.db.query("board_games").collect(),
    await ctx.db.query("board_game_history").collect(),
    await ctx.db.query("board_game_marks").collect(),
    await ctx.db.query("client_operations").collect(),
  ]));
}

test("an enrolled starter cannot send a plaintext stake or a stake bound elsewhere", async () => {
  const { alice, bob, game } = await pair();
  const operation = op();
  const revision = operation.p_client_operation_id;
  await expect(move(alice, game, 0, { p_stake: marker }, operation)).rejects.toThrow(/42501/);
  await expect(move(alice, game, 0, { p_stake: marker, p_game_number: 1 }, operation)).rejects.toThrow(/42501/);
  const good = await sealedStake(alice, game, revision);
  for (const changed of [
    { p_stake: good },
    { p_stake: good, p_game_number: 2 },
    { p_stake: await sealedStake(alice, game, newUuid()), p_game_number: 1 },
    { p_stake: await alice.seal("board_mark", `${game.id}:1`, revision, marker), p_game_number: 1 },
    { p_stake: await bob.seal("board_stake", `${game.id}:1`, revision, marker), p_game_number: 1 },
    { p_stake: await sealedStake(alice, game, revision, "x".repeat(241)), p_game_number: 1 },
    { p_stake: await alice.seal("board_stake", `${game.id}:1`, revision, marker, "p"), p_game_number: 1 },
  ]) {
    await expect(move(alice, game, 0, changed, operation)).rejects.toThrow(/42501/);
  }
  // A game number without a stake is never sent by an enrolled phone.
  await expect(move(alice, game, 0, { p_game_number: 1 })).rejects.toThrow(/42501/);
  // A plain move without a stake still works.
  const played = await move(alice, game, 0);
  expect(played).toMatchObject({ moves: [0], stake: null, stake_revision: null });
});

test("a sealed stake is stored as sent and rides through the game, history, rematch and game chat", async () => {
  const { t, alice, bob, coupleId, game } = await pair();
  const operation = op();
  const revision = operation.p_client_operation_id;
  const stake = await sealedStake(alice, game, revision);
  const first = { p_stake: stake, p_game_number: 1 };
  const answer = await move(alice, game, ALICE_WINS[0], first, operation);
  expect(answer).toMatchObject({ stake, stake_revision: revision, stake_by_user_id: alice.userId });
  // A retry of the same operation is answered from its record.
  expect(await move(alice, game, ALICE_WINS[0], first, operation)).toEqual(answer);

  let current: Game = answer;
  for (const [index, cell] of ALICE_WINS.slice(1).entries()) {
    current = await move(index % 2 === 0 ? bob : alice, current, cell);
  }
  const bobView = await bob.as.query(api.boardGames.get_board_games, {});
  expect(bobView.games[0]).toMatchObject({ status: "finished", winner_user_id: alice.userId, stake, stake_revision: revision });

  const history = await bob.as.query(api.boardGames.get_board_game_history, { p_kind: "connect_four", p_limit: 10 });
  expect(history.games).toEqual([
    expect.objectContaining({ game_id: game.id, game_number: 1, first_user_id: alice.userId, stake, stake_revision: revision }),
  ]);
  const chat = await bob.as.query(api.gameConversations.get_game_conversation, {
    p_couple_id: coupleId, p_source: { kind: "connect_four", couple_id: coupleId, game_number: 1 },
  });
  expect(chat?.result).toMatchObject({ game_id: game.id, stake, stake_revision: revision });

  const next = await bob.as.mutation(api.boardGames.start_rematch, { ...op(), p_game_id: game.id, p_expected_version: current.version });
  expect(next).toMatchObject({ game_number: 2, stake: null, stake_revision: null, previous: { stake, stake_revision: revision } });

  // Bob starts game 2. Alice's game-1 stake can't be replayed into it.
  const replay = op();
  const game2 = { id: game.id, version: next.version, game_number: 2 };
  await expect(move(bob, game2, 3, { p_stake: stake, p_game_number: 2 }, replay)).rejects.toThrow(/42501/);
  // A stake sealed for the next game number while this one is current fails as stale.
  const early = op();
  await expect(move(bob, game2, 3, {
    p_stake: await bob.seal("board_stake", `${game.id}:3`, early.p_client_operation_id, marker), p_game_number: 3,
  }, early)).rejects.toThrow(/40001/);

  expect(await rawRows(t)).not.toContain(marker);
});

test("only the starter's first move takes a sealed stake", async () => {
  const { alice, bob, game } = await pair();
  const opening = await move(alice, game, 0);
  const operation = op();
  const stake = await bob.seal("board_stake", `${game.id}:1`, operation.p_client_operation_id, marker);
  await expect(move(bob, opening, 1, { p_stake: stake, p_game_number: 1 }, operation)).rejects.toThrow(/23514/);
});

test("an enrolled mark is sealed for its owner and opaque at rest", async () => {
  const { t, alice, bob } = await pair();
  const revision = newUuid();
  const drawing = await alice.seal("board_mark", alice.userId, revision, marker);
  const plain = btoa(marker);
  await expect(alice.as.mutation(api.boardGames.set_board_game_mark, { p_drawing: plain })).rejects.toThrow(/42501/);
  await expect(alice.as.mutation(api.boardGames.set_board_game_mark, { p_drawing: drawing })).rejects.toThrow(/42501/);
  for (const wrong of [
    await alice.seal("board_mark", bob.userId, revision, marker),
    await alice.seal("board_stake", alice.userId, revision, marker),
    await alice.seal("board_mark", alice.userId, revision, marker, "p"),
    await bob.seal("board_mark", alice.userId, revision, marker),
    await alice.seal("board_mark", alice.userId, revision, "x".repeat(48 * 1024 + 1)),
  ]) {
    await expect(alice.as.mutation(api.boardGames.set_board_game_mark, { p_drawing: wrong, p_revision: revision })).rejects.toThrow(/42501/);
  }
  await expect(alice.as.mutation(api.boardGames.set_board_game_mark, { p_drawing: drawing, p_revision: newUuid() })).rejects.toThrow(/42501/);

  const saved = await alice.as.mutation(api.boardGames.set_board_game_mark, { p_drawing: drawing, p_revision: revision });
  expect(saved).toEqual({ updated_at: expect.any(String) });
  const seen = await bob.as.query(api.boardGames.get_board_game_marks, {});
  expect(seen.partner).toEqual({ drawing, drawing_revision: revision, updated_at: saved!.updated_at });
  expect(seen.mine).toBeNull();
  expect(await rawRows(t)).not.toContain(marker);
  expect(await rawRows(t)).not.toContain(plain);

  expect(await alice.as.mutation(api.boardGames.set_board_game_mark, { p_drawing: null })).toBeNull();
  expect((await bob.as.query(api.boardGames.get_board_game_marks, {})).partner).toBeNull();
});

test("a personal mark saved before pairing stays with its owner", async () => {
  const { t, alice, bob, coupleId } = await pair();
  const revision = newUuid();
  const drawing = await alice.seal("board_mark", alice.userId, revision, marker, "p");
  const now = new Date().toISOString();
  await t.run(async (ctx) => {
    await ctx.db.insert("board_game_marks", {
      couple_id: coupleId, user_id: alice.userId, drawing, drawing_revision: revision, created_at: now, updated_at: now,
    });
  });
  expect((await alice.as.query(api.boardGames.get_board_game_marks, {})).mine).toMatchObject({ drawing, drawing_revision: revision });
  expect((await bob.as.query(api.boardGames.get_board_game_marks, {})).partner).toBeNull();
});

test("a legacy couple never stores something that looks sealed", async () => {
  const t = newTest();
  const { first: a } = await createCouple(t);
  await a.as.mutation(api.games.set_game_settings, { p_play_style: "against", p_language: "en" });
  const game = await a.as.mutation(api.boardGames.ensure_board_game, { p_kind: "connect_four" });
  const fake = `p1.s.${newUuid()}.x`;
  await expect(move(a, game, 0, { p_stake: fake })).rejects.toThrow(/42501/);
  await expect(move(a, game, 0, { p_stake: "a dinner", p_game_number: 1 })).rejects.toThrow(/42501/);
  await expect(a.as.mutation(api.boardGames.set_board_game_mark, { p_drawing: fake })).rejects.toThrow(/42501/);
  await expect(a.as.mutation(api.boardGames.set_board_game_mark, { p_drawing: btoa("mark"), p_revision: newUuid() }))
    .rejects.toThrow(/42501/);
  expect(await move(a, game, 0, { p_stake: "  a dinner  " })).toMatchObject({ stake: "a dinner", stake_revision: null });
  expect(await a.as.mutation(api.boardGames.set_board_game_mark, { p_drawing: btoa("mark") })).toEqual({ updated_at: expect.any(String) });
  expect((await a.as.query(api.boardGames.get_board_game_marks, {})).mine).toMatchObject({ drawing: btoa("mark"), drawing_revision: null });
});
