import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api, internal } from "./_generated/api";
import { enrollPair, unsealed } from "./encryption.testHelpers";
import { sha256Hex } from "./lib/crypto";
import { answerDetails, currentQuestionFor, dailyQuestionsFor, insertAnswerAsset, seedCatalog, textQuestions } from "./daily.setup";
import { buildAppApsPayload } from "./lib/apns";
import { updateDailyAnswerText } from "./lib/dailyAnswers";
import { attachProtectedFile, sealedAnswerPayload } from "./dailyEncryption.testHelpers";
import { newUuid } from "./lib/ids";
import { deliverDuePushes } from "./push.testing";
import { addDevice, createCouple, createSignedInUser, newTest, setTimeZone, transactionClock, type TestConvex, type TestUser } from "./test.setup";

const OSLO: [string, string] = ["Europe/Oslo", "Europe/Oslo"];
const CLIENT_ID = newUuid();
let sequence = 0;

beforeEach(() => {
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-10-10T10:00:00.000Z"));
});
afterEach(() => {
  vi.useRealTimers();
});

function op(at: string = new Date().toISOString()) {
  sequence += 1;
  return {
    p_client_operation_id: newUuid(),
    p_client_id: CLIENT_ID,
    p_client_sequence: sequence,
    p_local_created_at: at,
  };
}

const start = (user: TestUser, args = op()) =>
  user.as.mutation(api.daily.start_daily_challenge_snapshot, args).then(([snapshot]) => snapshot.questions);
const shuffle = (user: TestUser, args = op()) =>
  user.as.mutation(api.daily.shuffle_daily_question_snapshot, args).then(([snapshot]) => snapshot.questions);
const today = (user: TestUser) =>
  user.as.query(api.daily.get_today_daily_challenge_snapshot, {}).then(([snapshot]) => snapshot.questions);

async function newCouple(t: TestConvex, options?: Parameters<typeof createCouple>[1]) {
  const couple = await createCouple(t, options);
  const pair = await enrollPair(t, couple);
  return { ...couple, first: pair.alice, second: pair.bob, pair };
}
type Member = Awaited<ReturnType<typeof newCouple>>["first"];

/**
 * The answer payload the app sends for the plain `payload`: the text, the pick and the photo
 * description sealed for this answer and this operation, and the proof of the attached files.
 * A user without keys sends the payload as it is, to see which door refuses it first.
 */
const sealedPayloads = new Map<string, Record<string, unknown>>();
/** A retry of the same write sends the very envelopes the first send did. */
async function sealedPayload(user: TestUser | Member, instanceId: string, payload: Record<string, unknown>, revision: string) {
  if (!("seal" in user)) return payload;
  const key = JSON.stringify([user.userId, instanceId, payload, revision]);
  if (!sealedPayloads.has(key)) sealedPayloads.set(key, await sealPayload(user, instanceId, payload, revision));
  return sealedPayloads.get(key)!;
}

const sealPayload = sealedAnswerPayload;

async function submit(user: TestUser | Member, instanceId: string, payload: Record<string, unknown>, at?: string, args = op(at)) {
  return user.as.mutation(api.daily.submit_daily_answer, {
    p_instance_id: instanceId,
    p_payload: await sealedPayload(user, instanceId, payload, args.p_client_operation_id),
    ...args,
  });
}

/** The answer rows with the text, the pick and the photo description unsealed. */
const unsealedRow = <Row extends { text_body: string | null; selected_user_id?: string | null; media_accessibility_text?: string | null }>(row: Row): Row => ({
  ...row,
  text_body: unsealed(row.text_body),
  ...("selected_user_id" in row ? { selected_user_id: unsealed(row.selected_user_id ?? null) } : {}),
  ...("media_accessibility_text" in row ? { media_accessibility_text: unsealed(row.media_accessibility_text ?? null) } : {}),
});
const details = async (t: TestConvex, user: TestUser, day: string) => (await answerDetails(t, user, day)).map(unsealedRow);

/** The text edit that `firstDay:save_first_day_answer` runs when the answer already exists. */
async function editText(t: TestConvex, user: Member | TestUser, instanceId: string, text: string | null) {
  const operation = op();
  const own = await t.run((ctx) =>
    ctx.db.query("daily_question_answers").withIndex("by_instance_id_user_id", (q) => q.eq("instance_id", instanceId).eq("user_id", user.userId)).unique());
  const answerId = own?.id ?? newUuid();
  const previous = own?.answer_revision ?? newUuid();
  const revision = operation.p_client_operation_id;
  const object = `${answerId}:${instanceId}`;
  const sealed = "seal" in user
    ? {
        text: await user.seal("daily_text", object, revision, text ?? "", "g"),
        proof: await user.seal("first_day_edit", object, `${revision}:${previous}`, "1", "g"),
      }
    : { text: text ?? "", proof: "" };
  return t.run((ctx) =>
    updateDailyAnswerText(ctx, user.userId, instanceId, sealed.text, {
      clientOperationId: operation.p_client_operation_id,
      clientId: operation.p_client_id,
      clientSequence: operation.p_client_sequence,
      localCreatedAt: operation.p_local_created_at,
    }, { answerId, previous, proof: sealed.proof }),
  );
}

async function readyCouple(
  options: { timeZones?: [string, string]; questions?: Parameters<typeof seedCatalog>[1]; enforceLimits?: boolean } = {},
) {
  const t = newTest({ enforceLimits: options.enforceLimits });
  await seedCatalog(t, options.questions ?? textQuestions(12));
  const couple = await newCouple(t, { timeZones: options.timeZones ?? OSLO });
  await start(couple.first);
  const question = await currentQuestionFor(t, couple.first.userId);
  return { t, couple, a: couple.first, b: couple.second, question };
}

/** The row of the day's own question in a snapshot. */
const currentOf = <Row extends { is_current_day: boolean }>(rows: Row[]) => rows.find((row) => row.is_current_day)!;

/** Moves the clock to 10:00 UTC on a day in October 2026 and starts that day. */
async function nextDay(user: TestUser, day: string) {
  vi.setSystemTime(new Date(`2026-10-${day}T10:00:00.000Z`));
  return await start(user);
}

describe("start_daily_challenge_snapshot", () => {
  test("a started and answered question shows up in that question's chat", async () => {
    const { couple, a, b, question } = await readyCouple();
    await submit(a, question.id, { text: "mine" });
    await submit(b, question.id, { text: "yours" });
    const chat = await b.as.query(api.dailyQuestionChat.get_daily_question_chat, {
      p_couple_id: couple.coupleId,
      p_question_id: question.question_id,
    });
    expect(chat.questions.map((row) => row.instance_id)).toEqual([question.id]);
  });

  test("seeds one question per couple day, and both partners get the same one", async () => {
    const { t, a, b, question } = await readyCouple();
    const aRows = await today(a);
    expect(aRows).toHaveLength(1);
    expect(aRows[0]).toMatchObject({
      instance_id: question.id,
      local_date: "2026-10-10",
      instance_status: "active",
      is_current_day: true,
      answer_kinds: ["text"],
      own_answer_id: null,
      partner_answer_id: null,
      can_view_partner_answer: false,
    });
    expect(aRows[0].prompt_en).toMatch(/prompt en$/);
    expect(aRows[0].prompt_nb).toMatch(/prompt nb$/);
    expect((await start(b)).map((row) => row.instance_id)).toEqual([question.id]);
    expect(await t.run((ctx) => ctx.db.query("daily_question_instances").collect())).toHaveLength(1);
  });

  test("a replay of the same client operation returns the same day and adds nothing", async () => {
    const { t, a } = await readyCouple();
    const args = op();
    const first = await start(a, args);
    const second = await start(a, args);
    expect(second.map((row) => row.instance_id)).toEqual(first.map((row) => row.instance_id));
    await start(a, op());
    expect(await t.run((ctx) => ctx.db.query("daily_question_instances").collect())).toHaveLength(1);
    await expect(
      start(a, { ...args, p_local_created_at: "2026-10-10T10:05:00.000Z" }),
    ).rejects.toThrow(/23505.*client operation replay hash mismatch/);
  });

  test("reports the shared anchor zone before the first couple day exists", async () => {
    const t = newTest();
    const couple = await createCouple(t, { timeZones: ["Europe/Oslo", "America/Los_Angeles"] });
    const [snapshot] = await couple.first.as.query(api.daily.get_today_daily_challenge_snapshot, {});
    expect(snapshot.couple_day_id).toBeNull();
    expect(snapshot.anchor_time_zone_id).toBe("America/Los_Angeles");
  });

  test("returns the snapshot shape the app decodes", async () => {
    const { t, a } = await readyCouple();
    const [snapshot] = await a.as.query(api.daily.get_today_daily_challenge_snapshot, {});
    expect(snapshot.questions).toHaveLength(1);
    expect(snapshot.answer_details).toEqual([]);
    expect(snapshot.streak).toEqual({
      current_count: 0,
      longest_count: 0,
      last_qualified_date: null,
      save_available: false,
      restore_available: false,
      restorable_count: 0,
      save_deadline: null,
      restore_deadline: null,
      saved_on: null,
      freeze_available: false,
      freeze_ready_at: null,
      freeze_saved_streak: false,
      next_activity_deadline_at: null,
      rest_starts_at: null,
      rest_ends_at: null,
      current_user_contributed_today: false,
      partner_contributed_today: false,
    });
    const timestamp = await transactionClock(t);
    expect(snapshot.generated_at).toBe(timestamp("2026-10-10T10:00:00.000Z"));
  });

  test("needs a signed-in user in an entitled couple", async () => {
    const t = newTest();
    await seedCatalog(t, textQuestions(6));
    await expect(t.mutation(api.daily.start_daily_challenge_snapshot, op())).rejects.toThrow(/42501.*authenticated user required/);
    const lonely = await createSignedInUser(t);
    await expect(start(lonely)).rejects.toThrow(/42501.*active entitled couple access is required/);
    await expect(t.query(api.daily.get_today_daily_challenge_snapshot, {})).rejects.toThrow(/42501.*authenticated user required/);
    await expect(lonely.as.query(api.daily.get_today_daily_challenge_snapshot, {})).rejects.toThrow(/42501.*active entitled couple access is required/);
    const unpaid = await createCouple(t, { entitled: false });
    await expect(unpaid.first.as.query(api.daily.get_today_daily_challenge_snapshot, {})).rejects.toThrow(/42501.*active entitled couple access is required/);
    await expect(start(unpaid.first)).rejects.toThrow(/42501.*active entitled couple access is required/);
  });

  test("fails with a clear error when no question is eligible", async () => {
    const t = newTest();
    await seedCatalog(t, []);
    const couple = await newCouple(t);
    await expect(start(couple.first)).rejects.toThrow(/22023.*no eligible daily questions are available/);
  });
});

describe("answers and the reveal rule", () => {
  test("a partner's answer stays hidden in every read until both have answered", async () => {
    const { t, a, b, question } = await readyCouple();
    const secret = "only for the reveal";
    const answerId = await submit(a, question.id, { text: secret });

    const bRows = await today(b);
    expect(bRows).toHaveLength(1);
    expect(bRows[0]).toMatchObject({ partner_answer_id: answerId, can_view_partner_answer: false, own_answer_id: null });

    const dayId = bRows[0].couple_day_id;
    const reads = [
      await details(t, b, dayId),
      (await b.as.query(api.daily.get_daily_answer_history_details, {})).rows,
      (await b.as.query(api.daily.get_daily_questions_history, {})).rows,
      await b.as.query(api.daily.get_today_daily_challenge_snapshot, {}),
    ];
    expect(JSON.stringify(reads)).not.toContain(secret);
    expect(reads[0]).toEqual([expect.objectContaining({ answer_id: answerId, can_view_answer: false, text_body: null, media_asset_ids: [] })]);
    expect(reads[1]).toEqual([]);
    expect(reads[2]).toEqual([]);

    // The author sees their own text, the outsider sees nothing at all.
    const own = await details(t, a, dayId);
    expect(own[0]).toMatchObject({ can_view_answer: true, is_own_answer: true, text_body: secret });
    const outsider = await newCouple(t);
    expect(await details(t, outsider.first, dayId)).toEqual([]);

    // The partner answers, and now both sides see both answers.
    await submit(b, question.id, { text: "reply" });
    const afterB = await details(t, b, dayId);
    expect(afterB.map((item) => [item.text_body, item.can_view_answer]).sort()).toEqual([
      [secret, true],
      ["reply", true],
    ]);
    expect((await b.as.query(api.daily.get_daily_answer_history_details, {})).rows).toHaveLength(2);
    expect((await today(a))[0].can_view_partner_answer).toBe(true);
    expect((await today(b))[0].can_view_partner_answer).toBe(true);
  });

  test("either partner can answer first, and someone outside the couple cannot answer at all", async () => {
    const { t, a, b, question } = await readyCouple();
    await expect(submit(b, question.id, { text: "me first" })).resolves.toEqual(expect.any(String));
    await expect(submit(a, question.id, { text: "then me" })).resolves.toEqual(expect.any(String));

    const outsider = await newCouple(t);
    await expect(submit(outsider.first, question.id, { text: "not mine" })).rejects.toThrow(
      /42501.*active entitled couple access is required/,
    );
    const lonely = await createSignedInUser(t);
    await expect(submit(lonely, question.id, { text: "not mine" })).rejects.toThrow(/42501/);
  });

  test("submitting twice with one client operation stores one answer", async () => {
    const { t, a, question } = await readyCouple();
    const operation = op();
    const answerId = newUuid().toUpperCase();
    const args = {
      p_instance_id: question.id, p_payload: await sealedPayload(a, question.id, { text: "once", answer_id: answerId }, operation.p_client_operation_id), ...operation,
    };
    const stored = await a.as.mutation(api.daily.submit_daily_answer, args);
    expect(await a.as.mutation(api.daily.submit_daily_answer, args)).toBe(stored);
    expect(stored).toBe(answerId.toLowerCase());
    expect(await t.run((ctx) => ctx.db.query("daily_question_answers").collect())).toHaveLength(1);
    const changed = await sealedPayload(a, question.id, { text: "changed", answer_id: answerId }, operation.p_client_operation_id);
    await expect(
      a.as.mutation(api.daily.submit_daily_answer, { ...args, p_payload: changed }),
    ).rejects.toThrow(/23505.*client operation replay hash mismatch/);
    // A second operation for the same question hits the one-answer-per-person rule.
    await expect(submit(a, question.id, { text: "again" })).rejects.toThrow(
      /23505.*daily_question_answers_instance_user_unique/,
    );
  });

  test("refuses a payload that is not sealed for this answer, and checks the answer kinds", async () => {
    const { t, a, couple, question } = await readyCouple();
    const refused = /42501.*verified encryption required/;
    const send = (payload: unknown) =>
      a.as.mutation(api.daily.submit_daily_answer, { p_instance_id: question.id, p_payload: payload, ...op() });
    await expect(send([])).rejects.toThrow(/23514.*answer payload must be an object/);
    await expect(send({})).rejects.toThrow(refused);
    await expect(send({ text: "plain words" })).rejects.toThrow(refused);
    await expect(send({ answer_id: newUuid(), text: "plain words" })).rejects.toThrow(refused);
    await expect(send({ answer_id: newUuid(), text: "hi", extra: "x".repeat(20_000) })).rejects.toThrow(/23514.*answer payload is too large/);
    await expect(send({ answer_id: newUuid(), text: "hi", extra: "x" })).rejects.toThrow(refused);
    await expect(send({ answer_id: newUuid(), media_asset_ids: "nope" })).rejects.toThrow(refused);
    const operation = op();
    const sealed = await sealPayload(a, question.id, { text: "hi" }, operation.p_client_operation_id);
    const other = await sealPayload(a, question.id, { text: "hi" }, newUuid());
    await expect(a.as.mutation(api.daily.submit_daily_answer, {
      p_instance_id: question.id, p_payload: { ...sealed, text: other.text }, ...operation,
    })).rejects.toThrow(refused);
    await expect(a.as.mutation(api.daily.submit_daily_answer, {
      p_instance_id: question.id, p_payload: { ...sealed, media_asset_ids: [newUuid()] }, ...operation,
    })).rejects.toThrow(refused);
    // Sealed, a pick the question does not offer is refused for its kind.
    await expect(submit(a, question.id, { partner_choice_user_id: couple.second.userId })).rejects.toThrow(
      /23514.*answer kind is not allowed for this question/,
    );
    await expect(submit(a, newUuid(), { text: "x" })).rejects.toThrow(/22023.*daily question instance was not found/);
    expect(await t.run((ctx) => ctx.db.query("daily_question_answers").collect())).toEqual([]);
  });

  test("authored transcripts survive storage and reveal only with their recording", async () => {
    const { t, a, b, couple, question } = await readyCouple({
      questions: textQuestions(12).map((item) => ({ ...item, kinds: ["text", "voice"] })),
    });
    const answerId = newUuid();
    const { id: asset } = await attachProtectedFile(couple.pair, answerId, "voice_note");
    const transcript = "Jeg savner deg. Fugler synger.";
    const payload = { answer_id: answerId, media_asset_ids: [asset], media_accessibility_text: transcript };
    const outsider = await createCouple(t);
    await expect(submit(outsider.first, question.id, payload)).rejects.toThrow(/42501/);
    await expect(t.mutation(api.daily.submit_daily_answer, { p_instance_id: question.id, p_payload: payload, ...op() })).rejects.toThrow(/42501/);
    await submit(a, question.id, payload);
    const stored = await t.run((ctx) => ctx.db.query("daily_question_answers").withIndex("by_uuid", (q) => q.eq("id", answerId)).unique());
    expect(unsealed(stored!.media_accessibility_text)).toBe(transcript);
    expect(stored!.media_accessibility_text).not.toContain(transcript);
    const day = question.couple_day_id!;
    const hidden = [
      await details(t, b, day),
      (await b.as.query(api.daily.get_daily_answer_history_details, {})).rows,
      await b.as.query(api.daily.get_today_daily_challenge_snapshot, {}),
      await b.as.query(api.dailyQuestionChat.get_daily_question_chat, { p_couple_id: couple.coupleId, p_question_id: question.question_id }),
    ];
    expect(JSON.stringify(hidden)).not.toContain(transcript);
    expect(await details(t, outsider.first, day)).toEqual([]);
    await expect(outsider.first.as.query(api.dailyQuestionChat.get_daily_question_chat, { p_couple_id: couple.coupleId, p_question_id: question.question_id })).rejects.toThrow(/42501/);
    await submit(b, question.id, { text: "Me too" });
    const revealed = await details(t, b, day);
    expect(revealed.find((row) => row.answer_id === answerId)).toMatchObject({ media_accessibility_text: transcript, media_asset_ids: [asset] });
  });

  test("refuses descriptions without an attachment, over the limit, or of a non-text type", async () => {
    const { a, question } = await readyCouple();
    for (const value of ["not attached", "x".repeat(2001), { description: "x" }]) {
      await expect(submit(a, question.id, { text: "answer", media_accessibility_text: value })).rejects.toThrow(/42501.*verified encryption required/);
    }
  });

  test("text plus photo answers attach media, and the photo stays hidden until the partner answers", async () => {
    const { t, couple, a, b, question } = await readyCouple({
      questions: textQuestions(12).map((item) => ({ ...item, kinds: ["text", "photo"] as ("text" | "photo")[] })),
    });
    const answerId = newUuid();
    const { id: assetId } = await attachProtectedFile(couple.pair, answerId, "daily_answer_media");
    await submit(a, question.id, { text: "caption", answer_id: answerId, media_asset_ids: [assetId.toUpperCase()], media_accessibility_text: "Two people beside a lake" });
    const day = question.couple_day_id!;
    const mine = await details(t, a, day);
    expect(mine[0]).toMatchObject({ text_body: "caption", media_asset_ids: [assetId], media_accessibility_text: "Two people beside a lake", can_view_answer: true });
    const theirs = await details(t, b, day);
    expect(theirs[0]).toMatchObject({ text_body: null, media_asset_ids: [], media_accessibility_text: null, can_view_answer: false });
    // The asset has to be reserved for this answer, so tomorrow's question cannot reuse it.
    await nextDay(a, "11");
    const tomorrow = await currentQuestionFor(t, a.userId);
    await expect(submit(a, tomorrow.id, { text: "x", media_asset_ids: [assetId] })).rejects.toThrow(
      /42501.*verified encryption required/,
    );
    // A hidden asset drops out of the list.
    await t.run(async (ctx) => {
      const asset = (await ctx.db.query("media_assets").collect())[0];
      await ctx.db.patch(asset._id, { moderation_status: "hidden" });
    });
    const hidden = await details(t, a, day);
    expect(hidden[0].media_asset_ids).toEqual([]);
  });

  test("a partner choice answer keeps the pick sealed, and its author reads it back", async () => {
    const { t, a, question } = await readyCouple({
      questions: textQuestions(12).map((item) => ({ ...item, kinds: ["text", "partner_choice"] as ("text" | "partner_choice")[] })),
    });
    await submit(a, question.id, { partner_choice_user_id: a.userId.toUpperCase(), text: "me" });
    const day = question.couple_day_id!;
    expect((await details(t, a, day))[0].selected_user_id).toBe(a.userId);
  });

  test("editing text moves the answered time and locks once the partner answers", async () => {
    const { t, a, b, question } = await readyCouple();
    const answerId = await submit(a, question.id, { text: "draft" });
    vi.setSystemTime(new Date("2026-10-10T10:30:00.000Z"));
    const edit = (user: TestUser, text: string | null) => editText(t, user, question.id, text);
    expect(await edit(a, "better")).toBe(answerId);
    const [detail] = await details(t, a, question.couple_day_id!);
    expect(detail).toMatchObject({ text_body: "better", answered_at: "2026-10-10T10:30:00.000Z" });
    await expect(edit(a, null)).rejects.toThrow(/42501.*verified encryption required/);
    await expect(t.run((ctx) => updateDailyAnswerText(ctx, a.userId, question.id, "plain words", {
      clientOperationId: newUuid(), clientId: CLIENT_ID, clientSequence: 1, localCreatedAt: new Date().toISOString(),
    }, { answerId, previous: newUuid(), proof: "plain" }))).rejects.toThrow(/42501.*verified encryption required/);
    await expect(edit(b, "x")).rejects.toThrow(/22023.*there is no answer to edit/);
    await submit(b, question.id, { text: "my turn" });
    await expect(edit(a, "too late")).rejects.toThrow(/23514.*answers cannot be edited after your partner has answered/);
  });
});

describe("partner pushes", () => {
  const outboxFor = (t: TestConvex, user: TestUser) =>
    t.run(async (ctx) =>
      (await ctx.db.query("notification_outbox").collect()).filter((row) => row.recipient_user_id === user.userId),
    );
  const pushesDue = async (t: TestConvex, at = "2026-10-10T10:00:10.000Z") => {
    const timestamp = await transactionClock(t);
    vi.setSystemTime(new Date(timestamp(at)));
    return await deliverDuePushes(t);
  };

  test("the first answer tells the partner, and the second tells the first that both answers are ready", async () => {
    const { t, a, b, question } = await readyCouple();
    await addDevice(t, a.userId);
    await addDevice(t, b.userId);
    await submit(a, question.id, { text: "hello" });
    expect((await outboxFor(t, b)).map((row) => row.kind)).toEqual(["daily_challenge_completed"]);
    // The push waits a little, so a quick answer from the partner can change it.
    expect(await deliverDuePushes(t)).toEqual([]);
    const [toB] = await pushesDue(t);
    expect(toB).toMatchObject({ title: "Your partner answered today's question" });
    expect(toB.payload).toMatchObject({
      type: "daily_challenge_completed",
      instance_ids: [question.id],
      deeplink: `paeonia://daily/today?coupleDayId=${question.couple_day_id}`,
    });

    vi.setSystemTime(new Date("2026-10-10T11:00:00.000Z"));
    await submit(b, question.id, { text: "hi" });
    expect((await outboxFor(t, a)).map((row) => row.kind)).toEqual(["partner_answered"]);
    const [toA] = await pushesDue(t, "2026-10-10T11:00:10.000Z");
    expect(toA).toMatchObject({ title: "Your partner answered too" });
    expect(toA.payload).toMatchObject({
      type: "partner_answered",
      instance_ids: [question.id],
      question_count: 1,
      deeplink: `paeonia://daily/reveal?instanceId=${question.id}&coupleDayId=${question.couple_day_id}`,
    });
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("someone who turned off partner answers gets no 'answered too' push", async () => {
    const { t, a, b, question } = await readyCouple();
    await addDevice(t, a.userId);
    await addDevice(t, b.userId);
    await a.as.mutation(api.identity.set_notification_preference, { p_column: "partner_answered_enabled", p_enabled: false });
    await submit(a, question.id, { text: "hello" });
    const firstAnswerClock = await transactionClock(t);
    vi.setSystemTime(new Date("2026-10-10T10:00:30.000Z"));
    await submit(b, question.id, { text: "hi" });
    // b answered second and has the setting on, so b still hears that a's answer is ready.
    const delivered = await pushesDue(t, firstAnswerClock("2026-10-10T10:00:10.000Z"));
    expect(delivered.map((push) => [push.target_device_id, push.payload.type])).toEqual([
      [(await outboxFor(t, b))[0].target_device_id, "partner_answered"],
    ]);
    expect(await outboxFor(t, a)).toEqual([]);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("turning off partner answers after the push was queued stops it when it is due", async () => {
    const { t, a, b, question } = await readyCouple();
    await addDevice(t, a.userId);
    await submit(a, question.id, { text: "hello" });
    await submit(b, question.id, { text: "hi" });
    expect((await outboxFor(t, a)).map((row) => row.kind)).toEqual(["partner_answered"]);
    await a.as.mutation(api.identity.set_notification_preference, { p_column: "partner_answered_enabled", p_enabled: false });
    expect(await pushesDue(t)).toEqual([]);
    expect(await outboxFor(t, a)).toEqual([expect.objectContaining({ kind: "partner_answered", failed_at: expect.any(String) })]);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("answering back and seeing the reveal before the push goes out drops it", async () => {
    const { t, a, b, question } = await readyCouple();
    await addDevice(t, b.userId);
    await submit(a, question.id, { text: "hello" });
    await submit(b, question.id, { text: "quick reply" });
    await b.as.mutation(api.chatPresence.mark_daily_answer_seen, { p_instance_id: question.id });
    expect(await pushesDue(t)).toEqual([]);
    expect(await outboxFor(t, b)).toEqual([
      expect.objectContaining({ kind: "daily_challenge_completed", last_error: "notification is out of date" }),
    ]);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("answering second without seeing the partner's answer still brings the push", async () => {
    // b composed before a's answer reached b's phone, so b's app showed no reveal.
    const { t, a, b, question } = await readyCouple();
    await addDevice(t, b.userId);
    await submit(a, question.id, { text: "hello" });
    await submit(b, question.id, { text: "sent before seeing it" });
    const [push] = await pushesDue(t);
    expect(push).toMatchObject({ title: "Your partner answered too" });
    expect(push.payload).toMatchObject({
      type: "partner_answered",
      deeplink: `paeonia://daily/reveal?instanceId=${question.id}&coupleDayId=${question.couple_day_id}`,
    });
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("an answer the first partner already opened sends nothing", async () => {
    const { t, a, b, question } = await readyCouple();
    await addDevice(t, a.userId);
    await submit(a, question.id, { text: "hello" });
    await submit(b, question.id, { text: "reply" });
    await a.as.mutation(api.chatPresence.mark_daily_answer_seen, { p_instance_id: question.id });
    expect(await pushesDue(t)).toEqual([]);
    expect(await outboxFor(t, a)).toEqual([
      expect.objectContaining({ kind: "partner_answered", last_error: "notification is out of date" }),
    ]);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("a late answer and today's answer in a row send one push for both", async () => {
    const { t, a, b, question: yesterday } = await readyCouple();
    await addDevice(t, b.userId);
    await submit(b, yesterday.id, { text: "waiting for you" });
    await t.run(async (ctx) => {
      for (const row of await ctx.db.query("notification_outbox").collect()) await ctx.db.delete(row._id);
    });

    await nextDay(a, "11");
    const todays = await currentQuestionFor(t, a.userId);
    await submit(a, yesterday.id, { text: "sorry, late" });
    await submit(a, todays.id, { text: "today" });
    expect(await outboxFor(t, b)).toHaveLength(1);
    const [push] = await pushesDue(t, "2026-10-11T10:00:10.000Z");
    // Today's question still waits for b, so the push asks for that answer.
    expect(push.payload).toMatchObject({
      type: "daily_challenge_completed",
      deeplink: `paeonia://daily/today?coupleDayId=${todays.couple_day_id}`,
    });
    expect([...(push.payload.instance_ids as string[])].sort()).toEqual([yesterday.id, todays.id].sort());
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("the first answer rings ten seconds later", async () => {
    const { t, a, b, question } = await readyCouple();
    await addDevice(t, b.userId);
    await submit(a, question.id, { text: "hello" });
    expect(await pushesDue(t, "2026-10-10T10:00:09.999Z")).toEqual([]);
    const [push] = await pushesDue(t, "2026-10-10T10:00:10.000Z");
    expect(push).toMatchObject({ title: "Your partner answered today's question", deliver_quietly: false });
    expect(buildAppApsPayload(push).aps).toMatchObject({ sound: "default" });
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("answering within the ten seconds turns the partner's push into 'answered too'", async () => {
    const { t, a, b, question } = await readyCouple();
    await addDevice(t, b.userId);
    await submit(a, question.id, { text: "hello" });
    const firstAnswerClock = await transactionClock(t);
    expect((await outboxFor(t, b)).map((row) => row.kind)).toEqual(["daily_challenge_completed"]);
    vi.setSystemTime(new Date("2026-10-10T10:00:05.000Z"));
    await submit(b, question.id, { text: "together" });
    const [push] = await pushesDue(t, firstAnswerClock("2026-10-10T10:00:10.000Z"));
    expect(push).toMatchObject({ title: "Your partner answered too" });
    expect(push.payload).toMatchObject({ type: "partner_answered", question_count: 1 });
    expect((await outboxFor(t, b)).map((row) => row.kind)).toEqual(["partner_answered"]);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  /** b answered yesterday's and today's question, and a answers yesterday's late. b's push about it has gone out. */
  async function afterLateAnswerPush() {
    const { t, couple, a, b, question: yesterday } = await readyCouple();
    const device = await addDevice(t, b.userId);
    await submit(b, yesterday.id, { text: "waiting for you" });
    await nextDay(a, "11");
    const todays = await currentQuestionFor(t, a.userId);
    await submit(b, todays.id, { text: "today too" });
    await t.run(async (ctx) => {
      for (const row of await ctx.db.query("notification_outbox").collect()) await ctx.db.delete(row._id);
    });
    const lateAnswer = op();
    await submit(a, yesterday.id, { text: "sorry, late" }, undefined, lateAnswer);
    const [first] = await pushesDue(t, "2026-10-11T10:00:10.000Z");
    expect(first).toMatchObject({ target_device_id: device.id, deliver_quietly: false, apns_collapse_id: `daily:${couple.coupleId}` });
    expect(first.payload).toMatchObject({ type: "partner_answered", question_count: 1 });
    return { t, a, b, yesterday, todays, first, lateAnswer };
  }

  test("an answer soon after the push replaces it quietly and counts both questions", async () => {
    const { t, a, b, yesterday, todays, first, lateAnswer } = await afterLateAnswerPush();
    // The phone retries the late answer. It was saved already, so nothing new goes out.
    await submit(a, yesterday.id, { text: "sorry, late" }, undefined, lateAnswer);
    expect(await outboxFor(t, b)).toHaveLength(1);
    vi.setSystemTime(new Date("2026-10-11T10:03:00.000Z"));
    await submit(a, todays.id, { text: "and today" });
    expect(await outboxFor(t, b)).toHaveLength(2);
    const [update] = await pushesDue(t, "2026-10-11T10:03:10.000Z");
    expect(update).toMatchObject({
      title: "Your partner answered too",
      apns_collapse_id: first.apns_collapse_id,
      deliver_quietly: true,
    });
    expect(update.payload).toMatchObject({ type: "partner_answered", question_count: 2 });
    const aps = buildAppApsPayload(update).aps as Record<string, unknown>;
    expect(aps["interruption-level"]).toBe("passive");
    expect(aps.sound).toBeUndefined();
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("an answer after the follow-up window rings again with a fresh push", async () => {
    const { t, a, todays } = await afterLateAnswerPush();
    vi.setSystemTime(new Date("2026-10-11T10:06:00.000Z"));
    await submit(a, todays.id, { text: "and today" });
    const [push] = await pushesDue(t, "2026-10-11T10:06:10.000Z");
    expect(push).toMatchObject({ deliver_quietly: false });
    expect(push.payload).toMatchObject({ type: "partner_answered", question_count: 1, instance_ids: [todays.id] });
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });
});

describe("seen answers", () => {
  test("each side sees when the other first saw their answer", async () => {
    const { t, a, b, question } = await readyCouple();
    const seen = (user: TestUser) => user.as.mutation(api.chatPresence.mark_daily_answer_seen, { p_instance_id: question.id });
    const row = async (user: TestUser) => (await today(user)).find((item) => item.instance_id === question.id)!;

    await submit(a, question.id, { text: "mine" });
    // b can't read a's answer before answering, so b can't have seen it.
    await expect(seen(b)).rejects.toThrow(/23514.*partner answer is not visible yet/);

    vi.setSystemTime(new Date("2026-10-10T11:00:00.000Z"));
    await submit(b, question.id, { text: "reply" });
    expect(await row(a)).toMatchObject({ partner_answer_seen_at: null, own_answer_seen_by_partner_at: null });

    vi.setSystemTime(new Date("2026-10-10T12:00:00.000Z"));
    await seen(a);
    vi.setSystemTime(new Date("2026-10-10T13:00:00.000Z"));
    await seen(a);
    expect(await row(a)).toMatchObject({ partner_answer_seen_at: "2026-10-10T12:00:00.000Z", own_answer_seen_by_partner_at: null });
    expect(await row(b)).toMatchObject({ partner_answer_seen_at: null, own_answer_seen_by_partner_at: "2026-10-10T12:00:00.000Z" });
    const history = (await b.as.query(api.daily.get_daily_questions_history, {})).rows;
    expect(history.find((item) => item.instance_id === question.id)).toMatchObject({
      own_answer_seen_by_partner_at: "2026-10-10T12:00:00.000Z",
    });

    const stranger = await createSignedInUser(t);
    await expect(
      stranger.as.mutation(api.chatPresence.mark_daily_answer_seen, { p_instance_id: question.id }),
    ).rejects.toThrow(/42501/);
  });
});

describe("shuffle", () => {
  test("swaps the day's question for both partners, skips the old one, and stops once someone answered", async () => {
    const { t, a, b, question: before } = await readyCouple();
    const rows = await shuffle(b);
    expect(rows).toHaveLength(1);
    const replaced = rows[0];
    expect(replaced.instance_id).not.toBe(before.id);
    expect(replaced.question_id).not.toBe(before.question_id);
    expect((await today(a)).map((row) => row.instance_id)).toEqual([replaced.instance_id]);
    const state = await t.run(async (ctx) => ({
      old: await ctx.db.query("daily_question_instances").withIndex("by_uuid", (q) => q.eq("id", before.id)).unique(),
      shuffles: await ctx.db.query("daily_question_shuffles").collect(),
    }));
    expect(state.old).toMatchObject({ status: "shuffled", replaced_by_instance_id: replaced.instance_id });
    const timestamp = await transactionClock(t);
    expect(state.old?.replaced_at).toBe(timestamp("2026-10-10T10:00:00.000Z"));
    expect(state.shuffles).toEqual([
      expect.objectContaining({
        user_id: b.userId,
        skipped_instance_id: before.id,
        replacement_instance_id: replaced.instance_id,
        exclude_until: timestamp("2026-10-24T10:00:00.000Z"),
      }),
    ]);

    await expect(submit(a, before.id, { text: "late" })).rejects.toThrow(/23514.*shuffled daily questions cannot be answered/);
    await expect(editText(t, a, before.id, "x")).rejects.toThrow(/23514.*shuffled daily questions cannot be edited/);

    // Once the partner has answered, the question is theirs to share and stays.
    await submit(a, replaced.instance_id, { text: "answered" });
    await expect(shuffle(b)).rejects.toThrow(/23514.*answered daily questions cannot be shuffled/);
  });

  test("needs a signed-in user in an entitled couple", async () => {
    const { t } = await readyCouple();
    await expect(t.mutation(api.daily.shuffle_daily_question_snapshot, op())).rejects.toThrow(/42501.*authenticated user required/);
    const lonely = await createSignedInUser(t);
    await expect(shuffle(lonely)).rejects.toThrow(/42501.*active entitled couple access is required/);
    const unpaid = await createCouple(t, { entitled: false });
    await expect(shuffle(unpaid.first)).rejects.toThrow(/42501.*active entitled couple access is required/);
  });

  test("a replayed shuffle changes nothing the second time", async () => {
    const { t, a } = await readyCouple();
    const args = op();
    const first = await shuffle(a, args);
    const second = await shuffle(a, args);
    expect(second.map((row) => row.instance_id)).toEqual(first.map((row) => row.instance_id));
    expect(await t.run((ctx) => ctx.db.query("daily_question_shuffles").collect())).toHaveLength(1);
  });

  test("allows 30 shuffles a day per person and refuses the 31st", async () => {
    const { t, a } = await readyCouple({ questions: textQuestions(45) });
    for (let index = 0; index < 30; index += 1) {
      await shuffle(a);
    }
    await expect(shuffle(a)).rejects.toThrow(/23514.*daily shuffle limit reached/);
    expect(await t.run((ctx) => ctx.db.query("daily_question_shuffles").collect())).toHaveLength(30);
  }, 60_000);

  test("a skipped question stays out for both partners for 14 days", async () => {
    // Three questions: the day's question and two spares. Two skips use up the spares, and the
    // skipped ones and today's are all out, for either partner.
    const { a, b } = await readyCouple({ questions: textQuestions(3) });
    await shuffle(a);
    await shuffle(b);
    await expect(shuffle(a)).rejects.toThrow(/22023.*no eligible daily questions are available/);
    await expect(shuffle(b)).rejects.toThrow(/22023.*no eligible daily questions are available/);
  });

  test("a skipped question stays away on later days and comes back once 14 days have passed", async () => {
    // Two questions. While the skipped one is out, the couple gets the other one again every day.
    const { a, b, question: skipped } = await readyCouple({ questions: textQuestions(2) });
    const other = currentOf(await shuffle(a)).question_id;
    expect(other).not.toBe(skipped.question_id);
    expect(currentOf(await nextDay(b, "11")).question_id).toBe(other);
    expect(currentOf(await nextDay(a, "23")).question_id).toBe(other);
    // The skip was at 10:00 on 10 October.
    vi.setSystemTime(new Date("2026-10-24T12:00:00.000Z"));
    expect(currentOf(await start(b)).question_id).toBe(skipped.question_id);
  });
});

describe("skipping while a partner is writing", () => {
  const setDraft = (user: TestUser, instanceId: string, hasDraft: boolean) =>
    user.as.mutation(api.daily.set_daily_draft, { p_instance_id: instanceId, p_has_draft: hasDraft });

  test("only the couple can report a draft on its question", async () => {
    const { t, question } = await readyCouple();
    const outsider = await newCouple(t);
    await expect(setDraft(outsider.first, question.id, true)).rejects.toThrow(/42501.*active entitled couple access is required/);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("a partner's draft shows in the other's snapshot and blocks both skips until it is cleared", async () => {
    const { t, a, b, question } = await readyCouple();
    await setDraft(b, question.id, true);
    expect(currentOf(await today(a)).partner_has_draft).toBe(true);
    expect(currentOf(await today(b)).partner_has_draft).toBe(false);
    await expect(shuffle(a)).rejects.toThrow(/23514.*partner is answering this daily question/);

    await setDraft(b, question.id, false);
    expect(currentOf(await today(a)).partner_has_draft).toBe(false);
    expect(currentOf(await shuffle(a)).instance_id).not.toBe(question.id);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("the partner's snapshot names the question the other skipped, and the skipper's own does not", async () => {
    const { a, b, question } = await readyCouple();
    const replaced = currentOf(await shuffle(a));
    expect(replaced.partner_skipped_instance_id).toBeNull();
    expect(currentOf(await today(b))).toMatchObject({
      instance_id: replaced.instance_id,
      partner_skipped_instance_id: question.id,
    });
  });
});

describe("time zones and day boundaries", () => {
  test("the couple day follows the westmost partner and bounds a first answer", async () => {
    const t = newTest();
    await seedCatalog(t, textQuestions(12));
    const couple = await newCouple(t, { timeZones: ["Europe/Oslo", "America/Los_Angeles"] });
    const at = "2026-10-10T23:30:00.000Z";
    vi.setSystemTime(new Date(at));
    const rows = await start(couple.first, op(at));
    expect(rows[0]).toMatchObject({ local_date: "2026-10-10", starts_at: "2026-10-10T07:00:00.000Z", ends_at: "2026-10-11T07:00:00.000Z" });
    const question = rows[0].instance_id;
    await expect(submit(couple.first, question, { text: "x" }, "2026-10-11T07:00:00.000Z")).rejects.toThrow(
      /23514.*daily answer timestamp is outside the question day/,
    );
    await expect(submit(couple.first, question, { text: "x" }, "2026-10-10T06:59:59.999Z")).rejects.toThrow(
      /23514.*daily answer timestamp is outside the question day/,
    );
    await expect(submit(couple.first, question, { text: "x" }, "2026-10-11T06:59:59.000Z")).resolves.toEqual(expect.any(String));
  });

  test("a partner who changes time zone mid-day does not move the day that already started", async () => {
    const { t, a, b, question } = await readyCouple();
    const started = { local_date: "2026-10-10", starts_at: "2026-10-09T22:00:00.000Z", ends_at: "2026-10-10T22:00:00.000Z" };
    expect(currentOf(await today(a))).toMatchObject(started);
    // Los Angeles is now the westmost zone. Its 10 October runs until 07:00 UTC on the 11th.
    vi.setSystemTime(new Date("2026-10-10T15:00:00.000Z"));
    await setTimeZone(t, b.userId, "America/Los_Angeles");
    expect(currentOf(await start(b))).toMatchObject({ ...started, instance_id: question.id });
    expect(currentOf(await today(a))).toMatchObject({ ...started, instance_id: question.id });
    // The day still ends at midnight in Oslo. An answer written before then, sent later, still counts.
    vi.setSystemTime(new Date("2026-10-10T22:30:00.000Z"));
    await expect(submit(a, question.id, { text: "late" })).rejects.toThrow(
      /23514.*daily answer timestamp is outside the question day/,
    );
    await expect(submit(a, question.id, { text: "in time" }, "2026-10-10T21:59:00.000Z")).resolves.toEqual(expect.any(String));
  });

  test("when the westmost partner moves further west, the rest of their day is a couple day of its own", async () => {
    const { t, a, b, question } = await readyCouple();
    vi.setSystemTime(new Date("2026-10-10T15:00:00.000Z"));
    await setTimeZone(t, b.userId, "America/Los_Angeles");
    // Midnight in Oslo ended the day that started there. In Los Angeles it is 15:30 on 10 October.
    vi.setSystemTime(new Date("2026-10-10T22:30:00.000Z"));
    const rest = currentOf(await start(b));
    expect(rest).toMatchObject({ local_date: "2026-10-10", starts_at: "2026-10-10T22:00:00.000Z", ends_at: "2026-10-11T07:00:00.000Z" });
    expect(rest.instance_id).not.toBe(question.id);
    await submit(a, rest.instance_id, { text: "after midnight" });
    const [snapshot] = await a.as.query(api.daily.get_today_daily_challenge_snapshot, {});
    expect(snapshot).toMatchObject({ couple_day_id: rest.couple_day_id, streak: { current_user_contributed_today: true } });

    vi.setSystemTime(new Date("2026-10-11T07:00:00.000Z"));
    expect(currentOf(await start(a))).toMatchObject({
      local_date: "2026-10-11",
      starts_at: "2026-10-11T07:00:00.000Z",
      ends_at: "2026-10-12T07:00:00.000Z",
    });
  });

  test("both halves of a date after a move west count once for the streak", async () => {
    const { t, a, b, question } = await readyCouple();
    await submit(a, question.id, { text: "mine" });
    await submit(b, question.id, { text: "yours" });
    vi.setSystemTime(new Date("2026-10-10T15:00:00.000Z"));
    await setTimeZone(t, b.userId, "America/Los_Angeles");
    vi.setSystemTime(new Date("2026-10-10T22:30:00.000Z"));
    const rest = currentOf(await start(b));
    await submit(a, rest.instance_id, { text: "mine again" });
    await submit(b, rest.instance_id, { text: "yours again" });
    const [streak] = await a.as.query(api.streaks.get_couple_streak, {});
    expect(streak).toMatchObject({ current_count: 1, last_qualified_date: "2026-10-10" });

    // Within the deadline the card shows, the next date carries the streak on.
    const nextAt = new Date(Date.parse(streak.next_activity_deadline_at!) - 3_600_000).toISOString();
    vi.setSystemTime(new Date(nextAt));
    const next = currentOf(await start(a));
    await submit(a, next.instance_id, { text: "next day" });
    await submit(b, next.instance_id, { text: "next day too" });
    expect((await a.as.query(api.streaks.get_couple_streak, {}))[0]).toMatchObject({ current_count: 2 });
  });

  test("when the westmost partner moves east, the next day starts where the day that started ends", async () => {
    const LOS_ANGELES: [string, string] = ["America/Los_Angeles", "America/Los_Angeles"];
    const { t, a, b, question } = await readyCouple({ timeZones: LOS_ANGELES });
    vi.setSystemTime(new Date("2026-10-10T20:00:00.000Z"));
    await setTimeZone(t, a.userId, "Europe/Oslo");
    await setTimeZone(t, b.userId, "Europe/Oslo");
    vi.setSystemTime(new Date("2026-10-11T07:00:00.000Z"));
    const next = currentOf(await start(a));
    expect(next).toMatchObject({ local_date: "2026-10-11", starts_at: "2026-10-11T07:00:00.000Z", ends_at: "2026-10-11T22:00:00.000Z" });
    // Written at 01:00 in Oslo, while the Los Angeles day still ran, and sent later. It counts for that day.
    await submit(a, question.id, { text: "late" }, "2026-10-10T23:00:00.000Z");
    const activity = await t.run((ctx) => ctx.db.query("couple_activity_events").collect());
    expect(activity.map((event) => event.couple_day_id)).toEqual([question.couple_day_id]);
  });

  test("a start at the same instant lands on different couple days for different zones", async () => {
    const t = newTest();
    await seedCatalog(t, textQuestions(12));
    const oslo = await newCouple(t, { timeZones: OSLO });
    const auckland = await newCouple(t, { timeZones: ["Pacific/Auckland", "Pacific/Auckland"] });
    const at = "2026-10-10T20:00:00.000Z";
    vi.setSystemTime(new Date(at));
    const [osloRow] = await start(oslo.first, op(at));
    const [aucklandRow] = await start(auckland.first, op(at));
    expect(osloRow.local_date).toBe("2026-10-10");
    expect(aucklandRow.local_date).toBe("2026-10-11");
  });

  test("a question one partner answered carries over, and the other can still answer it late", async () => {
    const { a, b, question } = await readyCouple();
    await submit(a, question.id, { text: "waiting" });
    await nextDay(b, "11");
    const rows = await today(b);
    expect(rows).toHaveLength(2);
    expect(rows[0].is_current_day).toBe(true);
    expect(rows[1]).toMatchObject({ instance_id: question.id, is_current_day: false, can_view_partner_answer: false, local_date: "2026-10-10" });
    // a sees it too, waiting for b.
    expect((await today(a)).map((row) => row.instance_id)).toContain(question.id);

    // b answers late and the exchange resolves. It stays on the list for the rest of the day it finished.
    await submit(b, question.id, { text: "sorry, late" });
    const after = (await today(b)).find((row) => row.instance_id === question.id)!;
    expect(after).toMatchObject({ is_current_day: false, can_view_partner_answer: true });
    await nextDay(b, "12");
    expect((await today(b)).some((row) => row.instance_id === question.id)).toBe(false);
  });

  test("a question nobody answered ends with its day", async () => {
    const { a, question } = await readyCouple();
    await nextDay(a, "11");
    expect((await today(a)).map((row) => row.instance_id)).not.toContain(question.id);
    await expect(submit(a, question.id, { text: "too late" })).rejects.toThrow(
      /23514.*daily answer timestamp is outside the question day/,
    );
  });
});

describe("history", () => {
  test("lists what the viewer answered, newest day first, with the day each exchange finished", async () => {
    const { t, a, b, question: first } = await readyCouple();
    await submit(a, first.id, { text: "one" });
    expect((await b.as.query(api.daily.get_daily_questions_history, {})).rows).toEqual([]);
    vi.setSystemTime(new Date("2026-10-11T10:00:00.000Z"));
    await submit(b, first.id, { text: "reply" });
    await nextDay(a, "12");
    const third = await currentQuestionFor(t, a.userId);
    await submit(a, third.id, { text: "three" });
    const rows = (await a.as.query(api.daily.get_daily_questions_history, {})).rows;
    expect(rows.map((row) => [row.instance_id, row.effective_local_date, row.can_view_partner_answer, row.is_current_day])).toEqual([
      [third.id, "2026-10-12", false, false],
      [first.id, "2026-10-11", true, false],
    ]);
    const details = (await a.as.query(api.daily.get_daily_answer_history_details, {})).rows;
    expect(details.map((row) => unsealed(row.text_body))).toEqual(["three", "one", "reply"]);
  });

  test("pages by the viewer's own answers, so a long answer history reads in bounded pages", async () => {
    const { t, a, b, question } = await readyCouple({ enforceLimits: true });
    await submit(a, question.id, { text: "one" });
    await submit(b, question.id, { text: "reply" });
    // Later answers that lead nowhere, such as ones from a couple that is gone. Reading them all at
    // once would pass Convex's 4,096 index reads per call.
    await t.run(async (ctx) => {
      for (let i = 0; i < 4_500; i += 1) {
        const at = new Date(Date.parse("2026-10-10T13:00:00.000Z") + i * 1000).toISOString();
        await ctx.db.insert("daily_question_answers", {
          id: newUuid(), instance_id: newUuid(), user_id: a.userId, created_at: at, updated_at: at, moderation_status: "visible",
        });
      }
    });
    const pages = async (path: typeof api.daily.get_daily_questions_history | typeof api.daily.get_daily_answer_history_details) => {
      const rows: { instance_id: string }[] = [];
      let before: string | null = null;
      let count = 0;
      do {
        const page: { rows: { instance_id: string }[]; next_before: string | null } = await a.as.query(path, { p_before: before });
        rows.push(...page.rows);
        before = page.next_before;
        count += 1;
      } while (before !== null);
      return { rows, count };
    };
    const questions = await pages(api.daily.get_daily_questions_history);
    expect(questions.rows.map((row) => row.instance_id)).toEqual([question.id]);
    expect(questions.count).toBeGreaterThan(40);
    expect((await pages(api.daily.get_daily_answer_history_details)).rows).toHaveLength(2);
  }, 60_000);

  test("an exchange stays on the day it finished after a partner changes time zone", async () => {
    const { t, a, b, question } = await readyCouple();
    await submit(a, question.id, { text: "one" });
    // 07:00 on 2026-10-11 in Oslo, still 22:00 on 2026-10-10 in Los Angeles.
    vi.setSystemTime(new Date("2026-10-11T05:00:00.000Z"));
    await submit(b, question.id, { text: "reply" });
    const history = async () =>
      ((await a.as.query(api.daily.get_daily_questions_history, {})).rows).map((row) => row.effective_local_date);
    expect(await history()).toEqual(["2026-10-11"]);
    await setTimeZone(t, b.userId, "America/Los_Angeles");
    expect(await history()).toEqual(["2026-10-11"]);
  });
});

describe("questions the couple had before", () => {
  test("once every question was used, the one the couple had longest ago comes back first, even when it cannot resurface", async () => {
    const { t, a } = await readyCouple({ questions: textQuestions(3).map((item) => ({ ...item, resurfaceable: false })) });
    await nextDay(a, "11");
    await nextDay(a, "12");
    const [first, second, third] = await dailyQuestionsFor(t, a.userId);
    expect(new Set([first.question_id, second.question_id, third.question_id]).size).toBe(3);
    await nextDay(a, "13");
    expect((await currentQuestionFor(t, a.userId)).question_id).toBe(first.question_id);
  });

  test("a question that can resurface stays away for its months, then comes back with the day it was answered", async () => {
    // The couple gets "first", "second" and "again" on 10, 11 and 12 October. Only "again" may come
    // back, after a month. Once all three were used, a question that cannot come back yet loses to
    // the one the couple had longest ago, so "again" shows up only when its month has passed.
    const t = newTest();
    const seeded = await seedCatalog(t, [
      { key: "first", resurfaceable: false },
      { key: "second", resurfaceable: false },
      { key: "again", months: 1 },
    ]);
    const activate = (keys: string[]) =>
      t.run(async (ctx) => {
        for (const question of seeded) {
          const row = await ctx.db.query("questions").withIndex("by_uuid", (q) => q.eq("id", question.id)).unique();
          await ctx.db.patch(row!._id, { status: keys.includes(question.key) ? "active" : "draft" });
        }
      });
    await activate(["first"]);
    const { first: a, second: b } = await newCouple(t, { timeZones: OSLO });
    expect(currentOf(await start(a)).question_key).toBe("first");
    await activate(["first", "second"]);
    expect(currentOf(await nextDay(a, "11")).question_key).toBe("second");
    await activate(["first", "second", "again"]);
    const again = currentOf(await nextDay(a, "12"));
    expect(again.question_key).toBe("again");
    await submit(a, again.instance_id, { text: "one" });
    await submit(b, again.instance_id, { text: "two" });

    vi.setSystemTime(new Date("2026-11-11T10:00:00.000Z"));
    expect(currentOf(await start(a)).question_key).toBe("first");
    vi.setSystemTime(new Date("2026-11-12T12:00:00.000Z"));
    expect(currentOf(await start(a))).toMatchObject({
      question_key: "again",
      earlier_round_count: 1,
      latest_earlier_round_local_date: "2026-10-12",
    });
  });
});

describe("get_daily_challenge_snapshot", () => {
  async function todayDayId(t: TestConvex) {
    return await t.run(async (ctx) => (await ctx.db.query("couple_days").first())!.id);
  }

  test("matches the start mutation's snapshot for the same day and names the day window", async () => {
    const { t, a } = await readyCouple();
    const dayId = await todayDayId(t);
    const [started] = await a.as.mutation(api.daily.start_daily_challenge_snapshot, op());
    const [watched] = await a.as.query(api.daily.get_daily_challenge_snapshot, { p_couple_day_id: dayId });
    expect(watched).toEqual(started);
    expect(watched.questions).toHaveLength(1);
    expect(watched).toMatchObject({
      couple_day_id: dayId,
      local_date: "2026-10-10",
      anchor_time_zone_id: "Europe/Oslo",
      starts_at: "2026-10-09T22:00:00.000Z",
      ends_at: "2026-10-10T22:00:00.000Z",
    });
    const [oneShot] = await a.as.query(api.daily.get_today_daily_challenge_snapshot, {});
    expect(oneShot.couple_day_id).toBe(dayId);
    expect(oneShot.ends_at).toBe(watched.ends_at);
  });

  test("today's snapshot ignores the day key and finds the new day after midnight", async () => {
    const { t, a } = await readyCouple();
    const dayId = await todayDayId(t);
    const [keyed] = await a.as.query(api.daily.get_today_daily_challenge_snapshot, { p_day_key: "2026-10-10" });
    expect(keyed.couple_day_id).toBe(dayId);
    vi.setSystemTime(new Date("2026-10-10T22:30:00.000Z"));
    const [afterMidnight] = await a.as.query(api.daily.get_today_daily_challenge_snapshot, {
      p_day_key: keyed.ends_at ?? undefined,
    });
    expect(afterMidnight.couple_day_id).toBeNull();
    expect(afterMidnight.ends_at).toBeNull();
  });

  test("accepts an uppercase id and does not change with the clock", async () => {
    const { t, a } = await readyCouple();
    const dayId = await todayDayId(t);
    const [first] = await a.as.query(api.daily.get_daily_challenge_snapshot, { p_couple_day_id: dayId.toUpperCase() });
    vi.setSystemTime(new Date("2026-10-10T15:00:00.000Z"));
    const [later] = await a.as.query(api.daily.get_daily_challenge_snapshot, { p_couple_day_id: dayId });
    expect(later).toEqual(first);
  });

  test("a shuffle, a partner's answer, and a reveal change the result", async () => {
    const { t, a, b } = await readyCouple();
    const dayId = await todayDayId(t);
    const read = async (user: TestUser) => (await user.as.query(api.daily.get_daily_challenge_snapshot, { p_couple_day_id: dayId }))[0];
    const before = await read(b);

    await shuffle(b);
    const shuffled = await read(b);
    expect(shuffled.questions.map((row) => row.instance_id)).not.toEqual(before.questions.map((row) => row.instance_id));
    const question = shuffled.questions[0].instance_id;

    await submit(a, question, { text: "hello" });
    const partnerAnswered = await read(b);
    expect(partnerAnswered.questions[0].partner_answer_id).not.toBeNull();
    expect(partnerAnswered.questions[0].can_view_partner_answer).toBe(false);
    expect(partnerAnswered.answer_details.every((row) => row.text_body === null || row.is_own_answer)).toBe(true);

    await submit(b, question, { text: "reply" });
    const revealed = await read(b);
    expect(revealed.questions[0].can_view_partner_answer).toBe(true);
    expect(unsealed(revealed.answer_details.find((row) => !row.is_own_answer)!.text_body)).toBe("hello");
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("the shuffle snapshot carries the day it shuffled", async () => {
    const { t, a } = await readyCouple();
    const dayId = await todayDayId(t);
    const [snapshot] = await a.as.mutation(api.daily.shuffle_daily_question_snapshot, op());
    expect(snapshot.couple_day_id).toBe(dayId);
  });

  test("fails for people outside the couple, unknown days, and signed-out callers", async () => {
    const { t, a } = await readyCouple();
    const dayId = await todayDayId(t);
    const outsider = await createCouple(t, { timeZones: OSLO });
    const denied = /42501.*active entitled couple access is required/;
    await expect(
      outsider.first.as.query(api.daily.get_daily_challenge_snapshot, { p_couple_day_id: dayId }),
    ).rejects.toThrow(denied);
    await expect(
      a.as.query(api.daily.get_daily_challenge_snapshot, { p_couple_day_id: newUuid() }),
    ).rejects.toThrow(denied);
    await expect(t.query(api.daily.get_daily_challenge_snapshot, { p_couple_day_id: dayId })).rejects.toThrow(
      /42501.*authenticated user required/,
    );
    await expect(a.as.query(api.daily.get_daily_challenge_snapshot, { p_couple_day_id: "nope" })).rejects.toThrow(/22P02/);
  });

  test("fails once the couple lost access", async () => {
    const t = newTest();
    await seedCatalog(t, textQuestions(12));
    const couple = await createCouple(t, { timeZones: OSLO });
    await start(couple.first);
    const dayId = await todayDayId(t);
    await t.run(async (ctx) => {
      for (const row of await ctx.db.query("entitlement_grants").collect()) await ctx.db.delete(row._id);
    });
    await expect(
      couple.first.as.query(api.daily.get_daily_challenge_snapshot, { p_couple_day_id: dayId }),
    ).rejects.toThrow(/42501/);
  });
});

describe("the streak", () => {
  test("each partner's answer counts, and both together start the streak", async () => {
    const { t, a, b, question } = await readyCouple();
    await submit(a, question.id, { text: "mine" });
    const events = await t.run((ctx) => ctx.db.query("couple_activity_events").collect());
    expect(events.map((row) => [row.activity_kind, row.user_id, row.couple_day_id])).toEqual([
      ["daily_answer_submitted", a.userId, question.couple_day_id],
    ]);
    expect(await a.as.query(api.streaks.get_couple_streak, {})).toEqual([
      expect.objectContaining({ current_count: 0, current_user_contributed_today: true, partner_contributed_today: false }),
    ]);
    const [partnerView] = await b.as.query(api.daily.get_daily_challenge_snapshot, { p_couple_day_id: question.couple_day_id! });
    expect(partnerView.streak).toMatchObject({ current_user_contributed_today: false, partner_contributed_today: true });

    await submit(b, question.id, { text: "yours" });
    const [streak] = await b.as.query(api.streaks.get_couple_streak, {});
    expect(streak).toMatchObject({
      current_count: 1,
      longest_count: 1,
      last_qualified_date: "2026-10-10",
      // Local midnight two days after the qualifying day, in Oslo.
      next_activity_deadline_at: "2026-10-11T22:00:00.000Z",
      current_user_contributed_today: true,
      partner_contributed_today: true,
    });
    const [snapshot] = await b.as.query(api.daily.get_today_daily_challenge_snapshot, {});
    expect(snapshot.streak).toMatchObject({ current_count: 1 });
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("an answer counts on the day it was written only when it arrives within a day", async () => {
    const { t, a, b, question } = await readyCouple();
    const streakDayOf = (user: TestUser) =>
      t.run(async (ctx) =>
        (await ctx.db.query("couple_activity_events").collect()).find((row) => row.user_id === user.userId)?.couple_day_id,
      );
    // Written on the 10th before a night without signal, and sent the next morning.
    vi.setSystemTime(new Date("2026-10-11T07:00:00.000Z"));
    await submit(a, question.id, { text: "last night" }, "2026-10-10T21:00:00.000Z");
    expect(await streakDayOf(a)).toBe(question.couple_day_id);

    // Three days on, a phone clock set back to the 10th fills no missed day. The answer is kept and counts today.
    await nextDay(b, "13");
    const todays = await currentQuestionFor(t, b.userId);
    await submit(b, question.id, { text: "clock set back" }, "2026-10-10T12:00:00.000Z");
    expect(await streakDayOf(b)).toBe(todays.couple_day_id);
    const answers = await details(t, b, question.couple_day_id!);
    expect(answers.map((row) => row.answer_user_id).sort()).toEqual([a.userId, b.userId].sort());
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("a late answer counts on the day it was given", async () => {
    const { t, a, b, question } = await readyCouple();
    await submit(a, question.id, { text: "mine" });
    await nextDay(b, "11");
    const todays = await currentQuestionFor(t, b.userId);
    await submit(b, question.id, { text: "late" });
    const late = await t.run(async (ctx) =>
      (await ctx.db.query("couple_activity_events").collect()).find((row) => row.user_id === b.userId),
    );
    expect(late?.couple_day_id).toBe(todays.couple_day_id);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });
});

describe("reset_daily_challenge_for_testing", () => {
  test("clears today's answers and skips, then seeds a fresh question", async () => {
    const { t, couple, a, b, question: before } = await readyCouple();
    await shuffle(a);
    const question = await currentQuestionFor(t, a.userId);
    await submit(a, question.id, { text: "mine" });
    await submit(b, question.id, { text: "reply" });
    await a.as.mutation(api.chatPresence.mark_daily_answer_seen, { p_instance_id: question.id });
    const reset = await t.mutation(internal.daily.reset_daily_challenge_for_testing, { p_couple_id: couple.coupleId });
    expect(reset).toBe(1);
    const state = await t.run(async (ctx) => ({
      answers: await ctx.db.query("daily_question_answers").collect(),
      shuffles: await ctx.db.query("daily_question_shuffles").collect(),
      instances: await ctx.db.query("daily_question_instances").collect(),
      seen: await ctx.db.query("daily_answer_seen_states").collect(),
    }));
    expect(state.answers).toEqual([]);
    expect(state.seen).toEqual([]);
    expect(state.shuffles).toEqual([]);
    expect(state.instances).toHaveLength(1);
    expect(state.instances[0].status).toBe("active");
    expect(state.instances.map((row) => row.id)).not.toContain(before.id);
    await expect(t.mutation(internal.daily.reset_daily_challenge_for_testing, { p_couple_id: null })).rejects.toThrow(
      /22023.*p_couple_id is required/,
    );
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });
});
