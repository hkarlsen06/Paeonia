import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api } from "./_generated/api";
import { encryptedPair } from "./encryption.testHelpers";
import { retireLegacyConsensioRound, spotTableDistance } from "./lib/consensio";
import { newUuid } from "./lib/ids";
import { nowIso } from "./lib/time";
import { failure, op } from "./media.testing";
import type { TestConvex } from "./test.setup";
import { coupleMac, digits, guessKey, paddedTopic, spotTable, type CoupleMac } from "./wordGames.testHelpers";

let scheduled: TestConvex | null = null;
beforeEach(() => {
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-12-14T12:00:00.000Z"));
});
afterEach(async () => {
  if (scheduled) await scheduled.finishAllScheduledFunctions(vi.runAllTimers);
  scheduled = null;
  vi.useRealTimers();
});

async function start() {
  const pair = await encryptedPair();
  scheduled = pair.t;
  await pair.alice.as.mutation(api.games.set_game_settings, { p_play_style: "together", p_language: "en" });
  await pair.alice.as.mutation(api.consensio.ensure_consensio_game, {});
  return { ...pair, mac: coupleMac() };
}
type Setup = Awaited<ReturnType<typeof start>>;
type Member = Setup["alice"];

const view = (user: Member) => user.as.query(api.consensio.get_consensio, {});
const rounds = (t: TestConvex) => t.run((ctx) => ctx.db.query("consensio_rounds").collect());

async function placeRequest(user: Member, mac: CoupleMac, spot: number, args = op(), roundId = newUuid()) {
  const data = await view(user);
  const choice = data.game!.choices[0];
  const revision = args.p_client_operation_id;
  return {
    ...args,
    p_round_id: roundId,
    p_sealed_topic: await user.seal("consensio_topic", roundId, revision, paddedTopic(choice), "s"),
    p_sealed_spot: await user.seal("consensio_spot", roundId, revision, digits(spot), "g"),
    p_spot_table: await spotTable(mac, roundId, spot),
    p_round_number: data.game!.round_count + 1,
  };
}
type PlaceRequest = Awaited<ReturnType<typeof placeRequest>>;
const place = (user: Member, request: PlaceRequest) => user.as.mutation(api.consensio.place_consensio_spot, request);

async function guessRequest(user: Member, mac: CoupleMac, roundId: string, guess: number, args = op()) {
  return {
    ...args,
    p_round_id: roundId,
    p_sealed_guess: await user.seal("consensio_guess", roundId, args.p_client_operation_id, digits(guess), "s"),
    p_guess_key: await guessKey(mac, roundId, guess),
  };
}
type GuessRequest = Awaited<ReturnType<typeof guessRequest>>;
const guess = (user: Member, request: GuessRequest) => user.as.mutation(api.consensio.guess_consensio_spot, request);

describe("spot table", () => {
  test("unlocks the distance of exactly the guess made, including both ends and a guess on the spot", async () => {
    const mac = coupleMac();
    const roundId = newUuid();
    for (const spot of [0, 42, 100]) {
      const table = await spotTable(mac, roundId, spot);
      for (const value of [0, 1, 41, 42, 43, 99, 100]) {
        expect(spotTableDistance(table, await guessKey(mac, roundId, value))).toBe(Math.abs(value - spot));
      }
      expect(spotTableDistance(table, await guessKey(coupleMac(), roundId, spot))).toBeNull();
      expect(spotTableDistance(table, await guessKey(mac, newUuid(), spot))).toBeNull();
    }
  });

  test("names no spot by its order or its masked distances", async () => {
    const mac = coupleMac();
    const roundId = newUuid();
    const low = await spotTable(mac, roundId, 0);
    const high = await spotTable(mac, roundId, 100);
    // Same tags in the same order, whatever the spot.
    expect(low.map((entry) => entry.slice(0, 32))).toEqual(high.map((entry) => entry.slice(0, 32)));
    expect(new Set(low.map((entry) => entry.slice(32))).size).toBeGreaterThan(50);
  });
});

describe("sealed rounds", () => {
  test("an enrolled placer can't place plaintext, name a catalog topic, or send a malformed table", async () => {
    const { alice, bob, mac } = await start();
    const valid = await placeRequest(alice, mac, 42);
    const { p_round_id: roundId, p_client_operation_id: revision } = valid;
    const choice = (await view(alice)).game!.choices[0];
    const legacy = { ...op(), p_round_id: roundId, p_topic_id: choice.topic_id, p_topic_language: choice.language, p_spot: 42, p_round_number: 1 };
    for (const request of [
      legacy,
      { ...valid, p_spot: 42 },
      { ...valid, p_topic_id: choice.topic_id },
      { ...valid, p_subject: "camping" },
      { ...valid, p_spot_table: undefined },
      { ...valid, p_spot_table: valid.p_spot_table.slice(1) },
      { ...valid, p_spot_table: [...valid.p_spot_table].reverse() },
      { ...valid, p_sealed_spot: await alice.seal("consensio_spot", roundId, revision, "42", "g") },
      { ...valid, p_sealed_spot: await alice.seal("consensio_spot", roundId, revision, "042", "s") },
      { ...valid, p_sealed_topic: await alice.seal("consensio_topic", roundId, revision, JSON.stringify(choice), "s") },
      { ...valid, p_sealed_topic: await alice.seal("consensio_topic", newUuid(), revision, paddedTopic(choice), "s") },
      { ...valid, p_sealed_topic: await bob.seal("consensio_topic", roundId, revision, paddedTopic(choice), "s") },
    ]) {
      expect((await failure(alice.as.mutation(api.consensio.place_consensio_spot, request))).code).toBe("42501");
    }
    expect((await view(alice)).current_round).toBeNull();
  });

  test("the guesser gets the topic but not the spot or its table, and all three dealt topics are used", async () => {
    const { t, alice, bob, mac } = await start();
    const dealt = (await view(alice)).game!.choices.map((choice) => choice.topic_id).sort();
    const request = await placeRequest(alice, mac, 42);
    const placed = await place(alice, request);
    expect(placed).toMatchObject({ sealed_topic: request.p_sealed_topic, sealed_spot: request.p_sealed_spot, content_revision: request.p_client_operation_id });
    expect(placed).toMatchObject({ subject: null, topic_id: null, spot: null });
    expect(await place(alice, request)).toEqual(placed);

    const guesserView = await view(bob);
    expect(guesserView.current_round).toMatchObject({ sealed_topic: request.p_sealed_topic, sealed_spot: null, spot: null });
    const text = JSON.stringify(guesserView);
    expect(text).not.toContain(request.p_sealed_spot);
    for (const entry of request.p_spot_table) expect(text).not.toContain(entry.slice(0, 32));
    expect(JSON.stringify(await view(alice))).not.toContain(request.p_spot_table[0].slice(0, 32));
    expect(JSON.stringify(await bob.as.query(api.consensio.get_consensio_history, { p_limit: 5 }))).not.toContain(request.p_sealed_spot);

    const used = await t.run((ctx) => ctx.db.query("consensio_used_topics").collect());
    expect(used.map((row) => row.topic_id).sort()).toEqual(dealt);
  });

  test("a sealed guess scores from the table alone, drops it and releases the spot", async () => {
    const { t, alice, bob, mac } = await start();
    const placed = await placeRequest(alice, mac, 42);
    await place(alice, placed);
    const request = await guessRequest(bob, mac, placed.p_round_id, 50);
    const guessed = await guess(bob, request);
    expect(guessed).toMatchObject({
      distance: 8, points: 3, guess: null, sealed_guess: request.p_sealed_guess,
      guess_revision: request.p_client_operation_id, sealed_spot: placed.p_sealed_spot,
    });
    expect(await guess(bob, request)).toEqual(guessed);
    expect((await rounds(t))[0].spot_table).toBeUndefined();
    expect((await view(bob)).game).toMatchObject({ shared_points: 3, turn_user_id: bob.userId });
    expect((await view(bob)).current_round).toMatchObject({ sealed_spot: placed.p_sealed_spot, distance: 8 });
    expect((await view(alice)).current_round).toMatchObject({ sealed_guess: request.p_sealed_guess });
    const history = await alice.as.query(api.consensio.get_consensio_history, { p_limit: 5 });
    expect(history.rounds).toHaveLength(1);
    expect(history.records.partner).toMatchObject({ guesses: 1, average_distance: 8 });
  });

  test("a guess on the spot scores 5 and counts as spot on", async () => {
    const { alice, bob, mac } = await start();
    const placed = await placeRequest(alice, mac, 0);
    await place(alice, placed);
    expect(await guess(bob, await guessRequest(bob, mac, placed.p_round_id, 0))).toMatchObject({ distance: 0, points: 5 });
    const records = (await bob.as.query(api.consensio.get_consensio_history, { p_limit: 5 })).records;
    expect(records.mine).toMatchObject({ spot_ons: 1 });
  });

  test("a guess with the wrong key, in plaintext, or by the placer is refused", async () => {
    const { alice, bob, mac } = await start();
    const placed = await placeRequest(alice, mac, 42);
    await place(alice, placed);
    const roundId = placed.p_round_id;
    const valid = await guessRequest(bob, mac, roundId, 50);
    for (const request of [
      { ...op(), p_round_id: roundId, p_guess: 50 },
      { ...valid, p_guess: 50 },
      { ...valid, p_guess_key: await guessKey(coupleMac(), roundId, 50) },
      { ...valid, p_guess_key: valid.p_guess_key.slice(2) },
      { ...valid, p_sealed_guess: await bob.seal("consensio_guess", roundId, valid.p_client_operation_id, "50", "s") },
    ]) {
      expect((await failure(bob.as.mutation(api.consensio.guess_consensio_spot, request))).code).toBe("42501");
    }
    expect((await failure(guess(alice, await guessRequest(alice, mac, roundId, 42)))).code).toBe("42501");
    expect((await view(bob)).current_round).toMatchObject({ guessed_at: null, sealed_spot: null });
  });

  test("a plaintext round waiting for a guess is taken back, so the placer places it sealed", async () => {
    const { t, alice, bob, mac, coupleId } = await start();
    const game = (await view(alice)).game!;
    await t.run(async (ctx) => {
      const now = nowIso();
      await ctx.db.insert("consensio_rounds", {
        id: newUuid(), game_id: game.id, couple_id: coupleId, round_number: 1, placer_user_id: alice.userId,
        guesser_user_id: bob.userId, subject: "Camping", left_end: "never", right_end: "always", spot: 42,
        placed_at: now, created_at: now, updated_at: now,
      });
      const row = await ctx.db.query("consensio_games").first();
      await ctx.db.patch(row!._id, { turn_user_id: bob.userId, round_count: 1 });
    });
    const legacyRound = (await view(bob)).current_round!;
    expect((await failure(guess(bob, await guessRequest(bob, mac, legacyRound.id, 40)))).code).toBe("42501");

    expect(await t.run((ctx) => retireLegacyConsensioRound(ctx, coupleId, "en"))).toBe(true);
    expect(await rounds(t)).toEqual([]);
    expect((await view(alice)).game).toMatchObject({ turn_user_id: alice.userId, round_count: 0 });
    await place(alice, await placeRequest(alice, mac, 10));
    expect(await t.run((ctx) => retireLegacyConsensioRound(ctx, coupleId, "en"))).toBe(false);
  });
});
