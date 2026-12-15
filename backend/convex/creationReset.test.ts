import { afterEach, beforeEach, expect, test, vi } from "vitest";
import { api, internal } from "./_generated/api";
import { b64, encryptedPair } from "./encryption.testHelpers";
import {
  acceptance, approval, challenge, makePeriod, makeVault, paired, replacement, request, signedItem,
} from "./encryptionTrust.testing";
import { resetCreations } from "./lib/creationReset";
import { sha256Hex } from "./lib/crypto";
import { getByUuid } from "./lib/db";
import { exquisiteCorpseBackend } from "./lib/exquisiteCorpse";
import { newUuid } from "./lib/ids";
import { storyChainBackend } from "./lib/storyChain";
import { nowIso } from "./lib/time";
import { op, setMediaEnv } from "./media.testing";
import { protectedUpload, type ProtectedPair } from "./mediaEncryption.testing";
import { createCouple } from "./test.setup";

beforeEach(() => {
  setMediaEnv();
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-12-13T12:00:00Z"));
});
afterEach(() => {
  vi.useRealTimers();
  vi.unstubAllEnvs();
});

const settings = { p_play_style: "together" as const, p_language: "en" as const };
const history = { p_starred_only: false, p_limit: 10 };

async function games() {
  const pair = await encryptedPair();
  await pair.alice.as.mutation(api.games.set_game_settings, settings);
  return pair;
}

const reset = ({ t, coupleId }: ProtectedPair) => t.run(ctx => resetCreations(ctx, coupleId, nowIso()));

async function write(pair: ProtectedPair, gameId: string, length: number) {
  const story = newUuid();
  const start = { ...op(), p_game_id: gameId, p_story_id: story };
  await pair.alice.as.mutation(api.storyChain.start_story, start);
  let previous: string | undefined;
  for (let number = 1; number <= length; ++number) {
    const writer = number % 2 ? pair.alice : pair.bob;
    const operation = op();
    const line = newUuid();
    const text = await writer.seal("story_line", `${story}:${line}`, operation.p_client_operation_id, "A sealed line");
    await writer.as.mutation(api.storyChain.add_story_line, {
      ...operation, p_story_id: story, p_line_id: line, p_text: text, p_previous_line_id: previous, p_is_last: number === 8,
    });
    previous = line;
  }
  return { story, start, previous };
}

async function title(writer: ProtectedPair["alice"], story: string) {
  const operation = op();
  return writer.as.mutation(api.storyChain.name_story, {
    ...operation, p_story_id: story,
    p_title: await writer.seal("story_title", story, operation.p_client_operation_id, "A title"),
  });
}

test.each([1, 8])("sets aside a %i-line draft without scoring it or reviving an old reminder", async length => {
  const pair = await games();
  const { t, alice, bob, coupleId } = pair;
  const { game_id } = await alice.as.mutation(api.storyChain.ensure_story_chain_game, {});
  const finished = await write(pair, game_id, 8);
  await title(alice, finished.story);
  const draft = await write(pair, game_id, length);
  const player = length === 8 ? alice : bob;
  const before = await player.as.query(api.storyChain.get_story_chain, {});
  expect(before.current_story?.state).toBe(length === 8 ? "titling" : "writing");
  const remind = () => t.run(async ctx => {
    const game = await getByUuid(ctx, "story_chain_games", game_id);
    await ctx.db.patch(game!._id, { turn_reminder_sent_at: nowIso() });
  });
  await remind();
  const payload = { game_id, couple_id: coupleId, step: `turn_${before.game!.turn_number}` };
  const wanted = () => t.run(ctx => storyChainBackend.pushStillWanted(ctx, "game_turn_reminder", payload, player.userId));
  expect(await wanted()).toBe(true);

  await reset(pair);
  const screen = await player.as.query(api.storyChain.get_story_chain, {});
  expect(screen.game).toMatchObject({
    state: "choosing_opening", current_story_id: null, turn_user_id: player.userId,
    story_count: 2, finished_count: 1, turn_number: before.game!.turn_number + 1, version: before.game!.version + 1,
  });
  expect(screen.current_story).toBeNull();
  expect(screen.previous_story?.id).toBe(finished.story);
  expect(screen.opening_choices?.length).toBeGreaterThan(0);
  expect(await wanted()).toBe(false);
  await remind();
  expect(await wanted()).toBe(false);
  expect(await t.run(ctx => storyChainBackend.pushStillWanted(ctx, "game_turn_ready", {
    ...payload, round_id: draft.previous, step: length === 8 ? "last_line" : undefined,
  }, player.userId))).toBe(false);
  for (const reader of [alice, bob]) {
    expect(await reader.as.query(api.storyChain.get_story_chain_story, { p_story_id: draft.story })).toBeNull();
    const page = await reader.as.query(api.storyChain.get_story_chain_history, history);
    expect(page.stories.map(story => story.id)).toEqual([finished.story]);
  }
  const kept = await t.run(ctx => getByUuid(ctx, "story_chain_stories", draft.story));
  expect(kept?.lines).toHaveLength(length);
  const lines = async (user_id: string) => (await t.query(internal.dataExport.export_rows, {
    user_id, table: "story_chain_stories", scope_value: coupleId, cursor: null, device_assembly: true,
  })).rows.find(row => row.id === draft.story)?.lines;
  expect(await lines(alice.userId)).toContainEqual(expect.objectContaining({ text: kept!.lines[0].text }));
  expect(await lines(bob.userId)).toContainEqual(expect.objectContaining({ text_included: false }));
  expect(JSON.stringify(await lines(bob.userId))).not.toContain(kept!.lines[0].text);
  await expect(alice.as.mutation(api.storyChain.start_story, draft.start)).rejects.toThrow(/23514/);
  await expect(title(player, draft.story)).rejects.toThrow(/23514/);
  await reset(pair);
  expect((await player.as.query(api.storyChain.get_story_chain, {})).game).toEqual(screen.game);
  const next = await write({ ...pair, alice: player }, game_id, 1);
  const later = await alice.as.query(api.storyChain.get_story_chain, {});
  expect(later.current_story).toMatchObject({ id: next.story, story_number: 3 });
  expect(later.previous_story?.id).toBe(finished.story);
  await t.finishAllScheduledFunctions(vi.runAllTimers);
});

async function draw(pair: ProtectedPair, game: string, figure: string, index: number) {
  const parentId = newUuid();
  const inputs = {
    parentId, pathContext: { game_id: game }, kind: "exquisite_corpse_part" as const,
    type: "drawing_payload" as const, audience: "g" as const,
  };
  const drawing = await protectedUpload(pair, { ...inputs, purpose: "exquisite_corpse_drawing" });
  await drawing.finish();
  const strip = index < 3 ? await protectedUpload(pair, { ...inputs, purpose: "exquisite_corpse_strip" }) : null;
  if (strip) await strip.finish();
  const args = {
    ...op(), p_game_id: game, p_figure_id: figure, p_part_id: parentId, p_part_index: index,
    p_drawing_media_asset_id: drawing.assetId, p_strip_media_asset_id: strip?.assetId,
  };
  await pair.alice.as.mutation(api.exquisiteCorpse.submit_exquisite_corpse_part, args);
  return args;
}

test("detached figures never reveal a part and a fresh head can follow completed history", async () => {
  const pair = await games();
  const { t, alice, bob, coupleId } = pair;
  const swapped = { ...pair, alice: bob, bob: alice };
  const { game_id } = await alice.as.mutation(api.exquisiteCorpse.ensure_exquisite_corpse_game, {});
  const finished = newUuid();
  for (let index = 0; index < 4; ++index) await draw(index % 2 ? swapped : pair, game_id, finished, index);
  const draft = newUuid();
  const part = await draw(swapped, game_id, draft, 0);
  const link = (reader: typeof alice, asset: string) => reader.as.mutation(
    api.media.get_media_signed_url, { p_media_asset_id: asset },
  );
  expect(await link(bob, part.p_drawing_media_asset_id)).toHaveLength(1);
  expect(await link(alice, part.p_strip_media_asset_id!)).toHaveLength(1);
  const edit = op();
  const description = {
    ...edit, p_target: { kind: "exquisite_corpse" as const, part_id: part.p_part_id },
    p_text: await bob.seal("media_description", part.p_part_id, edit.p_client_operation_id, "A head", "g"),
  };
  await bob.as.mutation(api.media.update_accessibility_text, description);
  const waiting = { game_id, couple_id: coupleId, round_id: draft };
  const wanted = () => t.run(ctx => exquisiteCorpseBackend.pushStillWanted(ctx, "game_turn_ready", waiting, alice.userId));
  expect(await wanted()).toBe(true);

  await reset(pair);
  const screen = await alice.as.query(api.exquisiteCorpse.get_exquisite_corpse, {});
  expect(screen.game).toMatchObject({
    figure_id: null, part_index: 0, figure_number: 3, turn_user_id: alice.userId, figures_finished: 1,
  });
  expect(screen.current_figure).toBeNull();
  expect(screen.recent_figures.map(figure => figure.id)).toEqual([finished]);
  expect(await wanted()).toBe(false);
  for (const reader of [alice, bob]) {
    await expect(link(reader, part.p_drawing_media_asset_id)).rejects.toThrow(/42501/);
    await expect(link(reader, part.p_strip_media_asset_id!)).rejects.toThrow(/42501/);
    expect(await reader.as.query(api.exquisiteCorpse.get_exquisite_corpse_figure, { p_figure_id: draft })).toBeNull();
    const page = await reader.as.query(api.exquisiteCorpse.get_exquisite_corpse_history, history);
    expect(page.figures.map(figure => figure.id)).toEqual([finished]);
  }
  await expect(bob.as.mutation(api.media.update_accessibility_text, description)).rejects.toThrow(/42501/);
  await expect(protectedUpload(swapped, {
    parentId: part.p_part_id, pathContext: { game_id }, type: "drawing_payload", audience: "g",
    kind: "exquisite_corpse_part", purpose: "exquisite_corpse_drawing",
  })).rejects.toThrow(/42501/);
  await expect(bob.as.mutation(api.exquisiteCorpse.submit_exquisite_corpse_part, part)).rejects.toThrow(/23514/);
  const exported = async (user_id: string) => (await t.query(internal.dataExport.export_rows, {
    user_id, table: "exquisite_corpse_parts", scope_value: coupleId, cursor: null, device_assembly: true,
  })).rows.some(row => row.id === part.p_part_id);
  expect(await exported(bob.userId)).toBe(true);
  expect(await exported(alice.userId)).toBe(false);
  await reset(pair);
  const next = newUuid();
  await draw(pair, game_id, next, 0);
  const after = await bob.as.query(api.exquisiteCorpse.get_exquisite_corpse, {});
  expect(after.current_figure).toMatchObject({ id: next, number: 3 });
  expect(after.current_figure?.parts[0].drawing_media_asset_id).toBeNull();
  await t.finishAllScheduledFunctions(vi.runAllTimers);
});

test("a different couple and local unenrolled deployments keep their turns", async () => {
  const pair = await games();
  const other = await createCouple(pair.t);
  const { first } = other;
  await first.as.mutation(api.games.set_game_settings, settings);
  const { game_id } = await first.as.mutation(api.storyChain.ensure_story_chain_game, {});
  const story = newUuid();
  await first.as.mutation(api.storyChain.start_story, { ...op(), p_game_id: game_id, p_story_id: story });
  await reset(pair);
  await pair.t.run(ctx => resetCreations(ctx, other.coupleId, nowIso()));
  expect((await first.as.query(api.storyChain.get_story_chain, {})).current_story?.id).toBe(story);
  expect(await pair.alice.as.query(api.storyChain.get_story_chain_story, { p_story_id: story })).toBeNull();
  await pair.t.finishAllScheduledFunctions(vi.runAllTimers);
});

type Installed = Awaited<ReturnType<typeof paired>>;

// Use the existing upload and game fixtures with real enrollment certificates and signed epochs.
async function players({ t, alice, bob, coupleId, period }: Installed): Promise<ProtectedPair> {
  const player = (vault: Installed["alice"]): ProtectedPair["alice"] => ({
    ...vault,
    archiveId: vault.account.archive_id,
    deviceId: vault.phone.device.id,
    device: { sign: vault.phone.sign, publicKey: vault.phone.device.signing_key },
    root: { sign: vault.issuer.sign, publicKey: vault.account.signing_key },
    seal: (kind, object, revision, text, audience = "s") =>
      signedItem(vault, period, kind, object, revision, text, audience),
  });
  const couple = await t.run(ctx => getByUuid(ctx, "couples", coupleId));
  return { t, alice: player(alice), bob: player(bob), coupleId, pairId: couple!.pair_id, epoch: period.epoch.id };
}

async function released({ alice, bob }: Installed, next: Installed["alice"]) {
  const recovery = await request(alice, next.phone, "released");
  const grant_id = newUuid();
  const device_id = bob.phone.device.id;
  const packet = b64(crypto.getRandomValues(new Uint8Array(128)).buffer);
  const signature = await bob.phone.sign(
    ["history1", challenge(recovery), device_id, grant_id, 0, await sha256Hex(packet)].join("."),
  );
  await bob.as.mutation(api.encryptionHistory.store_page, {
    id: recovery.id, device_id, grant_id, page: 0, packet, signature,
  });
  await bob.as.mutation(api.encryption.approve_device, await approval(recovery, bob.phone, grant_id));
  return recovery;
}

test.each(["rotate", "abandon", "released"] as const)("public mutual approval after %s preserves playable turns", async kind => {
  vi.stubEnv("INVITE_CODE_PEPPER", "synthetic-creation-recovery");
  vi.stubEnv("PAEONIA_LEGACY_UNENROLLED", undefined);
  const enrolled = await paired();
  const { t, alice, bob, coupleId, period } = enrolled;
  const pair = await players(enrolled);
  await alice.as.mutation(api.games.set_game_settings, settings);
  const chain = await alice.as.mutation(api.storyChain.ensure_story_chain_game, {});
  const folded = await alice.as.mutation(api.exquisiteCorpse.ensure_exquisite_corpse_game, {});
  const writing = await write(pair, chain.game_id, 1);
  const figure = newUuid();
  await draw(pair, folded.game_id, figure, 0);
  const current = async () => [
    (await bob.as.query(api.storyChain.get_story_chain, {})).current_story?.id,
    (await bob.as.query(api.exquisiteCorpse.get_exquisite_corpse, {})).current_figure?.id,
  ];
  const next = await makeVault(alice, alice.account);
  const method = kind === "released" ? await released(enrolled, next) : kind;
  await alice.as.mutation(api.encryption.replace_vault, await replacement(alice, next, method));
  const change = await makePeriod(bob, next, coupleId, period);
  await bob.as.mutation(api.encryption.propose_epoch, { epoch: change.epoch });
  await reset(pair); // Even an accidental early call cannot touch either in-progress creation.
  expect(await current()).toEqual([writing.story, figure]);
  await next.as.mutation(api.encryption.accept_epoch, await acceptance(change, next.phone));
  const fresh = await players({ ...enrolled, alice: bob, bob: next, period: change });
  if (kind !== "rotate") {
    expect(await current()).toEqual([undefined, undefined]);
    const newStory = await write(fresh, chain.game_id, 1);
    const newFigure = newUuid();
    await draw(fresh, folded.game_id, newFigure, 0);
    expect(await current()).toEqual([newStory.story, newFigure]);
  } else {
    expect(await current()).toEqual([writing.story, figure]);
    const line = newUuid();
    const operation = op();
    await bob.as.mutation(api.storyChain.add_story_line, {
      ...operation, p_story_id: writing.story, p_previous_line_id: writing.previous, p_line_id: line,
      p_text: await signedItem(bob, change, "story_line", `${writing.story}:${line}`, operation.p_client_operation_id, "Continued", "s"),
      p_is_last: false,
    });
    await draw(fresh, folded.game_id, figure, 1);
    expect((await bob.as.query(api.storyChain.get_story_chain, {})).current_story?.lines).toHaveLength(2);
    expect((await bob.as.query(api.exquisiteCorpse.get_exquisite_corpse, {})).current_figure?.parts).toHaveLength(2);
  }
  await t.finishAllScheduledFunctions(vi.runAllTimers);
});
