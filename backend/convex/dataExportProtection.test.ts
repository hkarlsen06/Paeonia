import { afterEach, beforeEach, expect, test, vi } from "vitest";
import { api, internal } from "./_generated/api";
import { answeredRound, seedQuestion } from "./dailyChat.setup";
import { currentQuestionFor, seedCatalog } from "./daily.setup";
import { attachProtectedFile } from "./dailyEncryption.testHelpers";
import { encryptedPair } from "./encryption.testHelpers";
import { protectExportRow } from "./lib/dataExportProtection";
import { getByUuid } from "./lib/db";
import { newUuid } from "./lib/ids";
import { sharedNameRevision } from "./lib/profileNames";
import { nowIso } from "./lib/time";
import { op, photo, sealedMemory, setMediaEnv, storeBlob, uploadAsset } from "./media.testing";
import { sealedMediaSend, sealedReaction } from "./sealedChat.testHelpers";
import { sha256Hex } from "./lib/crypto";
import { createCouple, newTest, type TestConvex } from "./test.setup";

beforeEach(() => {
  setMediaEnv();
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-10-06T12:00:00Z"));
});
afterEach(() => { vi.useRealTimers(); });

function page(t: TestConvex, user_id: string, table: string, scope_value?: string) {
  return t.query(internal.dataExport.export_rows, { user_id, table, scope_value, cursor: null });
}

test("partner fields require the exact object and version as well as current membership", async () => {
  const { alice, bob, coupleId } = await encryptedPair();
  const scope = { all: [coupleId], active: [coupleId], partners: { [coupleId]: bob.userId } };
  const id = newUuid();
  const version = newUuid();
  const fixtures: [string, string, string, Record<string, unknown>, string?][] = [
    ["memories", "title", "memory_title", { title_object: id, title_revision: version, id: version }],
    ["memories", "title", "memory_title", { title_revision: version }],
    ["memories", "sealed_place", "memory_place", { place_revision: version }],
    ["visits", "sealed_place", "visit_place", { place_revision: version }],
    ["countdowns", "title", "countdown_title", { title_revision: version }],
    ["call_plans", "title", "call_plan_title", { title_revision: version, saved_by_user_id: bob.userId }],
    ["together_list_items", "title", "together_item", { added_by_user_id: bob.userId }, id],
    ["exquisite_corpse_figures", "name", "creature_name", { named_by_user_id: bob.userId }, id],
    ["story_chain_stories", "opening_id", "story_opening_id", { opening_revision: version, starter_user_id: bob.userId }],
    ["story_chain_stories", "opening_text", "story_opening", { opening_revision: version, starter_user_id: bob.userId }],
  ];
  for (const [table, field, kind, extra, revision = version] of fixtures) {
    const value = await bob.seal(kind, id, revision, "shared");
    const row = { id, couple_id: coupleId, ...extra, [field]: value };
    const project = (wire: string, access = scope) => protectExportRow(table, { ...row, [field]: wire }, alice.userId, access);
    expect(project(value)[field]).toBe(value);
    if (extra.title_object) {
      expect(() => protectExportRow(table, { ...row, id: newUuid() }, alice.userId, scope)).toThrow();
    }
    const swapped = await bob.seal(kind, newUuid(), revision, "different");
    const outdated = await bob.seal(kind, id, newUuid(), "old");
    expect(() => project(swapped)).toThrow();
    expect(() => project(outdated)).toThrow();
    const separated = { ...scope, active: [], partners: {} };
    if (table === "call_plans") {
      // An authored plan outlives its partner-edited title.
      const retained = project(value, separated);
      expect(retained.title).toBeUndefined();
      expect(retained.title_revision).toBeUndefined();
    } else {
      expect(() => project(value, separated)).toThrow();
    }
  }
});

test("board stakes stay with the same starter and round in the game, rematch and history", async () => {
  const { alice, bob, coupleId } = await encryptedPair();
  const scope = { all: [coupleId], active: [coupleId], partners: { [coupleId]: bob.userId } };
  const id = newUuid();
  const stake_revision = newUuid();
  const stake = await bob.seal("board_stake", id + ":3", stake_revision, "cook");
  const original = { game_number: 3, first_user_id: bob.userId, stake, stake_revision };
  const board = (fields: Record<string, unknown>) => protectExportRow(
    "board_games", { id, couple_id: coupleId, ...fields }, alice.userId, scope,
  );
  expect(board(original).stake).toBe(stake);
  expect(board({ game_number: 4, previous: original }).previous).toEqual(original);
  expect(protectExportRow("board_game_history", {
    game_id: id, couple_id: coupleId, ...original,
  }, alice.userId, scope).stake).toBe(stake);
  expect(() => board({ ...original, game_number: 4 })).toThrow();
  expect(() => board({ previous: { ...original, first_user_id: alice.userId } })).toThrow();
});

test("only the author's envelope is present, even before both people answer or after the relationship ends", async () => {
  const { t, alice, bob, coupleId } = await encryptedPair();
  await seedCatalog(t, [{ key: "a_question", kinds: ["text"] }]);
  await alice.as.mutation(api.daily.start_daily_challenge_snapshot, op());
  const instance = await currentQuestionFor(t, alice.userId);
  const id = newUuid();
  const operation = op();
  const text = await alice.seal("daily_text", id + ":" + instance.id, operation.p_client_operation_id, "private", "g");
  await alice.as.mutation(api.daily.submit_daily_answer, {
    ...operation, p_instance_id: instance.id, p_payload: { answer_id: id, text },
  });
  const author = () => page(t, alice.userId, "daily_question_answers");
  const partner = () => page(t, bob.userId, "daily_question_answers");
  expect((await author()).rows).toMatchObject([{ sealed_text: text, user_id: alice.userId }]);
  expect((await partner()).rows).toEqual([]);
  const deadline = new Date(Date.now() + 30 * 86_400_000).toISOString();
  await t.run(async (ctx) => {
    const couple = await getByUuid(ctx, "couples", coupleId);
    await ctx.db.patch(couple!._id, {
      status: "ended", ended_at: nowIso(), delete_after: deadline,
    });
  });
  expect((await author()).rows).toMatchObject([{ sealed_text: text }]);
  expect((await partner()).rows).toEqual([]);
  // Even when the cleanup worker has not yet run, the data is no longer eligible at the deadline.
  vi.setSystemTime(new Date(deadline));
  expect((await author()).rows).toEqual([]);
});

test("a misplaced partner envelope fails closed before transport, even inside the requester's own note", async () => {
  const { t, alice, bob, coupleId } = await encryptedPair();
  const revision = newUuid();
  const text = await bob.seal("note", bob.userId, revision, "private");
  await t.run(async (ctx) => {
    await ctx.db.insert("couple_notes", {
      couple_id: coupleId, user_id: alice.userId, text, text_revision: revision,
      created_at: nowIso(),
    });
  });
  await expect(page(t, alice.userId, "couple_notes", coupleId)).rejects.toThrow();
});

test("a profile exports its personal name and revision once, without the shared copy", async () => {
  const { t, alice, bob, epoch } = await encryptedPair();
  const name_revision = newUuid();
  const sealed_display_name = await alice.seal("profile_name", alice.userId, name_revision, "My chosen name", "p");
  const shared_display_name = await alice.seal("shared_profile_name", alice.userId, sharedNameRevision(name_revision, epoch), "My chosen name");
  await t.run(async (ctx) => {
    const profile = await ctx.db.query("profiles").withIndex("by_user_id", (q) => q.eq("user_id", alice.userId)).unique();
    await ctx.db.patch(profile!._id, {
      sealed_display_name, shared_display_name, name_revision,
    });
  });
  const { rows } = await page(t, alice.userId, "profiles");
  expect(rows).toMatchObject([{ user_id: alice.userId, display_name: sealed_display_name, name_revision }]);
  const wire = JSON.stringify(rows);
  for (const hidden of ["sealed_display_name", "shared_display_name", shared_display_name]) {
    expect(wire).not.toContain(hidden);
  }
  const partner = JSON.stringify((await page(t, bob.userId, "profiles")).rows);
  for (const hidden of [name_revision, sealed_display_name, shared_display_name]) expect(partner).not.toContain(hidden);
});

test("only a live owner file gets a descriptor, the reserve operation and a media path", async () => {
  const pair = await encryptedPair();
  const { t, alice, bob } = pair;
  const { id, descriptor } = await attachProtectedFile(pair, newUuid(), "daily_answer_media");
  const shared = await alice.seal("unused", id, newUuid(), "separate transfer");
  await t.run(async (ctx) => {
    const asset = await getByUuid(ctx, "media_assets", id);
    await ctx.db.patch(asset!._id, { shared_encrypted_descriptor: shared });
  });
  const assets = () => page(t, alice.userId, "media_assets");
  const paths = () => t.query(internal.dataExport.export_media_paths, {
    user_id: alice.userId, asset_ids: [id],
  });
  const [mine] = (await assets()).rows;
  expect(mine).toMatchObject({ encrypted_descriptor: descriptor, reserved_by_client_operation_id: expect.any(String) });
  expect(JSON.stringify(mine)).not.toContain(shared);
  expect((await paths())[0]!.path).toMatch(/\.bin$/);
  expect((await page(t, bob.userId, "media_assets")).rows).toEqual([]);
  await t.run(async (ctx) => {
    const asset = await getByUuid(ctx, "media_assets", id);
    await ctx.db.patch(asset!._id, { deleted_at: nowIso(), accessibility_text: "a stale description" });
  });
  expect(await paths()).toEqual([]);
  const [tombstone] = (await assets()).rows;
  expect(tombstone!.encrypted_descriptor).toBeUndefined();
  expect(tombstone!.accessibility_text).toBeUndefined();
  expect(tombstone!.reserved_by_client_operation_id).toBeUndefined();
});

test("a jointly edited story carries a shared title and only the requester's private lines and dares", async () => {
  const { t, alice, bob, coupleId } = await encryptedPair();
  const id = newUuid();
  const titleRevision = newUuid();
  const title = await bob.seal("story_title", id, titleRevision, "a shared title");
  const lines = await Promise.all([alice, bob].map(async (author, index) => {
    const line = newUuid();
    const revision = newUuid();
    const object = id + ":" + line;
    return {
      id: line, number: index + 1, author_user_id: author.userId, revision, created_at: nowIso(),
      text: await author.seal("story_line", object, revision, "line-" + index),
      dare_word: await author.seal("story_dare", object, revision, "secret-" + index),
    };
  }));
  await t.run(async (ctx) => {
    await ctx.db.insert("story_chain_stories", {
      id, game_id: newUuid(), couple_id: coupleId, starter_user_id: alice.userId, story_number: 1,
      state: "finished", lines, title, title_revision: titleRevision, titled_by_user_id: bob.userId,
      created_at: nowIso(), updated_at: nowIso(), seen_by: [],
    });
  });
  const story = (await page(t, alice.userId, "story_chain_stories", coupleId)).rows[0]!;
  expect(story.title).toBe(title);
  expect(story.lines).toMatchObject([lines[0], { number: 2, text_included: false }]);
  const wire = JSON.stringify(story);
  expect(wire).not.toContain(lines[1]!.text);
  expect(wire).not.toContain(lines[1]!.dare_word);
  expect(wire).not.toContain(lines[1]!.revision);
});

test("the drawer alone gets an unfinished answer and the server's comparison tag never leaves storage", async () => {
  const { t, alice, bob, coupleId } = await encryptedPair();
  const id = newUuid();
  const word = await alice.seal("draw_guess_word", id, id, "sunrise");
  const tag = "ab".repeat(32);
  const move = await t.run(async (ctx) => await ctx.db.insert("game_moves", {
    id, game_id: newUuid(), couple_id: coupleId, round_number: 1, drawer_user_id: alice.userId,
    guesser_user_id: bob.userId, state: "guessing", chat_result_available: false, difficulty: "custom",
    sealed_word: word, word_tag: tag, points: 0, started_at: nowIso(), speed_bonus: 0, attempt_count: 0,
    created_at: nowIso(), updated_at: nowIso(),
  }));
  const current = async (user: string) => (await page(t, user, "game_moves", coupleId)).rows[0]!;
  const drawer = await current(alice.userId);
  expect(drawer.sealed_word).toBe(word);
  expect(drawer.word_tag).toBeUndefined();
  const guesser = await current(bob.userId);
  expect(guesser.sealed_word).toBeUndefined();
  expect(JSON.stringify(guesser)).not.toContain(tag);
  await t.run(async (ctx) => { await ctx.db.patch(move, { state: "solved", ended_at: nowIso() }); });
  const finished = await current(bob.userId);
  expect(finished.sealed_word).toBe(word);
  expect(finished.word_tag).toBeUndefined();
  const other = newUuid();
  const otherWord = await alice.seal("draw_guess_word", other, other, "a different round");
  await t.run(async (ctx) => { await ctx.db.patch(move, { sealed_word: otherWord }); });
  await expect(current(bob.userId)).rejects.toThrow();
});

test("an album hidden while the file purge is pending loses its export keys, paths and bytes immediately", async () => {
  const { t, alice, coupleId } = await encryptedPair();
  const image = await uploadAsset(t, alice, photo(coupleId));
  const { memoryId, args } = await sealedMemory(alice, { p_media_asset_ids: [image.assetId] });
  await alice.as.mutation(api.memories.create_memory, args);
  const text = await alice.seal("media_description", image.assetId, newUuid(), "a beach");
  const moderate = (moderation_status: "visible" | "rejected") => t.run(async ctx => {
    const row = await getByUuid(ctx, "media_assets", image.assetId);
    await ctx.db.patch(row!._id, { accessibility_text: text, moderation_status });
  });
  // Moderation takes the file out of the export. The author keeps their own description.
  await moderate("rejected");
  expect((await page(t, alice.userId, "media_assets")).rows[0]).toMatchObject({ accessibility_text: text });
  await moderate("visible");
  const ids = { user_id: alice.userId, asset_ids: [image.assetId] };
  expect(await t.query(internal.dataExport.export_assets, ids)).toHaveLength(1);
  await t.run(async ctx => {
    const memory = await getByUuid(ctx, "memories", memoryId);
    await ctx.db.patch(memory!._id, { deleted_at: nowIso() });
  });
  expect(await t.query(internal.dataExport.export_assets, ids)).toEqual([]);
  expect(await t.query(internal.dataExport.export_media_paths, ids)).toEqual([]);
  expect((await t.query(internal.dataExport.export_media_page, { user_id: alice.userId, cursor: null })).files).toEqual([]);
  const [asset] = (await page(t, alice.userId, "media_assets")).rows;
  expect(asset).not.toHaveProperty("encrypted_descriptor");
  expect(asset).not.toHaveProperty("accessibility_text");
});

test("an export skips chat reactions and attachments before the deleted thread's cleanup runs", async () => {
  const { t, alice, bob, coupleId } = await encryptedPair();
  const { memoryId, args } = await sealedMemory(alice, { p_media_asset_ids: [] });
  await alice.as.mutation(api.memories.create_memory, args);
  const image = await uploadAsset(t, alice, photo(coupleId, "thread_message_media", "thread_media"));
  const [message] = await alice.as.mutation(api.threads.create_memory_thread_with_message, {
    ...await sealedMediaSend(alice, `memory:${memoryId}`, [image]), p_memory_id: memoryId,
  });
  await bob.as.mutation(api.reactions.set_reaction, await sealedReaction(bob, "thread_message", message.message_id, "❤️"));
  const assets = () => t.query(internal.dataExport.export_assets, { user_id: alice.userId, asset_ids: [image.assetId] });
  expect(await assets()).toHaveLength(1);
  expect((await page(t, bob.userId, "reactions")).rows).toHaveLength(1);
  await t.run(async ctx => {
    const thread = await getByUuid(ctx, "conversation_threads", message.thread_id);
    await ctx.db.patch(thread!._id, { deleted_at: nowIso() });
  });
  expect(await assets()).toEqual([]);
  expect((await page(t, bob.userId, "reactions")).rows).toEqual([]);
});

test("only an intentionally disclosed problem screenshot can be included without a media descriptor", async () => {
  const { t, alice, coupleId } = await encryptedPair();
  const reservation = {
    ...op(), p_reserved_parent_kind: "problem_report", p_reserved_parent_id: newUuid(), p_media_type: "image",
    p_upload_purpose: "problem_report_screenshot", p_file_extension: "jpg", p_support_disclosure: true,
  };
  const [reserved] = await alice.as.mutation(api.media.create_pending_media_upload, reservation);
  const bytes = new TextEncoder().encode("selected synthetic screenshot");
  const { p_file_extension: _extension, ...finalize } = {
    ...reservation, ...op(), p_media_asset_id: reserved.media_asset_id, p_width: 100, p_height: 100,
    p_reserved_by_client_operation_id: reservation.p_client_operation_id,
    p_storage_id: await storeBlob(t, bytes, "image/jpeg"), p_bucket: reserved.bucket, p_storage_path: reserved.storage_path,
    p_byte_size: bytes.length, p_sha256_hex: await sha256Hex(bytes), p_mime_type: "image/jpeg",
  };
  await alice.as.mutation(api.media.finalize_media_upload, finalize);
  const screenshot = { assetId: reserved.media_asset_id as string };
  // A finished upload that lost its descriptor is not a file the export can carry.
  const image = await uploadAsset(t, alice, photo(coupleId));
  await t.run(async (ctx) => {
    const asset = await getByUuid(ctx, "media_assets", image.assetId);
    await ctx.db.patch(asset!._id, { encrypted_descriptor: undefined });
  });
  const result = await t.query(internal.dataExport.export_media_page, {
    user_id: alice.userId, cursor: null,
  });
  expect(result.files.map((file) => file.id)).toEqual([screenshot.assetId]);
  expect(JSON.stringify(result)).not.toContain(image.assetId);
  expect(result.skipped).toBe(1);
  const assets = (await page(t, alice.userId, "media_assets")).rows;
  const picture = assets.find(asset => asset.id === image.assetId)!;
  const report = assets.find(asset => asset.id === screenshot.assetId)!;
  expect(picture.unavailable_fields).toContain("file_metadata");
  expect(picture.sha256).toBeUndefined();
  expect(picture.storage_path).toBeUndefined();
  expect(report.sha256).toBeDefined();
});

test("a materialized drawing awaiting the owner's grant stays private and exportable to its author", async () => {
  const { t, alice, bob, coupleId } = await encryptedPair();
  const canvas_id = newUuid();
  const id = newUuid();
  const asset = newUuid();
  const sealed = await alice.seal("widget_draft_bounds", asset, asset, '{"strokeCount":7}', "p");
  const accessibilityText = await alice.seal("media_description", id, newUuid(), "my drawing", "p");
  await t.run(async (ctx) => {
    await ctx.db.insert("widget_canvases", {
      id: canvas_id, couple_id: coupleId, created_at: nowIso(), updated_at: nowIso(),
    });
    await ctx.db.insert("widget_drawing_revisions", {
      id, canvas_id, author_user_id: alice.userId, payload_media_asset_id: asset,
      format: "pkdrawing", format_version: 1, compression: "none", payload_bytes: 142, uncompressed_bytes: 142,
      bounds: { sealed, accessibilityText, x: 100 }, stroke_count: 7, point_count: 42,
      renderer_version: 1, client_decode_validated_at: nowIso(), client_renderer_version: "1",
      client_validation_version: "1", moderation_status: "visible", created_at: nowIso(), updated_at: nowIso(),
    });
  });
  const [row] = (await page(t, alice.userId, "widget_drawing_revisions")).rows;
  expect(row!.bounds).toEqual({ sealed, accessibilityText });
  expect(row!.stroke_count).toBeUndefined();
  expect(row!.point_count).toBeUndefined();
  expect((await page(t, bob.userId, "widget_drawing_revisions")).rows).toEqual([]);
});

test("a descriptor copied onto a different asset cannot enable file transfer", async () => {
  const pair = await encryptedPair();
  const { t, alice } = pair;
  const first = await attachProtectedFile(pair, newUuid(), "daily_answer_media");
  const second = await attachProtectedFile(pair, newUuid(), "daily_answer_media");
  await t.run(async (ctx) => {
    const asset = await getByUuid(ctx, "media_assets", first.id);
    await ctx.db.patch(asset!._id, { encrypted_descriptor: second.descriptor });
  });
  const rows = () => page(t, alice.userId, "media_assets");
  const paths = () => t.query(internal.dataExport.export_media_paths, {
    user_id: alice.userId, asset_ids: [first.id],
  });
  await expect(paths()).rejects.toThrow();
  await expect(rows()).rejects.toThrow();
});

test("older notification previews, reaction payloads and provider errors cannot expose private content", async () => {
  const t = newTest();
  const { first, second, coupleId } = await createCouple(t);
  const marker = "old-private-preview-" + newUuid();
  await t.run(async (ctx) => {
    const common = {
      recipient_user_id: first.userId, target_device_id: newUuid(), push_token_hash: marker,
      apns_environment: "sandbox" as const, redaction_level: "private" as const, apns_push_type: "alert" as const,
      payload_version: 1, scheduled_for: nowIso(), created_at: nowIso(),
    };
    await ctx.db.insert("notification_outbox", {
      ...common, id: newUuid(), kind: "reaction_added", title: marker, body: marker, last_error: marker,
      payload: { type: "reaction_added", couple_id: coupleId, actor_user_id: second.userId, emoji: "🚲" },
      dedupe_key: marker, apns_collapse_id: marker,
    });
    await ctx.db.insert("notification_outbox", {
      ...common, id: newUuid(), kind: "breach_notice", title: "Notice", body: "From Paeonia",
      payload: { type: "breach_notice" },
    });
  });
  const notifications = (await page(t, first.userId, "notification_outbox")).rows;
  expect(notifications).toHaveLength(2);
  const bytes = JSON.stringify(notifications);
  expect(bytes).not.toContain(marker);
  expect(bytes).not.toContain("🚲");
  expect(bytes).toContain("reaction_added");
  expect(bytes).toContain("From Paeonia");
});

test("a retired Piccante hide never appears in the other player's export", async () => {
  const { t, alice, bob, coupleId } = await encryptedPair();
  const table = "piccante_retired_hides";
  const author = () => page(t, alice.userId, table, coupleId);
  const other = () => page(t, bob.userId, table, coupleId);
  const game = newUuid();
  const revision = newUuid();
  const personal = await alice.seal("piccante_interrupted", game + ":2", revision, "hidden", "p");
  const key = await t.run(ctx => ctx.db.insert(table, {
    id: newUuid(), game_id: game, couple_id: coupleId, user_id: alice.userId, size: 4, game_number: 2,
    retired_at: nowIso(), revision, sealed_choice: personal,
  }));
  expect((await other()).rows).toEqual([]);
  expect((await author()).rows).toMatchObject([{ sealed_choice: personal, revision }]);
  expect((await other()).rows).toEqual([]);
  const sealed_chili = await alice.seal("piccante_chili", game + ":2", revision, "salt", "g");
  const sealed_note = await alice.seal("piccante_note", game + ":2", revision, "text", "g");
  await t.run(ctx => ctx.db.patch(key, { sealed_choice: undefined, sealed_chili, sealed_note }));
  expect((await author()).rows).toMatchObject([{ sealed_chili, sealed_note }]);
  expect((await other()).rows).toEqual([]);
  const wrong = await bob.seal("piccante_note", game + ":2", revision, "text", "g");
  await t.run(ctx => ctx.db.patch(key, { sealed_note: wrong }));
  await expect(author()).rejects.toThrow();
});
