import { describe, expect, test } from "vitest";
import { api } from "./_generated/api";
import { encryptedPair } from "./encryption.testHelpers";
import { newUuid } from "./lib/ids";
import { pointsFor } from "./lib/guessMySpot";
import { protectedUpload } from "./mediaEncryption.testing";
import { failure, op } from "./media.testing";
import schema from "./schema";

type Pair = Awaited<ReturnType<typeof encryptedPair>>;
type Member = Pair["alice"];
const PLACE = "CANARY-SPOT-PLACE";
const spotJson = JSON.stringify({ latitude: 59.911491, longitude: 10.757933, place_name: PLACE, place_city: "Oslo",
  place_country_code: "NO", taken_on: "2026-06-01" }).padEnd(1024, " ");
const guessJson = JSON.stringify({ latitude: 60.39299, longitude: 5.32415 }).padEnd(64, " ");

async function storage(p: Pair) {
  return p.t.run(async ctx => {
    const tables = Object.keys(schema.tables) as (keyof typeof schema.tables)[];
    const rows = await Promise.all(tables.map(table => ctx.db.query(table).collect()));
    return JSON.stringify([rows, await ctx.db.system.query("_scheduled_functions").collect()]);
  });
}

async function photo(p: Pair, roundId: string) {
  const upload = await protectedUpload(p, { purpose: "guess_my_spot_photo", kind: "guess_my_spot_round", parentId: roundId, audience: "g", description: "A lake at dusk" });
  await upload.finish();
  return upload.assetId;
}

async function sent(p: Pair, sender: Member = p.alice) {
  await sender.as.mutation(api.guessMySpot.ensure_guess_my_spot_game, {});
  const roundId = newUuid();
  const assetId = await photo(p, roundId);
  const operation = newUuid();
  const sealed = await sender.seal("guess_spot", roundId, operation, spotJson, "g");
  const args = { ...op(operation), p_round_id: roundId, p_round_number: 1, p_media_asset_id: assetId, p_sealed_spot: sealed };
  return { roundId, assetId, operation, sealed, args, send: () => sender.as.mutation(api.guessMySpot.send_guess_my_spot_photo, args) };
}

describe("encrypted Guess my spot", () => {
  test("a send carries only the sealed spot and refuses plaintext, misbound and forged envelopes", async () => {
    const p = await encryptedPair();
    const s = await sent(p);
    const plain = { p_latitude: 59.9, p_longitude: 10.7, p_place_name: PLACE };
    const { p_sealed_spot: _, ...withoutSpot } = s.args;
    // The plaintext arguments no longer exist, so the validator refuses them. Without the spot nothing is stored.
    await expect(p.alice.as.mutation(api.guessMySpot.send_guess_my_spot_photo, { ...withoutSpot, ...plain })).rejects.toThrow(/Unexpected field/);
    await expect(p.alice.as.mutation(api.guessMySpot.send_guess_my_spot_photo, { ...s.args, ...plain })).rejects.toThrow(/Unexpected field/);
    expect((await failure(p.alice.as.mutation(api.guessMySpot.send_guess_my_spot_photo, withoutSpot))).code).toBe("42501");
    expect((await failure(p.alice.as.mutation(api.guessMySpot.send_guess_my_spot_photo, { ...s.args, ...op() }))).code).toBe("42501");
    const short = await p.alice.seal("guess_spot", s.roundId, s.operation, "{}", "g");
    expect((await failure(p.alice.as.mutation(api.guessMySpot.send_guess_my_spot_photo, { ...s.args, p_sealed_spot: short }))).code).toBe("42501");
    const shared = await p.alice.seal("guess_spot", s.roundId, s.operation, spotJson, "s");
    expect((await failure(p.alice.as.mutation(api.guessMySpot.send_guess_my_spot_photo, { ...s.args, p_sealed_spot: shared }))).code).toBe("42501");
    const forged = await p.bob.seal("guess_spot", s.roundId, s.operation, spotJson, "g");
    expect((await failure(p.alice.as.mutation(api.guessMySpot.send_guess_my_spot_photo, { ...s.args, p_sealed_spot: forged }))).code).toBe("42501");

    const round = await s.send();
    expect(round).toMatchObject({ sealed_spot: s.sealed, spot_revision: s.operation, spot_latitude: null, place_name: null });
    expect(await s.send()).toEqual(round);
    const guesser = await p.bob.as.query(api.guessMySpot.get_guess_my_spot, {});
    expect(guesser.current_round).toMatchObject({ sealed_spot: null, spot_revision: null, spot_latitude: null, taken_on: null });
    expect(guesser.current_round!.photo_accessibility_text).toMatch(/^p1\.g\./);
    expect(JSON.stringify(guesser)).not.toContain(s.sealed);
    expect(await storage(p)).not.toContain(PLACE);
  });

  test("a sealed guess releases the spot, and either phone scores it once", async () => {
    const p = await encryptedPair();
    const s = await sent(p);
    await s.send();
    const operation = newUuid();
    const pin = await p.bob.seal("guess_spot_guess", s.roundId, operation, guessJson, "s");
    const guess = { ...op(operation), p_round_id: s.roundId, p_sealed_guess: pin };
    await expect(p.bob.as.mutation(api.guessMySpot.submit_guess_my_spot_guess, { ...op(), p_round_id: s.roundId, p_latitude: 60, p_longitude: 5 } as never))
      .rejects.toThrow(/Unexpected field/);
    expect((await failure(p.bob.as.mutation(api.guessMySpot.submit_guess_my_spot_guess, { ...op(), p_round_id: s.roundId }))).code).toBe("42501");
    expect((await failure(p.bob.as.mutation(api.guessMySpot.submit_guess_my_spot_guess, { ...guess, ...op() }))).code).toBe("42501");
    expect((await failure(p.alice.as.mutation(api.guessMySpot.submit_guess_my_spot_guess, {
      ...guess, p_sealed_guess: await p.alice.seal("guess_spot_guess", s.roundId, operation, guessJson, "s") }))).code).toBe("42501");
    expect((await failure(p.bob.as.mutation(api.guessMySpot.score_guess_my_spot_round, { p_round_id: s.roundId, p_distance_m: 10 }))).code).toBe("42501");

    const guessed = await p.bob.as.mutation(api.guessMySpot.submit_guess_my_spot_guess, guess);
    expect(guessed).toMatchObject({ sealed_spot: s.sealed, spot_revision: s.operation, sealed_guess: pin, guess_revision: operation,
      distance_m: null, points: null, guess_latitude: null });
    expect(await p.bob.as.mutation(api.guessMySpot.submit_guess_my_spot_guess, guess)).toEqual(guessed);
    const sender = await p.alice.as.query(api.guessMySpot.get_guess_my_spot, {});
    expect(sender.current_round).toMatchObject({ sealed_guess: pin, guess_revision: operation });
    expect(sender.game!.turn_user_id).toBe(p.bob.userId);

    for (const distance of [-1, 1.5, 30_000_000]) {
      expect((await failure(p.bob.as.mutation(api.guessMySpot.score_guess_my_spot_round, { p_round_id: s.roundId, p_distance_m: distance }))).code).toBe("23514");
    }
    const scored = await p.alice.as.mutation(api.guessMySpot.score_guess_my_spot_round, { p_round_id: s.roundId, p_distance_m: 305_000 });
    expect(scored).toMatchObject({ distance_m: 305_000, points: pointsFor(305_000) });
    expect(await p.bob.as.mutation(api.guessMySpot.score_guess_my_spot_round, { p_round_id: s.roundId, p_distance_m: 1 })).toMatchObject({ distance_m: 305_000 });
    const view = await p.bob.as.query(api.guessMySpot.get_guess_my_spot, {});
    expect(view.game).toMatchObject({ shared_points: pointsFor(305_000), my_points: pointsFor(305_000), partner_points: 0 });
    const history = await p.bob.as.query(api.guessMySpot.get_guess_my_spot_history, {});
    expect(history.rounds).toHaveLength(1);
    expect(history.records.mine).toMatchObject({ guesses: 1, closest_m: 305_000 });
  });

  test("an unscored round still lists in history and deleting it drops its sealed place and guess", async () => {
    const p = await encryptedPair();
    const s = await sent(p);
    await s.send();
    const operation = newUuid();
    await p.bob.as.mutation(api.guessMySpot.submit_guess_my_spot_guess, {
      ...op(operation), p_round_id: s.roundId, p_sealed_guess: await p.bob.seal("guess_spot_guess", s.roundId, operation, guessJson, "s") });
    const history = await p.alice.as.query(api.guessMySpot.get_guess_my_spot_history, {});
    expect(history.rounds).toHaveLength(1);
    expect(history.records.partner).toMatchObject({ guesses: 0 });
    for (const m of [p.alice, p.bob]) await m.as.mutation(api.guessMySpot.mark_guess_my_spot_reveal_seen, { p_round_id: s.roundId });
    await p.alice.as.mutation(api.guessMySpot.delete_guess_my_spot_round, { ...op(), p_round_id: s.roundId });
    const row = await p.t.run(ctx => ctx.db.query("guess_my_spot_rounds").first());
    expect(row!.deleted_at).toEqual(expect.any(String));
    expect(Object.keys(row!)).not.toEqual(expect.arrayContaining(["sealed_spot"]));
    expect(Object.keys(row!)).not.toEqual(expect.arrayContaining(["sealed_guess"]));
  });
});
