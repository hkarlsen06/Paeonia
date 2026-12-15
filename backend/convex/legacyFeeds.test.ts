import { expect, test } from "vitest";
import { api } from "./_generated/api";
import { answeredRound, answerIdOf, seedQuestion } from "./dailyChat.setup";
import { encryptedPair } from "./encryption.testHelpers";
import { mediaFixture, prepareMigration } from "./legacyMedia.testing";
import { getByUuid } from "./lib/db";
import { encryptionAccount } from "./lib/encryption";
import { newUuid } from "./lib/ids";
import { dailySources } from "./lib/legacyDaily";
import { nowIso } from "./lib/time";
import { makeAsset } from "./reports.fixtures";
import { createCouple, newTest } from "./test.setup";

const old = "PRE-ENROLLMENT " + newUuid();
const previous = "2025-09-05T08:00:00.000Z";
const later = "2025-09-05T09:00:00.000Z";

/** Alice completed her import. Bob still has a legitimate path to import his original rows. */
async function duringImport() {
  const pair = await encryptedPair();
  const { t, alice, bob, coupleId, epoch } = pair;
  await t.run(async ctx => {
    const a = await encryptionAccount(ctx, alice.userId);
    const b = await encryptionAccount(ctx, bob.userId);
    await ctx.db.patch(a!._id, { import_phase: "complete" });
    await ctx.db.patch(b!._id, { import_phase: "offered" });
  });
  async function proof(route: string) {
    const prefix = ["read1", alice.userId, alice.archiveId, alice.deviceId, coupleId, epoch, route].join(".");
    return { p_reader: prefix + "." + await alice.device.sign(prefix) };
  }
  return { ...pair, proof };
}

test("an enrolled chat keeps the cursor across an unimported last message and removes legacy emoji", async () => {
  const { t, alice, bob, coupleId, proof } = await duringImport();
  const thread = newUuid(), current = newUuid(), pending = newUuid();
  const body = await alice.seal("thread_body", current, current, "current");
  const dates = { created_at: previous, updated_at: previous };
  const visibility = { ...dates, couple_id: coupleId, moderation_status: "visible" as const };
  const source = await t.run(async ctx => {
    await ctx.db.insert("conversation_threads", {
      ...visibility, kind: "couple", id: thread, created_by_user_id: alice.userId,
    });
    await ctx.db.insert("thread_messages", {
      ...visibility, id: current, thread_id: thread, sender_user_id: alice.userId, sealed_body: body, body_revision: current,
    });
    await ctx.db.insert("reactions", {
      ...dates, couple_id: coupleId, target_kind: "thread_message", target_id: current, user_id: bob.userId, emoji: "💛",
    });
    return ctx.db.insert("thread_messages", {
      ...visibility, id: pending, thread_id: thread, sender_user_id: bob.userId, created_at: later, body: old,
    });
  });
  const args = { p_thread_id: thread, p_limit: 1, ...await proof("threads:get_thread_messages") };
  const head = await alice.as.query(api.threads.get_thread_messages, args);
  const next = await alice.as.query(api.threads.get_thread_messages, {
    ...args, p_before_created_at: later, p_before_message_id: pending,
  });
  const conversations = await alice.as.query(api.threads.get_conversation_threads, await proof("threads:get_conversation_threads"));
  const partner = await bob.as.query(api.threads.get_thread_messages, { p_thread_id: thread, p_limit: 20 });
  const wire = JSON.stringify([head, next, conversations, partner]);
  expect(wire).not.toContain(old);
  expect(wire).not.toContain("💛");
  expect(head).toMatchObject({ has_more: true, messages: [{ message_id: pending, legacy_withheld: true, body: null }] });
  expect(next).toMatchObject({ has_more: false, messages: [{ message_id: current, body, body_revision: current, reactions: [] }] });
  expect(conversations).toMatchObject([{ thread_id: thread, last_message_id: pending, last_message_body: null, legacy_withheld: true }]);
  expect((await t.run(ctx => ctx.db.get(source)))?.body).toBe(old);

  // A completed import must become readable on the same query without purging the other author's page.
  const revision = newUuid();
  const imported = await bob.seal("thread_body", pending, revision, old, "s", true);
  await t.run(ctx => ctx.db.patch(source, { body: undefined, sealed_body: imported, body_revision: revision }));
  const after = await alice.as.query(api.threads.get_thread_messages, args);
  expect(after.messages[0]).toMatchObject({ message_id: pending, body: imported, body_revision: revision });
  expect(after.messages[0]).not.toHaveProperty("legacy_withheld");

  // A pre-enrollment single-use item cannot be reissued as a regular photo.
  await t.run(ctx => ctx.db.patch(source, {
    sealed_body: undefined, body_revision: undefined, view_once: "unopened",
  }));
  expect((await alice.as.query(api.threads.get_thread_messages, args)).messages[0]).toMatchObject({
    message_id: pending, legacy_withheld: true, media: [], body: null,
  });
});

test("the first enrollment switches both readers, even before the partner has a device or the couple has a key", async () => {
  const t = newTest();
  const couple = await createCouple(t);
  const { first, second } = couple;
  const question = await seedQuestion(t);
  const hidden = await answeredRound(t, couple, question, {
    at: previous, answeredBy: [second], texts: { [second.userId]: old },
  });
  const visible = await answeredRound(t, couple, question, {
    texts: { [first.userId]: old, [second.userId]: old },
  });
  const theirAnswer = await answerIdOf(t, visible, second);
  await t.run(async ctx => {
    const labels = await ctx.db.query("question_version_localizations").collect();
    for (const label of labels) {
      await ctx.db.patch(label._id, { option_a: "Sea " + label.locale, option_b: "Mountains " + label.locale });
    }
    await ctx.db.insert("question_answer_kinds", {
      question_version_id: question.versionId, answer_kind: "either_or", created_at: nowIso(),
    });
    await ctx.db.insert("daily_answer_option_choice", { answer_id: theirAnswer, option: "b" });
  });
  await first.as.mutation(api.favorites.set_favorite, {
    p_kind: "daily_answer", p_target_id: theirAnswer, p_favorited: true,
  });
  const summary = () => first.as.query(api.favorites.get_favorite_summaries, {
    p_items: [{ kind: "daily_answer", target_id: theirAnswer }],
  });
  const read = (user: typeof first) => user.as.query(api.dailyQuestionChat.get_daily_question_chat, {
    p_couple_id: couple.coupleId, p_question_id: question.id,
  });
  // The unreleased TestFlight environment still supports two legacy readers.
  expect((await read(first)).answer_details.filter(row => row.instance_id === visible)).toMatchObject([
    { text_body: old }, { text_body: old },
  ]);
  expect(await summary()).toMatchObject([{ summary: { option_en: "Mountains en", option_nb: "Mountains nb" } }]);
  await t.run(ctx => ctx.db.insert("encryption_accounts", {
    user_id: first.userId, archive_id: newUuid(), signing_key: "test", agreement_key: "test",
    generation: 1, predecessor: "-", backup: "test", signature: "test", created_at: nowIso(),
  }));
  expect(await summary()).toMatchObject([{ summary: {
    answer_text: null, option_en: null, option_nb: null, legacy_withheld: true,
  } }]);
  for (const user of [first, second]) {
    const result = await read(user);
    expect(JSON.stringify(result)).not.toContain(old);
    const answers = result.answer_details.filter(row => row.instance_id === visible);
    expect(answers).toHaveLength(2);
    for (const answer of answers) {
      expect(answer).toMatchObject({ text_body: null, selected_option: null, legacy_withheld: true, can_view_answer: true });
    }
    const ownOnly = result.answer_details.find(row => row.instance_id === hidden);
    if (user === first) {
      expect(ownOnly).toMatchObject({ can_view_answer: false, text_body: null });
      expect(ownOnly).not.toHaveProperty("legacy_withheld");
    } else {
      expect(ownOnly).toMatchObject({ can_view_answer: true, text_body: null, legacy_withheld: true });
    }
  }
});

test("daily history, today, favorites and the question chat withhold only the unimported answer", async () => {
  const { t, alice, bob, coupleId, pairId, proof } = await duringImport();
  const question = await seedQuestion(t);
  const instance = await answeredRound(t, { first: alice, second: bob, coupleId, pairId }, question, {
    texts: { [alice.userId]: "mine", [bob.userId]: old },
  });
  const mine = await answerIdOf(t, instance, alice);
  const theirs = await answerIdOf(t, instance, bob);
  const revision = newUuid();
  const sealed = await alice.seal("daily_text", mine + ":" + instance, revision, "mine", "g", true);
  await t.run(async ctx => {
    const answer = await getByUuid(ctx, "daily_question_answers", mine);
    const scope = { userId: alice.userId, partnerId: bob.userId, coupleId };
    const edit = await dailySources.daily_question_answers.read(ctx, scope, answer!._id, revision);
    if (!edit || "unsupported" in edit) throw new Error("missing daily import");
    await edit.apply(ctx, [sealed]);
    await ctx.db.insert("reactions", {
      couple_id: coupleId, target_kind: "daily_answer", target_id: mine, user_id: bob.userId,
      emoji: "💛", created_at: previous, updated_at: previous,
    });
  });
  const today = await alice.as.query(api.daily.get_today_daily_challenge_snapshot, await proof("daily:get_today_daily_challenge_snapshot"));
  const history = await alice.as.query(api.daily.get_daily_answer_history_details, {});
  const chat = await alice.as.query(api.dailyQuestionChat.get_daily_question_chat, { p_couple_id: coupleId, p_question_id: question.id });
  await alice.as.mutation(api.favorites.set_favorite, { p_kind: "daily_answer", p_target_id: theirs, p_favorited: true });
  const favorites = await alice.as.query(api.favorites.get_favorite_summaries, {
    p_items: [{ kind: "daily_answer", target_id: theirs }],
  });
  const lookBack = await alice.as.query(api.lookBack.get_look_back, {
    p_now: new Date(Date.now() + 100 * 86_400_000).toISOString(),
  });
  expect(JSON.stringify([today, history, chat, favorites, lookBack])).not.toContain(old);
  expect(lookBack.item?.question).toMatchObject({
    own_answer: { text: sealed, answer_revision: revision },
    partner_answer: { text: null, selected_user_id: null, legacy_withheld: true },
  });
  for (const rows of [today[0].answer_details, history.rows, chat.answer_details]) {
    expect(rows.find(row => row.answer_id === mine)).toMatchObject({ text_body: sealed, answer_revision: revision });
    expect(rows.find(row => row.answer_id === theirs)).toMatchObject({
      text_body: null, can_view_answer: true, legacy_withheld: true, media_asset_ids: [],
    });
  }
  expect(chat.reactions).toEqual([]);
  expect(favorites).toMatchObject([{ summary: { answer_text: null, legacy_withheld: true } }]);
});

test("legacy private notes and locations never ride a sealed memory or plan page", async () => {
  const { t, alice, bob, coupleId, pairId, proof } = await duringImport();
  const first = newUuid(), second = newUuid(), revision = newUuid();
  const title = await alice.seal("memory_title", first, revision, "newer");
  const original = await alice.seal("memory_title", second, revision, "imported", "s", true);
  const dates = { created_at: previous, updated_at: later };
  const edited = { ...dates, couple_id: coupleId, created_by_user_id: bob.userId, last_edited_by_user_id: alice.userId };
  const memory = { ...edited, memory_date: "2025-12-01", moderation_status: "visible" as const, revision: 2 };
  const item = newUuid();
  const sealed = await alice.seal("together_item", item, item, "item");
  const media = await makeAsset(t, { first: alice, second: bob, coupleId, pairId });
  await t.run(async ctx => {
    await ctx.db.insert("memories", { ...memory, id: first, title, title_revision: revision });
    const asset = await getByUuid(ctx, "media_assets", media.id);
    await ctx.db.patch(asset!._id, { width: 1043, height: 763 });
    await ctx.db.insert("memory_media", {
      ...dates, id: asset!.reserved_parent_id, memory_id: first, media_asset_id: media.id,
      owner_user_id: alice.userId, sort_order: 0, moderation_status: "visible",
    });
    await ctx.db.insert("memories", { ...memory, id: second, title: original, title_revision: revision });
    await ctx.db.insert("memories", { ...memory, id: newUuid(), title: old });
    await ctx.db.insert("memory_notes", {
      ...dates, id: newUuid(), memory_id: second, user_id: bob.userId, body: old, revision: 1, moderation_status: "visible",
    });
    await ctx.db.insert("visits", {
      ...edited, id: newUuid(), start_date: "2025-04-10", end_date: "2025-04-15", together_from: "2025-04-10",
      first_day_set_at: previous, place: { name: old, latitude: 31.123452, longitude: 32.178043 },
    });
    for (const [id, value] of [[item, sealed], [newUuid(), "p1." + old]]) {
      await ctx.db.insert("together_list_items", {
        ...dates, couple_id: coupleId, id, title: value, added_by_user_id: alice.userId, last_edited_by_user_id: bob.userId,
      });
    }
    await ctx.db.insert("countdowns", {
      ...edited, id: newUuid(), title: old, target_date: "2027-03-01", repeats: "yearly",
    });
    await ctx.db.insert("call_plans", {
      ...dates, id: newUuid(), couple_id: coupleId, title: old, repeat: "weekly", local_time: "18:40",
      time_zone_id: "Europe/Oslo", weekday: 5, skipped_dates: [], created_by_user_id: bob.userId,
      saved_by_user_id: bob.userId, revision: 1,
    });
    await ctx.db.insert("reactions", {
      ...dates, couple_id: coupleId, target_kind: "memory", target_id: first, user_id: bob.userId, emoji: "💛",
    });
  });
  const rows = await alice.as.query(api.memories.get_memories, await proof("memories:get_memories"));
  const reader = await proof("memories:get_memory");
  for (const row of rows) {
    const single = await alice.as.query(api.memories.get_memory, { ...reader, p_memory_id: row.memory_id });
    expect(single).toEqual(row);
  }
  await expect(alice.as.query(api.memories.get_memory, {
    ...await proof("memories:get_memories"), p_memory_id: first,
  })).rejects.toThrow();
  const visits = await alice.as.query(api.visits.get_visits, await proof("visits:get_visits"));
  const calls = await alice.as.query(api.callPlans.get_call_plans, await proof("callPlans:get_call_plans"));
  const datesPage = await alice.as.query(api.countdowns.get_countdowns, await proof("countdowns:get_countdowns"));
  const reactions = await alice.as.query(api.reactions.get_reactions, await proof("reactions:get_reactions"));
  const wire = JSON.stringify([rows, visits, calls, datesPage, reactions]);
  expect(wire).not.toContain(old);
  expect(wire).not.toContain("31.123452");
  expect(wire).not.toContain("💛");
  expect(rows).toHaveLength(3);
  expect(rows.find(row => row.memory_id === first)).toMatchObject({
    title, title_revision: revision, memory_media_states: [{
      media_asset_id: media.id, mime_type: null, width: null, height: null, duration_ms: null,
    }],
  });
  const mixed = rows.find(row => row.memory_id === second);
  expect(mixed).toMatchObject({ title: null, partner_note_body: null, legacy_withheld: true });
  expect(mixed).not.toHaveProperty("title_revision");
  expect(visits.visits).toMatchObject([{ place: null, legacy_withheld: true }]);
  expect(visits.items.find(row => row.id === item)).toMatchObject({ title: sealed });
  expect(visits.items.find(row => row.id !== item)).toMatchObject({ title: null, legacy_withheld: true });
  expect(calls.plans).toMatchObject([{ title: null, legacy_withheld: true }]);
  expect(datesPage.countdowns).toMatchObject([{ title: null, legacy_withheld: true }]);
  expect(reactions.reactions).toMatchObject([{ target_id: first, emoji: null }]);
});

test("unopened letters keep their original embargo through enrollment", async () => {
  const { t, alice, bob, coupleId } = await duringImport();
  const now = nowIso();
  const ids = { sealed: newUuid(), delivered: newUuid(), opened: newUuid() };
  await t.run(async ctx => {
    for (const state of ["sealed", "delivered", "opened"] as const) {
      await ctx.db.insert("letters", {
        id: ids[state], author_user_id: bob.userId, recipient_user_id: alice.userId, couple_id: coupleId,
        template_key: "thank_you", body: old, moderation_status: "visible",
        state, delivery_kind: "now", deliver_at: now, waits_since: now, created_at: now,
        delivered_at: state === "sealed" ? undefined : now, opened_at: state === "opened" ? now : undefined,
      });
    }
  });
  const recipient = await alice.as.query(api.letters.get_letters, {});
  const author = await bob.as.query(api.letters.get_letters, {});
  expect(JSON.stringify([recipient, author])).not.toContain(old);
  expect(JSON.stringify(recipient)).not.toContain(ids.sealed);
  expect(recipient.waiting).toMatchObject([{ id: ids.delivered, body: null, template_key: null, created_at: null }]);
  expect(recipient.waiting[0]).not.toHaveProperty("legacy_withheld");
  const opened = recipient.received.letters.find(item => item.id === ids.opened);
  expect(opened).toMatchObject({ legacy_withheld: true, body: null, template_key: null });
  expect(author.sent.letters).toHaveLength(3);
  for (const item of author.sent.letters) expect(item).toMatchObject({ legacy_withheld: true, body: null, template_key: null });
});

test("a drawing's cursor survives while its legacy geometry and derived cards wait for the same import", async () => {
  const f = await prepareMigration("widget");
  const revision = await f.t.run(ctx => getByUuid(ctx, "widget_drawing_revisions", f.parent));
  const canvas = () => f.bob.as.query(api.widget.get_widget_canvas, {});
  const history = () => f.bob.as.query(api.widget.get_widget_drawing_revisions, { p_canvas_id: revision!.canvas_id });
  const favorite = { kind: "widget_drawing" as const, target_id: f.parent };
  await f.bob.as.mutation(api.favorites.set_favorite, { p_kind: favorite.kind, p_target_id: f.parent, p_favorited: true });
  const saved = () => f.bob.as.query(api.favorites.get_favorite_summaries, { p_items: [favorite] });
  const lookBack = () => f.bob.as.query(api.lookBack.get_look_back, {
    p_now: new Date(Date.parse(f.date) + 100 * 86_400_000).toISOString(),
  });
  const [head] = await canvas();
  const [past] = await history();
  expect(head).toMatchObject({
    canvas_id: revision!.canvas_id, active_revision_id: f.parent, payload_media_asset_id: null, legacy_withheld: true,
  });
  expect(past).toMatchObject({ revision_id: f.parent, created_at: f.date, payload_media_asset_id: null, legacy_withheld: true });
  for (const row of [head, past]) {
    expect(row).not.toHaveProperty("bounds");
    expect(row).not.toHaveProperty("payload_storage_path");
    expect(row).not.toHaveProperty("stroke_count");
    expect(JSON.stringify(row)).not.toContain(f.description);
  }
  expect(await saved()).toEqual([]);
  expect((await lookBack()).item).toBeNull();

  await f.stage();
  await f.commit(await f.readback());
  const bounds = { sealed: f.envelopes.sealed_bounds, accessibilityText: f.envelopes.accessibility_text };
  expect(await canvas()).toMatchObject([{ payload_media_asset_id: f.id, bounds }]);
  expect(await history()).toMatchObject([{ created_at: f.date, revision_id: f.parent, bounds }]);
  expect(await saved()).toMatchObject([{ target_id: f.parent, summary: { bounds } }]);
  expect((await lookBack()).item).toMatchObject({ drawing: { revision_id: f.parent, bounds } });
  await f.t.run(ctx => ctx.db.patch(revision!._id, { moderation_status: "hidden" }));
  for (const row of [...await canvas(), ...await history()]) {
    expect(row.payload_media_asset_id).toBeNull();
    expect(row).not.toHaveProperty("legacy_withheld");
  }
});

test("a widget photo and a chat attachment use their protected descriptors only after import", async () => {
  const photo = await prepareMigration("widgetPhoto");
  const own = () => photo.alice.as.query(api.widgetPhotos.get_widget_photos, {});
  const partner = () => photo.bob.as.query(api.widgetPhotos.get_widget_photos, {});
  expect((await own()).from_me).toBeNull();
  expect((await partner()).from_partner).toBeNull();
  await photo.stage();
  await photo.commit(await photo.readback());
  const encrypted = { encrypted_media: { encrypted_descriptor: photo.envelopes.encrypted_descriptor } };
  expect((await own()).from_me).toMatchObject(encrypted);
  expect((await partner()).from_partner).toMatchObject(encrypted);

  const chat = await prepareMigration("chat");
  const thread = await chat.t.run(ctx => ctx.db.query("conversation_threads").unique());
  const messages = () => chat.bob.as.query(api.threads.get_thread_messages, { p_thread_id: thread!.id, p_limit: 10 });
  const before = await messages();
  expect(before.messages).toMatchObject([{ message_id: chat.parent, legacy_withheld: true, media_asset_ids: [], media: [] }]);
  expect(JSON.stringify(before)).not.toContain(chat.description);
  await chat.stage();
  await chat.commit(await chat.readback());
  const after = await messages();
  expect(after.messages).toMatchObject([{
    message_id: chat.parent, media_asset_ids: [chat.id],
    media: [{ accessibility_text: chat.envelopes.accessibility_text, encrypted_media: {
      encrypted_descriptor: chat.envelopes.encrypted_descriptor,
    } }],
  }]);
});

test("an excluded view-once photo preserves its gate and never exposes the original file metadata", async () => {
  const f = await mediaFixture("viewOnce");
  const thread = await f.t.run(ctx => ctx.db.query("conversation_threads").unique());
  const page = await f.bob.as.query(api.threads.get_thread_messages, { p_thread_id: thread!.id, p_limit: 10 });
  expect(page.messages).toMatchObject([{
    message_id: f.parent, view_once: "unopened", media_asset_ids: [f.id], legacy_withheld: true,
    media: [{ media_asset_id: f.id, mime_type: null, width: null, height: null, duration_ms: null, accessibility_text: null }],
  }]);
  expect(page.messages[0].media[0]).not.toHaveProperty("encrypted_media");
  expect(JSON.stringify(page)).not.toContain(f.description);
  await expect(f.bob.as.mutation(api.media.get_media_signed_url, {
    p_media_asset_id: f.id,
  })).rejects.toThrow(/42501/);
});
