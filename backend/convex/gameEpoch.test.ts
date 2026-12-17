import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api } from "./_generated/api";
import { acceptance, activate, makePeriod, makeVault, paired, replacement, signedItem } from "./encryptionTrust.testing";
import { getGame } from "./lib/drawAndGuess";
import { getCoupleGame as getTopic, newestRounds as topics } from "./lib/consensio";
import { getCoupleGame as getSpot, newestRounds as places, pointsFor } from "./lib/guessMySpot";
import { getByUuid } from "./lib/db";
import { newUuid } from "./lib/ids";
import { newestGame } from "./lib/mindMeld";
import { getPiccanteGame, newPiccanteState } from "./lib/piccante";
import { nowIso } from "./lib/time";
import { op } from "./media.testing";
import { protectedUpload, type ProtectedPair } from "./mediaEncryption.testing";

beforeEach(() => {
  vi.useFakeTimers();
  vi.stubEnv("INVITE_CODE_PEPPER", "synthetic-game-recovery");
});
afterEach(() => {
  vi.useRealTimers();
  vi.unstubAllEnvs();
});

// Use the real signed setup, replacement and mutual verification. Game fixtures have opaque
// payloads because this transition must never inspect protected choices or guesses.
async function waiting() {
  const pair = await paired();
  const { t, alice, bob, coupleId } = pair;
  const now = nowIso();
  const creator = alice.userId;
  const peer = bob.userId;
  const base = { couple_id: coupleId, created_at: now, updated_at: now };
  const standard = { ...base, created_by_user_id: creator, version: 4 };
  const turn = { ...standard, turn_started_at: now, turn_user_id: peer, shared_points: 17 };
  const points_by_user = { [creator]: 5, [peer]: 12 };
  const word = newUuid();
  const spot = newUuid();
  const topic = newUuid();
  const meld = newUuid();
  const finished = newUuid();
  await t.run(async ctx => {
    const id = newUuid();
    await ctx.db.insert("games", { ...turn, id, points_by_user, turn_number: 4, kind: "draw_and_guess",
      state: "guessing", current_round_id: word, word_histories: {
        [creator]: { sealed: "mine", revision: newUuid() }, [peer]: { sealed: "theirs", revision: newUuid() },
      } });
    await ctx.db.insert("game_moves", { ...base, game_id: id, id: word, round_number: 4, drawer_user_id: creator,
      guesser_user_id: peer, state: "guessing", chat_result_available: false, difficulty: "easy", points: 1,
      attempt_count: 1, sealed_word: "sealed", word_tag: "tag", speed_bonus: 0, started_at: now });
    const topicGame = newUuid();
    await ctx.db.insert("consensio_games", { ...turn, id: topicGame, round_count: 2, choices: [] });
    const placed = { ...base, game_id: topicGame, placer_user_id: creator, guesser_user_id: peer,
      sealed_topic: "subject", sealed_spot: "spot", content_revision: newUuid(), placed_at: now };
    await ctx.db.insert("consensio_rounds", { ...placed, id: finished, round_number: 1, guessed_at: now,
      sealed_guess: "result", guess_revision: newUuid(), distance: 2, points: 5 });
    await ctx.db.insert("consensio_rounds", { ...placed, id: topic, round_number: 2, spot_table: ["tag"] });
    const spotGame = newUuid();
    await ctx.db.insert("guess_my_spot_games", { ...turn, id: spotGame, round_count: 1, points_by_user });
    await ctx.db.insert("guess_my_spot_rounds", { ...base, id: spot, game_id: spotGame, round_number: 1,
      sender_user_id: creator, guesser_user_id: peer, photo_media_asset_id: newUuid(),
      sealed_spot: "place", spot_revision: newUuid(), sent_at: now });
    const mind = newUuid();
    await ctx.db.insert("mind_meld_games", { ...standard, id: mind, game_number: 2, state: "playing", end_seen_by_user: {} });
    await ctx.db.insert("mind_meld_rounds", { ...base, game_id: mind, id: meld, round_number: 1,
      state: "open", waiting_since: now });
    await ctx.db.insert("mind_meld_words", { couple_id: coupleId, game_id: mind, user_id: peer, round_id: meld,
      sealed_word: "sealed", word_revision: newUuid(), locked_at: now,
      word_tags: { exact: "tag", edit: "tag", stem: "tag", substitute: [], delete: [] } });
    const state = newPiccanteState(creator, peer, 7, now);
    state.phase = "hiding";
    state.size = 9;
    state.chilis.push({ user_id: creator, sealed: {
      revision: newUuid(), chili: "tile", note: "note", commitments: ["commit"], openings: ["opening"],
    } });
    await ctx.db.insert("piccante_games", { ...base, id: newUuid(), version: 5,
      games_finished: 6, turn_started_at: now, wins_by_user: { [peer]: 6 }, state });
  });
  const read = () => t.run(async ctx => {
    const topicGame = (await getTopic(ctx, coupleId))!;
    const spotGame = (await getSpot(ctx, coupleId))!;
    return {
      draw: (await getGame(ctx, coupleId, "draw_and_guess"))!,
      move: (await getByUuid(ctx, "game_moves", word))!,
      topics: await topics(ctx, topicGame.id, 2), topicGame,
      rawTopic: await getByUuid(ctx, "consensio_rounds", topic),
      places: await places(ctx, spotGame.id, 2), spotGame,
      mind: (await newestGame(ctx, coupleId))!,
      thought: await ctx.db.query("mind_meld_words").withIndex("by_round_id_user_id", q => q.eq("round_id", meld)).first(),
      box: (await getPiccanteGame(ctx, coupleId))!,
    };
  });
  return { ...pair, finished, read };
}

describe("game continuation after replacing an archive", () => {
  test.each(["rotate", "abandon"] as const)("after %s, retire incompatible unfinished rounds only on mutual approval", async kind => {
    const { alice, bob, read, period, coupleId, finished } = await waiting();
    const previous = await read();
    const next = await makeVault(alice, alice.account);
    await alice.as.mutation(api.encryption.replace_vault, await replacement(alice, next, kind));
    const change = await makePeriod(bob, next, coupleId, period);
    await bob.as.mutation(api.encryption.propose_epoch, { epoch: change.epoch });
    expect(await read()).toEqual(previous);
    const stamp = await acceptance(change, next.phone);
    await next.as.mutation(api.encryption.accept_epoch, stamp);
    const state = await read();
    expect(state.draw).toMatchObject({ state: "choosing_word", turn_number: 5, shared_points: 17 });
    expect(state.move.word_tag).toBeUndefined();
    expect(state.move.state).toBe("missed");
    expect(state.draw.word_histories?.[bob.userId]).toEqual(previous.draw.word_histories?.[bob.userId]);
    expect(state.topics.map(item => item.id)).toEqual([finished]);
    expect(state.rawTopic?.spot_table).toBeUndefined();
    expect(state.topicGame).toMatchObject({ turn_user_id: alice.userId, shared_points: 17, round_count: 2 });
    expect(state.topicGame.choices).toHaveLength(3);
    expect(state.mind.state).toBe("ended");
    expect(state.thought?.word_tags).toBeUndefined();
    if (kind === "rotate") {
      expect(state.draw.word_histories).toEqual(previous.draw.word_histories);
      expect(state.places).toEqual(previous.places);
      expect(state.box).toEqual(previous.box);
    } else {
      expect(state.draw.word_histories?.[alice.userId]).toBeUndefined();
      expect(state.places).toHaveLength(0);
      expect(state.spotGame).toMatchObject({ turn_user_id: alice.userId, shared_points: 17 });
      expect(state.box.state).toMatchObject({ game_number: 8, phase: "choosing", chilis: [] });
      expect(state.box.games_finished).toBe(6);
      expect(state.box.wins_by_user).toEqual(previous.box.wins_by_user);
    }
    await expect(next.as.mutation(api.encryption.accept_epoch, stamp)).rejects.toThrow();
    expect(await read()).toEqual(state);
  });

  test("an intervening rotation cannot conceal loss since the previous accepted keys", async () => {
    const { alice, bob, read, period, coupleId } = await waiting();
    const lost = await makeVault(alice, alice.account);
    await alice.as.mutation(api.encryption.replace_vault, await replacement(alice, lost, "abandon"));
    const incomplete = await makePeriod(lost, bob, coupleId, period);
    await lost.as.mutation(api.encryption.propose_epoch, { epoch: incomplete.epoch });
    const next = await makeVault(lost, lost.account);
    await lost.as.mutation(api.encryption.replace_vault, await replacement(lost, next, "rotate"));
    await activate(next, bob, await makePeriod(next, bob, coupleId, incomplete));
    const state = await read();
    expect(state.places).toHaveLength(0);
    expect(state.box.state.phase).toBe("choosing");
  });
});

type Players = Awaited<ReturnType<typeof paired>>;
type Player = Players["alice"];
type Period = Players["period"];
const spot = api.guessMySpot;
const real = { latitude: 60, longitude: 10 };
const pin = { latitude: 60.05, longitude: 9.91 };
/** The great-circle distance in whole metres, as the phone measures it before it reports the score. */
function haversineMeters(a: typeof real, b: typeof real) {
  const rad = Math.PI / 180;
  const dLat = (b.latitude - a.latitude) * rad;
  const dLng = (b.longitude - a.longitude) * rad;
  const h = Math.sin(dLat / 2) ** 2 + Math.cos(a.latitude * rad) * Math.cos(b.latitude * rad) * Math.sin(dLng / 2) ** 2;
  return Math.round(2 * 6371.0088 * 1000 * Math.asin(Math.min(1, Math.sqrt(h))));
}

async function reader(owner: Player, period: Period, route: string) {
  const prefix = ["read1", owner.userId, owner.account.archive_id, owner.phone.device.id,
    period.epoch.couple_id, period.epoch.id, "guessMySpot:" + route].join(".");
  return { p_reader: prefix + "." + await owner.phone.sign(prefix) };
}

// Adapt the trust fixture to the existing signed media upload helper. The ciphertexts,
// reservations, sends, guesses and device changes all go through their public mutations.
function player(owner: Player, period: Period): ProtectedPair["alice"] {
  return {
    ...owner, archiveId: owner.account.archive_id, deviceId: owner.phone.device.id,
    root: { publicKey: owner.account.signing_key, sign: owner.issuer.sign },
    device: { publicKey: owner.phone.device.signing_key, sign: owner.phone.sign },
    seal: (kind, id, revision, text, audience = "s") => signedItem(owner, period, kind, id, revision, text, audience),
  };
}

async function sendSpot(p: Players, sender: Player, guesser: Player, period: Period, number: number) {
  const { t, coupleId } = p;
  const round = newUuid();
  const pairId = await t.run(async ctx => (await getByUuid(ctx, "couples", coupleId))!.pair_id);
  const upload = await protectedUpload({
    t, coupleId, pairId, epoch: period.epoch.id, alice: player(sender, period), bob: player(guesser, period),
  }, { purpose: "guess_my_spot_photo", kind: "guess_my_spot_round", parentId: round, audience: "g" });
  await upload.finish();
  const send = op();
  const sealed = await signedItem(sender, period, "guess_spot", round, send.p_client_operation_id,
    JSON.stringify(real).padEnd(1024), "g");
  return sender.as.mutation(spot.send_guess_my_spot_photo, {
    ...send, ...await reader(sender, period, "send_guess_my_spot_photo"),
    p_sealed_spot: sealed, p_round_id: round, p_round_number: number, p_media_asset_id: upload.assetId,
  });
}

async function startOver(owner: Player) {
  const next = await makeVault(owner, owner.account);
  await owner.as.mutation(api.encryption.replace_vault, await replacement(owner, next, "abandon"));
  return next;
}

test.each(["sender", "guesser", "both"] as const)(
  "Guess my spot keeps an unscored reveal across archive loss (%s)", async lost => {
    const p = await paired();
    const { alice, bob, coupleId, period } = p;
    await alice.as.mutation(spot.ensure_guess_my_spot_game, {});
    const sent = await sendSpot(p, alice, bob, period, 1);
    const move = op();
    const guess = await signedItem(bob, period, "guess_spot_guess", sent.id, move.p_client_operation_id,
      JSON.stringify(pin).padEnd(64), "s");
    const reveal = await bob.as.mutation(spot.submit_guess_my_spot_guess, {
      ...move, p_round_id: sent.id, p_sealed_guess: guess,
    });
    expect(reveal).toMatchObject({
      guessed_at: expect.any(String), sealed_guess: guess, sealed_spot: sent.sealed_spot, distance_m: null, points: null,
    });
    const sender = lost === "guesser" ? alice : await startOver(alice);
    const guesser = lost === "sender" ? bob : await startOver(bob);
    const current = await makePeriod(sender, guesser, coupleId, period);
    await activate(sender, guesser, current);

    const readerArgs = await reader(guesser, current, "get_guess_my_spot");
    const active = () => guesser.as.query(spot.get_guess_my_spot, readerArgs);
    const historyArgs = await reader(sender, current, "get_guess_my_spot_history");
    const history = () => sender.as.query(spot.get_guess_my_spot_history, historyArgs);
    expect((await history()).rounds).toMatchObject([{
      id: sent.id, sealed_spot: sent.sealed_spot, sealed_guess: guess, distance_m: null, points: null,
    }]);
    expect((await active()).game).toMatchObject({ turn_user_id: bob.userId, shared_points: 0, round_count: 1 });
    const distance = haversineMeters(real, pin);
    const score = async (owner: Player, value: number) => owner.as.mutation(spot.score_guess_my_spot_round, {
      ...await reader(owner, current, "score_guess_my_spot_round"), p_round_id: sent.id, p_distance_m: value,
    });
    await expect(score(lost === "guesser" ? bob : alice, distance)).rejects.toThrow(/42501/);
    const points = lost === "both" ? 0 : pointsFor(distance);
    if (lost !== "both") {
      const remaining = lost === "sender" ? bob : alice;
      expect(await score(remaining, distance)).toMatchObject({ distance_m: distance, points });
      expect(await score(remaining, 0)).toMatchObject({ distance_m: distance, points });
    }
    // Sending the next photo never depends on recovering an old distance.
    await sendSpot(p, guesser, sender, current, 2);
    const state = await active();
    expect(state.game).toMatchObject({
      turn_user_id: alice.userId, round_count: 2, shared_points: points, my_points: points, partner_points: 0,
    });
    expect(state.previous_round).toMatchObject({ id: sent.id, distance_m: lost === "both" ? null : distance });
    expect((await history()).rounds.map(round => round.id)).toEqual([sent.id]);
  },
);
