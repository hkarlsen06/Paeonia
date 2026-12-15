import { afterEach, beforeEach, expect, test, vi } from "vitest";
import { api, internal } from "./_generated/api";
import { encryptedPair } from "./encryption.testHelpers";
import { getByUuid } from "./lib/db";
import { ideaCatalog } from "./lib/exquisiteCorpse";
import { newUuid } from "./lib/ids";
import { STORY_OPENINGS, STORY_WORDS } from "./lib/storyChain";
import { op, setMediaEnv } from "./media.testing";
import { protectedUpload, type ProtectedPair } from "./mediaEncryption.testing";

beforeEach(() => {
  setMediaEnv();
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-12-13T12:00:00Z"));
});
afterEach(() => vi.useRealTimers());

async function games() {
  const pair = await encryptedPair();
  await pair.alice.as.mutation(api.games.set_game_settings, { p_play_style: "together", p_language: "en" });
  return pair;
}

const marker = "private-creation-8675309";

test("every catalog fits the padded UTF-8 widths the phones use", () => {
  const bytes = (text: string) => new TextEncoder().encode(text).length;
  for (const language of ["en", "nb"] as const) {
    const catalogs = [
      [STORY_OPENINGS[language], 256], [STORY_WORDS[language], 80],
      ...[0, 1, 2, 3].map((index) => [ideaCatalog(language, index), 128] as const),
    ] as const;
    for (const [entries, width] of catalogs) {
      expect(entries.length).toBeLessThanOrEqual(2_048);
      expect(entries.filter(({ id, text }) => bytes(id) > 64 || bytes(text) > width)).toEqual([]);
    }
  }
});

async function verifyFinishedViews(
  pair: ProtectedPair, kind: "story_chain" | "exquisite_corpse", id: string, title: string,
) {
  const { alice, bob, coupleId } = pair;
  const favorite = kind === "story_chain" ? "story_chain_story" : "corpse_figure";
  const target = kind === "story_chain" ? "story_chain_story" : "exquisite_corpse_figure";
  const operation = op();
  const emoji = await bob.seal("reaction", `${target}:${id}`, operation.p_client_operation_id, "💜");
  await bob.as.mutation(api.reactions.set_reaction, {
    p_kind: target, p_target_id: id, p_emoji: emoji, p_operation: operation,
  });
  const feed = await alice.as.query(api.reactions.get_reactions, {});
  expect(feed.reactions).toContainEqual(expect.objectContaining({ emoji, target_id: id, target_kind: target }));
  await bob.as.mutation(api.favorites.set_favorite, { p_kind: favorite, p_target_id: id, p_favorited: true });
  const [saved] = await bob.as.query(api.favorites.get_favorite_summaries, { p_items: [{ kind: favorite, target_id: id }] });
  const author = kind === "story_chain" ? alice.userId : bob.userId;
  expect(saved.summary).toMatchObject({ title, title_author: author });
  const conversation = await bob.as.query(api.gameConversations.get_game_conversation, {
    p_couple_id: coupleId, p_source: { kind, id },
  });
  expect(conversation?.result).toMatchObject({ id, [kind === "story_chain" ? "title" : "name"]: title });
}

test("an enrolled writer cannot send a plaintext opening or line", async () => {
  const { alice } = await games();
  const { game_id } = await alice.as.mutation(api.storyChain.ensure_story_chain_game, {});
  const start = { ...op(), p_game_id: game_id, p_story_id: newUuid() };
  await expect(alice.as.mutation(api.storyChain.start_story, { ...start, p_opening_id: "key_under_bench" }))
    .rejects.toThrow(/42501/);
  await alice.as.mutation(api.storyChain.start_story, start);
  const line = { ...op(), p_story_id: start.p_story_id, p_line_id: newUuid(), p_text: marker, p_is_last: false };
  await expect(alice.as.mutation(api.storyChain.add_story_line, line)).rejects.toThrow(/42501/);
});

test("story openings, dare words, lines and title stay opaque through history and retries", async () => {
  const pair = await games();
  const { t, alice, bob } = pair;
  const { game_id } = await alice.as.mutation(api.storyChain.ensure_story_chain_game, {});
  const story = newUuid();
  const start = op();
  const opening = {
    ...start, p_game_id: game_id, p_story_id: story,
    p_opening_id: await alice.seal("story_opening_id", story, start.p_client_operation_id, marker.padEnd(64)),
    p_opening_text: await alice.seal("story_opening", story, start.p_client_operation_id, marker.padEnd(256)),
    p_choice_tag: "1".repeat(64), p_choice_language: "en" as const,
  };
  await alice.as.mutation(api.storyChain.start_story, opening);
  let priorLine: string | undefined;
  for (let number = 1; number <= 8; number++) {
    const writer = number % 2 ? alice : bob;
    const operation = op();
    const revision = operation.p_client_operation_id;
    const id = newUuid();
    const object = `${story}:${id}`;
    const line = {
      ...operation, p_story_id: story, p_line_id: id, p_is_last: number === 8,
      p_text: await writer.seal("story_line", object, revision, marker + (number === 2 ? " secretdare" : "")),
      ...(priorLine ? { p_previous_line_id: priorLine } : {}),
      ...(number === 1 ? {
        p_dare_word: await writer.seal("story_dare", object, revision, "secretdare".padEnd(80)),
        p_dare_word_id: await writer.seal("story_dare_id", object, revision, marker.padEnd(64)),
        p_choice_tag: "2".repeat(64), p_choice_language: "en" as const,
      } : {}),
    };
    if (number === 1) {
      for (const changed of [
        { p_line_id: newUuid() }, { p_client_operation_id: newUuid() },
        { p_dare_word: "plaintext" }, { p_dare_word_id: "popcorn" }, { p_choice_tag: "plaintext" },
        { p_text: await bob.seal("story_line", object, revision, marker) },
        { p_text: await alice.seal("story_line", object, revision, "x".repeat(961)) },
      ]) {
        await expect(writer.as.mutation(api.storyChain.add_story_line, { ...line, ...changed })).rejects.toThrow(/42501/);
      }
    }
    if (number === 2) {
      await expect(writer.as.mutation(api.storyChain.add_story_line, { ...line, p_previous_line_id: undefined }))
        .rejects.toThrow(/23514/);
    }
    const accepted = await writer.as.mutation(api.storyChain.add_story_line, line);
    priorLine = id;
    expect(await writer.as.mutation(api.storyChain.add_story_line, line)).toEqual(accepted);
    if (number === 1) {
      const screen = await bob.as.query(api.storyChain.get_story_chain, {});
      expect(screen.current_story?.lines[0]).toMatchObject({ revision, text: line.p_text, dare_word: line.p_dare_word });
      expect(screen).toMatchObject({ used_choice_tags: [line.p_choice_tag], choice_language: "en" });
    }
  }
  const operation = op();
  const title = await alice.seal("story_title", story, operation.p_client_operation_id, marker);
  const name = { ...operation, p_story_id: story, p_title: title };
  await expect(alice.as.mutation(api.storyChain.name_story, { ...name, p_title: marker })).rejects.toThrow(/42501/);
  await alice.as.mutation(api.storyChain.name_story, name);
  const page = await bob.as.query(api.storyChain.get_story_chain_history, { p_starred_only: false, p_limit: 10 });
  expect(page.stories[0]).toMatchObject({
    id: story, first_line: opening.p_opening_text, first_line_revision: start.p_client_operation_id,
    title, title_revision: operation.p_client_operation_id, titled_by_user_id: alice.userId,
  });
  const state = await alice.as.query(api.storyChain.get_story_chain, {});
  expect(state).toMatchObject({ used_choice_tags: [opening.p_choice_tag] });
  await verifyFinishedViews(pair, "story_chain", story, title);
  const rows = await t.run(async (ctx) => [
    await ctx.db.query("story_chain_stories").collect(), await ctx.db.query("story_chain_used").collect(),
    await ctx.db.query("client_operations").collect(), await ctx.db.query("notification_outbox").collect(),
  ]);
  expect(JSON.stringify([rows, page, state])).not.toContain(marker);
  expect(JSON.stringify(rows)).not.toContain("secretdare");
  expect(JSON.stringify(rows)).not.toContain("💜");
  await t.run(async (ctx) => {
    const device = await getByUuid(ctx, "encryption_devices", alice.deviceId);
    await ctx.db.patch(device!._id, { revoked_at: new Date().toISOString() });
  });
  await expect(alice.as.mutation(api.storyChain.name_story, name)).rejects.toThrow(/42501/);
  await t.finishAllScheduledFunctions(vi.runAllTimers);
});

async function part(pair: ProtectedPair, game: string, figure: string, index: number) {
  const { alice } = pair;
  const id = newUuid();
  const options = {
    type: "drawing_payload" as const, kind: "exquisite_corpse_part" as const, audience: "g" as const,
    parentId: id, pathContext: { game_id: game },
  };
  const drawing = await protectedUpload(pair, { ...options, purpose: "exquisite_corpse_drawing", description: marker });
  await drawing.finish();
  const strip = index < 3 ? await protectedUpload(pair, { ...options, purpose: "exquisite_corpse_strip" }) : null;
  if (strip) await strip.finish();
  const operation = op();
  const object = `${figure}:${id}:${index}`;
  const args = {
    ...operation, p_game_id: game, p_figure_id: figure, p_part_id: id, p_part_index: index,
    p_drawing_media_asset_id: drawing.assetId, p_strip_media_asset_id: strip?.assetId,
    p_idea_id: await alice.seal("creature_idea_id", object, operation.p_client_operation_id, marker.padEnd(64), "g"),
    p_idea_text: await alice.seal("creature_idea", object, operation.p_client_operation_id, marker.padEnd(128), "g"),
  };
  return { args, drawing, strip, object };
}

test("a folded part releases only the strip, including media links, until the feet arrive", async () => {
  const pair = await games();
  const { t, alice, bob } = pair;
  const { game_id } = await alice.as.mutation(api.exquisiteCorpse.ensure_exquisite_corpse_game, {});
  const figure = newUuid();
  const head = await part(pair, game_id, figure, 0);
  for (const changed of [
    { p_idea_id: "head-grandma" }, { p_idea_text: "a grandma" }, { p_idea_text: undefined },
    { p_idea_id: await alice.seal("creature_idea_id", head.object, head.args.p_client_operation_id, marker.padEnd(64)) },
  ]) {
    await expect(alice.as.mutation(api.exquisiteCorpse.submit_exquisite_corpse_part, { ...head.args, ...changed }))
      .rejects.toThrow(/42501/);
  }
  const send = () => alice.as.mutation(api.exquisiteCorpse.submit_exquisite_corpse_part, head.args);
  const first = await send();
  expect(await send()).toEqual(first);
  const folded = await bob.as.query(api.exquisiteCorpse.get_exquisite_corpse, {});
  expect(folded.ideas.length).toBeGreaterThan(12);
  await expect(bob.as.query(api.gameConversations.get_game_conversation, {
    p_couple_id: pair.coupleId, p_source: { kind: "exquisite_corpse", id: figure },
  })).rejects.toThrow(/42501/);
  expect(folded.current_figure?.parts[0]).toMatchObject({
    drawing_media_asset_id: null, drawing_accessibility_text: null, idea: null, strip_media_asset_id: head.strip?.assetId,
  });
  for (const secret of [
    head.drawing.assetId, head.args.p_idea_id, head.args.p_idea_text, head.drawing.reserve.p_accessibility_text!,
    head.args.p_client_operation_id,
  ]) expect(JSON.stringify(folded)).not.toContain(secret);
  const link = (asset: string) => bob.as.mutation(api.media.get_media_signed_url, { p_media_asset_id: asset });
  await expect(link(head.drawing.assetId)).rejects.toThrow(/42501/);
  expect((await link(head.strip!.assetId))[0].media?.encrypted_descriptor).toBe(head.strip?.descriptor);
  const exportedParts = (user_id: string) => t.query(internal.dataExport.export_rows, {
    user_id, table: "exquisite_corpse_parts", scope_value: pair.coupleId, cursor: null, device_assembly: true,
  });
  expect((await exportedParts(alice.userId)).rows).toMatchObject([{ idea_text: head.args.p_idea_text }]);
  expect((await exportedParts(bob.userId)).rows).toEqual([]);
  expect(await t.query(internal.dataExport.export_media_paths, {
    user_id: bob.userId, asset_ids: [head.drawing.assetId, head.strip!.assetId], device_assembly: true,
  })).toEqual([]);
  const changeDrawer = (drawer: string) => t.run(async (ctx) => {
    const row = await getByUuid(ctx, "exquisite_corpse_parts", head.args.p_part_id);
    await ctx.db.patch(row!._id, { drawer_user_id: drawer });
  });
  await changeDrawer(bob.userId);
  await expect(bob.as.query(api.exquisiteCorpse.get_exquisite_corpse, {})).rejects.toThrow(/42501/);
  await expect(link(head.drawing.assetId)).rejects.toThrow(/42501/);
  await expect(link(head.strip!.assetId)).rejects.toThrow(/42501/);
  await changeDrawer(alice.userId);
  const changeUploadOwner = (owner: string) => t.run(async (ctx) => {
    const asset = await getByUuid(ctx, "media_assets", head.strip!.assetId);
    await ctx.db.patch(asset!._id, { owner_user_id: owner });
  });
  await changeUploadOwner(bob.userId);
  await expect(link(head.strip!.assetId)).rejects.toThrow(/42501/);
  await changeUploadOwner(alice.userId);
  const detail = () => bob.as.query(api.exquisiteCorpse.get_exquisite_corpse_figure, { p_figure_id: figure });
  expect(await detail()).toBeNull();
  for (const index of [1, 2, 3]) {
    const players = index % 2 ? { ...pair, alice: bob, bob: alice } : pair;
    const next = await part(players, game_id, figure, index);
    await players.alice.as.mutation(api.exquisiteCorpse.submit_exquisite_corpse_part, next.args);
  }
  expect((await detail())?.parts[0]).toMatchObject({
    drawing_accessibility_text: head.drawing.reserve.p_accessibility_text,
    idea: { id: head.args.p_idea_id, text: head.args.p_idea_text },
    idea_revision: head.args.p_client_operation_id,
  });
  expect((await link(head.drawing.assetId))[0].media?.encrypted_descriptor).toBe(head.drawing.descriptor);
  const name = await bob.seal("creature_name", figure, figure, marker);
  const mark = (value: string) => bob.as.mutation(api.exquisiteCorpse.mark_exquisite_corpse_reveal_seen, {
    p_figure_id: figure, p_name: value,
  });
  await expect(mark(marker)).rejects.toThrow(/42501/);
  expect(await mark(name)).toMatchObject({ name, named_by_user_id: bob.userId });
  await expect(mark(marker)).rejects.toThrow(/42501/);
  const history = await alice.as.query(api.exquisiteCorpse.get_exquisite_corpse_history, { p_starred_only: false, p_limit: 10 });
  expect(history.figures[0]).toMatchObject({ name, named_by_user_id: bob.userId });
  await verifyFinishedViews(pair, "exquisite_corpse", figure, name);
  const rows = await t.run(async (ctx) => [
    await ctx.db.query("exquisite_corpse_parts").collect(), await ctx.db.query("exquisite_corpse_figures").collect(),
    await ctx.db.query("client_operations").collect(), await ctx.db.query("media_assets").collect(),
    await ctx.db.query("notification_outbox").collect(),
  ]);
  expect(JSON.stringify([rows, history])).not.toContain(marker);
  await t.finishAllScheduledFunctions(vi.runAllTimers);
});

test("an enrolled player cannot append a sealed turn to an unmigrated creation", async () => {
  const pair = await games();
  const { t, alice, bob } = pair;
  const { game_id } = await alice.as.mutation(api.storyChain.ensure_story_chain_game, {});
  const story = newUuid();
  await alice.as.mutation(api.storyChain.start_story, { ...op(), p_game_id: game_id, p_story_id: story });
  await t.run(async (ctx) => {
    const row = await getByUuid(ctx, "story_chain_stories", story);
    await ctx.db.patch(row!._id, { opening_id: "old", opening_text: "An old opening" });
  });
  const line = newUuid();
  const revision = op();
  await expect(alice.as.mutation(api.storyChain.add_story_line, {
    ...revision, p_story_id: story, p_line_id: line, p_is_last: false,
    p_text: await alice.seal("story_line", `${story}:${line}`, revision.p_client_operation_id, marker),
  })).rejects.toThrow(/42501/);

  const game = (await alice.as.mutation(api.exquisiteCorpse.ensure_exquisite_corpse_game, {})).game_id;
  const figure = newUuid();
  const head = await part(pair, game, figure, 0);
  await alice.as.mutation(api.exquisiteCorpse.submit_exquisite_corpse_part, head.args);
  await t.run(async (ctx) => {
    const row = await getByUuid(ctx, "media_assets", head.drawing.assetId);
    await ctx.db.patch(row!._id, { encrypted_descriptor: undefined });
  });
  const body = await part({ ...pair, alice: bob, bob: alice }, game, figure, 1);
  await expect(bob.as.mutation(api.exquisiteCorpse.submit_exquisite_corpse_part, body.args)).rejects.toThrow(/42501/);
  await t.finishAllScheduledFunctions(vi.runAllTimers);
});
