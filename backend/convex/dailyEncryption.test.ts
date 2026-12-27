import { afterEach, beforeEach, expect, test, vi } from "vitest";
import { api } from "./_generated/api";
import { currentQuestionFor, insertAnswerAsset, seedCatalog, type AnswerKind } from "./daily.setup";
import { attachProtectedFile, type Member } from "./dailyEncryption.testHelpers";
import { encryptedPair, enrollPair } from "./encryption.testHelpers";
import { sha256Hex } from "./lib/crypto";
import { getByUuid } from "./lib/db";
import { newUuid } from "./lib/ids";
import { nowIso } from "./lib/time";
import { failure, op, setMediaEnv } from "./media.testing";
import { createCouple, createSignedInUser } from "./test.setup";

beforeEach(() => {
  setMediaEnv();
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-10-06T12:00:00Z"));
});
afterEach(() => { vi.useRealTimers(); });

async function start(kinds: AnswerKind[] = ["text"]) {
  const pair = await encryptedPair();
  const { t, alice } = pair;
  await seedCatalog(t, [{ key: "a_question", kinds }]);
  await alice.as.mutation(api.daily.start_daily_challenge_snapshot, op());
  return { ...pair, instance: await currentQuestionFor(t, alice.userId) };
}

async function textRequest(member: Member, instance: string, text: string) {
  const operation = op();
  const id = newUuid();
  return {
    ...operation, p_instance_id: instance,
    p_payload: {
      answer_id: id,
      text: await member.seal("daily_text", `${id}:${instance}`, operation.p_client_operation_id, text, "g"),
    },
  };
}

test("an enrolled pair cannot submit plaintext, hide content in extra fields or replay another signed scope", async () => {
  const { t, alice, bob, instance } = await start(["text", "partner_choice"]);
  const args = await textRequest(alice, instance.id, "not received");
  const send = (payload: Record<string, unknown>) => alice.as.mutation(api.daily.submit_daily_answer, { ...args, p_payload: payload });
  const revision = args.p_client_operation_id;
  const object = `${args.p_payload.answer_id}:${instance.id}`;
  const valid = args.p_payload.text;
  for (const text of [
    "readable", " p1.malformed", valid.slice(0, -6) + "aaaa==",
    await alice.seal("daily_text", object, revision, "A", "s"),
    await alice.seal("daily_text", object, newUuid(), "A", "g"),
    await alice.seal("daily_text", object, revision, "", "g"),
    await alice.seal("daily_text", object, revision, "😀".repeat(2001), "g"),
    await bob.seal("daily_text", object, revision, "A", "g"),
  ]) {
    expect((await failure(send({ ...args.p_payload, text }))).code).toBe("42501");
  }
  for (const fields of [
    { partner_choice_user_id: bob.userId }, { option_choice: "a" }, { caption: "private" },
    { answer_id: newUuid() }, { media_accessibility_text: "clear" }, { text: { raw: valid } },
  ]) {
    expect((await failure(send({ ...args.p_payload, ...fields }))).code).toBe("42501");
  }
  expect(await t.run((ctx) => ctx.db.query("daily_question_answers").collect())).toEqual([]);
});

test("withholds every wrapped answer field in every view until both answer, and rechecks moderation and device on retry", async () => {
  const { t, alice, bob, coupleId, instance } = await start(["text", "partner_choice"]);
  const marker = "answer-canary-" + newUuid();
  const args = await textRequest(alice, instance.id, marker);
  const id = args.p_payload.answer_id;
  const revision = args.p_client_operation_id;
  const partner = await alice.seal("daily_partner", `${id}:${instance.id}`, revision, bob.userId, "g");
  const send = () => alice.as.mutation(api.daily.submit_daily_answer, {
    ...args, p_payload: { ...args.p_payload, partner_choice_user_id: partner },
  });
  expect(await send()).toBe(id);
  expect(await send()).toBe(id);
  const own = await alice.as.query(api.daily.get_today_daily_challenge_snapshot, {});
  const expected = { text_body: args.p_payload.text, selected_user_id: partner, answer_revision: revision };
  expect(own[0].answer_details[0]).toMatchObject(expected);

  const chatArgs = { p_couple_id: coupleId, p_question_id: instance.question_id };
  const favorite = { kind: "daily_answer" as const, target_id: id };
  const saved = () => bob.as.query(api.favorites.get_favorite_summaries, { p_items: [favorite] });
  const save = () => bob.as.mutation(api.favorites.set_favorite, { p_kind: favorite.kind, p_target_id: id, p_favorited: true });
  const chat = () => bob.as.query(api.dailyQuestionChat.get_daily_question_chat, chatArgs);
  const history = () => bob.as.query(api.daily.get_daily_answer_history_details, {});
  const today = () => bob.as.query(api.daily.get_daily_challenge_snapshot, { p_couple_day_id: instance.couple_day_id! });
  const outsider = await createSignedInUser(t);
  expect((await failure(outsider.as.query(api.dailyQuestionChat.get_daily_question_chat, chatArgs))).code).toBe("42501");
  expect((await failure(save())).code).toBe("23514");
  const hidden = await chat();
  expect(hidden.answer_details[0]).toMatchObject({ can_view_answer: false, text_body: null, selected_user_id: null, media_asset_ids: [] });
  expect(JSON.stringify([hidden, await history(), await today(), await saved()])).not.toContain("p1.");

  const reply = await textRequest(bob, instance.id, "😀".repeat(2000));
  const replyId = await bob.as.mutation(api.daily.submit_daily_answer, reply);
  expect((await chat()).answer_details.find((row) => row.answer_id === id)).toMatchObject(expected);
  expect((await history()).rows.find((row) => row.answer_id === id)).toMatchObject(expected);
  expect((await today())[0].answer_details.find((row) => row.answer_id === id)).toMatchObject(expected);
  await save();
  expect((await saved())[0].summary).toMatchObject({ answer_text: args.p_payload.text, selected_user_id: partner });
  const card = await bob.as.query(api.lookBack.get_look_back, { p_now: "2026-10-21T12:00:00.000Z" });
  expect(card.item?.question?.partner_answer.text).toBe(args.p_payload.text);

  const stored = await t.run((ctx) => Promise.all([
    ctx.db.query("daily_question_answers").collect(),
    ctx.db.query("client_operations").collect(), ctx.db.query("notification_outbox").collect(),
    ctx.db.system.query("_scheduled_functions").collect(),
  ]));
  expect(stored[0]).toHaveLength(2);
  expect(JSON.stringify(stored)).not.toContain(marker);
  expect(JSON.stringify(stored.slice(1))).not.toContain("p1.");
  await t.run(async (ctx) => {
    await ctx.db.patch((await getByUuid(ctx, "daily_question_answers", replyId))!._id, { moderation_status: "hidden" });
    await ctx.db.patch((await getByUuid(ctx, "encryption_devices", alice.deviceId))!._id, { revoked_at: nowIso() });
  });
  expect(JSON.stringify([await chat(), await history(), await today(), await saved()])).not.toContain("p1.");
  expect((await failure(send())).code).toBe("42501");
});

test("a media-only answer cannot attach a legacy asset to bypass verified sharing", async () => {
  const { t, alice, coupleId, instance } = await start(["photo"]);
  const answerId = newUuid();
  const asset = await insertAnswerAsset(t, { ownerUserId: alice.userId, coupleId, answerId });
  const args = { ...op(), p_instance_id: instance.id, p_payload: { answer_id: answerId, media_asset_ids: [asset] } };
  expect((await failure(alice.as.mutation(api.daily.submit_daily_answer, args))).code).toBe("42501");
  expect(await t.run((ctx) => ctx.db.query("daily_answer_media").collect())).toEqual([]);
});

test.each(["photo", "voice"] as const)("withholds the %s descriptor, transcript and caption until reveal", async (kind) => {
  const pair = await start(["text", kind]);
  const { t, alice, bob, instance } = pair;
  const args = await textRequest(alice, instance.id, "😀".repeat(2000));
  const id = args.p_payload.answer_id;
  const media = await attachProtectedFile(pair, id, kind === "photo" ? "daily_answer_media" : "voice_note");
  const revision = args.p_client_operation_id;
  const description = await alice.seal("media_description", id, revision, "🌼".repeat(2000), "g");
  const proof = await alice.seal("daily_media", `${id}:${instance.id}`, `${revision}:${await sha256Hex(media.id)}`, "1", "g");
  const payload = { ...args.p_payload, media_asset_ids: [media.id], media_accessibility_text: description, media_proof: proof };
  const send = (values: Record<string, unknown>) => alice.as.mutation(api.daily.submit_daily_answer, { ...args, p_payload: values });
  const wrongProof = await alice.seal("daily_media", `${id}:${instance.id}`, `${revision}:${await sha256Hex(newUuid())}`, "1", "g");
  expect((await failure(send({ ...payload, media_proof: wrongProof }))).code).toBe("42501");
  expect((await failure(send({ ...payload, media_accessibility_text: "clear" }))).code).toBe("42501");
  const stored = await t.run((ctx) => getByUuid(ctx, "media_assets", media.id));
  await t.run((ctx) => ctx.db.patch(stored!._id, { encrypted_descriptor: undefined }));
  expect((await failure(send(payload))).code).toBe("42501");
  await t.run((ctx) => ctx.db.patch(stored!._id, { encrypted_descriptor: media.descriptor }));
  await send(payload);
  const signed = () => bob.as.mutation(api.media.get_media_signed_url, { p_media_asset_id: media.id });
  const snapshot = async () => (await bob.as.query(api.daily.get_today_daily_challenge_snapshot, {}))[0].answer_details;
  expect((await failure(signed())).code).toBe("42501");
  expect(JSON.stringify(await snapshot())).not.toContain("p1.");
  expect((await snapshot())[0].media_asset_ids).toEqual([]);
  const reply = await textRequest(bob, instance.id, "answer");
  await bob.as.mutation(api.daily.submit_daily_answer, reply);
  expect((await snapshot()).find((row) => row.answer_id === id)).toMatchObject({
    text_body: args.p_payload.text, media_accessibility_text: description, media_asset_ids: [media.id],
  });
  expect((await signed())[0]).toMatchObject({ media: { encrypted_descriptor: media.descriptor } });
  await t.run(async (ctx) => {
    await ctx.db.patch((await getByUuid(ctx, "daily_question_answers", id))!._id, { deleted_at: nowIso() });
  });
  expect((await failure(signed())).code).toBe("42501");
});

test("another couple cannot tell when a question was asked or whether it was shuffled", async () => {
  const { t, alice } = await encryptedPair();
  await seedCatalog(t, [{ key: "first" }, { key: "second" }]);
  await alice.as.mutation(api.daily.start_daily_challenge_snapshot, op());
  const instance = await currentQuestionFor(t, alice.userId);
  const other = await enrollPair(t, await createCouple(t));
  const args = await textRequest(other.alice, instance.id, "theirs");
  const denied = { code: "42501", message: "active entitled couple access is required" };
  const attempt = (p_local_created_at: string) =>
    failure(other.alice.as.mutation(api.daily.submit_daily_answer, { ...args, p_local_created_at }));

  expect(await attempt(args.p_local_created_at)).toEqual(denied);
  expect(await attempt("2026-10-01T12:00:00.000Z")).toEqual(denied);
  await alice.as.mutation(api.daily.shuffle_daily_question_snapshot, op());
  expect(await attempt(args.p_local_created_at)).toEqual(denied);
});
