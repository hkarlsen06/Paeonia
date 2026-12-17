import { afterEach, beforeEach, expect, test, vi } from "vitest";
import { api } from "./_generated/api";
import { pick } from "./drawAndGuess.testHelpers";
import { enrollPair } from "./encryption.testHelpers";
import { newUuid } from "./lib/ids";
import { endCouple, failure, op, setMediaEnv, uploadAsset } from "./media.testing";
import { createCouple, createSignedInUser, newTest, type TestConvex } from "./test.setup";

type Pair = Awaited<ReturnType<typeof enrollPair>>;
type Member = Pair["alice"];

beforeEach(() => {
  setMediaEnv();
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-10-10T12:00:00.000Z"));
});
afterEach(() => vi.useRealTimers());

/** Uploads a sealed drawing. `sealedText` is the description envelope the server stored, the only form anyone sees. */
async function drawing(t: TestConvex, pair: Pair, author: Member, game: string, parent: string,
  purpose: "game_drawing_payload" | "exquisite_corpse_drawing" | "exquisite_corpse_strip", text?: string) {
  const uploaded = await uploadAsset(t, author, {
    kind: purpose === "game_drawing_payload" ? "game_move" : "exquisite_corpse_part",
    purpose, mediaType: "drawing_payload", extension: "pkdrawing", mime: "application/octet-stream",
    parentId: parent, coupleId: pair.coupleId, gameId: game, accessibilityText: text,
  });
  const sealedText = await t.run(async ctx =>
    (await ctx.db.query("media_assets").withIndex("by_uuid", q => q.eq("id", uploaded.assetId)).unique())?.accessibility_text);
  return { ...uploaded, sealedText };
}

/** An edit of a description, sealed for the couple the way the phone does. */
async function description(user: Member, object: string, text: string) {
  const operation = op();
  return { operation, text: await user.seal("media_description", object, operation.p_client_operation_id, text, "g") };
}

async function drawRound() {
  const pair = await encryptedPairWithDevices();
  const { t, alice: first } = pair;
  await first.as.mutation(api.games.set_game_settings, { p_play_style: "together", p_language: "en" });
  const { game_id } = await first.as.mutation(api.drawAndGuess.ensure_draw_and_guess_game, {});
  const { round_id: roundId } = await pick(first, game_id, "custom", "giraffe");
  const text = "A yellow outline with a long neck, four legs and brown spots.";
  const asset = await drawing(t, pair, first, game_id, roundId, "game_drawing_payload", text);
  return { t, couple: { first, second: pair.bob, coupleId: pair.coupleId }, gameId: game_id, roundId, asset, text };
}

async function encryptedPairWithDevices() {
  const t = newTest();
  return await enrollPair(t, await createCouple(t));
}

async function creature() {
  const pair = await encryptedPairWithDevices();
  const { t, alice: first } = pair;
  await first.as.mutation(api.games.set_game_settings, { p_play_style: "together", p_language: "en" });
  const { game_id } = await first.as.mutation(api.exquisiteCorpse.ensure_exquisite_corpse_game, {});
  return { t, pair, couple: { first, second: pair.bob, coupleId: pair.coupleId }, gameId: game_id, figureId: newUuid() };
}

async function part(s: Awaited<ReturnType<typeof creature>>, index: 0 | 1 | 2 | 3, text: string) {
  const author = index % 2 === 1 ? s.couple.second : s.couple.first;
  const id = newUuid();
  const full = await drawing(s.t, s.pair, author, s.gameId, id, "exquisite_corpse_drawing", text);
  const strip = index < 3 ? await drawing(s.t, s.pair, author, s.gameId, id, "exquisite_corpse_strip") : undefined;
  await author.as.mutation(api.exquisiteCorpse.submit_exquisite_corpse_part, {
    ...op(), p_game_id: s.gameId, p_figure_id: s.figureId, p_part_id: id, p_part_index: index,
    p_drawing_media_asset_id: full.assetId, ...(strip ? { p_strip_media_asset_id: strip.assetId } : {}),
  });
  return { id, full, strip, author };
}

test("Draw & Guess shares authored clue text only after committing its full drawing", async () => {
  const s = await drawRound();
  expect((await s.couple.second.as.query(api.drawAndGuess.get_draw_and_guess, {})).current_round?.drawing_accessibility_text).toBeNull();
  expect((await failure(s.couple.second.as.mutation(api.media.get_media_signed_url,
    { p_media_asset_id: s.asset.assetId }))).code).toBe("42501");
  await s.couple.first.as.mutation(api.drawAndGuess.submit_drawing,
    { ...op(), p_round_id: s.roundId, p_media_asset_id: s.asset.assetId });
  const visible = await s.couple.second.as.query(api.drawAndGuess.get_draw_and_guess, {});
  expect(visible.current_round?.drawing_accessibility_text).toBe(s.asset.sealedText);
  expect(visible.current_round?.drawing_accessibility_text).not.toContain("giraffe");
  await s.couple.second.as.mutation(api.drawAndGuess.give_up_round, { ...op(), p_round_id: s.roundId });
  expect((await s.couple.second.as.query(api.drawAndGuess.get_draw_and_guess_history_round,
    { p_round_id: s.roundId }))?.drawing_accessibility_text).toBe(s.asset.sealedText);
});

test("Draw & Guess description corrections require the owner, access and a live full drawing", async () => {
  const s = await drawRound();
  await s.couple.first.as.mutation(api.drawAndGuess.submit_drawing,
    { ...op(), p_round_id: s.roundId, p_media_asset_id: s.asset.assetId });
  const edit = await description(s.couple.first, s.roundId, "Two oval ears above the outline.");
  const request = { ...edit.operation, p_target: { kind: "draw_and_guess" as const, round_id: s.roundId }, p_text: edit.text };
  const outsider = await createSignedInUser(s.t);
  for (const user of [outsider, s.couple.second]) {
    expect((await failure(user.as.mutation(api.media.update_accessibility_text, request))).code).toBe("42501");
  }
  expect((await s.couple.second.as.query(api.drawAndGuess.get_draw_and_guess, {})).current_round?.drawing_accessibility_text)
    .toBe(s.asset.sealedText);
  const before = (await s.couple.first.as.query(api.drawAndGuess.get_draw_and_guess, {})).current_round;
  await s.couple.first.as.mutation(api.media.update_accessibility_text, request);
  const after = (await s.couple.second.as.query(api.drawAndGuess.get_draw_and_guess, {})).current_round;
  expect(after?.drawing_accessibility_text).toBe(edit.text);
  expect(after?.word).toBe(before?.word);
  expect(after?.state).toBe(before?.state);
  await s.t.run(async ctx => {
    const asset = await ctx.db.query("media_assets").withIndex("by_uuid", q => q.eq("id", s.asset.assetId)).unique();
    await ctx.db.patch(asset!._id, { deleted_at: new Date().toISOString() });
  });
  expect((await failure(s.couple.first.as.mutation(api.media.update_accessibility_text, request))).code).toBe("42501");
});

test("Odd Creatures full descriptions never accompany an unfinished fold strip", async () => {
  const s = await creature();
  const head = await part(s, 0, "A hidden smiling head with three green eyes.");
  for (const user of [s.couple.first, s.couple.second]) {
    const view = await user.as.query(api.exquisiteCorpse.get_exquisite_corpse, {});
    expect(view.current_figure?.parts[0].drawing_accessibility_text).toBeNull();
  }
  const strip = await s.couple.second.as.mutation(api.media.get_media_signed_url, { p_media_asset_id: head.strip!.assetId });
  expect(strip[0]).not.toHaveProperty("accessibility_text");
  expect(JSON.stringify(strip)).not.toContain("three green eyes");
  expect((await failure(s.couple.second.as.mutation(api.media.get_media_signed_url,
    { p_media_asset_id: head.full.assetId }))).code).toBe("42501");
  const parts = [
    head,
    await part(s, 1, "A square purple body with two arms."),
    await part(s, 2, "Two blue legs with striped socks."),
    await part(s, 3, "Two big boots with laces."),
  ];
  const revealed = await s.couple.second.as.query(api.exquisiteCorpse.get_exquisite_corpse, {});
  const figure = revealed.recent_figures.find(f => f.id === s.figureId) ?? revealed.current_figure;
  expect(figure?.parts.map(p => p.drawing_accessibility_text)).toEqual(parts.map(item => item.full.sealedText));
  expect(parts.every(item => item.full.sealedText?.startsWith("p1.g."))).toBe(true);
});

test("Odd Creatures rejects full descriptions attached to readable strip assets", async () => {
  const s = await creature();
  expect((await failure(drawing(s.t, s.pair, s.couple.first, s.gameId, newUuid(),
    "exquisite_corpse_strip", "Secret full head"))).code).toBe("23514");
});

test("Odd Creatures correction is author-only and remains hidden until final reveal", async () => {
  const s = await creature();
  const head = await part(s, 0, "Original hidden head.");
  const edit = await description(s.couple.first, head.id, "A round head with four eyes.");
  const request = { ...edit.operation, p_target: { kind: "exquisite_corpse" as const, part_id: head.id }, p_text: edit.text };
  const outsider = await createSignedInUser(s.t);
  for (const user of [outsider, s.couple.second]) {
    expect((await failure(user.as.mutation(api.media.update_accessibility_text, request))).code).toBe("42501");
  }
  await s.couple.first.as.mutation(api.media.update_accessibility_text, request);
  expect((await s.couple.second.as.query(api.exquisiteCorpse.get_exquisite_corpse, {}))
    .current_figure?.parts[0].drawing_accessibility_text).toBeNull();
  await endCouple(s.t, s.couple.coupleId, s.couple.first.userId);
  expect((await failure(s.couple.first.as.mutation(api.media.update_accessibility_text, request))).code).toBe("42501");
});

test("Odd Creatures cannot edit metadata after the part reference is removed", async () => {
  const s = await creature();
  const head = await part(s, 0, "A head.");
  await s.t.run(async ctx => {
    const stored = await ctx.db.query("exquisite_corpse_parts").withIndex("by_uuid", q => q.eq("id", head.id)).unique();
    await ctx.db.delete(stored!._id);
  });
  const edit = await description(s.couple.first, head.id, "A changed head.");
  expect((await failure(s.couple.first.as.mutation(api.media.update_accessibility_text, {
    ...edit.operation, p_target: { kind: "exquisite_corpse", part_id: head.id }, p_text: edit.text,
  }))).code).toBe("42501");
});
