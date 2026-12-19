import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api } from "./_generated/api";
import { seedCatalog, textQuestions } from "./daily.setup";
import { enrollSolo, unsealed } from "./encryption.testHelpers";
import { newUuid } from "./lib/ids";
import { FIRST_DAY_QUESTION_KEY } from "./lib/firstDay";
import { mediaNotSharedYet } from "./lib/mediaEncryption";
import { mediaAssetHasLiveReference } from "./lib/mediaOrphans";
import { failure, op, setMediaEnv, uploadAsset, widgetPayloadArgs, type Uploaded } from "./media.testing";
import { addDevice, createCouple, createSignedInUser, grantLifetime, newTest, transactionClock, type TestConvex, type TestUser } from "./test.setup";

const NOW = "2026-10-10T12:00:00.000Z";

beforeEach(() => {
  setMediaEnv();
  process.env.INVITE_CODE_PEPPER = "test-pepper-value-for-pairing-invite-hashes";
  vi.useFakeTimers();
  vi.setSystemTime(new Date(NOW));
});
afterEach(() => {
  vi.useRealTimers();
  delete process.env.INVITE_CODE_PEPPER;
});

/** A person on their first day, with keys: nothing they write there is accepted without them. */
async function inviter(t: TestConvex, options: { entitled?: boolean; name?: string } = {}) {
  const user = await createSignedInUser(t, { name: options.name ?? "Inviter", timeZone: "Europe/Oslo" });
  if (options.entitled !== false) await grantLifetime(t, user.userId);
  return await enrollSolo(t, user);
}
type Member = Awaited<ReturnType<typeof inviter>>;

/** The answer as the phone sends it: sealed for the person alone, for this question and this write. */
async function sealedAnswer(user: Member, versionId: string, text: string, operation = op()) {
  return {
    ...operation,
    p_question_version_id: versionId,
    p_text: await user.seal("first_day_answer", versionId, operation.p_client_operation_id, text, "p"),
  };
}

async function uploadDraftDrawing(t: TestConvex, user: TestUser): Promise<Uploaded> {
  return await uploadAsset(t, user, {
    kind: "widget_drawing_revision",
    purpose: "widget_drawing_payload",
    mediaType: "drawing_payload",
    extension: "pkdrawing",
    mime: "application/octet-stream",
    pathContext: { first_day_draft: true },
  });
}

async function drawingArgs(user: Member, up: Uploaded) {
  return { ...op(), ...await widgetPayloadArgs(user, up) };
}

const draftOf = (user: TestUser) => user.as.query(api.firstDay.get_first_day_draft, {});
const assetOf = (t: TestConvex, assetId: string) =>
  t.run((ctx) => ctx.db.query("media_assets").withIndex("by_uuid", (q) => q.eq("id", assetId)).unique());

describe("start_first_day_draft", () => {
  test("picks one question answered only in writing, once", async () => {
    const t = newTest();
    await seedCatalog(t, [
      { key: "choice", kinds: ["text", "partner_choice"] },
      { key: "photo_only", kinds: ["photo"] },
      { key: "written" },
      { key: "written_or_photo", kinds: ["text", "photo"] },
      { key: "written_or_voice", kinds: ["text", "voice"] },
    ]);
    const user = await inviter(t, { entitled: false });
    expect(await draftOf(user)).toBeNull();

    const draft = await user.as.mutation(api.firstDay.start_first_day_draft, {});
    expect(draft.question?.question_key).toBe("written");
    expect(draft.question).toMatchObject({ answer_text: null, answered_at: null, prompt_nb: expect.stringContaining("prompt nb") });
    const timestamp = await transactionClock(t);
    expect(draft).toMatchObject({ started_on: null, drawing: null, updated_at: timestamp(NOW) });

    expect(await user.as.mutation(api.firstDay.start_first_day_draft, {})).toEqual(draft);
    expect(await draftOf(user)).toEqual(draft);
    expect(await t.run((ctx) => ctx.db.query("first_day_drafts").collect())).toHaveLength(1);
  });

  test("refuses a user who already has a couple", async () => {
    const t = newTest();
    await seedCatalog(t, textQuestions(4));
    const couple = await createCouple(t);
    expect(await failure(couple.first.as.mutation(api.firstDay.start_first_day_draft, {}))).toEqual({
      code: "23505",
      message: "user already has an active couple",
    });
  });
});

describe("set_first_day_started_on", () => {
  test("saves and clears the date without a subscription and refuses a future date", async () => {
    const t = newTest();
    const user = await inviter(t, { entitled: false });
    await user.as.mutation(api.firstDay.set_first_day_started_on, { ...op(), p_started_on: "2026-10-10" });
    expect(await draftOf(user)).toMatchObject({ started_on: "2026-10-10", question: null });

    expect(await failure(user.as.mutation(api.firstDay.set_first_day_started_on, { ...op(), p_started_on: "2026-10-11" }))).toEqual({
      code: "23514",
      message: "relationship start date must be today or earlier",
    });

    await user.as.mutation(api.firstDay.set_first_day_started_on, { ...op(), p_started_on: null });
    expect(await draftOf(user)).toMatchObject({ started_on: null });
  });
});

describe("save_first_day_answer", () => {
  test("needs a drafted question and an answer sealed for it, not a subscription, and replaces an earlier answer", async () => {
    const t = newTest();
    await seedCatalog(t, textQuestions(4));
    const couple = await createCouple(t);
    expect(
      await failure(
        couple.first.as.mutation(api.firstDay.save_first_day_answer, { ...op(), p_question_version_id: newUuid(), p_text: "Hello" }),
      ),
    ).toEqual({ code: "42501", message: "verified encryption required" });

    const user = await inviter(t, { entitled: false });
    const draft = await user.as.mutation(api.firstDay.start_first_day_draft, {});
    const versionId = draft.question!.question_version_id;
    const save = async (text: string, id = versionId) => user.as.mutation(api.firstDay.save_first_day_answer, await sealedAnswer(user, id.toUpperCase(), text));

    expect(await failure(save("Hello", newUuid()))).toEqual({ code: "22023", message: "first day question was not found" });
    // The server cannot count what it cannot read, so a blank or long answer is the phone's to refuse.
    // It does refuse text that is not sealed for this person, this question and this write.
    const plain = (text: string, args: Record<string, unknown> = {}) =>
      failure(user.as.mutation(api.firstDay.save_first_day_answer, { ...op(), p_question_version_id: versionId, p_text: text, ...args }));
    expect(await plain("Hello")).toEqual({ code: "42501", message: "verified encryption required" });
    const other = op();
    expect((await plain(await user.seal("first_day_answer", versionId, newUuid(), "Hello", "p"), other)).code).toBe("42501");
    expect((await plain(await user.seal("first_day_answer", newUuid(), other.p_client_operation_id, "Hello", "p"), other)).code).toBe("42501");
    expect((await plain(await user.seal("first_day_answer", versionId, other.p_client_operation_id, "Hello", "s"), other)).code).toBe("42501");

    await save("Hello");
    const timestamp = await transactionClock(t);
    const saved = (await draftOf(user))!.question;
    expect(saved).toMatchObject({ answered_at: timestamp(NOW) });
    expect(unsealed(saved!.answer_text)).toBe("Hello");
    await save("Edited");
    expect(unsealed((await draftOf(user))!.question?.answer_text)).toBe("Edited");
  });
});

describe("first day drawing", () => {
  test("reserves the upload under the user's drafts path without a couple, and needs a subscription", async () => {
    const t = newTest();
    const unpaid = await inviter(t, { entitled: false });
    expect(await failure(uploadDraftDrawing(t, unpaid))).toEqual({
      code: "42501",
      message: "direct entitlement is required for first day content",
    });
    const couple = await createCouple(t);
    expect(await failure(uploadDraftDrawing(t, couple.first))).toEqual({ code: "42501", message: "verified encryption required" });

    const user = await inviter(t);
    const up = await uploadDraftDrawing(t, user);
    expect(up.storagePath).toBe(`drafts/${user.userId}/revisions/${up.parentId}/drawing.bin`);
    expect(up.bucket).toBe("widget-drawings");
    const asset = await assetOf(t, up.assetId);
    expect(asset?.couple_id).toBeUndefined();
    expect(asset?.upload_status).toBe("finalized");
  });

  test("saves the drawing on the draft and queues a replaced one for deletion", async () => {
    const t = newTest();
    const user = await inviter(t);
    const first = await uploadDraftDrawing(t, user);
    const timestamp = await transactionClock(t);
    const args = await drawingArgs(user, first);
    expect(await user.as.mutation(api.firstDay.save_first_day_drawing, args)).toEqual({
      revision_id: first.parentId,
      media_asset_id: first.assetId,
      saved_at: timestamp(NOW),
    });
    expect((await draftOf(user))!.drawing).toEqual({
      media_asset_id: first.assetId,
      revision_id: first.parentId,
      saved_at: timestamp(NOW),
      bounds: args.p_bounds,
    });
    expect(await t.run((ctx) => mediaAssetHasLiveReference(ctx, first.assetId))).toBe(true);

    // Before pairing, only the inviter can read their saved drawing.
    const [signed] = await user.as.mutation(api.media.get_media_signed_url, { p_media_asset_id: first.assetId });
    expect(signed.media_asset_id).toBe(first.assetId);
    const stranger = await inviter(t);
    expect(await failure(stranger.as.mutation(api.media.get_media_signed_url, { p_media_asset_id: first.assetId }))).toEqual({
      code: "42501",
      message: "media asset is not available",
    });

    expect(
      await failure(user.as.mutation(api.firstDay.save_first_day_drawing, { ...args, p_payload_bytes: first.bytes.length + 1 })),
    ).toEqual({ code: "42501", message: "verified encryption required" });

    const second = await uploadDraftDrawing(t, user);
    await user.as.mutation(api.firstDay.save_first_day_drawing, await drawingArgs(user, second));
    expect((await draftOf(user))!.drawing?.media_asset_id).toBe(second.assetId);
    expect(await assetOf(t, first.assetId)).toMatchObject({ storage_delete_status: "pending" });
    expect(await assetOf(t, second.assetId)).toMatchObject({ storage_delete_status: "none" });
  });
});

describe("accept_pairing_invite with a first day draft", () => {
  async function inviterWithDraft(t: TestConvex, options: { answered?: boolean; pinnedQuestion?: boolean } = {}) {
    await seedCatalog(
      t,
      options.pinnedQuestion === false ? textQuestions(8) : [{ key: FIRST_DAY_QUESTION_KEY }, ...textQuestions(7)],
    );
    const creator = await inviter(t);
    await addDevice(t, creator.userId, { locale: "en" });
    const draft = await creator.as.mutation(api.firstDay.start_first_day_draft, {});
    await creator.as.mutation(api.firstDay.set_first_day_started_on, { ...op(), p_started_on: "2026-09-01" });
    if (options.answered !== false) {
      await creator.as.mutation(api.firstDay.save_first_day_answer,
        await sealedAnswer(creator, draft.question!.question_version_id, "First answer"));
    }
    const drawing = await uploadDraftDrawing(t, creator);
    await creator.as.mutation(api.firstDay.save_first_day_drawing, await drawingArgs(creator, drawing));
    const { invite_code: code } = await creator.as.mutation(api.pairing.create_pairing_invite, op());
    const partner = await inviter(t, { name: "Partner", entitled: false });
    await addDevice(t, partner.userId, { locale: "en" });
    return { creator, partner, draft, drawing, code };
  }

  test("turns the draft into the couple's first day, and keeps the answer private until its owner grants it", async () => {
    const t = newTest();
    const { creator, partner, draft, drawing, code } = await inviterWithDraft(t);

    const coupleId = (await partner.as.mutation(api.pairing.accept_pairing_invite, { ...op(), p_invite_code: code })).couple_id!;

    const state = await t.run(async (ctx) => ({
      couple: await ctx.db.query("couples").withIndex("by_uuid", (q) => q.eq("id", coupleId)).unique(),
      drafts: await ctx.db.query("first_day_drafts").collect(),
      answers: await ctx.db.query("daily_question_answers").collect(),
      activity: await ctx.db.query("couple_activity_events").collect(),
      outbox: await ctx.db.query("notification_outbox").collect(),
    }));
    expect(state.couple?.started_on).toBe("2026-09-01");

    // The draft's question is the couple's one question today. The answer waits in the inviter's own
    // draft, sealed for them alone, and the couple holds none until they grant it from a verified phone.
    const [snapshot] = await partner.as.query(api.daily.get_today_daily_challenge_snapshot, {});
    expect(snapshot.questions).toHaveLength(1);
    expect(snapshot.questions[0]).toMatchObject({
      question_version_id: draft.question!.question_version_id,
      own_answer_id: null,
      partner_answer_id: null,
      can_view_partner_answer: false,
    });
    expect(state.answers).toEqual([]);
    expect(state.drafts).toHaveLength(1);
    expect(state.drafts[0]).toMatchObject({
      user_id: creator.userId,
      gift_couple_id: coupleId,
      gift_partner_id: partner.userId,
      gift_instance_id: snapshot.questions[0].instance_id,
    });
    expect(unsealed(state.drafts[0].answer!.body)).toBe("First answer");
    expect(state.drafts[0].drawing).toBeUndefined();
    expect(state.drafts[0].started_on).toBeUndefined();
    expect(state.activity.map((row) => [row.activity_kind, row.user_id])).not.toContainEqual(["daily_answer_submitted", creator.userId]);

    // The drawing is the active widget revision, by the inviter. Its file is theirs alone until they grant it.
    const [own] = await creator.as.query(api.widget.get_widget_canvas, {});
    expect(own).toMatchObject({
      active_revision_id: drawing.parentId,
      active_revision_author_user_id: creator.userId,
      payload_media_asset_id: drawing.assetId,
    });
    const [canvas] = await partner.as.query(api.widget.get_widget_canvas, {});
    expect(canvas).toMatchObject({ active_revision_id: drawing.parentId, payload_media_asset_id: null });
    // Until the inviter's phone wraps it, the partner's phone is told to ask again shortly.
    expect(await failure(partner.as.mutation(api.media.get_media_signed_url, { p_media_asset_id: drawing.assetId })))
      .toEqual(mediaNotSharedYet);

    // No visible pushes for the partner. The inviter hears that their partner joined.
    expect(state.outbox.filter((row) => row.recipient_user_id === partner.userId && row.apns_push_type === "alert")).toEqual([]);
    const joined = state.outbox.filter((row) => row.kind === "partner_joined");
    expect(joined).toEqual([
      expect.objectContaining({
        recipient_user_id: creator.userId,
        payload: expect.objectContaining({ couple_id: coupleId, deeplink: "paeonia://us" }),
      }),
    ]);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("a partner who made their own first day gives the inviter the top drawing and a shared first question", async () => {
    const t = newTest();
    const { creator, partner, draft, drawing, code } = await inviterWithDraft(t);
    expect(draft.question!.question_key).toBe(FIRST_DAY_QUESTION_KEY);
    await grantLifetime(t, partner.userId);
    const partnerDraft = await partner.as.mutation(api.firstDay.start_first_day_draft, {});
    expect(partnerDraft.question!.question_version_id).toBe(draft.question!.question_version_id);
    await partner.as.mutation(api.firstDay.save_first_day_answer,
      await sealedAnswer(partner, partnerDraft.question!.question_version_id, "Partner's first answer"));
    const partnerDrawing = await uploadDraftDrawing(t, partner);
    await partner.as.mutation(api.firstDay.save_first_day_drawing, await drawingArgs(partner, partnerDrawing));

    const coupleId = (await partner.as.mutation(api.pairing.accept_pairing_invite, { ...op(), p_invite_code: code })).couple_id!;

    // The partner's drawing is on top and the inviter's is its parent. Its file is the partner's alone until they grant it.
    const [canvas] = await creator.as.query(api.widget.get_widget_canvas, {});
    expect(canvas).toMatchObject({ active_revision_id: partnerDrawing.parentId, payload_media_asset_id: null });
    const [partnersOwn] = await partner.as.query(api.widget.get_widget_canvas, {});
    expect(partnersOwn).toMatchObject({
      active_revision_author_user_id: partner.userId,
      payload_media_asset_id: partnerDrawing.assetId,
    });
    const revisions = await t.run((ctx) => ctx.db.query("widget_drawing_revisions").collect());
    expect(revisions.find((row) => row.id === partnerDrawing.parentId)?.parent_revision_id).toBe(drawing.parentId);

    // A drawing waits for its owner's grant, so it sends no drawing push yet.
    const outbox = await t.run((ctx) => ctx.db.query("notification_outbox").collect());
    expect(outbox.filter((row) => row.kind === "widget_updated")).toEqual([]);

    // Both answers sit on the same question, each waiting in its owner's draft for them to grant it.
    const instances = await t.run((ctx) =>
      ctx.db.query("daily_question_instances").withIndex("by_couple_id_question_id", (q) => q.eq("couple_id", coupleId)).collect(),
    );
    expect(instances).toHaveLength(1);
    const drafts = await t.run((ctx) => ctx.db.query("first_day_drafts").collect());
    expect(drafts.map((row) => [row.user_id, row.gift_instance_id, row.gift_partner_id]).sort()).toEqual([
      [creator.userId, instances[0].id, partner.userId],
      [partner.userId, instances[0].id, creator.userId],
    ].sort());
    expect(await t.run((ctx) => ctx.db.query("daily_question_answers").collect())).toEqual([]);
    for (const person of [creator, partner]) {
      const [view] = await person.as.query(api.daily.get_today_daily_challenge_snapshot, {});
      expect(view.questions).toHaveLength(1);
      expect(view.questions[0].can_view_partner_answer).toBe(false);
    }
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("when both partners answered different first questions, neither answer is lost", async () => {
    const t = newTest();
    // Without the pinned question in the catalog each draft gets a random one.
    const { creator, partner, draft, code } = await inviterWithDraft(t, { pinnedQuestion: false });
    // The joining partner had started a couple too, and answered another question.
    await grantLifetime(t, partner.userId);
    let partnerDraft = await partner.as.mutation(api.firstDay.start_first_day_draft, {});
    for (let attempt = 0; partnerDraft.question!.question_version_id === draft.question!.question_version_id; attempt += 1) {
      // The picker is random, so pick again until the two drafts hold different questions.
      if (attempt > 20) throw new Error("the drafts kept the same question");
      await t.run(async (ctx) => {
        const row = (await ctx.db.query("first_day_drafts").collect()).find((item) => item.user_id === partner.userId)!;
        await ctx.db.delete(row._id);
      });
      partnerDraft = await partner.as.mutation(api.firstDay.start_first_day_draft, {});
    }
    await partner.as.mutation(api.firstDay.save_first_day_answer,
      await sealedAnswer(partner, partnerDraft.question!.question_version_id, "Partner's first answer"));

    await partner.as.mutation(api.pairing.accept_pairing_invite, { ...op(), p_invite_code: code });

    // Today is the creator's question. The partner's answered question is the next day's.
    const [today] = await creator.as.query(api.daily.get_today_daily_challenge_snapshot, {});
    expect(today.questions.map((row) => row.question_version_id)).toEqual([draft.question!.question_version_id]);
    vi.setSystemTime(new Date("2026-10-11T12:00:00.000Z"));
    const [tomorrow] = await creator.as.mutation(api.daily.start_daily_challenge_snapshot, op());
    const next = tomorrow.questions.find((row) => row.is_current_day)!;
    expect(next).toMatchObject({
      question_version_id: partnerDraft.question!.question_version_id,
      own_answer_id: null,
      can_view_partner_answer: false,
    });
    // Each answer waits in its owner's draft, pinned to its own day's question.
    const drafts = await t.run((ctx) => ctx.db.query("first_day_drafts").collect());
    const giftOf = (userId: string) => drafts.find((row) => row.user_id === userId)?.gift_instance_id;
    expect(giftOf(creator.userId)).toBe(today.questions[0].instance_id);
    expect(giftOf(partner.userId)).toBe(next.instance_id);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("a couple that comes back on a day it already has a question gets the new draft's answer the next day", async () => {
    const t = newTest();
    const { creator, partner, code } = await inviterWithDraft(t);
    const coupleId = (await partner.as.mutation(api.pairing.accept_pairing_invite, { ...op(), p_invite_code: code })).couple_id!;
    await creator.as.mutation(api.relationship.leave_relationship, op());
    const draft = await creator.as.mutation(api.firstDay.start_first_day_draft, {});
    await creator.as.mutation(api.firstDay.save_first_day_answer,
      await sealedAnswer(creator, draft.question!.question_version_id, "Waiting answer"));
    vi.setSystemTime(new Date(Date.now() + 60_000));
    const { invite_id: inviteId, invite_code: newCode } = await creator.as.mutation(api.pairing.create_pairing_invite, op());
    expect((await partner.as.mutation(api.pairing.accept_pairing_invite, { ...op(), p_invite_code: newCode, p_restore: true })).couple_id).toBeNull();

    expect(
      await creator.as.mutation(api.pairing.answer_relationship_restore, { ...op(), p_invite_id: inviteId, p_requester_user_id: partner.userId, p_restore: true }),
    ).toEqual({ couple_id: coupleId, restored: true });

    const state = await t.run(async (ctx) => ({
      drafts: await ctx.db.query("first_day_drafts").collect(),
      instances: await ctx.db
        .query("daily_question_instances")
        .withIndex("by_couple_id_question_id", (q) => q.eq("couple_id", coupleId))
        .collect(),
    }));
    expect(new Set(state.instances.map((row) => row.couple_day_id)).size).toBe(state.instances.length);
    const waiting = state.drafts.find((row) => row.user_id === creator.userId)!;
    expect(unsealed(waiting.answer!.body)).toBe("Waiting answer");
    expect(waiting).toMatchObject({ gift_couple_id: coupleId });
    expect(state.instances.map((row) => row.id)).toContain(waiting.gift_instance_id);
  });

  test("a couple that comes back after moving west gets the new draft's answer on its next local day", async () => {
    const t = newTest();
    const { creator, partner, code } = await inviterWithDraft(t);
    // Today's couple day follows Oslo and ends at 22:00 UTC.
    const coupleId = (await partner.as.mutation(api.pairing.accept_pairing_invite, { ...op(), p_invite_code: code })).couple_id!;
    await creator.as.mutation(api.relationship.leave_relationship, op());
    // In Los Angeles, the instant Oslo's day ends is still the same local date.
    await t.run(async (ctx) => {
      for (const profile of await ctx.db.query("profiles").collect()) {
        await ctx.db.patch(profile._id, { time_zone_id: "America/Los_Angeles" });
      }
    });
    const draft = await creator.as.mutation(api.firstDay.start_first_day_draft, {});
    await creator.as.mutation(api.firstDay.save_first_day_answer,
      await sealedAnswer(creator, draft.question!.question_version_id, "Waiting answer"));
    vi.setSystemTime(new Date(Date.now() + 60_000));
    const { invite_id: inviteId, invite_code: newCode } = await creator.as.mutation(api.pairing.create_pairing_invite, op());
    await partner.as.mutation(api.pairing.accept_pairing_invite, { ...op(), p_invite_code: newCode, p_restore: true });

    expect(
      await creator.as.mutation(api.pairing.answer_relationship_restore, { ...op(), p_invite_id: inviteId, p_requester_user_id: partner.userId, p_restore: true }),
    ).toEqual({ couple_id: coupleId, restored: true });

    const days = await t.run(async (ctx) => {
      const rows = [];
      for (const instance of await ctx.db
        .query("daily_question_instances")
        .withIndex("by_couple_id_question_id", (q) => q.eq("couple_id", coupleId))
        .collect()) {
        const day = await ctx.db.query("couple_days").withIndex("by_uuid", (q) => q.eq("id", instance.couple_day_id!)).unique();
        rows.push(`${day!.local_date} ${day!.anchor_time_zone_id}`);
      }
      return rows.sort();
    });
    expect(days).toEqual(["2026-10-10 Europe/Oslo", "2026-10-11 America/Los_Angeles"]);
  }, 10_000);

  test("the start date passed to accept wins over the draft's", async () => {
    const t = newTest();
    const { partner, code } = await inviterWithDraft(t);
    const coupleId = (await partner.as.mutation(api.pairing.accept_pairing_invite, {
      ...op(),
      p_invite_code: code,
      p_started_on: "2025-01-01",
    })).couple_id!;
    const couple = await t.run((ctx) => ctx.db.query("couples").withIndex("by_uuid", (q) => q.eq("id", coupleId)).unique());
    expect(couple?.started_on).toBe("2025-01-01");
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });
});

describe("account deletion", () => {
  test("deletes the draft and queues its drawing for deletion", async () => {
    const t = newTest();
    const user = await inviter(t);
    const drawing = await uploadDraftDrawing(t, user);
    await user.as.mutation(api.firstDay.save_first_day_drawing, await drawingArgs(user, drawing));

    await user.as.mutation(api.identity.request_account_deletion, {});

    expect(await t.run((ctx) => ctx.db.query("first_day_drafts").collect())).toEqual([]);
    expect(await assetOf(t, drawing.assetId)).toMatchObject({ storage_delete_status: "pending" });
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });
});
