import { afterEach, beforeEach, expect, test, vi } from "vitest";
import { api } from "./_generated/api";
import { seedCatalog } from "./daily.setup";
import { encryptedPair } from "./encryption.testHelpers";
import { getByUuid } from "./lib/db";
import { FIRST_DAY_QUESTION_KEY, materializeFirstDayDrafts } from "./lib/firstDay";
import { newUuid } from "./lib/ids";
import { failure, op } from "./media.testing";

beforeEach(() => {
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-10-10T12:00:00.000Z"));
});
afterEach(() => { vi.useRealTimers(); });

async function beforePairing() {
  const pair = await encryptedPair();
  const { t, alice, bob, coupleId } = pair;
  const [question] = await seedCatalog(t, [{ key: FIRST_DAY_QUESTION_KEY }, { key: "other" }]);
  // Temporarily withhold the fixture's relationship and approval while each account owns only a draft.
  const membership = await t.run(async (ctx) => {
    const couple = (await getByUuid(ctx, "couples", coupleId))!;
    const epoch = (await ctx.db.query("encryption_epochs").unique())!;
    await ctx.db.patch(couple._id, { status: "ended" });
    await ctx.db.patch(epoch._id, { accepted_by: undefined, acceptance: undefined });
    return { couple: couple._id, epoch: epoch._id };
  });
  const accept = async () => await t.run(async (ctx) => {
    await ctx.db.patch(membership.couple, { status: "active" });
    await materializeFirstDayDrafts(ctx, { coupleId, creatorUserId: alice.userId, partnerUserId: bob.userId });
  });
  const verify = async () => await t.run((ctx) =>
    ctx.db.patch(membership.epoch, { accepted_by: bob.deviceId, acceptance: "fixture" }));
  const version = question.versionId;
  const operation = op();
  const revision = operation.p_client_operation_id;
  await alice.as.mutation(api.firstDay.start_first_day_draft, {});
  const personal = await alice.seal("first_day_answer", version, revision, "private gift marker", "p");
  const save = (p_text = personal) => alice.as.mutation(api.firstDay.save_first_day_answer, {
    ...operation, p_question_version_id: version, p_text,
  });
  return { ...pair, accept, verify, version, revision, personal, save };
}

test("a first-day answer stays personal before a pair, never entering an answer or operation response", async () => {
  const { alice, bob, t, save, personal, version, revision } = await beforePairing();
  for (const input of [
    "plaintext", await alice.seal("first_day_answer", version, revision, "gift", "g"),
    await alice.seal("first_day_answer", newUuid(), revision, "gift", "p"),
    await bob.seal("first_day_answer", version, revision, "gift", "p"),
  ]) {
    expect((await failure(save(input))).code).toBe("42501");
  }
  await save();
  await save();
  const draft = await alice.as.query(api.firstDay.get_first_day_draft, {});
  expect(draft?.question).toMatchObject({ answer_text: personal, answer_revision: revision });
  const widget = await alice.as.query(api.firstDay.get_first_day_draft, { p_drawing_only: true });
  expect(widget).toMatchObject({ question: null, started_on: null });
  expect(JSON.stringify(widget)).not.toContain("p1.");
  expect(personal.split(".")[11]).toBe("-");
  expect(await bob.as.query(api.firstDay.get_first_day_draft, {})).toBeNull();
  const [drafts, answers, operations] = await t.run((ctx) => Promise.all([
    ctx.db.query("first_day_drafts").collect(), ctx.db.query("daily_question_answers").collect(),
    ctx.db.query("client_operations").collect(),
  ]));
  expect(drafts).toHaveLength(1);
  expect(answers).toEqual([]);
  expect(JSON.stringify([drafts, operations])).not.toContain("private gift marker");
  expect(JSON.stringify(operations)).not.toContain("p1.");
});

test("an offline inviter grants only the saved gift to the verified pair, even on a later day", async () => {
  const { alice, bob, t, save, accept, verify, version, coupleId, personal, revision } = await beforePairing();
  await save();
  await accept();
  const pending = () => alice.as.query(api.firstDay.get_pending_first_day_answer, {});
  const stored = () => t.run((ctx) => ctx.db.query("daily_question_answers").collect());
  expect(await pending()).toBeNull();
  expect(await stored()).toEqual([]);
  const retained = await t.run((ctx) => ctx.db.query("first_day_drafts").unique());
  expect(retained).toMatchObject({ gift_couple_id: coupleId, gift_partner_id: bob.userId, answer: { body: personal } });
  const instance = retained!.gift_instance_id!;
  const id = retained!.gift_answer_id!;
  const shared = await alice.seal("daily_text", `${id}:${instance}`, revision, "private gift marker", "g");
  const grant = {
    p_couple_id: coupleId, p_partner_user_id: bob.userId, p_instance_id: instance, p_answer_id: id,
    p_answer_revision: revision, p_text: shared,
  };
  const publish = (args = grant) => alice.as.mutation(api.firstDay.grant_first_day_answer, args);
  expect((await failure(publish())).code).toBe("42501");
  expect((await failure(bob.as.mutation(api.daily.shuffle_daily_question_snapshot, op()))).code).toBe("23514");
  expect(JSON.stringify(await bob.as.query(api.daily.get_today_daily_challenge_snapshot, {}))).not.toContain("p1.");
  await verify();
  expect(await bob.as.query(api.firstDay.get_pending_first_day_answer, {})).toBeNull();
  expect(await pending()).toMatchObject({
    couple_id: coupleId, partner_user_id: bob.userId, answer_id: id, instance_id: instance,
    question_version_id: version, answer_revision: revision, answer_text: personal,
  });
  for (const changed of [
    { p_partner_user_id: newUuid() }, { p_couple_id: newUuid() }, { p_answer_id: newUuid() },
    { p_instance_id: newUuid() }, { p_answer_revision: newUuid() }, { p_text: personal }, { p_text: "clear" },
  ]) {
    expect((await failure(publish({ ...grant, ...changed }))).code).toBe("42501");
  }
  expect((await failure(bob.as.mutation(api.firstDay.grant_first_day_answer, grant))).code).toBe("42501");
  expect(await stored()).toEqual([]);
  vi.setSystemTime(new Date("2026-10-12T12:00:00.000Z"));
  await publish();
  await publish();
  await save();
  expect(await pending()).toBeNull();
  expect(await alice.as.query(api.firstDay.get_first_day_draft, {})).toBeNull();
  expect(await stored()).toMatchObject([{ id, user_id: alice.userId, instance_id: instance, sealed_text: shared }]);
  expect(await t.run((ctx) => ctx.db.query("daily_answer_text").collect())).toEqual([]);
  const snapshot = () => bob.as.query(api.daily.get_today_daily_challenge_snapshot, {});
  expect(JSON.stringify(await snapshot())).not.toContain("p1.");
  const operation = op();
  const reply = newUuid();
  await bob.as.mutation(api.daily.submit_daily_answer, {
    ...operation, p_instance_id: instance, p_payload: {
      answer_id: reply,
      text: await bob.seal("daily_text", `${reply}:${instance}`, operation.p_client_operation_id, "reply", "g"),
    },
  });
  expect((await snapshot())[0].answer_details.find((row) => row.answer_id === id)?.text_body).toBe(shared);
});

test("an explicit save from a still-open first question can be signed after verification and edited only before reveal", async () => {
  const { alice, bob, t, accept, verify, version, save } = await beforePairing();
  const target = () => alice.as.query(api.firstDay.get_paired_first_day_target, { p_question_version_id: version });
  expect(await target()).toBeNull();
  await accept();
  expect(await target()).toBeNull();
  // A delayed personal request must not publish itself when the recipient changes.
  expect((await failure(save())).code).toBe("23505");
  await verify();
  const current = (await target())!;
  expect(current).toMatchObject({ answer_id: null, previous_revision: null });
  const instanceId = current.instance_id;
  const answerId = newUuid();
  const create = op();
  const object = `${answerId}:${instanceId}`;
  const first = await alice.seal("daily_text", object, create.p_client_operation_id, "Late answer", "g");
  const args = {
    ...create, p_question_version_id: version, p_instance_id: instanceId, p_answer_id: answerId, p_text: first,
  };
  const savePaired = (write: typeof args & { p_previous_revision?: string; p_edit_proof?: string }) =>
    alice.as.mutation(api.firstDay.save_first_day_answer, write);
  expect((await failure(savePaired({ ...args, p_instance_id: newUuid() }))).code).toBe("42501");
  expect((await failure(savePaired({ ...args, p_text: "late plaintext" }))).code).toBe("42501");
  await savePaired(args);
  await savePaired(args);
  expect(await target()).toMatchObject({ answer_id: answerId, previous_revision: create.p_client_operation_id });

  const edit = async (previous: string) => {
    const operation = op();
    const revision = operation.p_client_operation_id;
    return {
      ...args, ...operation, p_previous_revision: previous,
      p_text: await alice.seal("daily_text", object, revision, "Edited after pairing", "g"),
      p_edit_proof: await alice.seal("first_day_edit", object, `${revision}:${previous}`, "1", "g"),
    };
  };
  const second = await edit(create.p_client_operation_id);
  const stale = await edit(create.p_client_operation_id);
  expect((await failure(savePaired({ ...second, p_edit_proof: first }))).code).toBe("42501");
  await savePaired(second);
  await savePaired(second);
  expect((await failure(savePaired(stale))).code).toBe("23505");
  const snapshot = () => bob.as.query(api.daily.get_today_daily_challenge_snapshot, {});
  expect(JSON.stringify(await snapshot())).not.toContain("p1.");
  const reply = op();
  const replyId = newUuid();
  await bob.as.mutation(api.daily.submit_daily_answer, {
    ...reply, p_instance_id: instanceId, p_payload: {
      answer_id: replyId, text: await bob.seal("daily_text", `${replyId}:${instanceId}`, reply.p_client_operation_id, "Hi", "g"),
    },
  });
  expect((await snapshot())[0].answer_details.find(row => row.answer_id === answerId)?.text_body).toBe(second.p_text);
  expect((await failure(savePaired(await edit(second.p_client_operation_id)))).code).toBe("23514");
  expect(await t.run(ctx => ctx.db.query("daily_answer_text").collect())).toEqual([]);
  const operations = await t.run(ctx => ctx.db.query("client_operations").collect());
  expect(JSON.stringify(operations)).not.toMatch(/Late answer|Edited after pairing|p1\./);
});

async function stagedGrant(member: Awaited<ReturnType<typeof encryptedPair>>["alice"], text: string) {
  const gift = (await member.as.query(api.firstDay.get_pending_first_day_answer, {}))!;
  const object = `${gift.answer_id}:${gift.instance_id}`;
  return {
    p_couple_id: gift.couple_id, p_partner_user_id: gift.partner_user_id,
    p_instance_id: gift.instance_id, p_answer_id: gift.answer_id, p_answer_revision: gift.answer_revision,
    p_text: await member.seal("daily_text", object, gift.answer_revision, text, "g"),
  };
}

test("two pre-pair answers require separate owner grants and reveal only after the second", async () => {
  const { t, alice, bob, version, save, accept, verify } = await beforePairing();
  await save();
  await bob.as.mutation(api.firstDay.start_first_day_draft, {});
  const operation = op();
  await bob.as.mutation(api.firstDay.save_first_day_answer, {
    ...operation, p_question_version_id: version,
    p_text: await bob.seal("first_day_answer", version, operation.p_client_operation_id, "second gift", "p"),
  });
  await accept();
  await verify();
  const first = await stagedGrant(alice, "private gift marker");
  const second = await stagedGrant(bob, "second gift");
  expect(first.p_instance_id).toBe(second.p_instance_id);
  expect(first.p_answer_id).not.toBe(second.p_answer_id);
  await bob.as.mutation(api.firstDay.grant_first_day_answer, second);
  const today = () => alice.as.query(api.daily.get_today_daily_challenge_snapshot, {});
  expect(JSON.stringify(await today())).not.toContain("p1.");
  const bypass = op();
  const substitute = newUuid();
  expect((await failure(alice.as.mutation(api.daily.submit_daily_answer, {
    ...bypass, p_instance_id: first.p_instance_id, p_payload: {
      answer_id: substitute,
      text: await alice.seal("daily_text", `${substitute}:${first.p_instance_id}`, bypass.p_client_operation_id, "other", "g"),
    },
  }))).code).toBe("23505");
  await alice.as.mutation(api.firstDay.grant_first_day_answer, first);
  expect((await today())[0].answer_details.map(row => row.text_body).sort()).toEqual([first.p_text, second.p_text].sort());
  expect(await t.run(ctx => ctx.db.query("first_day_drafts").collect())).toEqual([]);
});

test("a breakup consumes a pending gift without releasing it, including a queued signed grant", async () => {
  const { t, alice, bob, save, accept, verify } = await beforePairing();
  await save();
  await accept();
  await verify();
  const grant = await stagedGrant(alice, "private gift marker");
  expect(await bob.as.mutation(api.relationship.leave_relationship, op())).toBe(true);
  expect(await alice.as.query(api.firstDay.get_pending_first_day_answer, {})).toBeNull();
  expect(await alice.as.query(api.firstDay.get_first_day_draft, {})).toBeNull();
  expect((await failure(alice.as.mutation(api.firstDay.grant_first_day_answer, grant))).code).toBe("42501");
  expect(await t.run(ctx => ctx.db.query("daily_question_answers").collect())).toEqual([]);
});
