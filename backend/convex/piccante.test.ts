import { describe, expect, test } from "vitest";
import { api } from "./_generated/api";
import { newUuid } from "./lib/ids";
import { getByUuid } from "./lib/db";
import { piccanteBackend } from "./lib/piccante";
import { purgeCoupleContent } from "./lib/relationshipCleanup";
import type { GameChatSource } from "./lib/gameChatSubjects";
import { endCouple, failure, op } from "./media.testing";
import { createCouple, createSignedInUser, newTest, type TestUser } from "./test.setup";
const view = (u: TestUser) => u.as.query(api.piccante.get_piccante, {});
async function setup() {
  const t = newTest();
  const couple = await createCouple(t);
  const { first: a, second: b } = couple;
  await a.as.mutation(api.games.set_game_settings, { p_play_style: "against", p_language: "en" });
  const initial = await a.as.mutation(api.piccante.ensure_piccante_game, {});
  if (!initial.game) throw new Error("missing game");
  const gameId = initial.game.id;
  async function args(u = a) { return { ...op(), p_game_id: gameId, p_expected_version: (await view(u)).game!.version }; }
  return { t, couple, a, b, gameId, args };
}
async function ready() {
  const s = await setup();
  await s.a.as.mutation(api.piccante.choose_piccante_size, { ...await s.args(), p_size: 3 });
  await s.a.as.mutation(api.piccante.hide_piccante_chili, { ...await s.args(), p_tile: 0, p_note: "You owe me tea" });
  await s.b.as.mutation(api.piccante.hide_piccante_chili, { ...await s.args(s.b), p_tile: 8, p_note: "You owe me cake" });
  return s;
}
describe("Piccante authorization", () => {
  test("every public function refuses an unpaired user and an unentitled couple", async () => {
    const t = newTest();
    const loner = await createSignedInUser(t);
    const unpaid = await createCouple(t, { entitled: false });
    for (const u of [loner, unpaid.first]) {
      const args = { ...op(), p_game_id: newUuid(), p_expected_version: 1 };
      const calls = [
        u.as.query(api.piccante.get_piccante, {}),
        u.as.mutation(api.piccante.sample_piccante_clock, {}),
        u.as.query(api.piccante.get_piccante_result, { p_game_number: 1 }),
        u.as.mutation(api.piccante.ensure_piccante_game, {}),
        u.as.mutation(api.piccante.choose_piccante_size, { ...args, p_size: 3 }),
        u.as.mutation(api.piccante.hide_piccante_chili, { ...args, p_tile: 0 }),
        u.as.mutation(api.piccante.bite_piccante_chocolate, { ...args, p_tile: 0 }),
        u.as.mutation(api.piccante.sniff_piccante_chocolate, { ...args, p_tile: 0 }),
        u.as.mutation(api.piccante.start_piccante_rematch, args),
        u.as.mutation(api.piccante.mark_piccante_result_seen, { ...op(), p_game_id: args.p_game_id, p_game_number: 1 }),
      ];
      for (const result of await Promise.all(calls.map(failure))) expect(result.code).toBe("42501");
    }
  });
  test("another entitled couple cannot mutate the named game or read its result", async () => {
    const s = await setup();
    const other = (await createCouple(s.t)).first;
    const args = { ...await s.args(), ...op() };
    const calls = [
      other.as.mutation(api.piccante.choose_piccante_size, { ...args, p_size: 3 }),
      other.as.mutation(api.piccante.hide_piccante_chili, { ...args, p_tile: 0 }),
      other.as.mutation(api.piccante.bite_piccante_chocolate, { ...args, p_tile: 0 }),
      other.as.mutation(api.piccante.sniff_piccante_chocolate, { ...args, p_tile: 0 }),
      other.as.mutation(api.piccante.start_piccante_rematch, args),
      other.as.mutation(api.piccante.mark_piccante_result_seen, { ...op(), p_game_id: s.gameId, p_game_number: 1 }),
    ];
    for (const result of await Promise.all(calls.map(failure))) expect(result.code).toBe("42501");
    expect((await view(other)).game).toBeNull();
    expect(await other.as.query(api.piccante.get_piccante_result, { p_game_number: 1 })).toBeNull();
    await other.as.mutation(api.games.set_game_settings, { p_play_style: "together", p_language: "nb" });
    expect((await other.as.mutation(api.piccante.ensure_piccante_game, {})).game!.id).not.toBe(s.gameId);
  });
});
describe("Piccante integration", () => {
  test("both partners receive one future bite deadline and retries preserve it", async () => {
    const s = await ready();
    const args = { ...await s.args(s.b), p_tile: 1 };
    const before = Date.now();
    const first = await s.b.as.mutation(api.piccante.bite_piccante_chocolate, args);
    const a = (await view(s.a)).game!.bites;
    const b = (await view(s.b)).game!.bites;
    expect(a).toEqual(b);
    expect(Date.parse(a[0].play_at)).toBeGreaterThan(before);
    expect(await s.b.as.mutation(api.piccante.bite_piccante_chocolate, args)).toEqual(first);
    expect((await view(s.a)).game!.bites).toEqual(a);
  });
  test("choosing owes neither person a move, and a competing choice fails at the version check", async () => {
    const s = await setup();
    for (const u of [s.a, s.b]) {
      expect((await view(u)).game).toMatchObject({ phase: "choosing", turn_user_id: null });
      expect(await s.t.run(ctx => piccanteBackend.waitingFor!(ctx, s.couple.coupleId, u.userId))).toEqual([]);
    }
    const stale = await s.args();
    const nextWeek = new Date(Date.now() + 7 * 24 * 60 * 60 * 1000).toISOString();
    expect((await s.t.run(ctx => piccanteBackend.sendDueTurnReminders!(ctx, nextWeek, 100))).sent).toBe(0);
    const chosen = await s.b.as.mutation(api.piccante.choose_piccante_size, { ...await s.args(s.b), p_size: 5 });
    expect(chosen.game).toMatchObject({ starter_user_id: s.b.userId, turn_user_id: s.b.userId, phase: "hiding", size: 5 });
    expect((await failure(s.a.as.mutation(api.piccante.choose_piccante_size, { ...stale, p_size: 3 }))).code).toBe("40001");
    expect((await view(s.a)).game).toMatchObject({ starter_user_id: s.b.userId, size: 5 });
    expect((await failure(s.a.as.mutation(api.piccante.hide_piccante_chili, { ...await s.args(), p_tile: 1 }))).code).toBe("42501");
    await s.b.as.mutation(api.piccante.hide_piccante_chili, { ...await s.args(s.b), p_tile: 1 });
    expect((await view(s.a)).game!.turn_user_id).toBe(s.a.userId);
  });
  test("game chat keeps an unseen ending private until its viewer marks it seen", async () => {
    const s = await ready();
    await s.b.as.mutation(api.piccante.bite_piccante_chocolate, { ...await s.args(s.b), p_tile: 1 });
    await s.a.as.mutation(api.piccante.bite_piccante_chocolate, { ...await s.args(), p_tile: 8 });
    const source = { kind: "piccante", couple_id: s.couple.coupleId, game_number: 1 } satisfies GameChatSource;
    const result = await s.b.as.query(api.gameConversations.get_game_conversation, {
      p_couple_id: s.couple.coupleId, p_source: source,
    });
    expect(result).toMatchObject({ kind: "piccante", result: {
      phase: "biting", chilis: [], my_chili: null, my_note: null, winner_user_id: null,
      bites: [{ tile: 1, user_id: s.b.userId }],
    } });
    await s.b.as.mutation(api.piccante.mark_piccante_result_seen, { ...op(), p_game_id: s.gameId, p_game_number: 1 });
    expect(await s.b.as.query(api.piccante.get_piccante_result, { p_game_number: 1 }))
      .toMatchObject({ phase: "finished", loser_user_id: s.a.userId });
  });
  test("hides secrets, sniffs privately, reveals own-chili burn and stores game chat result", async () => {
    const s = await ready();
    expect((await view(s.b)).game).toMatchObject({ my_chili: 8, my_note: "You owe me cake", chilis: [], phase: "biting", turn_user_id: s.b.userId });
    expect(JSON.stringify(await view(s.b))).not.toContain("You owe me tea");
    const beforeSniff = (await view(s.a)).game!;
    await s.b.as.mutation(api.piccante.sniff_piccante_chocolate, { ...await s.args(s.b), p_tile: 0 });
    const { version: _before, ...partnerBefore } = beforeSniff;
    const { version: _after, ...partnerAfter } = (await view(s.a)).game!;
    expect(partnerAfter).toEqual(partnerBefore);
    expect((await view(s.b)).game!.my_sniff).toEqual({ tile: 0, has_chili: true });
    await s.b.as.mutation(api.piccante.bite_piccante_chocolate, { ...await s.args(s.b), p_tile: 8 });
    const end = await view(s.a);
    expect(end.game).toMatchObject({ phase: "finished", winner_user_id: s.a.userId, my_wins: 1, games_finished: 1 });
    expect(end.game!.chilis).toHaveLength(2);
    expect(end.unseen_result!.game_number).toBe(1);
    expect(await s.a.as.query(api.piccante.get_piccante_result, { p_game_number: 1 })).toMatchObject({ phase: "biting", chilis: [], bites: [] });
    const timeline = await s.a.as.query(api.gameConversations.get_game_chat_timeline, { p_couple_id: s.couple.coupleId, p_game_kind: "piccante", p_limit: 20 });
    expect(JSON.stringify(timeline)).toContain("piccante");
  });
  test("stale versions fail, retries are idempotent, rematch preserves unseen ending", async () => {
    const s = await ready();
    const move = { ...await s.args(s.b), p_tile: 0 };
    const first = await s.b.as.mutation(api.piccante.bite_piccante_chocolate, move);
    expect(await s.b.as.mutation(api.piccante.bite_piccante_chocolate, move)).toEqual(first);
    expect((await view(s.a)).game!.games_finished).toBe(1);
    expect((await failure(s.a.as.mutation(api.piccante.start_piccante_rematch, { ...await s.args(), p_expected_version: 1 }))).code).toBe("40001");
    await s.a.as.mutation(api.piccante.start_piccante_rematch, await s.args());
    expect((await view(s.a)).game).toMatchObject({ game_number: 2, starter_user_id: s.b.userId, phase: "choosing", my_wins: 1 });
    expect((await view(s.a)).unseen_result).toBeNull();
    expect((await view(s.b)).unseen_result).toMatchObject({ game_number: 1, phase: "finished" });
    await s.a.as.mutation(api.piccante.mark_piccante_result_seen, { ...op(), p_game_id: s.gameId, p_game_number: 1 });
    expect((await view(s.a)).unseen_result).toBeNull();
    expect((await view(s.b)).unseen_result).not.toBeNull();
  });
  test("seen metadata changes the query without consuming a move version", async () => {
    const s = await ready();
    await s.b.as.mutation(api.piccante.bite_piccante_chocolate, { ...await s.args(s.b), p_tile: 0 });
    const before = await view(s.a);
    for (let attempt = 0; attempt < 2; attempt++) {
      const seen = await s.a.as.mutation(api.piccante.mark_piccante_result_seen, {
        ...op(), p_game_id: s.gameId, p_game_number: 1,
      });
      expect(seen.game!.version).toBe(before.game!.version);
      expect(seen.unseen_result).toBeNull();
      expect((await view(s.a)).unseen_result).toBeNull();
      expect((await view(s.b)).unseen_result).not.toBeNull();
    }
    await s.a.as.mutation(api.piccante.start_piccante_rematch, {
      ...op(), p_game_id: s.gameId, p_expected_version: before.game!.version,
    });
    expect((await view(s.a)).game!.game_number).toBe(2);
  });
  test("access is checked again before replaying a completed operation", async () => {
    const s = await ready();
    const args = { ...await s.args(s.b), p_tile: 0 };
    await s.b.as.mutation(api.piccante.bite_piccante_chocolate, args);
    await endCouple(s.t, s.couple.coupleId, s.a.userId);
    expect((await failure(s.b.as.mutation(api.piccante.bite_piccante_chocolate, args))).code).toBe("42501");
  });
  test("waiting keys change on moves but not sniffs, cleanup removes all game rows", async () => {
    const s = await ready();
    const waits = () => s.t.run(ctx => piccanteBackend.waitingFor!(ctx, s.couple.coupleId, s.b.userId));
    const before = await waits();
    await s.b.as.mutation(api.piccante.sniff_piccante_chocolate, { ...await s.args(s.b), p_tile: 1 });
    expect(await waits()).toEqual(before);
    await s.b.as.mutation(api.piccante.bite_piccante_chocolate, { ...await s.args(s.b), p_tile: 1 });
    expect(await waits()).toEqual([]);
    await s.a.as.mutation(api.piccante.bite_piccante_chocolate, { ...await s.args(), p_tile: 0 });
    expect((await waits())[0].key).toMatch(/^result:/);
    await s.t.run(async (ctx) => purgeCoupleContent(ctx, (await getByUuid(ctx, "couples", s.couple.coupleId))!));
    expect(await s.t.run(async ctx => [...await ctx.db.query("piccante_games").collect(), ...await ctx.db.query("piccante_results").collect()])).toEqual([]);
  });
});
