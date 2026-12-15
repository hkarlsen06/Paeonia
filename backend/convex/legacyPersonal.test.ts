import { expect, test } from "vitest";
import { api } from "./_generated/api";
import { encryptedPair } from "./encryption.testHelpers";
import { getByUuid } from "./lib/db";
import { requireSealed } from "./lib/encryption";
import { newUuid } from "./lib/ids";
import { personalSources } from "./lib/legacyPersonal";
import { noImports, unsupportedImport } from "./lib/legacySource";
import { nowIso } from "./lib/time";

const dates = { created_at: "2025-07-04T18:02:03.000Z", updated_at: "2025-07-22T19:18:03.100Z" };

async function personal() {
  const { t, alice, bob, coupleId } = await encryptedPair();
  const scope = { userId: alice.userId, partnerId: bob.userId, coupleId };
  const couple = { couple_id: coupleId, ...dates };
  const messageID = newUuid();
  const storyID = newUuid();
  const noteTime = nowIso();
  const { ids, thread, asset, user } = await t.run(async ctx => {
    const user = await getByUuid(ctx, "users", alice.userId);
    const profile = await ctx.db.query("profiles").withIndex("by_user_id", q => q.eq("user_id", alice.userId)).unique();
    const member = await ctx.db.query("couple_members")
      .withIndex("by_couple_id_user_id", q => q.eq("couple_id", coupleId).eq("user_id", alice.userId)).unique();
    if (!profile || !member || !user) throw new Error("missing account fixture");
    await ctx.db.patch(user._id, { claim_display_name: "Provider" });
    await ctx.db.patch(profile._id, { display_name: "Åse", revision: 7 });
    await ctx.db.patch(member._id, { partner_nickname: "Søtnos" });
    const threadID = newUuid();
    const thread = await ctx.db.insert("conversation_threads", {
      ...couple, id: threadID, kind: "couple", created_by_user_id: bob.userId, counted_message_id: messageID,
      unread_for_user_id: bob.userId, moderation_status: "visible",
    });
    const photo = newUuid();
    const asset = await ctx.db.insert("media_assets", {
      ...couple, id: photo, owner_user_id: alice.userId, reserved_parent_kind: "story",
      reserved_parent_id: storyID, reserved_by_client_operation_id: newUuid(), bucket: "couple-media",
      expected_bucket: "couple-media", storage_path: "legacy-test", media_type: "image", expected_media_type: "image",
      upload_purpose: "story_photo", upload_status: "finalized", upload_expires_at: dates.created_at, moderation_status: "visible",
      storage_delete_status: "none", storage_delete_attempts: 0,
    });
    const ids = {
      profiles: profile._id,
      couple_members: member._id,
      thread_messages: await ctx.db.insert("thread_messages", {
        ...couple, id: messageID, thread_id: threadID, sender_user_id: alice.userId, body: "Hei 👋\n",
        edited_at: dates.updated_at, moderation_status: "visible", reply_to_message_id: newUuid(),
      }),
      reactions: await ctx.db.insert("reactions", {
        ...couple, target_kind: "thread_message", target_id: messageID, user_id: alice.userId, emoji: "💛",
      }),
      couple_notes: await ctx.db.insert("couple_notes", {
        couple_id: coupleId, user_id: alice.userId, text: "God morgen!", created_at: noteTime,
      }),
      stories: await ctx.db.insert("stories", {
        ...couple, id: storyID, author_user_id: alice.userId, media_asset_id: photo, caption: "Ved vannet", seen_at: dates.updated_at,
      }),
    };
    return { ids, thread, asset, user: user._id };
  });
  return { t, alice, bob, scope, ids, thread, user, asset, messageID, storyID };
}

test("owner imports keep signed provenance, privacy, unread state, expiry and attribution", async () => {
  const { t, alice, bob, scope, ids, thread, user, asset, messageID, storyID } = await personal();
  const partner = { userId: scope.partnerId, partnerId: scope.userId, coupleId: scope.coupleId };
  const unpaired = { userId: scope.userId, partnerId: null, coupleId: null };
  const threadBefore = await t.run(ctx => ctx.db.get(thread));
  const assetBefore = await t.run(ctx => ctx.db.get(asset));
  const cases = [
    ["profiles", "profile_name", scope.userId, "p", 320, "Åse"],
    ["couple_members", "partner_nickname", scope.coupleId, "p", 120, "Søtnos"],
    ["thread_messages", "thread_body", messageID, "s", 16_000, "Hei 👋\n"],
    ["reactions", "reaction", "thread_message:" + messageID, "s", 96, "💛"],
    ["couple_notes", "note", scope.userId, "s", 480, "God morgen!"],
    ["stories", "story_caption", storyID, "s", 800, "Ved vannet"],
  ] as const;
  for (const [table, kind, object, audience, maxBytes, value] of cases) {
    const source = personalSources[table];
    const id = ids[table];
    const revision = newUuid();
    expect((await t.run(ctx => source.scan(ctx, scope, null))).ids).toContain(id);
    if (table !== "profiles") expect(await t.run(ctx => source.scan(ctx, unpaired, null))).toEqual(noImports);
    const wire = await alice.seal(kind, object, revision, value, audience, true);
    const ordinary = await alice.seal(kind, object, revision, value, audience);
    await t.run(async ctx => {
      const before = await ctx.db.get(id);
      expect(await source.read(ctx, partner, id, revision)).toBeNull();
      if (table !== "profiles") {
        expect(await source.read(ctx, unpaired, id, revision)).toBeNull();
        expect(await source.read(ctx, { ...scope, coupleId: newUuid() }, id, revision)).toBeNull();
      }
      const edit = await source.read(ctx, table === "profiles" ? unpaired : scope, id, revision);
      if (!edit || "unsupported" in edit) throw new Error("expected readable " + table);
      expect(edit.fields).toEqual([{ kind, object, revision, value, audience, maxBytes }]);
      const expected = { userId: scope.userId, coupleId: audience === "p" ? null : scope.coupleId, ...edit.fields[0] };
      await expect(requireSealed(ctx, wire, expected)).rejects.toThrow();
      await expect(requireSealed(ctx, ordinary, { ...expected, imported: true })).rejects.toThrow();
      await requireSealed(ctx, wire, { ...expected, imported: true });
      await edit.apply(ctx, [wire]);
      const changes = {
        profiles: { display_name: undefined, sealed_display_name: wire, name_revision: revision },
        couple_members: { partner_nickname: wire, nickname_revision: revision },
        thread_messages: { body: undefined, sealed_body: wire, body_revision: revision },
        reactions: { emoji: wire, emoji_revision: revision },
        couple_notes: { text: wire, text_revision: revision },
        stories: { caption: wire, caption_revision: revision },
      };
      expect(await ctx.db.get(id)).toEqual({ ...before, ...changes[table] });
      expect(await source.read(ctx, scope, id, newUuid())).toBeNull();
    });
  }
  await t.run(async ctx => {
    expect(await ctx.db.get(user)).not.toHaveProperty("claim_display_name");
    expect(await ctx.db.get(ids.profiles)).not.toHaveProperty("shared_display_name");
    expect(await ctx.db.get(ids.profiles)).not.toHaveProperty("display_name");
    expect(await ctx.db.get(ids.thread_messages)).not.toHaveProperty("body");
    expect(await ctx.db.get(thread)).toEqual(threadBefore);
    expect(await ctx.db.get(asset)).toEqual(assetBefore);
    expect(await ctx.db.query("thread_messages").collect()).toHaveLength(1);
    expect(await ctx.db.query("reactions").collect()).toHaveLength(1);
    expect(await ctx.db.query("notification_outbox").collect()).toHaveLength(0);
    expect(await ctx.db.query("client_operations").collect()).toHaveLength(0);
  });
  const imported = expect.stringMatching(/^p1\.is\./);
  const page = await bob.as.query(api.threads.get_thread_messages, { p_thread_id: threadBefore!.id, p_limit: 10 });
  expect(page.messages).toMatchObject([{ message_id: messageID, body: imported, reactions: [{ emoji: imported }] }]);
  expect(await bob.as.query(api.threads.get_conversation_threads, {})).toMatchObject([{
    last_message_id: messageID, last_message_body: imported,
  }]);
  expect((await bob.as.query(api.reactions.get_reactions, {})).reactions).toEqual([]);
  expect(await bob.as.query(api.stories.get_stories, {})).toMatchObject({
    stories: [{ caption: imported }], notes: [{ text: imported }],
  });
});

test("deleted, moderated and view-once messages cannot be imported directly or through reactions", async () => {
  const { t, scope, ids, thread } = await personal();
  await t.run(async ctx => {
    const check = async () => {
      for (const table of ["reactions", "thread_messages"] as const) {
        expect(await personalSources[table].read(ctx, scope, ids[table], newUuid())).toBeNull();
      }
    };
    for (const view_once of ["unopened", "opened", "expired"] as const) {
      await ctx.db.patch(ids.thread_messages, { view_once });
      await check();
    }
    await ctx.db.patch(ids.thread_messages, { view_once: undefined, moderation_status: "hidden" });
    await check();
    await ctx.db.patch(ids.thread_messages, { moderation_status: "visible", deleted_at: dates.updated_at });
    await check();
    await ctx.db.patch(ids.thread_messages, { deleted_at: undefined });
    await ctx.db.patch(thread, { moderation_status: "pending_review" });
    await check();
    await ctx.db.patch(thread, { moderation_status: "visible", kind: "memory" });
    await check(); // A missing subject cannot authorize a message.
    await ctx.db.patch(thread, { kind: "couple", couple_id: newUuid() });
    await check();
  });
});

test("stale grants, provider-only names, expired notes, deleted stories and hidden media are ineligible", async () => {
  const { t, scope, ids, asset, storyID } = await personal();
  await t.run(async ctx => {
    await ctx.db.patch(ids.profiles, { display_name: undefined });
    expect(await personalSources.profiles.read(ctx, scope, ids.profiles, newUuid())).toBeNull();
    await ctx.db.patch(ids.couple_notes, { created_at: new Date(Date.now() - 24 * 3_600_000).toISOString() });
    expect(await personalSources.couple_notes.read(ctx, scope, ids.couple_notes, newUuid())).toBeNull();
    await ctx.db.patch(ids.reactions, { target_kind: "story", target_id: storyID });
    await ctx.db.patch(asset, { moderation_status: "removed" });
    for (const table of ["stories", "reactions"] as const) {
      expect(await personalSources[table].read(ctx, scope, ids[table], newUuid())).toBeNull();
    }
    await ctx.db.patch(asset, { moderation_status: "visible" });
    await ctx.db.patch(ids.stories, { deleted_at: dates.updated_at });
    for (const table of ["stories", "reactions"] as const) {
      expect(await personalSources[table].read(ctx, scope, ids[table], newUuid())).toBeNull();
    }
    await ctx.db.patch(ids.stories, { deleted_at: undefined });
    await ctx.db.patch(ids.couple_notes, { created_at: nowIso() });
    await ctx.db.patch(ids.couple_members, { status: "left", left_at: nowIso() });
    for (const table of Object.keys(ids) as (keyof typeof ids)[]) {
      expect(await personalSources[table].read(ctx, scope, ids[table], newUuid())).toBeNull();
    }
  });
});

test("oversized names, bodies, invalid emoji and unrepresentable story text are counted without truncation", async () => {
  const { t, scope, ids } = await personal();
  await t.run(async ctx => {
    await ctx.db.patch(ids.profiles, { display_name: "p".repeat(81) });
    await ctx.db.patch(ids.couple_members, { partner_nickname: "n".repeat(31) });
    await ctx.db.patch(ids.thread_messages, { body: "👋".repeat(4001) });
    await ctx.db.patch(ids.reactions, { emoji: "xx" });
    await ctx.db.patch(ids.couple_notes, { text: "X".repeat(61) });
    await ctx.db.patch(ids.stories, { caption: "X".repeat(101) });
    for (const table of Object.keys(ids) as (keyof typeof ids)[]) {
      const before = await ctx.db.get(ids[table]);
      expect(await personalSources[table].read(ctx, scope, ids[table], newUuid())).toEqual(unsupportedImport);
      expect(await ctx.db.get(ids[table])).toEqual(before);
    }
  });
});

test("a prefix alone cannot cause saved text to be silently skipped as ciphertext", async () => {
  const { t, scope, ids } = await personal();
  await t.run(async ctx => {
    const raw = "p1. legacy text";
    await ctx.db.patch(ids.profiles, { display_name: raw });
    await ctx.db.patch(ids.couple_members, { partner_nickname: raw });
    await ctx.db.patch(ids.thread_messages, { body: raw });
    await ctx.db.patch(ids.reactions, { emoji: raw });
    await ctx.db.patch(ids.couple_notes, { text: raw });
    await ctx.db.patch(ids.stories, { caption: raw });
    for (const table of Object.keys(ids) as (keyof typeof ids)[]) {
      expect(await personalSources[table].read(ctx, scope, ids[table], newUuid())).toEqual(unsupportedImport);
    }
  });
});

test("daily answer reactions track both people's visibility and the active question round", async () => {
  const { t, scope, ids } = await personal();
  await t.run(async ctx => {
    const instance_id = newUuid();
    const question = await ctx.db.insert("daily_question_instances", {
      id: instance_id, couple_id: scope.coupleId, question_id: newUuid(), question_version_id: newUuid(),
      status: "active", created_at: dates.created_at,
    });
    const target_id = newUuid();
    await ctx.db.insert("daily_question_answers", {
      id: target_id, instance_id, user_id: scope.partnerId, moderation_status: "visible", ...dates,
    });
    await ctx.db.patch(ids.reactions, { target_kind: "daily_answer", target_id });
    const read = () => personalSources.reactions.read(ctx, scope, ids.reactions, newUuid());
    expect(await read()).toBeNull();
    const own = await ctx.db.insert("daily_question_answers", {
      id: newUuid(), instance_id, user_id: scope.userId, moderation_status: "visible", ...dates,
    });
    expect(await read()).toMatchObject({ fields: [{ object: "daily_answer:" + target_id }] });
    await ctx.db.patch(own, { moderation_status: "hidden" });
    expect(await read()).toBeNull();
    await ctx.db.patch(own, { moderation_status: "visible" });
    await ctx.db.patch(question, { status: "shuffled" });
    expect(await read()).toBeNull();
  });
});

test("each game reaction requires a result already available to this couple", async () => {
  const { t, scope, ids } = await personal();
  await t.run(async ctx => {
    const couple = { couple_id: scope.coupleId, ...dates };
    const id = newUuid();
    const move = await ctx.db.insert("game_moves", {
      ...couple, id, game_id: newUuid(), round_number: 1, drawer_user_id: scope.partnerId, guesser_user_id: scope.userId,
      state: "guessing", chat_result_available: false, difficulty: "easy", points: 0, started_at: dates.created_at,
      speed_bonus: 0, attempt_count: 0,
    });
    const figure = await ctx.db.insert("exquisite_corpse_figures", {
      ...couple, id, game_id: newUuid(), number: 1, starter_user_id: scope.partnerId,
    });
    const story = await ctx.db.insert("story_chain_stories", {
      ...couple, id, game_id: newUuid(), story_number: 1, starter_user_id: scope.partnerId, lines: [], state: "titling", seen_by: [],
    });
    const targets = ["draw_and_guess_round", "exquisite_corpse_figure", "story_chain_story"] as const;
    const read = async (target_kind: typeof targets[number]) => {
      await ctx.db.patch(ids.reactions, { target_kind, target_id: id });
      return personalSources.reactions.read(ctx, scope, ids.reactions, newUuid());
    };
    for (const target of targets) expect(await read(target)).toBeNull();
    await ctx.db.patch(move, { state: "solved", ended_at: dates.updated_at });
    await ctx.db.patch(figure, { finished_at: dates.updated_at });
    await ctx.db.patch(story, { state: "finished", finished_at: dates.updated_at });
    for (const target of targets) expect(await read(target)).toMatchObject({ fields: [{ object: target + ":" + id }] });
    for (const key of [story, figure, move]) await ctx.db.patch(key, { couple_id: newUuid() });
    for (const target of targets) expect(await read(target)).toBeNull();
  });
});

test("a drawing reaction requires a live canvas and a memory reaction requires a visible memory", async () => {
  const { t, scope, ids } = await personal();
  await t.run(async ctx => {
    const couple = { couple_id: scope.coupleId, ...dates };
    const read = () => personalSources.reactions.read(ctx, scope, ids.reactions, newUuid());
    const id = newUuid();
    const canvas_id = newUuid();
    const canvas = await ctx.db.insert("widget_canvases", { ...couple, id: canvas_id });
    await ctx.db.insert("widget_drawing_revisions", {
      ...dates, id, canvas_id, author_user_id: scope.partnerId, format: "pkdrawing", format_version: 1,
      payload_media_asset_id: newUuid(), payload_bytes: 40, uncompressed_bytes: 40, compression: "none",
      renderer_version: 1, client_decode_validated_at: dates.created_at, client_renderer_version: "1",
      client_validation_version: "1", moderation_status: "visible",
    });
    await ctx.db.patch(ids.reactions, { target_kind: "widget_drawing", target_id: id });
    expect(await read()).toMatchObject({ fields: [{ object: "widget_drawing:" + id }] });
    await ctx.db.patch(canvas, { deleted_at: dates.updated_at });
    expect(await read()).toBeNull();
    const memory = await ctx.db.insert("memories", {
      ...couple, id, title: "Juli", memory_date: "2025-07-04", created_by_user_id: scope.partnerId,
      last_edited_by_user_id: scope.partnerId, revision: 1, moderation_status: "visible",
    });
    await ctx.db.patch(ids.reactions, { target_kind: "memory", target_id: id });
    expect(await read()).toMatchObject({ fields: [{ object: "memory:" + id }] });
    await ctx.db.patch(memory, { moderation_status: "hidden" });
    expect(await read()).toBeNull();
  });
});
