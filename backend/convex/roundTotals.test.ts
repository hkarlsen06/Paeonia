import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api } from "./_generated/api";
import type { Doc } from "./_generated/dataModel";
import { guessArgs, pick } from "./drawAndGuess.testHelpers";
import { encryptedPair } from "./encryption.testHelpers";
import { consensioBackend, getCoupleGame } from "./lib/consensio";
import type { WriterCtx } from "./lib/db";
import { drawAndGuessBackend, getGame } from "./lib/drawAndGuess";
import { resumeAfterKeyChange } from "./lib/gameEpoch";
import { newUuid } from "./lib/ids";
import { ROUNDS_COUNTED_PER_WRITE } from "./lib/roundTotals";
import { op } from "./media.testing";
import { coupleMac, digits, guessKey, paddedTopic, spotTable } from "./wordGames.testHelpers";

// The stored totals of Consensio and Draw & Guess against a full recount of the rounds, after every
// step of long random play. The recounts here are what the server ran before it stored totals.

beforeEach(() => {
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-12-24T12:00:00.000Z"));
});
afterEach(() => vi.useRealTimers());

/** A small seeded generator, so a failing sequence runs again. */
function generator(seed: number) {
  let state = seed;
  const next = () => {
    state = (state + 0x6d2b79f5) | 0;
    let t = Math.imul(state ^ (state >>> 15), 1 | state);
    t = (t + Math.imul(t ^ (t >>> 7), 61 | t)) ^ t;
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
  return { next, int: (n: number) => Math.floor(next() * n), chance: (p: number) => next() < p };
}

type Topic = Doc<"consensio_rounds">;
type Move = Doc<"game_moves">;

function recountGuesses(rounds: Topic[], userId: string) {
  const mine = rounds.filter((round) => !round.retired_at && round.guessed_at !== undefined && round.guesser_user_id === userId);
  const total = mine.reduce((sum, round) => sum + (round.distance ?? 0), 0);
  return {
    guesses: mine.length,
    spot_ons: mine.filter((round) => (round.distance ?? Infinity) <= 3).length,
    average_distance: mine.length > 0 ? Math.round(total / mine.length) : null,
  };
}

function recountSolves(moves: Move[], userId: string) {
  const solves = moves.filter((move) => move.guesser_user_id === userId && move.state === "solved");
  const timed = solves.filter((move) => (move.hints_used ?? 0) === 0 && move.solve_ms !== undefined);
  const average = timed.filter((move) => move.solve_ms! <= 600_000);
  const fastest = timed.reduce<Move | null>((best, move) => (best === null || move.solve_ms! < best.solve_ms! ? move : best), null);
  return {
    user_id: userId,
    solves: solves.length,
    first_try_solves: solves.filter((move) => (move.first_try_bonus ?? 0) > 0).length,
    average_solve_ms: average.length === 0 ? null : Math.round(average.reduce((sum, move) => sum + move.solve_ms!, 0) / average.length),
    fastest_solve_ms: fastest?.solve_ms ?? null,
    fastest_solve_word: null,
    ...(fastest ? { fastest_solve_sealed_word: {
      round_id: fastest.id, drawer_user_id: fastest.drawer_user_id, sealed_word: fastest.sealed_word,
    } } : {}),
    drawings_solved: moves.filter((move) => move.drawer_user_id === userId && move.state === "solved").length,
  };
}

async function start() {
  const pair = await encryptedPair();
  const { t, alice, bob, coupleId } = pair;
  const mac = coupleMac();
  const people = [alice, bob];
  const owner = (userId: string) => people.find((user) => user.userId === userId)!;
  await alice.as.mutation(api.games.set_game_settings, { p_play_style: "against", p_language: "en" });
  const begin = async () => {
    await alice.as.mutation(api.consensio.ensure_consensio_game, {});
    await alice.as.mutation(api.drawAndGuess.ensure_draw_and_guess_game, {});
  };
  await begin();

  const read = () => t.run(async (ctx) => ({
    topics: (await getCoupleGame(ctx, coupleId))!,
    draw: (await getGame(ctx, coupleId, "draw_and_guess"))!,
    rounds: await ctx.db.query("consensio_rounds").withIndex("by_couple_id", (q) => q.eq("couple_id", coupleId)).collect(),
    moves: await ctx.db.query("game_moves").withIndex("by_couple_id", (q) => q.eq("couple_id", coupleId)).collect(),
  }));

  async function place() {
    const { topics } = await read();
    const user = owner(topics.turn_user_id);
    const roundId = newUuid();
    const args = op();
    const spot = 50;
    await user.as.mutation(api.consensio.place_consensio_spot, {
      ...args, p_round_id: roundId, p_round_number: topics.round_count + 1, p_spot_table: await spotTable(mac, roundId, spot),
      p_sealed_topic: await user.seal("consensio_topic", roundId, args.p_client_operation_id, paddedTopic(topics.choices[0]), "s"),
      p_sealed_spot: await user.seal("consensio_spot", roundId, args.p_client_operation_id, digits(spot), "g"),
    });
  }
  async function guessTopic(round: Topic, value: number) {
    const user = owner(round.guesser_user_id);
    const args = op();
    await user.as.mutation(api.consensio.guess_consensio_spot, {
      ...args, p_round_id: round.id, p_guess_key: await guessKey(mac, round.id, value),
      p_sealed_guess: await user.seal("consensio_guess", round.id, args.p_client_operation_id, digits(value), "s"),
    });
  }
  const guessWord = async (move: Move, word: string, extra: Record<string, number | null> = {}) => {
    const user = owner(move.guesser_user_id);
    return await user.as.mutation(api.drawAndGuess.submit_guess, await guessArgs(user, move.id, word, extra));
  };
  const giveUp = (move: Move) =>
    owner(move.guesser_user_id).as.mutation(api.drawAndGuess.give_up_round, { ...op(), p_round_id: move.id });
  const pickWord = async () => {
    const { draw } = await read();
    await pick(owner(draw.turn_user_id), draw.id, "easy");
  };

  /** Both partners' answers, and the stored totals, against the rounds. */
  async function check(limit: number, before: number | null) {
    const { topics, draw, rounds, moves } = await read();
    const guessed = rounds.filter((round) => !round.retired_at && round.guessed_at !== undefined)
      .sort((a, b) => b.round_number - a.round_number);
    const page = guessed.filter((round) => round.round_number < (before ?? Infinity));
    for (const [me, partner] of [people, [...people].reverse()]) {
      const history = await me.as.query(api.consensio.get_consensio_history, { p_limit: limit, p_before_round_number: before });
      expect(history.rounds.map((round) => round.id)).toEqual(page.slice(0, limit).map((round) => round.id));
      expect(history.next_before_round_number).toBe(page.length > limit ? page[limit - 1].round_number : null);
      expect(history.records).toEqual({
        shared_points: topics.shared_points,
        mine: recountGuesses(rounds, me.userId), partner: recountGuesses(rounds, partner.userId),
      });
      const records = await me.as.query(api.drawAndGuess.get_draw_and_guess_records, {});
      expect(records.partners).toEqual([recountSolves(moves, me.userId), recountSolves(moves, partner.userId)]);
    }
    // What is stored, on its own, is a recount up to the round it names.
    const spots = topics.round_totals;
    const solves = draw.round_totals;
    for (const { userId } of people) {
      const guesses = recountGuesses(rounds.filter((round) => round.round_number <= (spots?.counted_through ?? -1)), userId);
      const stored = spots?.by_user[userId] ?? { guesses: 0, spot_ons: 0, distance: 0 };
      expect(stored).toMatchObject({ guesses: guesses.guesses, spot_ons: guesses.spot_ons });
      expect(stored.guesses ? Math.round(stored.distance / stored.guesses) : null).toBe(guesses.average_distance);
      const counted = recountSolves(moves.filter((move) => move.round_number <= (solves?.counted_through ?? -1)), userId);
      const kept = solves?.by_user[userId];
      expect(kept?.solves ?? 0).toBe(counted.solves);
      expect(kept?.first_try_solves ?? 0).toBe(counted.first_try_solves);
      expect(kept?.drawings_solved ?? 0).toBe(counted.drawings_solved);
      expect(kept?.average_solves ? Math.round(kept.average_solves_ms / kept.average_solves) : null).toBe(counted.average_solve_ms);
    }
  }
  return { ...pair, people, begin, read, place, guessTopic, guessWord, giveUp, pickWord, check };
}

describe("round totals", () => {
  test.each([1, 2, 3])("match a full recount after every step of random play (seed %i)", async (seed) => {
    const s = await start();
    const { t, alice, bob, coupleId } = s;
    const random = generator(seed);
    let generation = 1;
    let old: Pick<Doc<"consensio_games">, "round_totals"> & { drawn: Doc<"games">["round_totals"] } | null = null;

    for (let step = 0; step < 90; step += 1) {
      vi.setSystemTime(Date.now() + 1000 * (1 + random.int(100)));
      const { topics, draw, rounds, moves } = await s.read();
      const waiting = rounds.find((round) => !round.retired_at && round.guessed_at === undefined);
      const open = moves.find((move) => move.state === "drawing");
      const action = random.next();
      if (action < 0.35) {
        if (!waiting) await s.place();
        else {
          await s.guessTopic(waiting, random.int(101));
          expect((await s.read()).topics.round_totals?.counted_through).toBe(waiting.round_number);
        }
      } else if (action < 0.8) {
        if (!open) await s.pickWord();
        else if (random.chance(0.2)) await s.guessWord(open, "nope");
        else if (random.chance(0.15)) await s.giveUp(open);
        else {
          const time = random.chance(0.2) ? null : random.int(8) * 100_000;
          await s.guessWord(open, "cat", { p_solve_ms: time, p_hints_used: random.chance(0.3) ? 1 + random.int(3) : null });
          expect((await s.read()).draw.round_totals?.counted_through).toBe(open.round_number);
        }
      } else if (action < 0.85) {
        // New keys retire the Consensio round and end the drawing round.
        generation += 1;
        await t.run(async (ctx) => {
          const accounts = await ctx.db.query("encryption_accounts").collect();
          const account = (userId: string) => accounts.find((row) => row.user_id === userId)!;
          await resumeAfterKeyChange(ctx, { couple_id: coupleId, generation }, [account(alice.userId), account(bob.userId)]);
        });
      } else if (action < 0.9) {
        // A game from before totals.
        await t.run(async (ctx) => {
          await ctx.db.patch(topics._id, { round_totals: undefined });
          await ctx.db.patch(draw._id, { round_totals: undefined });
        });
      } else if (action < 0.95) {
        // Totals behind the rounds, as after play on an older deploy.
        const kept = old;
        if (kept) await t.run(async (ctx) => {
          await ctx.db.patch(topics._id, { round_totals: kept.round_totals });
          await ctx.db.patch(draw._id, { round_totals: kept.drawn });
        });
        old = { round_totals: topics.round_totals, drawn: draw.round_totals };
      } else if (action < 0.98) {
        // The operator deletes a finished round of each, and clears the totals (docs/backend/operations.md).
        old = null;
        await t.run(async (ctx) => {
          const round = rounds.filter((row) => row.guessed_at !== undefined);
          const move = moves.filter((row) => row.state === "solved" || row.state === "missed");
          if (round.length) await ctx.db.delete(round[random.int(round.length)]._id);
          if (move.length) await ctx.db.delete(move[random.int(move.length)]._id);
          await ctx.db.patch(topics._id, { round_totals: undefined });
          await ctx.db.patch(draw._id, { round_totals: undefined });
        });
      } else {
        // Every row goes with the couple, and a new game starts from nothing.
        old = null;
        await t.run(async (ctx: WriterCtx) => {
          for (const rows of [...consensioBackend.coupleRows, ...drawAndGuessBackend.coupleRows]) {
            for (const row of await rows(ctx, coupleId).take(1000)) await ctx.db.delete(row._id);
          }
        });
        await s.begin();
      }
      await s.check(1 + random.int(6), random.chance(0.5) ? null : random.int(20));
    }
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  }, 60_000);

  test("a long history from before totals is counted a bounded part at a time, and reads stay right meanwhile", async () => {
    const s = await start();
    await s.place();
    await s.guessTopic((await s.read()).rounds[0], 57);
    await s.pickWord();
    await s.guessWord((await s.read()).moves[0], "cat", { p_solve_ms: 4000 });
    const backlog = ROUNDS_COUNTED_PER_WRITE + 60;
    const { topics, draw, rounds, moves } = await s.read();
    await s.t.run(async (ctx) => {
      const { _id: _r, _creationTime: _rt, ...round } = rounds[0];
      const { _id: _m, _creationTime: _mt, ...move } = moves[0];
      for (let number = 2; number <= backlog; number += 1) {
        await ctx.db.insert("consensio_rounds", { ...round, id: newUuid(), round_number: number, distance: number % 9 });
        await ctx.db.insert("game_moves", { ...move, id: newUuid(), round_number: number, solve_ms: number * 10 });
      }
      await ctx.db.patch(topics._id, { round_totals: undefined, round_count: backlog });
      await ctx.db.patch(draw._id, { round_totals: undefined, turn_number: backlog + 1 });
    });
    const through = async () => {
      const { topics, draw } = await s.read();
      return [topics.round_totals?.counted_through, draw.round_totals?.counted_through];
    };
    await s.check(50, null);
    for (const expected of [ROUNDS_COUNTED_PER_WRITE, backlog + 2]) {
      await s.place();
      await s.guessTopic((await s.read()).rounds.at(-1)!, 40);
      await s.pickWord();
      await s.guessWord((await s.read()).moves.at(-1)!, "cat", { p_solve_ms: 5000 });
      expect(await through()).toEqual([expected, expected]);
      await s.check(50, null);
    }
    await s.t.finishAllScheduledFunctions(vi.runAllTimers);
  }, 60_000);
});
