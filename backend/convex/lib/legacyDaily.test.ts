import { afterEach, beforeEach, expect, test, vi } from "vitest";
import { api } from "../_generated/api";
import { answerDetails, currentQuestionFor, insertAnswerAsset, seedCatalog } from "../daily.setup";
import { encryptedPair } from "../encryption.testHelpers";
import { failure, op, setMediaEnv, uploadAsset } from "../media.testing";
import { protectedUpload } from "../mediaEncryption.testing";
import { createSignedInUser, grantLifetime, newTest, type TestConvex } from "../test.setup";
import { sha256Hex } from "./crypto";
import { getByUuid } from "./db";
import { requireSealed } from "./encryption";
import { FIRST_DAY_QUESTION_KEY, materializeFirstDayDrafts } from "./firstDay";
import { newUuid } from "./ids";
import { dailySources } from "./legacyDaily";
import { noImports, unsupportedImport, type ImportScope, type LegacySource } from "./legacySource";
import { nowIso } from "./time";

const { daily_question_answers: answers, first_day_drafts: drafts, letters } = dailySources;

beforeEach(() => {
  setMediaEnv();
  vi.stubEnv("INVITE_CODE_PEPPER", "synthetic-first-day-pairing-test-key");
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-10-10T12:00:00.000Z"));
});
afterEach(() => { vi.useRealTimers(); vi.unstubAllEnvs(); });

async function setup() {
  const pair = await encryptedPair();
  const scope = { userId: pair.alice.userId, partnerId: pair.bob.userId, coupleId: pair.coupleId };
  return {
    ...pair, scope, other: { ...scope, userId: scope.partnerId, partnerId: scope.userId },
    personal: { userId: scope.userId, partnerId: null, coupleId: null },
  };
}

type Fixture = Awaited<ReturnType<typeof setup>>;

function read(t: TestConvex, source: LegacySource, scope: ImportScope, id: string, revision = newUuid()) {
  return t.run(async ctx => {
    const result = await source.read(ctx, scope, id, revision);
    return result && "fields" in result ? result.fields : result;
  });
}

async function migrate(fixture: Fixture, source: LegacySource, key: string, scope: ImportScope = fixture.scope) {
  const { t, alice } = fixture;
  const revision = newUuid();
  const fields = await read(t, source, scope, key, revision);
  if (!Array.isArray(fields)) throw new Error("Expected an eligible source");
  const wires = await Promise.all(fields.map(f => alice.seal(f.kind, f.object, f.revision, f.value, f.audience, true)));
  await t.run(async ctx => {
    const edit = await source.read(ctx, scope, key, revision);
    if (!edit || !("fields" in edit)) throw new Error("Source changed");
    expect(edit.fields).toEqual(fields);
    for (const [index, f] of edit.fields.entries()) {
      await requireSealed(ctx, wires[index], {
        userId: scope.userId, coupleId: f.audience === "p" ? null : scope.coupleId,
        kind: f.kind, object: f.object, revision: f.revision, audience: f.audience, maxBytes: f.maxBytes, imported: true,
      });
    }
    await edit.apply(ctx, wires);
  });
  expect(await read(t, source, scope, key)).toBeNull();
  return { fields, wires, revision };
}

async function dailyFixture() {
  const fixture = await setup();
  const { t, alice, scope } = fixture;
  await seedCatalog(t, [{ key: "question", kinds: ["text", "partner_choice"] }]);
  await alice.as.mutation(api.daily.start_daily_challenge_snapshot, op());
  const instance = await currentQuestionFor(t, alice.userId);
  const id = newUuid();
  const now = nowIso();
  const key = await t.run(ctx => ctx.db.insert("daily_question_answers", {
    id, instance_id: instance.id, user_id: scope.userId, created_at: now, updated_at: now, moderation_status: "visible",
  }));
  return { ...fixture, key, instance, id, now };
}

test("daily answer imports the owner's text, pick and one attachment description without releasing them", async () => {
  const fixture = await dailyFixture();
  const { t, alice, bob, scope, key, instance, id, now, other, personal } = fixture;
  const asset = await insertAnswerAsset(t, { ownerUserId: alice.userId, coupleId: scope.coupleId, answerId: id });
  await t.run(async ctx => {
    await ctx.db.insert("daily_answer_text", { answer_id: id, couple_id: scope.coupleId, body: "\u0085text🌺\u200b" });
    await ctx.db.insert("daily_answer_partner_choice", { answer_id: id, selected_user_id: bob.userId });
    await ctx.db.insert("daily_answer_media", { answer_id: id, media_asset_id: asset, sort_order: 1 });
    await ctx.db.patch(key, { media_accessibility_text: "  alternate text\n" });
  });
  expect(await t.run(ctx => answers.scan(ctx, scope, null))).toEqual({ ids: [key], cursor: null });
  expect(await t.run(ctx => answers.scan(ctx, personal, null))).toEqual(noImports);
  for (const outsider of [other, personal, { ...scope, coupleId: newUuid() }, { ...scope, partnerId: newUuid() }]) {
    expect(await read(t, answers, outsider, key)).toBeNull();
  }
  const { fields, wires, revision } = await migrate(fixture, answers, key);
  const target = { object: `${id}:${instance.id}`, revision, audience: "g" };
  expect(fields).toEqual([
    { ...target, kind: "daily_text", value: "text🌺", maxBytes: 8_000 },
    { ...target, kind: "daily_partner", value: bob.userId, maxBytes: 36 },
    { ...target, kind: "daily_media", value: "1", maxBytes: 1, revision: revision + ":" + await sha256Hex(asset) },
    { ...target, kind: "media_description", object: id, value: "alternate text", maxBytes: 8_000 },
  ]);
  const row = await t.run(ctx => ctx.db.get(key));
  expect(row).toMatchObject({
    id, answer_revision: revision, sealed_text: wires[0], sealed_partner_choice: wires[1],
    media_accessibility_text: wires[3], created_at: now, updated_at: now, moderation_status: "visible",
  });
  expect(row?.answer_topic_id).toBeUndefined();
  expect(await t.run(ctx => ctx.db.query("daily_answer_text").collect())).toEqual([]);
  expect(await t.run(ctx => ctx.db.query("daily_answer_partner_choice").collect())).toEqual([]);
  expect((await answerDetails(t, alice, instance.couple_day_id!))[0]).toMatchObject({
    answer_revision: revision, text_body: wires[0], selected_user_id: wires[1], media_asset_ids: [asset],
    media_accessibility_text: wires[3], can_view_answer: true,
  });
  const hidden = await answerDetails(t, bob, instance.couple_day_id!);
  expect(hidden[0]).toMatchObject({ can_view_answer: false, media_asset_ids: [], text_body: null, selected_user_id: null });
  expect(JSON.stringify(hidden)).not.toContain("p1.");
});

test("a topic uses the question, not the instance, and respects private-topic consent", async () => {
  const fixture = await dailyFixture();
  const { t, scope, now, key, instance, id } = fixture;
  const collection = await t.run(async ctx => {
    const topic = newUuid();
    const ref = await ctx.db.insert("question_collections", {
      id: topic, kind: "topic", status: "active", private: true, created_at: now, updated_at: now,
    });
    await ctx.db.patch(instance._id, {
      topic_collection_id: topic, started_couple_day_id: instance.couple_day_id, couple_day_id: undefined,
    });
    await ctx.db.insert("daily_answer_option_choice", { answer_id: id, option: "b" });
    return ref;
  });
  expect(await read(t, answers, scope, key)).toBeNull();
  await t.run(ctx => ctx.db.patch(collection, { private: false }));
  const { fields, wires, revision } = await migrate(fixture, answers, key);
  expect(fields).toEqual([{
    kind: "daily_option", object: `${id}:${instance.question_id}`, audience: "g", value: "b", revision, maxBytes: 1,
  }]);
  expect(await t.run(ctx => ctx.db.get(key))).toMatchObject({
    sealed_option_choice: wires[0], answer_topic_id: instance.question_id, answer_revision: revision,
  });
  expect(await t.run(ctx => ctx.db.query("daily_answer_option_choice").collect())).toEqual([]);
});

test("an attachment-only answer signs its ordered links and refuses a hidden, foreign or substituted asset", async () => {
  const fixture = await dailyFixture();
  const { t, scope, key, instance, id } = fixture;
  const create = (mediaType: "image" | "voice") => insertAnswerAsset(t, {
    ownerUserId: scope.userId, coupleId: scope.coupleId, answerId: id, mediaType,
  });
  const first = await create("image"), second = await create("voice");
  const file = await t.run(async ctx => {
    await ctx.db.insert("daily_answer_media", { answer_id: id, media_asset_id: second, sort_order: 2 });
    await ctx.db.insert("daily_answer_media", { answer_id: id, media_asset_id: first, sort_order: 1 });
    return (await getByUuid(ctx, "media_assets", first))!;
  });
  for (const patch of [
    { moderation_status: "hidden" as const }, { deleted_at: nowIso() }, { reserved_parent_id: newUuid() },
    { owner_user_id: scope.partnerId }, { couple_id: newUuid() }, { upload_status: "pending" as const },
  ]) {
    await t.run(ctx => ctx.db.patch(file._id, patch));
    expect(await read(t, answers, scope, key)).toBeNull();
    await t.run(ctx => ctx.db.replace(file._id, file));
  }
  await t.run(ctx => ctx.db.patch(key, { media_accessibility_text: "ambiguous" }));
  expect(await read(t, answers, scope, key)).toEqual(unsupportedImport);
  await t.run(ctx => ctx.db.patch(key, { media_accessibility_text: undefined }));
  const { fields, revision } = await migrate(fixture, answers, key);
  expect(fields).toEqual([{
    kind: "daily_media", object: `${id}:${instance.id}`, audience: "g", value: "1", maxBytes: 1,
    revision: revision + ":" + await sha256Hex(first + ":" + second),
  }]);
  expect((await t.run(ctx => ctx.db.get(key)))?.answer_revision).toBe(revision);
  expect(await t.run(ctx => ctx.db.query("daily_answer_media").collect())).toHaveLength(2);
});

test("a rescan cannot import deleted, moderated, shuffled or cross-couple answers", async () => {
  const { t, scope, key, instance, id } = await dailyFixture();
  const text = await t.run(ctx => ctx.db.insert("daily_answer_text", { answer_id: id, couple_id: scope.coupleId, body: "ok" }));
  for (const source of [answers, drafts, letters]) {
    expect(await read(t, source, scope, text)).toBeNull();
    expect(await read(t, source, scope, "not-a-document")).toBeNull();
  }
  await t.run(ctx => ctx.db.patch(key, { deleted_at: nowIso() }));
  expect(await read(t, answers, scope, key)).toBeNull();
  await t.run(ctx => ctx.db.patch(key, { deleted_at: undefined, moderation_status: "hidden" }));
  expect(await read(t, answers, scope, key)).toBeNull();
  await t.run(async ctx => {
    await ctx.db.patch(key, { moderation_status: "visible" });
    await ctx.db.patch(instance._id, { status: "shuffled" });
  });
  expect(await read(t, answers, scope, key)).toBeNull();
  await t.run(async ctx => {
    await ctx.db.patch(instance._id, { status: "active" });
    await ctx.db.patch(text, { couple_id: newUuid() });
  });
  expect(await read(t, answers, scope, key)).toBeNull();
  await t.run(ctx => ctx.db.patch(text, { couple_id: scope.coupleId }));
  for (const body of ["\u0085\u200b", "🌺".repeat(2001), " p1.ambiguous"]) {
    await t.run(ctx => ctx.db.patch(text, { body }));
    expect(await read(t, answers, scope, key)).toEqual(unsupportedImport);
  }
  await t.run(ctx => ctx.db.patch(text, { body: "🌺".repeat(2000) }));
  expect(await read(t, answers, scope, key)).toHaveLength(1);
  await t.run(ctx => ctx.db.insert("daily_answer_partner_choice", { answer_id: id, selected_user_id: newUuid() }));
  expect(await read(t, answers, scope, key)).toBeNull();
});

test("an upgraded draft stays personal through pairing, then only its author grants the reserved answer", async () => {
  const fixture = await setup();
  const { t, alice, bob, coupleId, other, personal } = fixture;
  const [{ versionId }] = await seedCatalog(t, [{ key: FIRST_DAY_QUESTION_KEY }]);
  const saved = nowIso();
  const { key, couple } = await t.run(async ctx => {
    const couple = (await getByUuid(ctx, "couples", coupleId))!._id;
    await ctx.db.patch(couple, { status: "ended" });
    const key = await ctx.db.insert("first_day_drafts", {
      user_id: alice.userId, question_version_id: versionId, answer: { body: "\nfirst day\n", answered_at: saved },
      started_on: "2026-08-01", created_at: saved, updated_at: saved,
    });
    return { key, couple };
  });
  expect(await t.run(ctx => drafts.scan(ctx, personal, null))).toEqual({ ids: [key], cursor: null });
  expect(await read(t, drafts, other, key)).toBeNull();
  for (const draft of [
    await alice.as.query(api.firstDay.get_first_day_draft, {}),
    await alice.as.mutation(api.firstDay.start_first_day_draft, {}),
  ]) {
    expect(draft?.question).toMatchObject({ answer_text: null, answered_at: null });
    expect(draft?.question?.answer_revision).toBeUndefined();
  }
  const replacement = op();
  const text = await alice.seal("first_day_answer", versionId, replacement.p_client_operation_id, "replacement", "p");
  expect((await failure(alice.as.mutation(api.firstDay.save_first_day_answer, {
    ...replacement, p_question_version_id: versionId, p_text: text,
  }))).code).toBe("42501");
  const { fields, wires, revision } = await migrate(fixture, drafts, key, personal);
  expect(fields).toEqual([{
    kind: "first_day_answer", object: versionId, revision, audience: "p", maxBytes: 8_000, value: "first day",
  }]);
  expect(await t.run(ctx => ctx.db.get(key))).toMatchObject({
    user_id: alice.userId, question_version_id: versionId, answer: { body: wires[0], answered_at: saved },
    answer_revision: revision, started_on: "2026-08-01", created_at: saved, updated_at: saved,
  });
  await t.run(async ctx => {
    await ctx.db.patch(couple, { status: "active" });
    await materializeFirstDayDrafts(ctx, { coupleId, creatorUserId: alice.userId, partnerUserId: bob.userId });
  });
  expect(await t.run(ctx => ctx.db.query("daily_question_answers").collect())).toEqual([]);
  expect(await bob.as.query(api.firstDay.get_pending_first_day_answer, {})).toBeNull();
  const gift = (await alice.as.query(api.firstDay.get_pending_first_day_answer, {}))!;
  expect(gift).toMatchObject({
    couple_id: coupleId, partner_user_id: bob.userId, question_version_id: versionId,
    answer_revision: revision, answer_text: wires[0],
  });
  const wire = await alice.seal("daily_text", gift.answer_id + ":" + gift.instance_id, revision, "first day", "g");
  const grant = {
    p_couple_id: coupleId, p_partner_user_id: bob.userId, p_answer_id: gift.answer_id,
    p_instance_id: gift.instance_id, p_answer_revision: revision, p_text: wire,
  };
  await expect(bob.as.mutation(api.firstDay.grant_first_day_answer, grant)).rejects.toThrow();
  await alice.as.mutation(api.firstDay.grant_first_day_answer, grant);
  await alice.as.mutation(api.firstDay.grant_first_day_answer, grant);
  expect(await t.run(ctx => ctx.db.get(key))).toBeNull();
  expect(await t.run(ctx => ctx.db.query("daily_question_answers").unique())).toMatchObject({
    id: gift.answer_id, user_id: alice.userId, sealed_text: wire, answer_revision: revision,
  });
  expect(await t.run(ctx => ctx.db.query("daily_answer_text").collect())).toEqual([]);
});

test("first-day entries never authorize another relationship or turn malformed drafts into grants", async () => {
  const { t, scope, personal } = await setup();
  const now = nowIso();
  const key = await t.run(ctx => ctx.db.insert("first_day_drafts", {
    user_id: scope.userId, created_at: now, updated_at: now,
  }));
  expect(await read(t, drafts, personal, key)).toBeNull();
  await t.run(ctx => ctx.db.patch(key, { answer: { body: "unbound", answered_at: now } }));
  expect(await read(t, drafts, personal, key)).toEqual(unsupportedImport);
  await t.run(ctx => ctx.db.patch(key, {
    question_version_id: newUuid(), answer: { body: "🌺".repeat(2001), answered_at: now },
  }));
  expect(await read(t, drafts, personal, key)).toEqual(unsupportedImport);
  await t.run(ctx => ctx.db.patch(key, {
    answer: { body: "gift", answered_at: now }, gift_couple_id: newUuid(), gift_partner_id: scope.partnerId,
    gift_answer_id: newUuid(), gift_instance_id: newUuid(),
  }));
  expect(await read(t, drafts, personal, key)).toBeNull();
  expect(await read(t, drafts, scope, key)).toBeNull();
});

function legacyLetter(scope: Fixture["scope"], state: "sealed" | "delivered" | "opened") {
  const now = nowIso();
  return {
    id: newUuid(), author_user_id: scope.userId, recipient_user_id: scope.partnerId, couple_id: scope.coupleId,
    template_key: "thank_you" as const, body: "  a letter\n", moderation_status: "visible" as const,
    state, delivery_kind: "now" as const, deliver_at: now, waits_since: now, created_at: now,
    delivered_at: state === "sealed" ? undefined : now, opened_at: state === "opened" ? now : undefined,
  };
}

test.each(["sealed", "delivered", "opened"] as const)("a %s letter retains its recipient, delivery and reveal state", async state => {
  const fixture = await setup();
  const { t, alice, bob, scope, other, personal } = fixture;
  const old = legacyLetter(scope, state);
  const key = await t.run(ctx => ctx.db.insert("letters", old));
  expect(await t.run(ctx => letters.scan(ctx, personal, null))).toEqual(noImports);
  expect(await t.run(ctx => letters.scan(ctx, other, null))).toEqual(noImports);
  expect(await t.run(ctx => letters.scan(ctx, scope, null))).toEqual({ ids: [key], cursor: null });
  for (const outsider of [other, personal, { ...scope, partnerId: newUuid() }, { ...scope, coupleId: newUuid() }]) {
    expect(await read(t, letters, outsider, key)).toBeNull();
  }
  const { fields, revision, wires } = await migrate(fixture, letters, key);
  const target = { object: old.id, revision, audience: "g" };
  expect(fields).toEqual([
    { ...target, kind: "letter_body", value: "a letter", maxBytes: 8_000 },
    { ...target, kind: "letter_template", value: "thank_you       ", maxBytes: 16 },
  ]);
  const row = await t.run(ctx => ctx.db.get(key));
  expect(row?.template_key).toBeUndefined();
  expect(row).toMatchObject({
    id: old.id, state, waits_since: old.waits_since, created_at: old.created_at, deliver_at: old.deliver_at,
    recipient_user_id: bob.userId, body: wires[0], sealed_template: wires[1], content_revision: revision,
  });
  expect(row?.delivered_at).toBe(old.delivered_at);
  expect(row?.opened_at).toBe(old.opened_at);
  const visible = { id: old.id, state, body: wires[0], template_key: wires[1], content_revision: revision };
  expect((await alice.as.query(api.letters.get_letters, {})).sent.letters[0]).toMatchObject(visible);
  const inbox = await bob.as.query(api.letters.get_letters, {});
  if (state === "opened") {
    expect(inbox.received.letters[0]).toMatchObject(visible);
  } else {
    expect(JSON.stringify(inbox)).not.toContain("p1.");
    if (state === "sealed") expect(inbox.received.letters).toEqual([]);
    else expect(inbox.waiting[0]).toMatchObject({ id: old.id, state, body: null, template_key: null, created_at: null });
  }
});

test("the owner letter cursor is bounded and cannot rescue a withdrawn or unsupported row", async () => {
  const { t, scope, other } = await setup();
  const keys = await t.run(async ctx => {
    await ctx.db.insert("letters", legacyLetter(other, "opened"));
    const ids = [];
    for (let i = 0; i < 13; i++) ids.push(await ctx.db.insert("letters", legacyLetter(scope, "opened")));
    return ids;
  });
  const head = await t.run(ctx => letters.scan(ctx, scope, null));
  expect(head.ids).toHaveLength(12);
  expect(head.cursor).not.toBeNull();
  const tail = await t.run(ctx => letters.scan(ctx, scope, head.cursor));
  expect(tail.cursor).toBeNull();
  expect([...head.ids, ...tail.ids].sort()).toEqual([...keys].sort());
  const [id] = keys;
  await t.run(ctx => ctx.db.patch(id, { moderation_status: "hidden" }));
  expect(await read(t, letters, scope, id)).toBeNull();
  await t.run(ctx => ctx.db.patch(id, { moderation_status: "visible", deleted_at: nowIso() }));
  expect(await read(t, letters, scope, id)).toBeNull();
  for (const body of ["", "🌺".repeat(2001), "p1.partial"]) {
    await t.run(ctx => ctx.db.patch(id, { deleted_at: undefined, body }));
    expect(await read(t, letters, scope, id)).toEqual(unsupportedImport);
  }
  await t.run(ctx => ctx.db.patch(id, { template_key: undefined, body: "no template" }));
  expect(await read(t, letters, scope, id)).toEqual(unsupportedImport);
});

test.each([
  { kind: "answer", enrollCreator: false },
  { kind: "missing question", enrollCreator: false },
  { kind: "drawing", enrollCreator: false },
  { kind: "drawing", enrollCreator: true },
  { kind: "joiner answer", enrollCreator: true },
])(
  "pairing rolls back with an unmigrated $kind (creator enrolled: $enrollCreator)", async ({ kind, enrollCreator }) => {
    const t = newTest();
    const creator = await createSignedInUser(t);
    const partner = await createSignedInUser(t);
    await grantLifetime(t, creator.userId);
    await seedCatalog(t, [{ key: FIRST_DAY_QUESTION_KEY }]);
    const owner = kind === "joiner answer" ? partner : creator;
    const draft = await owner.as.mutation(api.firstDay.start_first_day_draft, {});
    if (kind === "drawing") {
      const up = await uploadAsset(t, creator, {
        kind: "widget_drawing_revision", purpose: "widget_drawing_payload", mediaType: "drawing_payload",
        extension: "pkdrawing", mime: "application/octet-stream", pathContext: { first_day_draft: true },
      });
      await creator.as.mutation(api.firstDay.save_first_day_drawing, {
        ...op(), p_payload_media_asset_id: up.assetId, p_payload_bytes: up.bytes.length,
        p_uncompressed_bytes: up.bytes.length, p_compression: "none", p_sha256_hex: up.sha256,
        p_stroke_count: 3, p_point_count: 40, p_bounds: { x: 0, y: 0, width: 10, height: 10 },
        p_client_decode_validated_at: nowIso(), p_client_renderer_version: "r1", p_client_validation_version: "v1",
      });
    } else {
      await owner.as.mutation(api.firstDay.save_first_day_answer, {
        ...op(), p_question_version_id: draft.question!.question_version_id, p_text: "unfinished import",
      });
      if (kind === "missing question") {
        await t.run(async ctx => {
          const row = (await ctx.db.query("first_day_drafts").unique())!;
          await ctx.db.patch(row._id, { question_version_id: newUuid() });
        });
      }
    }
    const { invite_code } = await creator.as.mutation(api.pairing.create_pairing_invite, op());
    await t.run(ctx => ctx.db.insert("encryption_accounts", {
      user_id: enrollCreator ? creator.userId : partner.userId,
      archive_id: newUuid(), signing_key: "fixture", agreement_key: "fixture",
      generation: 1, predecessor: "-", backup: "fixture", signature: "fixture", created_at: nowIso(),
    }));
    if (kind === "drawing" && enrollCreator) {
      expect((await creator.as.query(api.firstDay.get_first_day_draft, { p_drawing_only: true }))?.drawing).toBeNull();
    }
    const snapshot = () => t.run(async ctx => ({
      draft: await ctx.db.query("first_day_drafts").unique(), invite: await ctx.db.query("pairing_invites").unique(),
      couples: await ctx.db.query("couples").collect(), members: await ctx.db.query("couple_members").collect(),
      files: await ctx.db.query("media_assets").collect(), answers: await ctx.db.query("daily_question_answers").collect(),
      canvases: await ctx.db.query("widget_canvases").collect(), questions: await ctx.db.query("daily_question_instances").collect(),
    }));
    const before = await snapshot();
    expect(before.draft).not.toBeNull();
    const outcome = await failure(partner.as.mutation(api.pairing.accept_pairing_invite, {
      ...op(), p_invite_code: invite_code,
    }));
    expect(outcome).toEqual({ code: "42501", message: "verified encryption required" });
    expect(await snapshot()).toEqual(before);
  },
);

test("leaving the pair invalidates direct reads even with the previously valid scope and ids", async () => {
  const { t, scope, key, id } = await dailyFixture();
  const letter = await t.run(async ctx => {
    await ctx.db.insert("daily_answer_text", { answer_id: id, couple_id: scope.coupleId, body: "old answer" });
    return ctx.db.insert("letters", legacyLetter(scope, "opened"));
  });
  expect(await read(t, answers, scope, key)).toHaveLength(1);
  expect(await read(t, letters, scope, letter)).toHaveLength(2);
  await t.run(async ctx => {
    const member = await ctx.db.query("couple_members")
      .withIndex("by_user_id_status_couple_id", q => q.eq("user_id", scope.partnerId).eq("status", "active")).unique();
    await ctx.db.patch(member!._id, { status: "left", left_at: nowIso() });
  });
  expect(await read(t, answers, scope, key)).toBeNull();
  expect(await read(t, letters, scope, letter)).toBeNull();
});

async function draftUpload(fixture: Fixture) {
  const up = await protectedUpload(fixture, {
    kind: "widget_drawing_revision", purpose: "widget_drawing_payload", type: "drawing_payload",
    audience: "p", pathContext: { first_day_draft: true },
  });
  await up.finish();
  const sealed = await fixture.alice.seal("widget_draft_bounds", up.assetId, up.assetId, '{"strokeCount":3}', "p");
  return {
    ...op(), p_payload_media_asset_id: up.assetId, p_payload_bytes: up.bytes.length,
    p_uncompressed_bytes: up.bytes.length, p_compression: "none", p_bounds: { sealed }, p_sha256_hex: up.sha,
    p_client_decode_validated_at: nowIso(), p_client_renderer_version: "1", p_client_validation_version: "1",
  };
}

async function protectedDraft() {
  const fixture = await setup();
  const { t, alice, coupleId } = fixture;
  const couple = await t.run(async ctx => {
    const ref = (await getByUuid(ctx, "couples", coupleId))!._id;
    await ctx.db.patch(ref, { status: "ended" });
    return ref;
  });
  const upload = await draftUpload(fixture);
  await alice.as.mutation(api.firstDay.save_first_day_drawing, upload);
  const result = await alice.as.query(api.firstDay.get_first_day_draft, { p_drawing_only: true });
  expect(result?.drawing?.bounds).toEqual(upload.p_bounds);
  const asset = await t.run(ctx => getByUuid(ctx, "media_assets", upload.p_payload_media_asset_id));
  return { fixture, couple, ref: asset!._id };
}

test("a protected drawing whose asset cannot become a revision stays in the original draft", async () => {
  const { fixture: { t, alice, bob, coupleId }, couple, ref } = await protectedDraft();
  await t.run(ctx => ctx.db.patch(ref, { storage_path: "unrelated.bin" }));
  const before = await t.run(ctx => ctx.db.query("first_day_drafts").unique());
  const tryPairing = () => t.run(async ctx => {
    await ctx.db.patch(couple, { status: "active" });
    await materializeFirstDayDrafts(ctx, { coupleId, creatorUserId: alice.userId, partnerUserId: bob.userId });
  });
  expect((await failure(tryPairing())).code).toBe("42501");
  expect(await t.run(ctx => ctx.db.query("first_day_drafts").unique())).toEqual(before);
  expect(await t.run(ctx => ctx.db.get(ref))).toMatchObject({ storage_delete_status: "none" });
  expect((await t.run(ctx => ctx.db.get(couple)))?.status).toBe("ended");
  expect(await t.run(ctx => ctx.db.query("widget_drawing_revisions").collect())).toEqual([]);
});

test.each(["geometry", "file"])("an enrolled save cannot replace a drawing with unprotected %s", async part => {
  const { fixture, ref } = await protectedDraft();
  const { t, alice } = fixture;
  const replacement = await draftUpload(fixture);
  const before = await t.run(async ctx => {
    const row = (await ctx.db.query("first_day_drafts").unique())!;
    if (part === "geometry") {
      await ctx.db.patch(row._id, { drawing: { ...row.drawing!, bounds: { x: 0, y: 0, width: 3, height: 3 } } });
    } else {
      await ctx.db.patch(ref, { encrypted_descriptor: undefined });
    }
    return ctx.db.get(row._id);
  });
  expect((await alice.as.query(api.firstDay.get_first_day_draft, { p_drawing_only: true }))?.drawing).toBeNull();
  expect((await failure(alice.as.mutation(api.firstDay.save_first_day_drawing, replacement))).code).toBe("42501");
  expect(await t.run(ctx => ctx.db.query("first_day_drafts").unique())).toEqual(before);
  expect(await t.run(ctx => ctx.db.get(ref))).toMatchObject({ storage_delete_status: "none" });
});

test("an encrypted description changed after enrollment survives import of the original answer", async () => {
  const fixture = await dailyFixture();
  const { t, scope, alice, id, key } = fixture;
  const media = await insertAnswerAsset(t, { ownerUserId: scope.userId, coupleId: scope.coupleId, answerId: id });
  await t.run(async ctx => {
    await ctx.db.insert("daily_answer_media", { answer_id: id, media_asset_id: media, sort_order: 1 });
    await ctx.db.insert("daily_answer_text", { answer_id: id, couple_id: scope.coupleId, body: "original" });
  });
  const operation = op();
  const wire = await alice.seal("media_description", id, operation.p_client_operation_id, "new description", "g");
  await alice.as.mutation(api.media.update_accessibility_text, {
    ...operation, p_target: { kind: "daily", answer_id: id }, p_text: wire,
  });
  const imported = await migrate(fixture, answers, key);
  expect(imported.fields.map(field => field.kind)).toEqual(["daily_text", "daily_media"]);
  expect((await t.run(ctx => ctx.db.get(key)))?.media_accessibility_text).toBe(wire);
});
