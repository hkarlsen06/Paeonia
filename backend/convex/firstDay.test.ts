import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api } from "./_generated/api";
import { seedCatalog, textQuestions } from "./daily.setup";
import { newUuid } from "./lib/ids";
import { FIRST_DAY_QUESTION_KEY } from "./lib/firstDay";
import { mediaAssetHasLiveReference } from "./lib/mediaOrphans";
import { failure, op, setMediaEnv, uploadAsset, type Uploaded } from "./media.testing";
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

async function inviter(t: TestConvex, options: { entitled?: boolean } = {}): Promise<TestUser> {
  const user = await createSignedInUser(t, { name: "Inviter", timeZone: "Europe/Oslo" });
  if (options.entitled !== false) await grantLifetime(t, user.userId);
  return user;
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

function drawingArgs(up: Uploaded) {
  return {
    ...op(),
    p_payload_media_asset_id: up.assetId,
    p_payload_bytes: up.bytes.length,
    p_uncompressed_bytes: up.bytes.length,
    p_compression: "none",
    p_stroke_count: 3,
    p_point_count: 40,
    p_bounds: { x: 0, y: 0, width: 10, height: 10 },
    p_sha256_hex: up.sha256,
    p_client_decode_validated_at: NOW,
    p_client_renderer_version: "r1",
    p_client_validation_version: "v1",
  };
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
  test("needs a drafted question and 1 to 2000 characters, not a subscription, and replaces an earlier answer", async () => {
    const t = newTest();
    await seedCatalog(t, textQuestions(4));
    const couple = await createCouple(t);
    expect(
      await failure(
        couple.first.as.mutation(api.firstDay.save_first_day_answer, { ...op(), p_question_version_id: newUuid(), p_text: "Hello" }),
      ),
    ).toEqual({ code: "23505", message: "user already has an active couple" });

    const user = await inviter(t, { entitled: false });
    const draft = await user.as.mutation(api.firstDay.start_first_day_draft, {});
    const versionId = draft.question!.question_version_id;
    const save = (text: string, id = versionId) =>
      user.as.mutation(api.firstDay.save_first_day_answer, { ...op(), p_question_version_id: id.toUpperCase(), p_text: text });

    expect(await failure(save("Hello", newUuid()))).toEqual({ code: "22023", message: "first day question was not found" });
    expect(await failure(save("   "))).toEqual({ code: "23514", message: "answer text is required" });
    expect(await failure(save("x".repeat(2001)))).toEqual({ code: "23514", message: "answer text is too long" });

    await save("  Hello  ");
    const timestamp = await transactionClock(t);
    expect((await draftOf(user))!.question).toMatchObject({ answer_text: "Hello", answered_at: timestamp(NOW) });
    await save("Edited");
    expect((await draftOf(user))!.question?.answer_text).toBe("Edited");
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
    expect(await failure(uploadDraftDrawing(t, couple.first))).toEqual({ code: "23505", message: "user already has an active couple" });

    const user = await inviter(t);
    const up = await uploadDraftDrawing(t, user);
    expect(up.storagePath).toBe(`drafts/${user.userId}/revisions/${up.parentId}/drawing.pkdrawing`);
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
    expect(await user.as.mutation(api.firstDay.save_first_day_drawing, drawingArgs(first))).toEqual({
      revision_id: first.parentId,
      media_asset_id: first.assetId,
      saved_at: timestamp(NOW),
    });
    expect((await draftOf(user))!.drawing).toEqual({
      media_asset_id: first.assetId,
      revision_id: first.parentId,
      saved_at: timestamp(NOW),
      bounds: { x: 0, y: 0, width: 10, height: 10 },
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
      await failure(user.as.mutation(api.firstDay.save_first_day_drawing, { ...drawingArgs(first), p_payload_bytes: first.bytes.length + 1, p_uncompressed_bytes: first.bytes.length + 1 })),
    ).toEqual({ code: "23514", message: "widget drawing payload asset is not usable" });

    const second = await uploadDraftDrawing(t, user);
    await user.as.mutation(api.firstDay.save_first_day_drawing, drawingArgs(second));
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
      await creator.as.mutation(api.firstDay.save_first_day_answer, {
        ...op(),
        p_question_version_id: draft.question!.question_version_id,
        p_text: "First answer",
      });
    }
    const drawing = await uploadDraftDrawing(t, creator);
    await creator.as.mutation(api.firstDay.save_first_day_drawing, drawingArgs(drawing));
    const { invite_code: code } = await creator.as.mutation(api.pairing.create_pairing_invite, op());
    const partner = await createSignedInUser(t, { name: "Partner", timeZone: "Europe/Oslo" });
    await addDevice(t, partner.userId, { locale: "en" });
    return { creator, partner, draft, drawing, code };
  }

  test("turns the draft into the couple's first day", async () => {
    const t = newTest();
    const { creator, partner, draft, drawing, code } = await inviterWithDraft(t);

    const coupleId = (await partner.as.mutation(api.pairing.accept_pairing_invite, { ...op(), p_invite_code: code })).couple_id!;

    const state = await t.run(async (ctx) => ({
      couple: await ctx.db.query("couples").withIndex("by_uuid", (q) => q.eq("id", coupleId)).unique(),
      drafts: await ctx.db.query("first_day_drafts").collect(),
      activity: await ctx.db.query("couple_activity_events").collect(),
      outbox: await ctx.db.query("notification_outbox").collect(),
    }));
    expect(state.couple?.started_on).toBe("2026-09-01");
    expect(state.drafts).toEqual([]);
    // The inviter's answer counts for the streak on the first day.
    expect(state.activity.map((row) => [row.activity_kind, row.user_id])).toContainEqual(["daily_answer_submitted", creator.userId]);

    // The draft's question is the couple's one question today, with the inviter's answer waiting for the partner.
    const [snapshot] = await partner.as.query(api.daily.get_today_daily_challenge_snapshot, {});
    expect(snapshot.questions).toHaveLength(1);
    expect(snapshot.questions[0]).toMatchObject({
      question_version_id: draft.question!.question_version_id,
      own_answer_id: null,
      can_view_partner_answer: false,
    });
    expect(snapshot.questions[0].partner_answer_id).not.toBeNull();
    const [own] = await creator.as.query(api.daily.get_today_daily_challenge_snapshot, {});
    expect(own.answer_details.filter((row) => row.is_own_answer).map((row) => row.text_body)).toEqual(["First answer"]);

    // The drawing is the active widget revision, by the inviter, and the partner can open it.
    const [canvas] = await partner.as.query(api.widget.get_widget_canvas, {});
    expect(canvas).toMatchObject({
      active_revision_id: drawing.parentId,
      active_revision_author_user_id: creator.userId,
      payload_media_asset_id: drawing.assetId,
    });
    const [signed] = await partner.as.mutation(api.media.get_media_signed_url, { p_media_asset_id: drawing.assetId });
    expect(signed.media_asset_id).toBe(drawing.assetId);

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
    await partner.as.mutation(api.firstDay.save_first_day_answer, {
      ...op(),
      p_question_version_id: partnerDraft.question!.question_version_id,
      p_text: "Partner's first answer",
    });
    const partnerDrawing = await uploadDraftDrawing(t, partner);
    await partner.as.mutation(api.firstDay.save_first_day_drawing, drawingArgs(partnerDrawing));

    const coupleId = (await partner.as.mutation(api.pairing.accept_pairing_invite, { ...op(), p_invite_code: code })).couple_id!;

    // The partner's drawing is on top and the inviter's is its parent.
    const [canvas] = await creator.as.query(api.widget.get_widget_canvas, {});
    expect(canvas).toMatchObject({
      active_revision_id: partnerDrawing.parentId,
      active_revision_author_user_id: partner.userId,
      payload_media_asset_id: partnerDrawing.assetId,
    });
    const revisions = await t.run((ctx) => ctx.db.query("widget_drawing_revisions").collect());
    expect(revisions.find((row) => row.id === partnerDrawing.parentId)?.parent_revision_id).toBe(drawing.parentId);

    // Only the inviter, who is not in the app, gets the visible drawing push.
    const outbox = await t.run((ctx) => ctx.db.query("notification_outbox").collect());
    const drawingAlerts = outbox.filter((row) => row.kind === "widget_updated" && row.apns_push_type === "alert");
    expect(drawingAlerts.map((row) => [row.recipient_user_id, row.payload.revision_id])).toEqual([
      [creator.userId, partnerDrawing.parentId],
    ]);

    // Both answers sit on the same question, so each person can read the other's.
    const instances = await t.run((ctx) =>
      ctx.db.query("daily_question_instances").withIndex("by_couple_id_question_id", (q) => q.eq("couple_id", coupleId)).collect(),
    );
    expect(instances).toHaveLength(1);
    for (const person of [creator, partner]) {
      const [view] = await person.as.query(api.daily.get_today_daily_challenge_snapshot, {});
      expect(view.questions).toHaveLength(1);
      expect(view.questions[0].can_view_partner_answer).toBe(true);
      expect(view.answer_details.map((row) => row.text_body).sort()).toEqual(["First answer", "Partner's first answer"]);
    }
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("only the inviter can correct the first drawing's description after pairing", async () => {
    const t = newTest();
    const { creator, partner, drawing, code } = await inviterWithDraft(t);
    await partner.as.mutation(api.pairing.accept_pairing_invite, { ...op(), p_invite_code: code });
    const args = { ...op(), p_target: { kind: "widget_drawing", revision_id: drawing.parentId } as const, p_text: "Two hearts" };
    expect(await failure(partner.as.mutation(api.media.update_accessibility_text, args))).toMatchObject({ code: "42501" });
    await creator.as.mutation(api.media.update_accessibility_text, args);
    const [canvas] = await partner.as.query(api.widget.get_widget_canvas, {});
    expect(canvas.bounds).toMatchObject({ accessibilityText: "Two hearts" });
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("an answer saved after the partner joined goes to the couple's first day question", async () => {
    const t = newTest();
    const { creator, partner, draft, code } = await inviterWithDraft(t, { answered: false });
    await partner.as.mutation(api.pairing.accept_pairing_invite, { ...op(), p_invite_code: code });
    const save = (text: string) =>
      creator.as.mutation(api.firstDay.save_first_day_answer, {
        ...op(),
        p_question_version_id: draft.question!.question_version_id,
        p_text: text,
      });

    // The question gets its answer, and the partner hears about it like any first answer.
    await save("Late answer");
    // Saving again edits it in place.
    await save("Edited after pairing");

    const [own] = await creator.as.query(api.daily.get_today_daily_challenge_snapshot, {});
    const texts = own.answer_details.filter((row) => row.is_own_answer).map((row) => row.text_body);
    expect(texts).toEqual(["Edited after pairing"]);
    const outbox = await t.run((ctx) => ctx.db.query("notification_outbox").collect());
    expect(outbox.filter((row) => row.recipient_user_id === partner.userId && row.kind === "daily_challenge_completed")).toHaveLength(1);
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
    await partner.as.mutation(api.firstDay.save_first_day_answer, {
      ...op(),
      p_question_version_id: partnerDraft.question!.question_version_id,
      p_text: "Partner's first answer",
    });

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
    expect(next.partner_answer_id).not.toBeNull();
    const [partnerView] = await partner.as.query(api.daily.get_today_daily_challenge_snapshot, {});
    expect(partnerView.answer_details.filter((row) => row.is_own_answer).map((row) => row.text_body)).toEqual([
      "Partner's first answer",
    ]);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("a couple that comes back on a day it already has a question gets the new draft's answer the next day", async () => {
    const t = newTest();
    const { creator, partner, code } = await inviterWithDraft(t);
    const coupleId = (await partner.as.mutation(api.pairing.accept_pairing_invite, { ...op(), p_invite_code: code })).couple_id!;
    await creator.as.mutation(api.relationship.leave_relationship, op());
    const draft = await creator.as.mutation(api.firstDay.start_first_day_draft, {});
    await creator.as.mutation(api.firstDay.save_first_day_answer, {
      ...op(),
      p_question_version_id: draft.question!.question_version_id,
      p_text: "Waiting answer",
    });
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
      texts: await ctx.db.query("daily_answer_text").collect(),
    }));
    expect(state.drafts).toEqual([]);
    expect(new Set(state.instances.map((row) => row.couple_day_id)).size).toBe(state.instances.length);
    expect(state.texts.map((row) => row.body)).toContain("Waiting answer");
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
    await creator.as.mutation(api.firstDay.save_first_day_answer, {
      ...op(),
      p_question_version_id: draft.question!.question_version_id,
      p_text: "Waiting answer",
    });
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
    await user.as.mutation(api.firstDay.save_first_day_drawing, drawingArgs(drawing));

    await user.as.mutation(api.identity.request_account_deletion, {});

    expect(await t.run((ctx) => ctx.db.query("first_day_drafts").collect())).toEqual([]);
    expect(await assetOf(t, drawing.assetId)).toMatchObject({ storage_delete_status: "pending" });
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });
});
