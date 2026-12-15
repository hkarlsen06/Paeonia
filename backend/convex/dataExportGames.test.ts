import { expect, test } from "vitest";
import { internal } from "./_generated/api";
import { encryptedPair } from "./encryption.testHelpers";
import { getByUuid } from "./lib/db";
import { newUuid } from "./lib/ids";
import { nowIso } from "./lib/time";
import { paddedTopic, paddedWord } from "./wordGames.testHelpers";

type Pair = Awaited<ReturnType<typeof encryptedPair>>;

async function rows({ t, coupleId }: Pair, user_id: string, table: string) {
  return (await t.query(internal.dataExport.export_rows, {
    table, user_id, device_assembly: true, cursor: null, scope_value: coupleId,
  })).rows;
}

test("Mind Meld exports one's own word without the match key, tags, or the other player's word", async () => {
  const pair = await encryptedPair();
  const { t, alice, bob, coupleId } = pair;
  const round = newUuid();
  const game = newUuid();
  const words = await Promise.all([alice, bob].map(async (player) => {
    const revision = newUuid();
    const sealed_word = await player.seal("mind_meld_word", round, revision, paddedWord("Fjell"), "g");
    await t.run((ctx) => ctx.db.insert("mind_meld_words", {
      round_id: round, game_id: game, couple_id: coupleId, user_id: player.userId, locked_at: nowIso(),
      word_revision: revision, sealed_word, word_tags: { edit: "edit", stem: "stem", exact: "key", delete: [], substitute: [] },
    }));
    return sealed_word;
  }));
  await t.run((ctx) => ctx.db.insert("mind_meld_words", {
    round_id: newUuid(), game_id: game, couple_id: coupleId, user_id: alice.userId, locked_at: nowIso(),
    word: "old secret", match_key: "oldsecret",
  }));
  const result = await rows(pair, alice.userId, "mind_meld_words");
  expect(result).toHaveLength(2);
  const transport = JSON.stringify(result);
  expect(transport).toContain(words[0]);
  expect(transport).toContain("unavailable_fields");
  for (const hidden of [words[1], "old secret", "oldsecret", "match_key", "word_tags"]) expect(transport).not.toContain(hidden);
});

test("Consensio hides the gated spot until the guess and always excludes scoring tables", async () => {
  const pair = await encryptedPair();
  const { t, alice, bob, coupleId } = pair;
  const id = newUuid();
  const revision = newUuid();
  const topic = paddedTopic({ subject: "private", left_end: "slow", right_end: "fast" });
  const sealed_topic = await alice.seal("consensio_topic", id, revision, topic);
  const sealed_spot = await alice.seal("consensio_spot", id, revision, "023", "g");
  await t.run((ctx) => ctx.db.insert("consensio_rounds", {
    id, game_id: newUuid(), couple_id: coupleId, round_number: 1, placer_user_id: alice.userId,
    guesser_user_id: bob.userId, placed_at: nowIso(), created_at: nowIso(), updated_at: nowIso(),
    sealed_topic, sealed_spot, content_revision: revision, spot_table: ["hidden comparison data"],
  }));
  const mine = () => rows(pair, alice.userId, "consensio_rounds");
  const theirs = () => rows(pair, bob.userId, "consensio_rounds");
  expect(await mine()).toMatchObject([{ sealed_topic, sealed_spot }]);
  expect((await mine())[0]!.spot_table).toBeUndefined();
  const [before] = await theirs();
  expect(before!.sealed_topic).toBe(sealed_topic);
  expect(before!.sealed_spot).toBeUndefined();
  expect(before!.spot_table).toBeUndefined();
  const guess_revision = newUuid();
  const sealed_guess = await bob.seal("consensio_guess", id, guess_revision, "024");
  await t.run(async (ctx) => {
    const round = await getByUuid(ctx, "consensio_rounds", id);
    await ctx.db.patch(round!._id, { guessed_at: nowIso(), sealed_guess, guess_revision, distance: 1, points: 5 });
  });
  for (const result of [await mine(), await theirs()]) {
    expect(result).toMatchObject([{ sealed_topic, sealed_spot, sealed_guess, distance: 1, points: 5 }]);
    expect(result[0]!.spot_table).toBeUndefined();
  }
  // A real guess only releases the corresponding spot. The transport must never carry a
  // second round's signed spot or a different version for the same round.
  for (const [object, version] of [[newUuid(), revision], [id, newUuid()]] as const) {
    const swapped = await alice.seal("consensio_spot", object, version, "074", "g");
    await t.run(async (ctx) => {
      const round = await getByUuid(ctx, "consensio_rounds", id);
      await ctx.db.patch(round!._id, { sealed_spot: swapped });
    });
    await expect(theirs()).rejects.toThrow();
  }
  // A timestamp without the correct requester's signed guess cannot authorize another player's spot.
  const otherRound = await bob.seal("consensio_guess", newUuid(), guess_revision, "024");
  await t.run(async (ctx) => {
    const round = await getByUuid(ctx, "consensio_rounds", id);
    await ctx.db.patch(round!._id, { sealed_spot, sealed_guess: otherRound });
  });
  await expect(theirs()).rejects.toThrow();
});

test("a scored Guess my spot round still keeps the photo date and location with the sender", async () => {
  const pair = await encryptedPair();
  const { t, alice, bob, coupleId } = pair;
  const id = newUuid();
  const guess_revision = newUuid();
  const spot_revision = newUuid();
  const sealed_guess = await bob.seal("guess_spot_guess", id, guess_revision, '{"latitude":2,"longitude":5}'.padEnd(64));
  const sealed_spot = await alice.seal("guess_spot", id, spot_revision, '{"place_name":"private"}'.padEnd(1024), "g");
  const photo_media_asset_id = newUuid();
  await t.run((ctx) => ctx.db.insert("guess_my_spot_rounds", {
    id, game_id: newUuid(), couple_id: coupleId, round_number: 1,
    sender_user_id: alice.userId, guesser_user_id: bob.userId, created_at: nowIso(), updated_at: nowIso(),
    photo_media_asset_id, sent_at: nowIso(), guessed_at: nowIso(), distance_m: 943, points: 12,
    sealed_guess, sealed_spot, guess_revision, spot_revision,
  }));
  const result = (user: string) => rows(pair, user, "guess_my_spot_rounds");
  expect(await result(alice.userId)).toMatchObject([{ photo_media_asset_id, sealed_guess, sealed_spot }]);
  const [partner] = await result(bob.userId);
  expect(partner).toMatchObject({ sealed_guess, guess_revision, points: 12 });
  for (const field of ["sealed_spot", "spot_revision", "photo_media_asset_id"]) expect(partner![field]).toBeUndefined();
  await t.run(async (ctx) => {
    const round = await getByUuid(ctx, "guess_my_spot_rounds", id);
    await ctx.db.patch(round!._id, { deleted_at: nowIso() });
  });
  const deleted = JSON.stringify(await result(alice.userId));
  expect(deleted).not.toContain(sealed_guess);
  expect(deleted).not.toContain(sealed_spot);
});

test("Piccante exports only the requester's hide and sniff, even from a finished result", async () => {
  const pair = await encryptedPair();
  const { t, alice, bob, coupleId } = pair;
  const game_id = newUuid();
  const object = game_id + ":1";
  const chilis = await Promise.all([alice, bob].map(async (user) => {
    const revision = newUuid();
    return {
      user_id: user.userId,
      sealed: {
        revision, commitments: ["secret commitment"], openings: ["secret opening"],
        chili: await user.seal("piccante_chili", object, revision, String.fromCharCode(1) + "s".repeat(16), "g"),
        note: await user.seal("piccante_note", object, revision, "private".padEnd(240), "g"),
      },
    };
  }));
  const state = {
    game_number: 1, starter_user_id: alice.userId, partner_user_id: bob.userId,
    phase: "biting" as const, size: 3, sealed: true, chilis, bites: [], started_at: nowIso(),
    pending_bite: { tile: 4, user_id: bob.userId, bitten_at: nowIso() },
    sniffs: [{ user_id: bob.userId, tile: 1 }, { user_id: alice.userId, tile: 8 }],
  };
  await t.run(async (ctx) => {
    await ctx.db.insert("piccante_games", {
      id: game_id, couple_id: coupleId, state, version: 4, wins_by_user: {}, games_finished: 0,
      turn_started_at: nowIso(), created_at: nowIso(), updated_at: nowIso(),
    });
    await ctx.db.insert("piccante_results", {
      id: newUuid(), game_id, couple_id: coupleId, game_number: 1, seen_by_user_ids: [],
      state: { ...state, phase: "finished" }, finished_at: nowIso(),
    });
  });
  for (const table of ["piccante_games", "piccante_results"]) {
    const [row] = await rows(pair, alice.userId, table);
    const { revision, chili, note } = chilis[0]!.sealed;
    expect(row!.state).toMatchObject({
      chilis: [{ user_id: alice.userId, sealed: { revision, chili, note } }],
      sniffs: [{ user_id: alice.userId, tile: 8 }],
    });
    const bytes = JSON.stringify(row);
    for (const hidden of [chilis[1]!.sealed.chili, chilis[1]!.sealed.note, "openings", "commitments", "pending_bite"]) {
      expect(bytes).not.toContain(hidden);
    }
  }
});
