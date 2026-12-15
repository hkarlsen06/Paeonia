import { afterEach, beforeEach, expect, test, vi } from "vitest";
import { api } from "./_generated/api";
import { seedCatalog } from "./daily.setup";
import { activate, makePeriod, makeVault, pair, provision, replacement, signedItem } from "./encryptionTrust.testing";
import { FIRST_DAY_QUESTION_KEY, findFirstDayDraft } from "./lib/firstDay";
import { newUuid } from "./lib/ids";
import { failure, op } from "./media.testing";
import { grantLifetime, newTest } from "./test.setup";

type Owner = Awaited<ReturnType<typeof provision>>;
type Period = Awaited<ReturnType<typeof makePeriod>>;

beforeEach(() => {
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-10-10T12:00:00.000Z"));
  vi.stubEnv("INVITE_CODE_PEPPER", "synthetic-invite-fixture");
  vi.stubEnv("PAEONIA_LEGACY_UNENROLLED", undefined);
});
afterEach(() => {
  vi.useRealTimers();
  vi.unstubAllEnvs();
});

async function proof(owner: Owner, period: Period, path: string) {
  const prefix = ["read1", owner.userId, owner.account.archive_id, owner.phone.device.id,
    period.epoch.couple_id, period.epoch.id, path].join(".");
  return { p_reader: prefix + "." + await owner.phone.sign(prefix) };
}

async function pending(owner: Owner, period: Period) {
  return await owner.as.query(api.firstDay.get_pending_first_day_answer,
    await proof(owner, period, "firstDay:get_pending_first_day_answer"));
}

async function gifts() {
  const t = newTest({ enforceLimits: true });
  const alice = await provision(t);
  const bob = await provision(t);
  await grantLifetime(t, alice.userId);
  const [question] = await seedCatalog(t, [{ key: FIRST_DAY_QUESTION_KEY }]);
  const beforePairing = await makePeriod(alice, bob, newUuid());
  async function save(owner: Owner) {
    await owner.as.mutation(api.firstDay.start_first_day_draft, {});
    const operation = op();
    const text = await signedItem(owner, beforePairing, "first_day_answer", question.versionId,
      operation.p_client_operation_id, "private old answer", "p");
    await owner.as.mutation(api.firstDay.save_first_day_answer, {
      ...operation, p_question_version_id: question.versionId, p_text: text,
    });
    return text;
  }
  const original = await save(alice);
  const partner = await save(bob);
  return { t, alice, bob, original, partner };
}

test("a grant that lost its first request can still publish the original answer after a rotation", async () => {
  const { alice, bob, original } = await gifts();
  const couple = await pair(alice, bob);
  const first = await makePeriod(alice, bob, couple);
  await activate(alice, bob, first);
  const old = (await pending(alice, first))!;
  expect(old.answer_text).toBe(original);

  const next = await makeVault(alice, alice.account);
  await alice.as.mutation(api.encryption.replace_vault, await replacement(alice, next, "rotate"));
  const current = await makePeriod(bob, next, couple, first);
  await activate(bob, next, current);
  expect(await pending(next, current)).toEqual(old);
  const grant = {
    ...await proof(next, current, "firstDay:grant_first_day_answer"),
    p_couple_id: couple, p_partner_user_id: bob.userId, p_instance_id: old.instance_id,
    p_answer_id: old.answer_id, p_answer_revision: old.answer_revision,
    p_text: await signedItem(next, current, "daily_text", old.answer_id + ":" + old.instance_id,
      old.answer_revision, "private old answer", "g"),
  };
  await next.as.mutation(api.firstDay.grant_first_day_answer, grant);
  await next.as.mutation(api.firstDay.grant_first_day_answer, grant);
  expect(await pending(next, current)).toBeNull();
});

test.each(["before pairing", "before approval", "after approval"])(
  "a key abandoned %s only releases its owner's slot", async when => {
    const { t, alice, bob, original, partner } = await gifts();
    const next = await makeVault(alice, alice.account);
    const abandon = async () => await alice.as.mutation(api.encryption.replace_vault,
      await replacement(alice, next, "abandon"));
    if (when === "before pairing") await abandon();
    const couple = await pair(when === "before pairing" ? next : alice, bob);
    let first: Period | undefined;
    if (when === "after approval") {
      first = await makePeriod(alice, bob, couple);
      await activate(alice, bob, first);
    }
    const ownerDraft = () => t.run(ctx => findFirstDayDraft(ctx, alice.userId));
    const instance = (await ownerDraft())!.gift_instance_id!;
    if (when !== "before pairing") await abandon();
    expect((await ownerDraft())?.gift_instance_id).toBe(instance);
    const current = await makePeriod(bob, next, couple, first);
    await activate(bob, next, current);
    expect(await pending(next, current)).toBeNull();
    expect(await ownerDraft()).toMatchObject({ gift_couple_id: couple, answer: { body: original } });
    expect(await pending(bob, current)).toMatchObject({ answer_text: partner, instance_id: instance });

    async function answer(owner: Owner) {
      const operation = op();
      const id = newUuid();
      return await owner.as.mutation(api.daily.submit_daily_answer, {
        ...operation, ...await proof(owner, current, "daily:submit_daily_answer"), p_instance_id: instance,
        p_payload: { answer_id: id, text: await signedItem(owner, current, "daily_text",
          id + ":" + instance, operation.p_client_operation_id, "new answer", "g") },
      });
    }
    expect((await failure(answer(bob))).code).toBe("23505");
    if (when === "after approval") {
      await answer(next);
    } else {
      // A still-open first-day editor is also an explicit save. It must not consume the old envelope.
      const version = (await ownerDraft())!.question_version_id!;
      const target = await next.as.query(api.firstDay.get_paired_first_day_target, {
        ...await proof(next, current, "firstDay:get_paired_first_day_target"), p_question_version_id: version,
      });
      expect(target).toMatchObject({ instance_id: instance, answer_id: null, previous_revision: null });
      const operation = op();
      const id = operation.p_client_operation_id;
      await next.as.mutation(api.firstDay.save_first_day_answer, {
        ...operation, ...await proof(next, current, "firstDay:save_first_day_answer"),
        p_question_version_id: version, p_instance_id: instance, p_answer_id: id,
        p_text: await signedItem(next, current, "daily_text", id + ":" + instance, id, "a new edit", "g"),
      });
    }
    const answers = await t.run(ctx => ctx.db.query("daily_question_answers").collect());
    expect(answers).toHaveLength(1);
    expect(answers[0].user_id).toBe(alice.userId);
    expect(answers[0].sealed_text).not.toBe(original);
    expect((await ownerDraft())?.answer?.body).toBe(original);
  },
);
