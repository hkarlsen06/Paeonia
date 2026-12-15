import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api } from "./_generated/api";
import { encryptedPair } from "./encryption.testHelpers";
import { newUuid } from "./lib/ids";
import { retireLegacyMindMeldWords, roundOutcome, sealedRoundOutcome, validWordTags } from "./lib/mindMeld";
import { nowIso } from "./lib/time";
import { failure, op } from "./media.testing";
import type { TestConvex } from "./test.setup";
import { coupleMac, paddedWord, wordTagsFor, type CoupleMac } from "./wordGames.testHelpers";

/** What a reused client operation id with another request fails with. */
const CONFLICT = "23505";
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

/**
 * The same pairs are in ios/PaeoniaAppTests/Encryption/WordGameProtectionTests.swift. Each covers
 * one rule of `roundOutcome`: key spelling, stems, a changed, added or removed character, and the
 * 5 character floor of the edit rule.
 */
export const OUTCOME_VECTORS: [string, string, "match" | "near" | "miss"][] = [
  ["Ice cream", "ice-cream", "match"],
  ["Blåbær", "blaabaer", "match"],
  ["Café", "cafe", "match"],
  ["dogs", "dog", "near"],
  ["kidnapper", "kidnapping", "near"],
  ["house", "horse", "near"],
  ["planet", "plant", "near"],
  ["plant", "planet", "near"],
  ["fjord", "fjords", "near"],
  ["cat", "car", "miss"],
  ["bake", "cake", "miss"],
  ["abcde", "bacde", "miss"],
  ["silent", "listen", "miss"],
  ["volcano", "pizza", "miss"],
  ["number", "numbing", "near"],
  ["mamma", "mama", "near"],
];

async function start() {
  const pair = await encryptedPair();
  scheduled = pair.t;
  const mac = coupleMac();
  await pair.alice.as.mutation(api.mindMeld.start_mind_meld_game, {});
  return { ...pair, mac };
}
type Setup = Awaited<ReturnType<typeof start>>;
type Member = Setup["alice"];

const view = (user: Member) => user.as.query(api.mindMeld.get_mind_meld, {});

async function openRoundId(user: Member) {
  const round = (await view(user)).current!.rounds.at(-1)!;
  expect(round.state).toBe("open");
  return round.id;
}

async function lockRequest(user: Member, mac: CoupleMac, roundId: string, word: string, args = op()) {
  return {
    ...args,
    p_round_id: roundId,
    p_word: await user.seal("mind_meld_word", roundId, args.p_client_operation_id, paddedWord(word), "g"),
    p_word_tags: await wordTagsFor(mac, roundId, user.userId, word),
  };
}

const lock = (user: Member, args: Awaited<ReturnType<typeof lockRequest>>) => user.as.mutation(api.mindMeld.lock_mind_meld_word, args);
const words = (t: TestConvex) => t.run((ctx) => ctx.db.query("mind_meld_words").collect());

describe("keyed tags", () => {
  test("decide every outcome as roundOutcome does, in both orders", async () => {
    const mac = coupleMac();
    const round = newUuid();
    const [a, b] = [newUuid(), newUuid()];
    for (const [first, second, expected] of OUTCOME_VECTORS) {
      expect(roundOutcome(first, second)).toBe(expected);
      const tagsA = await wordTagsFor(mac, round, a, first);
      const tagsB = await wordTagsFor(mac, round, b, second);
      expect(validWordTags(tagsA) && validWordTags(tagsB)).toBe(true);
      expect([first, second, sealedRoundOutcome(tagsA, tagsB)]).toEqual([first, second, expected]);
      expect(sealedRoundOutcome(tagsB, tagsA)).toBe(expected);
    }
  });

  test("differ across rounds and couples, so the server can't link a word between rounds", async () => {
    const mac = coupleMac();
    const user = newUuid();
    const one = await wordTagsFor(mac, newUuid(), user, "volcano");
    const other = await wordTagsFor(mac, newUuid(), user, "volcano");
    const stranger = await wordTagsFor(coupleMac(), newUuid(), user, "volcano");
    const all = (tags: typeof one) => [tags.exact, tags.stem, tags.edit, ...tags.substitute, ...tags.delete];
    expect(all(one).filter((tag) => all(other).includes(tag) || all(stranger).includes(tag))).toEqual([]);
    // Two short words carry only pads, which differ by person, so they never look one edit apart.
    expect(sealedRoundOutcome(await wordTagsFor(mac, user, newUuid(), "cat"), await wordTagsFor(mac, user, newUuid(), "cot"))).toBe("miss");
  });

  test("reject unsorted, repeated, short or malformed lists", async () => {
    const tags = await wordTagsFor(coupleMac(), newUuid(), newUuid(), "volcano");
    expect(validWordTags(tags)).toBe(true);
    for (const broken of [
      { ...tags, substitute: [...tags.substitute].reverse() },
      { ...tags, delete: [tags.delete[0], ...tags.delete.slice(0, -1)] },
      { ...tags, delete: tags.delete.slice(1) },
      { ...tags, exact: tags.exact.toUpperCase() },
      { ...tags, stem: tags.stem + "00" },
    ]) {
      expect(validWordTags(broken)).toBe(false);
    }
  });
});

describe("sealed lock-in", () => {
  test("an enrolled pair can't lock in plaintext, untagged, wrongly bound or unpadded words", async () => {
    const { alice, bob, mac } = await start();
    const roundId = await openRoundId(alice);
    const valid = await lockRequest(alice, mac, roundId, "volcano");
    const revision = valid.p_client_operation_id;
    const tags = valid.p_word_tags;
    for (const request of [
      { ...op(), p_round_id: roundId, p_word: "volcano" },
      { ...valid, p_word: "volcano" },
      { ...valid, p_word_tags: undefined },
      { ...valid, p_word_tags: { ...tags, substitute: tags.substitute.slice(1) } },
      { ...valid, p_word: await alice.seal("mind_meld_word", roundId, revision, paddedWord("volcano"), "s") },
      { ...valid, p_word: await alice.seal("mind_meld_word", newUuid(), revision, paddedWord("volcano"), "g") },
      { ...valid, p_word: await alice.seal("mind_meld_word", roundId, newUuid(), paddedWord("volcano"), "g") },
      { ...valid, p_word: await alice.seal("mind_meld_word", roundId, revision, "volcano", "g") },
      { ...valid, p_word: await alice.seal("thread_body", roundId, revision, paddedWord("volcano"), "g") },
      { ...valid, p_word: await bob.seal("mind_meld_word", roundId, revision, paddedWord("volcano"), "g") },
    ]) {
      expect((await failure(alice.as.mutation(api.mindMeld.lock_mind_meld_word, request))).code).toBe("42501");
    }
    expect((await view(alice)).current!.rounds[0].my_word).toBeNull();
  });

  test("the partner sees neither the word nor any tag before the reveal, also on a retry", async () => {
    const { t, alice, bob, mac } = await start();
    const roundId = await openRoundId(alice);
    const request = await lockRequest(alice, mac, roundId, "volcano");
    const receipt = await lock(alice, request);
    expect(receipt).toMatchObject({ round_state: "open", outcome: null });
    expect(await lock(alice, request)).toEqual(receipt);

    const secrets = [request.p_word, request.p_word_tags.exact, request.p_word_tags.stem, request.p_word_tags.edit, ...request.p_word_tags.delete];
    const partnerView = JSON.stringify(await view(bob));
    for (const secret of secrets) expect(partnerView).not.toContain(secret);
    for (const secret of secrets.slice(1)) expect(JSON.stringify(await view(alice))).not.toContain(secret);
    const round = (await view(bob)).current!.rounds[0];
    expect(round).toMatchObject({ partner_locked: true, partner_word: null });
    expect(round).not.toHaveProperty("partner_word_revision");
    const mine = (await view(alice)).current!.rounds[0];
    expect(mine).toMatchObject({ my_word: request.p_word, my_word_revision: revision(request) });
    expect((await words(t))[0]).toMatchObject({ sealed_word: request.p_word, word_tags: request.p_word_tags });
    expect((await words(t))[0]).not.toHaveProperty("word");

    // Same operation, different word: refused, and nothing changes.
    const changed = await lockRequest(alice, mac, roundId, "pizza", request);
    expect((await failure(lock(alice, changed))).code).toBe(CONFLICT);
    expect((await words(t))).toHaveLength(1);
  });

  test("a match melds the game, drops the tags and reveals each sealed word with its revision", async () => {
    const { t, alice, bob, mac } = await start();
    const roundId = await openRoundId(alice);
    const first = await lockRequest(alice, mac, roundId, "Blåbær");
    await lock(alice, first);
    const second = await lockRequest(bob, mac, roundId, "blaabaer");
    expect(await lock(bob, second)).toMatchObject({ round_state: "revealed", outcome: "match", game_state: "melded" });
    expect((await words(t)).map((word) => word.word_tags)).toEqual([undefined, undefined]);

    const seen = (await view(bob)).current!.rounds[0];
    expect(seen).toMatchObject({
      outcome: "match",
      my_word: second.p_word, my_word_revision: revision(second),
      partner_word: first.p_word, partner_word_revision: revision(first),
    });
    const history = await bob.as.query(api.mindMeld.get_mind_meld_history, { p_limit: 5 });
    expect(history.games[0].rounds[0]).toMatchObject({
      my_word: second.p_word, my_word_revision: revision(second), partner_word: first.p_word, partner_word_revision: revision(first),
    });
    // A retry after the reveal answers with the same receipt and still no words.
    const retried = await lock(alice, first);
    expect(JSON.stringify(retried)).not.toContain("p1.");
  });

  test("near and missed rounds open the next round, and a near miss can be counted", async () => {
    const { alice, bob, mac } = await start();
    const play = async (a: string, b: string) => {
      const roundId = await openRoundId(alice);
      await lock(alice, await lockRequest(alice, mac, roundId, a));
      return { roundId, receipt: await lock(bob, await lockRequest(bob, mac, roundId, b)) };
    };
    expect((await play("volcano", "pizza")).receipt).toMatchObject({ outcome: "miss", game_state: "playing" });
    const near = await play("house", "horse");
    expect(near.receipt).toMatchObject({ outcome: "near", game_state: "playing" });
    expect(await bob.as.mutation(api.mindMeld.count_mind_meld_round, { p_round_id: near.roundId })).toMatchObject({ game_state: "melded" });
  });

  test("a plaintext word locked in before enrolling is dropped, and its writer locks in again", async () => {
    const { t, alice, bob, mac } = await start();
    const roundId = await openRoundId(alice);
    const game = (await view(alice)).current!;
    await t.run(async (ctx) => {
      await ctx.db.insert("mind_meld_words", {
        round_id: roundId, game_id: game.id, couple_id: (await view(alice)).couple_id, user_id: bob.userId,
        word: "volcano", match_key: "volcano", locked_at: nowIso(),
      });
    });
    expect(await lock(alice, await lockRequest(alice, mac, roundId, "volcano"))).toMatchObject({ round_state: "open" });
    const stored = await words(t);
    expect(stored).toHaveLength(1);
    expect(stored[0].user_id).toBe(alice.userId);
    expect(await lock(bob, await lockRequest(bob, mac, roundId, "volcano"))).toMatchObject({ outcome: "match" });
  });

  test("retiring legacy words empties only the open round's plaintext", async () => {
    const { t, alice, bob } = await start();
    const roundId = await openRoundId(alice);
    const data = await view(alice);
    await t.run(async (ctx) => {
      await ctx.db.insert("mind_meld_words", {
        round_id: roundId, game_id: data.current!.id, couple_id: data.couple_id, user_id: bob.userId,
        word: "volcano", match_key: "volcano", locked_at: nowIso(),
      });
      const round = await ctx.db.query("mind_meld_rounds").first();
      await ctx.db.patch(round!._id, { waiting_since: nowIso() });
    });
    expect(await t.run((ctx) => retireLegacyMindMeldWords(ctx, data.couple_id))).toBe(1);
    expect(await words(t)).toEqual([]);
    expect((await t.run((ctx) => ctx.db.query("mind_meld_rounds").first()))!.waiting_since).toBeUndefined();
    expect(await t.run((ctx) => retireLegacyMindMeldWords(ctx, data.couple_id))).toBe(0);
  });
});

function revision(request: { p_client_operation_id: string }) {
  return request.p_client_operation_id;
}
