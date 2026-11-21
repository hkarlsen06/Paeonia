import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api, internal } from "./_generated/api";
import { newUuid } from "./lib/ids";
import { cleanupCoupleContent, isPurgeable, purgeCoupleContent } from "./lib/relationshipCleanup";
import { createCouple, createSignedInUser, newTest, relationshipStateOf, transactionClock, type TestConvex, type TestCouple } from "./test.setup";

const NOW = "2026-10-10T12:00:00.000Z";

beforeEach(() => {
  vi.useFakeTimers();
  vi.setSystemTime(new Date(NOW));
});
afterEach(() => {
  vi.useRealTimers();
});

async function expectFail(promise: Promise<unknown>, code: string, message?: string) {
  const error = (await promise.then(
    () => null,
    (caught) => caught,
  )) as { data?: { code: string; message: string } } | null;
  expect(error?.data?.code).toBe(code);
  if (message) expect(error?.data?.message).toContain(message);
}

let sequence = 0;
const operation = (clientId = newUuid(), clientSequence = ++sequence) => ({
  p_client_operation_id: newUuid(),
  p_client_id: clientId,
  p_client_sequence: clientSequence,
  p_local_created_at: NOW,
});

const events = (t: TestConvex, coupleId: string) =>
  t.run(async (ctx) =>
    (await ctx.db.query("relationship_sync_events").collect()).filter((event) => event.couple_id === coupleId),
  );

describe("set_couple_started_on", () => {
  async function startedOnCouple() {
    const t = newTest();
    const couple = await createCouple(t, { timeZones: ["Pacific/Kiritimati", "America/Los_Angeles"] });
    return { t, ...couple };
  }
  const startedOn = (t: TestConvex, coupleId: string) =>
    t.run(async (ctx) => (await ctx.db.query("couples").collect()).find((couple) => couple.id === coupleId)?.started_on);

  test("an entitled partner sets their local today and both partners get a refresh event", async () => {
    const { t, coupleId, first } = await startedOnCouple();
    // 12:00 UTC is already 2026-10-11 in Kiritimati.
    expect(await first.as.mutation(api.relationship.set_couple_started_on, { p_started_on: "2026-10-11", ...operation() })).toBe("2026-10-11");
    expect(await startedOn(t, coupleId)).toBe("2026-10-11");
    const refresh = (await events(t, coupleId)).filter((event) => event.event_kind === "relationship_updated");
    expect(refresh).toHaveLength(2);
    expect(refresh[0]).toMatchObject({
      reason: "relationship_start_date_changed",
      initiated_by_user_id: first.userId,
      local_purge_scope: { relationship: "refresh" },
    });
  });

  test("the partner covered by the couple entitlement can edit the date", async () => {
    const { t, coupleId, second } = await startedOnCouple();
    expect(await second.as.mutation(api.relationship.set_couple_started_on, { p_started_on: "2020-02-29", ...operation() })).toBe("2020-02-29");
    expect(await startedOn(t, coupleId)).toBe("2020-02-29");
  });

  test("a date after the caller's local today is rejected", async () => {
    const { second } = await startedOnCouple();
    // Los Angeles is still on 2026-10-10.
    await expectFail(second.as.mutation(api.relationship.set_couple_started_on, { p_started_on: "2026-10-11", ...operation() }), "23514");
    await expectFail(second.as.mutation(api.relationship.set_couple_started_on, { p_started_on: null, ...operation() }), "23514");
    await expectFail(second.as.mutation(api.relationship.set_couple_started_on, { p_started_on: "2026-02-30", ...operation() }), "22007");
  });

  test("a delayed lower-sequence retry cannot overwrite a newer edit from the same client", async () => {
    const { t, coupleId, second } = await startedOnCouple();
    const clientId = newUuid();
    expect(await second.as.mutation(api.relationship.set_couple_started_on, { p_started_on: "2021-01-01", ...operation(clientId, 3) })).toBe("2021-01-01");
    expect(await second.as.mutation(api.relationship.set_couple_started_on, { p_started_on: "2019-01-01", ...operation(clientId, 2) })).toBe("2021-01-01");
    expect(await startedOn(t, coupleId)).toBe("2021-01-01");
    // Each non-superseded edit fans out to both partners.
    expect((await events(t, coupleId)).filter((event) => event.event_kind === "relationship_updated")).toHaveLength(2);
  });

  test("only a later edit from the same phone supersedes a retry", async () => {
    const { t, coupleId, second } = await startedOnCouple();
    const phone = newUuid();
    const otherPhone = newUuid();
    for (const [day, seq] of [["2021-01-01", 1], ["2021-01-02", 2], ["2021-01-03", 3]] as const) {
      await second.as.mutation(api.relationship.set_couple_started_on, { p_started_on: day, ...operation(phone, seq) });
    }
    await second.as.mutation(api.relationship.set_couple_started_on, { p_started_on: "2021-02-01", ...operation(otherPhone, 9) });
    // Sequence 4 is newer than everything this phone sent. The other phone's sequence 9 does not count.
    expect(await second.as.mutation(api.relationship.set_couple_started_on, { p_started_on: "2021-03-01", ...operation(phone, 4) })).toBe("2021-03-01");
    expect(await startedOn(t, coupleId)).toBe("2021-03-01");
  });

  test("the same date again writes nothing, and changes have their own limit", async () => {
    const { t, coupleId, first } = await startedOnCouple();
    await first.as.mutation(api.relationship.set_couple_started_on, { p_started_on: "2020-01-01", ...operation() });
    for (let i = 0; i < 40; i += 1) {
      await first.as.mutation(api.relationship.set_couple_started_on, { p_started_on: "2020-01-01", ...operation() });
    }
    expect((await events(t, coupleId)).filter((event) => event.event_kind === "relationship_updated")).toHaveLength(2);

    for (let day = 2; day <= 30; day += 1) {
      const date = `2020-01-${String(day).padStart(2, "0")}`;
      await first.as.mutation(api.relationship.set_couple_started_on, { p_started_on: date, ...operation() });
    }
    await expectFail(
      first.as.mutation(api.relationship.set_couple_started_on, { p_started_on: "2020-02-01", ...operation() }),
      "53300",
    );
    expect(await startedOn(t, coupleId)).toBe("2020-01-30");
  });

  test("a replay returns the stored date and a different request with the same operation id is refused", async () => {
    const { t, coupleId, first } = await startedOnCouple();
    const op = operation();
    await first.as.mutation(api.relationship.set_couple_started_on, { p_started_on: "2020-01-01", ...op });
    expect(await first.as.mutation(api.relationship.set_couple_started_on, { p_started_on: "2020-01-01", ...op })).toBe("2020-01-01");
    expect((await events(t, coupleId)).filter((event) => event.event_kind === "relationship_updated")).toHaveLength(2);
    await expectFail(
      first.as.mutation(api.relationship.set_couple_started_on, { p_started_on: "2020-01-02", ...op }),
      "23505",
      "client operation replay hash mismatch",
    );
  });

  test("a user outside an active entitled couple cannot change a relationship date", async () => {
    const { t } = await startedOnCouple();
    const outsider = await createSignedInUser(t, { timeZone: "Not/A_Time_Zone" });
    await expectFail(
      outsider.as.mutation(api.relationship.set_couple_started_on, { p_started_on: "2020-01-01", ...operation() }),
      "42501",
    );
    await expectFail(
      t.mutation(api.relationship.set_couple_started_on, { p_started_on: "2020-01-01", ...operation() }),
      "42501",
      "authenticated user required",
    );
  });

  test("an unentitled couple cannot change the date", async () => {
    const t = newTest();
    const couple = await createCouple(t, { entitled: false });
    await expectFail(
      couple.first.as.mutation(api.relationship.set_couple_started_on, { p_started_on: "2020-01-01", ...operation() }),
      "42501",
    );
  });
});

describe("leaving and blocking", () => {
  test("leave_relationship ends the couple, and a replay returns the stored answer", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    const op = operation();
    expect(await couple.first.as.mutation(api.relationship.leave_relationship, op)).toBe(true);
    expect(await couple.first.as.mutation(api.relationship.leave_relationship, op)).toBe(true);
    const rows = await t.run(async (ctx) => ({
      couples: await ctx.db.query("couples").collect(),
      members: await ctx.db.query("couple_members").collect(),
    }));
    expect(rows.couples[0]).toMatchObject({ status: "ended" });
    expect(Object.fromEntries(rows.members.map((member) => [member.user_id, member.status]))).toEqual({
      [couple.first.userId]: "left",
      [couple.second.userId]: "ended_notice_pending",
    });
    expect((await events(t, couple.coupleId)).filter((event) => event.reason === "user_left")).toHaveLength(2);
    // Nothing left to leave.
    expect(await couple.first.as.mutation(api.relationship.leave_relationship, operation())).toBe(false);
  });

  test("a signed out caller and a stranger leave nothing", async () => {
    const t = newTest();
    await createCouple(t);
    await expectFail(t.mutation(api.relationship.leave_relationship, operation()), "42501", "authenticated user required");
    const stranger = await createSignedInUser(t, {});
    expect(await stranger.as.mutation(api.relationship.leave_relationship, operation())).toBe(false);
    const couples = await t.run((ctx) => ctx.db.query("couples").collect());
    expect(couples[0].status).toBe("active");
  });

  test("mark_relationship_ended_notice_seen only works for the member with a pending notice", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    await couple.first.as.mutation(api.relationship.leave_relationship, operation());
    const stranger = await createSignedInUser(t, {});
    expect(await stranger.as.mutation(api.relationship.mark_relationship_ended_notice_seen, { p_couple_id: couple.coupleId })).toBe(false);
    expect(await couple.first.as.mutation(api.relationship.mark_relationship_ended_notice_seen, { p_couple_id: couple.coupleId })).toBe(false);
    expect(await couple.second.as.mutation(api.relationship.mark_relationship_ended_notice_seen, { p_couple_id: couple.coupleId })).toBe(true);
    expect(await couple.second.as.mutation(api.relationship.mark_relationship_ended_notice_seen, { p_couple_id: couple.coupleId })).toBe(false);
    const state = await relationshipStateOf(couple.second);
    const timestamp = await transactionClock(t);
    expect(state).toMatchObject({ member_status: "ended_notice_seen", ended_notice_seen_at: timestamp(NOW) });
  });
});

describe("mark_first_day_finished", () => {
  test("records it for the calling member only, and refuses strangers and ended couples", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    const stranger = await createSignedInUser(t, {});
    await expectFail(t.mutation(api.relationship.mark_first_day_finished, { p_couple_id: couple.coupleId }), "42501");
    expect(await stranger.as.mutation(api.relationship.mark_first_day_finished, { p_couple_id: couple.coupleId })).toBe(false);
    expect(await relationshipStateOf(couple.second)).toMatchObject({ first_day_finished_at: null });

    expect(await couple.second.as.mutation(api.relationship.mark_first_day_finished, { p_couple_id: couple.coupleId })).toBe(true);
    const timestamp = await transactionClock(t);
    expect(await relationshipStateOf(couple.second)).toMatchObject({ first_day_finished_at: timestamp(NOW) });
    expect(await relationshipStateOf(couple.first)).toMatchObject({ first_day_finished_at: null });

    // A later call keeps the first time.
    vi.setSystemTime(new Date("2026-10-11T12:00:00.000Z"));
    expect(await couple.second.as.mutation(api.relationship.mark_first_day_finished, { p_couple_id: couple.coupleId })).toBe(true);
    expect(await relationshipStateOf(couple.second)).toMatchObject({ first_day_finished_at: timestamp(NOW) });

    await couple.first.as.mutation(api.relationship.leave_relationship, operation());
    expect(await couple.first.as.mutation(api.relationship.mark_first_day_finished, { p_couple_id: couple.coupleId })).toBe(false);
  });
});

describe("relationship_state in get_access_snapshot", () => {
  test("projects the partner for an active couple and an ended one, and nothing otherwise", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    await t.run(async (ctx) => {
      const couplesRow = (await ctx.db.query("couples").first())!;
      await ctx.db.patch(couplesRow._id, { started_on: "2024-05-01" });
    });
    const active = await relationshipStateOf(couple.first);
    expect(active).toMatchObject({
      couple_id: couple.coupleId,
      pair_id: couple.pairId,
      relationship_status: "active",
      member_status: "active",
      accepted_invite: false,
      partner_user_id: couple.second.userId,
      partner_account_name: "Second Partner",
      partner_nickname: null,
      partner_profile_photo_asset_id: null,
      own_avatar_decoration: null,
      partner_avatar_decoration: null,
      started_on: "2024-05-01",
      ended_at: null,
      delete_after: null,
      ended_notice_seen_at: null,
      first_day_finished_at: null,
      reunion_celebration_due_at: null,
    });

    await couple.first.as.mutation(api.relationship.leave_relationship, operation());
    const ended = await relationshipStateOf(couple.second);
    const timestamp = await transactionClock(t);
    expect(ended).toMatchObject({ relationship_status: "ended", member_status: "ended_notice_pending", ended_at: timestamp(NOW) });
    const leaver = await relationshipStateOf(couple.first);
    expect(leaver).toMatchObject({ relationship_status: "ended", member_status: "left" });

    const stranger = await createSignedInUser(t, {});
    expect(await relationshipStateOf(stranger)).toBeNull();
  });

  test("hides a partner profile that is not visible", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    await t.run(async (ctx) => {
      const profile = await ctx.db
        .query("profiles")
        .withIndex("by_user_id", (q) => q.eq("user_id", couple.second.userId))
        .unique();
      await ctx.db.patch(profile!._id, { moderation_status: "hidden" });
    });
    const state = await relationshipStateOf(couple.first);
    expect(state).toMatchObject({ partner_user_id: couple.second.userId, partner_account_name: null });
  });
});

describe("get_relationship_sync_events", () => {
  test("returns only the caller's events in order, strictly after the cursor", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    for (const [time, value] of [
      ["2026-10-10T12:00:00.000Z", "2024-01-01"],
      ["2026-10-10T12:00:01.000Z", "2024-01-02"],
      ["2026-10-10T12:00:02.000Z", "2024-01-03"],
    ] as const) {
      vi.setSystemTime(new Date(time));
      await couple.first.as.mutation(api.relationship.set_couple_started_on, { p_started_on: value, ...operation() });
    }
    const all = await couple.first.as.query(api.relationship.get_relationship_sync_events, { p_limit: 100 });
    expect(all).toHaveLength(3);
    expect(all.map((event) => event.created_at)).toEqual([...all.map((event) => event.created_at)].sort());
    expect(all.every((event) => event.user_id === couple.first.userId)).toBe(true);
    expect(all[0]).toMatchObject({ event_kind: "relationship_updated", reason: "relationship_start_date_changed", ended_at: null });

    const page = await couple.first.as.query(api.relationship.get_relationship_sync_events, { p_limit: 2 });
    expect(page.map((event) => event.id)).toEqual(all.slice(0, 2).map((event) => event.id));
    const next = await couple.first.as.query(api.relationship.get_relationship_sync_events, {
      p_after_created_at: page[1].created_at,
      p_after_id: page[1].id.toUpperCase(),
      p_limit: 2,
    });
    expect(next.map((event) => event.id)).toEqual([all[2].id]);
    expect(
      await couple.first.as.query(api.relationship.get_relationship_sync_events, {
        p_after_created_at: all[2].created_at,
        p_after_id: all[2].id,
        p_limit: 10,
      }),
    ).toEqual([]);
    await expectFail(couple.first.as.query(api.relationship.get_relationship_sync_events, { p_limit: 0 }), "23514");
    const stranger = await createSignedInUser(t, {});
    expect(await stranger.as.query(api.relationship.get_relationship_sync_events, { p_limit: 10 })).toEqual([]);
  });

  test("the partner gets a relationship_ended event with the purge scope", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    await couple.first.as.mutation(api.relationship.leave_relationship, operation());
    const second = await couple.second.as.query(api.relationship.get_relationship_sync_events, { p_limit: 10 });
    expect(second).toHaveLength(1);
    expect(second[0]).toMatchObject({ event_kind: "relationship_ended", member_status: "ended_notice_pending", relationship_status: "ended" });
    expect(second[0].local_purge_scope).toEqual({
      relationship_content: "hide",
      location: "purge",
      widget_cache: "purge",
      pending_uploads: "review",
    });
  });
});

// ---- cleanup and purge ----

async function endedCoupleWithContent(t: TestConvex): Promise<TestCouple & { assetId: string; memoryId: string }> {
  const couple = await createCouple(t);
  await couple.first.as.mutation(api.relationship.leave_relationship, operation());
  const assetId = newUuid();
  const memoryId = newUuid();
  const threadId = newUuid();
  const dayId = newUuid();
  const instanceId = newUuid();
  const answerId = newUuid();
  await t.run(async (ctx) => {
    const row = (await ctx.db.query("couples").first())!;
    await ctx.db.patch(row._id, { delete_after: "2026-10-09T00:00:00.000Z" });
    const moderation = { moderation_status: "visible" as const };
    const times = { created_at: NOW, updated_at: NOW };
    await ctx.db.insert("media_assets", {
      id: assetId,
      owner_user_id: couple.first.userId,
      couple_id: couple.coupleId,
      reserved_parent_kind: "memory_media",
      reserved_parent_id: memoryId,
      reserved_by_client_operation_id: newUuid(),
      bucket: "couple-media",
      storage_path: `${couple.coupleId}/photo.jpg`,
      media_type: "image",
      upload_purpose: "memory_photo",
      expected_media_type: "image",
      expected_bucket: "couple-media",
      upload_status: "finalized",
      upload_expires_at: NOW,
      upload_finalized_at: NOW,
      storage_delete_status: "none",
      storage_delete_attempts: 0,
      ...moderation,
      ...times,
    });
    await ctx.db.insert("memories", {
      id: memoryId,
      couple_id: couple.coupleId,
      title: "Trip",
      memory_date: "2026-01-01",
      created_by_user_id: couple.first.userId,
      last_edited_by_user_id: couple.first.userId,
      revision: 1,
      ...moderation,
      ...times,
    });
    await ctx.db.insert("memory_notes", {
      id: newUuid(),
      memory_id: memoryId,
      user_id: couple.first.userId,
      body: "note",
      revision: 1,
      ...moderation,
      ...times,
    });
    await ctx.db.insert("memory_media", {
      id: newUuid(),
      memory_id: memoryId,
      media_asset_id: assetId,
      owner_user_id: couple.first.userId,
      sort_order: 0,
      ...moderation,
      ...times,
    });
    await ctx.db.insert("conversation_threads", {
      id: threadId,
      couple_id: couple.coupleId,
      kind: "memory",
      created_by_user_id: couple.first.userId,
      ...moderation,
      ...times,
    });
    await ctx.db.insert("thread_messages", {
      id: newUuid(),
      thread_id: threadId,
      couple_id: couple.coupleId,
      sender_user_id: couple.first.userId,
      body: "hi",
      ...moderation,
      ...times,
    });
    await ctx.db.insert("couple_days", {
      id: dayId,
      couple_id: couple.coupleId,
      local_date: "2026-10-09",
      anchor_time_zone_id: "UTC",
      starts_at: "2026-10-09T00:00:00.000Z",
      ends_at: "2026-10-10T00:00:00.000Z",
      created_at: NOW,
    });
    await ctx.db.insert("daily_question_instances", {
      id: instanceId,
      couple_day_id: dayId,
      couple_id: couple.coupleId,
      question_id: newUuid(),
      question_version_id: newUuid(),
      status: "active",
      created_at: NOW,
    });
    await ctx.db.insert("daily_question_answers", {
      id: answerId,
      instance_id: instanceId,
      user_id: couple.first.userId,
      ...moderation,
      ...times,
    });
    await ctx.db.insert("daily_answer_text", { answer_id: answerId, couple_id: couple.coupleId, body: "answer" });
    await ctx.db.insert("content_report_targets", {
      report_id: newUuid(),
      target_kind: "memory",
      memory_id: memoryId,
      created_at: NOW,
    });
  });
  return { ...couple, assetId, memoryId };
}

describe("relationship content cleanup", () => {
  test("hides content, queues media, marks the couple deleted, and tells both members", async () => {
    const t = newTest();
    const couple = await endedCoupleWithContent(t);
    const result = await t.mutation(internal.relationshipJobs.cleanup_expired_relationship_content, {});
    expect(result).toEqual([{ couple_id: couple.coupleId, queued_media_count: 1, sync_event_count: 2 }]);

    const state = await t.run(async (ctx) => ({
      couple: await ctx.db.query("couples").first(),
      memory: await ctx.db.query("memories").first(),
      note: await ctx.db.query("memory_notes").first(),
      message: await ctx.db.query("thread_messages").first(),
      answer: await ctx.db.query("daily_question_answers").first(),
      asset: await ctx.db.query("media_assets").first(),
    }));
    expect(state.couple?.status).toBe("deleted");
    const timestamp = await transactionClock(t);
    for (const row of [state.memory, state.note, state.message, state.answer]) {
      expect(row).toMatchObject({ deleted_at: timestamp(NOW), moderation_status: "hidden" });
    }
    expect(state.memory?.revision).toBe(2);
    expect(state.asset).toMatchObject({ storage_delete_status: "pending", deleted_at: timestamp(NOW) });
    const purged = (await events(t, couple.coupleId)).filter((event) => event.event_kind === "content_purged");
    expect(purged).toHaveLength(2);
    expect(purged[0]).toMatchObject({ reason: "relationship_cleanup", relationship_status: "deleted" });

    // The couple is not ended anymore, so a second run finds nothing.
    expect(await t.mutation(internal.relationshipJobs.cleanup_expired_relationship_content, {})).toEqual([]);
  });

  test("leaves couples inside their retention window alone", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    await couple.first.as.mutation(api.relationship.leave_relationship, operation());
    expect(await t.mutation(internal.relationshipJobs.cleanup_expired_relationship_content, {})).toEqual([]);
    expect(
      await t.mutation(internal.relationshipJobs.cleanup_expired_relationship_content, { p_now: "2026-12-01T00:00:00.000Z" }),
    ).toHaveLength(1);
  });

  test("a couple bigger than one chunk finishes over several, and each chunk leaves the done rows alone", async () => {
    const t = newTest();
    const couple = await endedCoupleWithContent(t);
    const chunks: boolean[] = [];
    for (let i = 0; i < 30 && chunks.at(-1) !== true; i += 1) {
      chunks.push(
        await t.run(async (ctx) => {
          const row = (await ctx.db.query("couples").first())!;
          return (await cleanupCoupleContent(ctx, row, NOW, { left: 2 })).done;
        }),
      );
    }
    expect(chunks.length).toBeGreaterThan(2);
    const state = await t.run(async (ctx) => ({
      couple: await ctx.db.query("couples").first(),
      memory: await ctx.db.query("memories").first(),
      note: await ctx.db.query("memory_notes").first(),
      asset: await ctx.db.query("media_assets").first(),
    }));
    expect(state.couple?.status).toBe("deleted");
    expect(state.memory?.revision).toBe(2);
    expect(state.note?.revision).toBe(2);
    expect(state.asset).toMatchObject({ storage_delete_status: "pending" });
    // The members hear about it once, in the last chunk.
    expect((await events(t, couple.coupleId)).filter((event) => event.reason === "relationship_cleanup")).toHaveLength(2);
  });
});

describe("relationship cleanup jobs", () => {
  async function endedCouple(t: TestConvex, deleteAfter: string) {
    const couple = await createCouple(t);
    await couple.first.as.mutation(api.relationship.leave_relationship, operation());
    await t.run(async (ctx) => {
      const row = (await ctx.db.query("couples").withIndex("by_uuid", (q) => q.eq("id", couple.coupleId)).unique())!;
      await ctx.db.patch(row._id, { delete_after: deleteAfter });
    });
    return couple;
  }
  const coupleRow = (t: TestConvex, coupleId: string) =>
    t.run((ctx) => ctx.db.query("couples").withIndex("by_uuid", (q) => q.eq("id", coupleId)).unique());

  test("a couple whose cleanup throws waits behind the others, and the next couple is still cleaned", async () => {
    const t = newTest();
    const broken = await endedCouple(t, "2026-10-08T00:00:00.000Z");
    const next = await endedCouple(t, "2026-10-09T00:00:00.000Z");
    // Two pair rows with one id make every read of the pair throw.
    await t.run(async (ctx) => {
      const couple = (await ctx.db.query("couples").withIndex("by_uuid", (q) => q.eq("id", broken.coupleId)).unique())!;
      const pair = (await ctx.db.query("relationship_pairs").withIndex("by_uuid", (q) => q.eq("id", couple.pair_id)).unique())!;
      const { _id: _, _creationTime: __, ...copy } = pair;
      await ctx.db.insert("relationship_pairs", copy);
    });
    const errors = vi.spyOn(console, "error").mockImplementation(() => {});

    expect(await t.mutation(internal.relationshipJobs.cleanup_expired_relationship_content, {})).toEqual([]);
    await t.finishAllScheduledFunctions(vi.runAllTimers);

    expect(errors).toHaveBeenCalledWith("relationship cleanup failed", expect.objectContaining({ couple_id: broken.coupleId }));
    expect(await coupleRow(t, broken.coupleId)).toMatchObject({ status: "ended", cleanup_failures: 1 });
    expect(await coupleRow(t, next.coupleId)).toMatchObject({ status: "deleted" });
    expect((await coupleRow(t, next.coupleId))?.cleanup_failures).toBeUndefined();
    errors.mockRestore();
  });

  test("a second cron start does not start a second run while one is going", async () => {
    const t = newTest();
    await endedCouple(t, "2026-10-08T00:00:00.000Z");
    await endedCouple(t, "2026-10-09T00:00:00.000Z");
    expect(await t.mutation(internal.relationshipJobs.cleanup_expired_relationship_content, {})).toHaveLength(1);
    // The first run scheduled its next chunk, so this start leaves the second couple to it.
    expect(await t.mutation(internal.relationshipJobs.cleanup_expired_relationship_content, {})).toEqual([]);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    const statuses = await t.run(async (ctx) => (await ctx.db.query("couples").collect()).map((couple) => couple.status));
    expect(statuses).toEqual(["deleted", "deleted"]);
  });

  test("a couple with thousands of messages is cleaned and purged in chunks that each read a bounded number of rows", async () => {
    // Every chunk before the fix read all of a thread's messages, so 3,000 of them broke this limit.
    const t = newTest({ enforceLimits: { documentsRead: 2000 } });
    const couple = await endedCouple(t, "2026-10-09T00:00:00.000Z");
    const threadId = newUuid();
    await t.run(async (ctx) => {
      await ctx.db.insert("conversation_threads", {
        id: threadId,
        couple_id: couple.coupleId,
        kind: "couple",
        created_by_user_id: couple.first.userId,
        moderation_status: "visible",
        created_at: NOW,
        updated_at: NOW,
      });
    });
    for (let batch = 0; batch < 3; batch += 1) {
      await t.run(async (ctx) => {
        for (let index = 0; index < 1000; index += 1) {
          await ctx.db.insert("thread_messages", {
            id: newUuid(),
            thread_id: threadId,
            couple_id: couple.coupleId,
            sender_user_id: couple.first.userId,
            body: "hi",
            moderation_status: "visible",
            created_at: NOW,
            updated_at: NOW,
          });
        }
      });
    }

    await t.mutation(internal.relationshipJobs.cleanup_expired_relationship_content, {});
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    // Reads in a test count against the limit too, so these look for one message that was missed.
    const missed = await t.run(async (ctx) => [
      ...(await ctx.db
        .query("thread_messages")
        .withIndex("by_thread_id_moderation_status_deleted_at_created_at", (q) => q.eq("thread_id", threadId).eq("moderation_status", "visible"))
        .take(1)),
      ...(await ctx.db
        .query("thread_messages")
        .withIndex("by_thread_id_moderation_status_deleted_at_created_at", (q) =>
          q.eq("thread_id", threadId).eq("moderation_status", "hidden").eq("deleted_at", undefined),
        )
        .take(1)),
    ]);
    expect(missed).toEqual([]);
    expect(await coupleRow(t, couple.coupleId)).toMatchObject({ status: "deleted" });

    await t.mutation(internal.relationshipJobs.purge_deleted_relationship_content, {});
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    expect(await t.run((ctx) => ctx.db.query("thread_messages").first())).toBeNull();
    expect((await coupleRow(t, couple.coupleId))?.purged_at).toBeDefined();
  });

  async function insertAsset(t: TestConvex, couple: TestCouple, storageDeleteStatus: "none" | "pending" | "deleted") {
    const id = newUuid();
    await t.run(async (ctx) => {
      await ctx.db.insert("media_assets", {
        id,
        owner_user_id: couple.first.userId,
        couple_id: couple.coupleId,
        reserved_parent_kind: "game_move",
        reserved_parent_id: newUuid(),
        reserved_by_client_operation_id: newUuid(),
        bucket: "game-drawings",
        storage_path: `${couple.coupleId}/${newUuid()}.png`,
        media_type: "image",
        upload_purpose: "game_drawing_payload",
        expected_media_type: "image",
        expected_bucket: "game-drawings",
        upload_status: "finalized",
        upload_expires_at: NOW,
        moderation_status: "visible",
        storage_delete_status: storageDeleteStatus,
        storage_delete_attempts: 0,
        created_at: NOW,
        updated_at: NOW,
      });
    });
    return id;
  }

  test("a game drawing is deleted with its couple when the media cron runs between cleanup chunks", async () => {
    const t = newTest();
    const couple = await endedCouple(t, "2026-10-09T00:00:00.000Z");
    const assetId = await insertAsset(t, couple, "none");
    const gameId = newUuid();
    await t.run(async (ctx) => {
      for (let round = 1; round <= 6; round += 1) {
        await ctx.db.insert("game_moves", {
          id: newUuid(),
          game_id: gameId,
          couple_id: couple.coupleId,
          round_number: round,
          drawer_user_id: couple.first.userId,
          guesser_user_id: couple.second.userId,
          state: "solved",
          chat_result_available: false,
          difficulty: "easy",
          word: "cat",
          points: 1,
          drawing_media_asset_id: assetId,
          started_at: NOW,
          speed_bonus: 0,
          attempt_count: 0,
          created_at: NOW,
          updated_at: NOW,
        });
      }
    });

    let done = false;
    for (let i = 0; i < 60 && !done; i += 1) {
      done = await t.run(async (ctx) => {
        const row = (await ctx.db.query("couples").withIndex("by_uuid", (q) => q.eq("id", couple.coupleId)).unique())!;
        return (await cleanupCoupleContent(ctx, row, NOW, { left: 2 })).done;
      });
      await t.mutation(internal.media.cleanup_media_storage, {});
    }
    expect(done).toBe(true);
    const asset = await t.run((ctx) => ctx.db.query("media_assets").withIndex("by_uuid", (q) => q.eq("id", assetId)).unique());
    expect(asset).toMatchObject({ storage_delete_status: "deleted" });
    const purgeable = await t.run(async (ctx) => isPurgeable(ctx, (await ctx.db.query("couples").withIndex("by_uuid", (q) => q.eq("id", couple.coupleId)).unique())!));
    expect(purgeable).toBe(true);
  });

  test("a purge that keeps failing beside a couple still waiting for its files ends its run", async () => {
    const t = newTest();
    const waiting = await endedCouple(t, "2026-10-08T00:00:00.000Z");
    const failing = await endedCouple(t, "2026-10-09T00:00:00.000Z");
    await t.mutation(internal.relationshipJobs.cleanup_expired_relationship_content, {});
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    // One file of the first couple is still being deleted, so it cannot be purged yet.
    await insertAsset(t, waiting, "pending");
    // A second row with the couple's id makes every chunk of the second couple throw.
    await t.run(async (ctx) => {
      const { _id: _, _creationTime: __, ...copy } = (await ctx.db.query("couples").withIndex("by_uuid", (q) => q.eq("id", failing.coupleId)).unique())!;
      await ctx.db.insert("couples", { ...copy, purged_at: NOW });
    });
    const errors = vi.spyOn(console, "error").mockImplementation(() => {});
    const failures = () => errors.mock.calls.filter(([message]) => message === "relationship purge failed").length;

    await t.mutation(internal.relationshipJobs.purge_deleted_relationship_content, {});
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    expect(failures()).toBe(1);

    // The next cron start tries it once more.
    await t.mutation(internal.relationshipJobs.purge_deleted_relationship_content, {});
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    expect(failures()).toBe(2);
    expect((await coupleRow(t, waiting.coupleId))?.purged_at).toBeUndefined();
    errors.mockRestore();
  });

  test("a couple with thousands of game guesses is cleaned and purged in chunks, and its files are queued for deletion", async () => {
    // Deleting a couple's game rows in one go read all of them, so 3,000 guesses broke this limit.
    const t = newTest({ enforceLimits: { documentsRead: 2000 } });
    const couple = await endedCouple(t, "2026-10-09T00:00:00.000Z");
    await insertAsset(t, couple, "none");
    for (let batch = 0; batch < 3; batch += 1) {
      await t.run(async (ctx) => {
        for (let index = 0; index < 1000; index += 1) {
          await ctx.db.insert("game_guesses", {
            id: newUuid(),
            move_id: newUuid(),
            couple_id: couple.coupleId,
            user_id: couple.second.userId,
            text: "cat",
            correct: false,
            created_at: NOW,
          });
        }
      });
    }

    await t.mutation(internal.relationshipJobs.cleanup_expired_relationship_content, {});
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    expect(await t.run((ctx) => ctx.db.query("game_guesses").first())).toBeNull();
    expect(await t.run((ctx) => ctx.db.query("media_assets").first())).toMatchObject({ storage_delete_status: "pending" });
    expect(await coupleRow(t, couple.coupleId)).toMatchObject({ status: "deleted" });
    expect((await coupleRow(t, couple.coupleId))?.cleanup_failures).toBeUndefined();

    await t.run(async (ctx) => {
      const asset = (await ctx.db.query("media_assets").first())!;
      await ctx.db.patch(asset._id, { storage_delete_status: "deleted", storage_deleted_at: NOW });
    });
    await t.mutation(internal.relationshipJobs.purge_deleted_relationship_content, {});
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    expect((await coupleRow(t, couple.coupleId))?.purged_at).toBeDefined();
    expect(await t.run((ctx) => ctx.db.query("media_assets").first())).toBeNull();
  });

  test("a chunk that runs out of the transaction's limits counts as a failure and leaves the run standing", async () => {
    const t = newTest({ enforceLimits: { documentsRead: 400 } });
    const couple = await endedCouple(t, "2026-10-09T00:00:00.000Z");
    await t.run(async (ctx) => {
      for (let index = 0; index < 500; index += 1) {
        await ctx.db.insert("couple_notes", { couple_id: couple.coupleId, user_id: newUuid(), text: "note", created_at: NOW });
      }
    });
    const errors = vi.spyOn(console, "error").mockImplementation(() => {});
    expect(await t.mutation(internal.relationshipJobs.cleanup_expired_relationship_content, {})).toEqual([]);
    expect(errors).toHaveBeenCalledWith("relationship cleanup failed", expect.objectContaining({ couple_id: couple.coupleId }));
    expect((await coupleRow(t, couple.coupleId))?.cleanup_failures).toBe(1);
    errors.mockRestore();
  });

  test("a purge chunk never deletes more rows than its budget, however many attachments a message has", async () => {
    const t = newTest();
    const couple = await endedCouple(t, "2026-10-09T00:00:00.000Z");
    const threadId = newUuid();
    const reportedMessage = newUuid();
    const reportedAsset = newUuid();
    await t.run(async (ctx) => {
      await ctx.db.insert("conversation_threads", {
        id: threadId,
        couple_id: couple.coupleId,
        kind: "couple",
        created_by_user_id: couple.first.userId,
        moderation_status: "visible",
        created_at: NOW,
        updated_at: NOW,
      });
      for (let index = 0; index < 5; index += 1) {
        const messageId = index === 0 ? reportedMessage : newUuid();
        await ctx.db.insert("thread_messages", {
          id: messageId,
          thread_id: threadId,
          couple_id: couple.coupleId,
          sender_user_id: couple.first.userId,
          body: "hi",
          moderation_status: "visible",
          created_at: NOW,
          updated_at: NOW,
        });
        for (let order = 0; order < 4; order += 1) {
          const assetId = index === 0 && order === 3 ? reportedAsset : newUuid();
          await ctx.db.insert("thread_message_media", { message_id: messageId, media_asset_id: assetId, sort_order: order });
        }
      }
      await ctx.db.insert("content_report_targets", {
        report_id: newUuid(),
        target_kind: "thread_message_media",
        message_media_message_id: reportedMessage,
        message_media_asset_id: reportedAsset,
        created_at: NOW,
      });
    });

    const deletedPerChunk: number[] = [];
    for (let i = 0; i < 40 && (await coupleRow(t, couple.coupleId))?.purged_at === undefined; i += 1) {
      deletedPerChunk.push(
        await t.run(async (ctx) => {
          const row = (await ctx.db.query("couples").withIndex("by_uuid", (q) => q.eq("id", couple.coupleId)).unique())!;
          return (await purgeCoupleContent(ctx, row, { left: 3 })).content_rows_deleted;
        }),
      );
    }
    expect(Math.max(...deletedPerChunk)).toBeLessThanOrEqual(3);
    const left = await t.run(async (ctx) => ({
      threads: await ctx.db.query("conversation_threads").collect(),
      messages: await ctx.db.query("thread_messages").collect(),
      media: await ctx.db.query("thread_message_media").collect(),
      target: await ctx.db.query("content_report_targets").first(),
    }));
    expect([left.threads, left.messages, left.media]).toEqual([[], [], []]);
    expect(left.target?.message_media_message_id).toBeUndefined();
    expect(left.target?.live_target_deleted_at).toBeDefined();
    expect((await coupleRow(t, couple.coupleId))?.purged_at).toBeDefined();
  });
});

describe("relationship content purge", () => {
  test("waits for the stored files to be deleted, then removes the rows and keeps report snapshots", async () => {
    const t = newTest();
    const couple = await endedCoupleWithContent(t);
    await t.mutation(internal.relationshipJobs.cleanup_expired_relationship_content, {});

    // The media asset is still pending storage deletion.
    expect(await t.mutation(internal.relationshipJobs.purge_deleted_relationship_content, {})).toEqual([]);
    await t.run(async (ctx) => {
      const asset = (await ctx.db.query("media_assets").first())!;
      await ctx.db.patch(asset._id, { storage_delete_status: "deleted", storage_deleted_at: NOW });
    });

    const result = await t.mutation(internal.relationshipJobs.purge_deleted_relationship_content, {});
    expect(result).toHaveLength(1);
    expect(result[0]).toMatchObject({ couple_id: couple.coupleId, media_rows_deleted: 1, sync_event_count: 2 });
    expect(result[0].content_rows_deleted).toBeGreaterThanOrEqual(8);

    const remaining = await t.run(async (ctx) => ({
      memories: await ctx.db.query("memories").collect(),
      notes: await ctx.db.query("memory_notes").collect(),
      media: await ctx.db.query("memory_media").collect(),
      threads: await ctx.db.query("conversation_threads").collect(),
      messages: await ctx.db.query("thread_messages").collect(),
      days: await ctx.db.query("couple_days").collect(),
      instances: await ctx.db.query("daily_question_instances").collect(),
      answers: await ctx.db.query("daily_question_answers").collect(),
      texts: await ctx.db.query("daily_answer_text").collect(),
      assets: await ctx.db.query("media_assets").collect(),
      target: await ctx.db.query("content_report_targets").first(),
      couple: await ctx.db.query("couples").first(),
    }));
    for (const rows of [
      remaining.memories,
      remaining.notes,
      remaining.media,
      remaining.threads,
      remaining.messages,
      remaining.days,
      remaining.instances,
      remaining.answers,
      remaining.texts,
      remaining.assets,
    ]) {
      expect(rows).toHaveLength(0);
    }
    expect(remaining.target?.memory_id).toBeUndefined();
    const timestamp = await transactionClock(t);
    expect(remaining.target?.live_target_deleted_at).toBe(timestamp(NOW));
    expect(remaining.couple?.status).toBe("deleted");
    const hardPurge = (await events(t, couple.coupleId)).filter((event) => event.reason === "relationship_hard_purge");
    expect(hardPurge).toHaveLength(2);
    expect(hardPurge[0]).toMatchObject({ event_kind: "content_purged", relationship_status: "deleted" });

    // A purged couple is out of the purge range, so it is not purged twice.
    expect(remaining.couple?.purged_at).toBeDefined();
    expect(await t.mutation(internal.relationshipJobs.purge_deleted_relationship_content, {})).toEqual([]);
  });

  test("a couple bigger than one chunk is purged over several", async () => {
    const t = newTest();
    const couple = await endedCoupleWithContent(t);
    await t.mutation(internal.relationshipJobs.cleanup_expired_relationship_content, {});
    await t.run(async (ctx) => {
      const asset = (await ctx.db.query("media_assets").first())!;
      await ctx.db.patch(asset._id, { storage_delete_status: "deleted", storage_deleted_at: NOW });
    });
    const chunks: boolean[] = [];
    for (let i = 0; i < 40 && chunks.at(-1) !== true; i += 1) {
      chunks.push(
        await t.run(async (ctx) => {
          const row = (await ctx.db.query("couples").first())!;
          return (await purgeCoupleContent(ctx, row, { left: 2 })).done;
        }),
      );
    }
    expect(chunks.length).toBeGreaterThan(2);
    const left = await t.run(async (ctx) => ({
      memories: await ctx.db.query("memories").collect(),
      messages: await ctx.db.query("thread_messages").collect(),
      answers: await ctx.db.query("daily_question_answers").collect(),
      days: await ctx.db.query("couple_days").collect(),
      assets: await ctx.db.query("media_assets").collect(),
      couple: await ctx.db.query("couples").first(),
    }));
    expect([left.memories, left.messages, left.answers, left.days, left.assets].every((rows) => rows.length === 0)).toBe(true);
    expect(left.couple?.purged_at).toBeDefined();
    expect((await events(t, couple.coupleId)).filter((event) => event.reason === "relationship_hard_purge")).toHaveLength(2);
  });

  test("keeps the couple's report snapshot assets", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    await couple.first.as.mutation(api.relationship.leave_relationship, operation());
    await t.run(async (ctx) => {
      const row = (await ctx.db.query("couples").first())!;
      await ctx.db.patch(row._id, { delete_after: "2026-10-09T00:00:00.000Z" });
      await ctx.db.insert("media_assets", {
        id: newUuid(),
        owner_user_id: couple.first.userId,
        couple_id: couple.coupleId,
        reserved_parent_kind: "report_snapshot",
        reserved_parent_id: newUuid(),
        reserved_by_client_operation_id: newUuid(),
        bucket: "report-snapshots",
        storage_path: "snap/1.jpg",
        media_type: "report_snapshot",
        upload_purpose: "report_snapshot",
        expected_media_type: "report_snapshot",
        expected_bucket: "report-snapshots",
        upload_status: "finalized",
        upload_expires_at: NOW,
        moderation_status: "visible",
        storage_delete_status: "none",
        storage_delete_attempts: 0,
        created_at: NOW,
        updated_at: NOW,
      });
    });
    await t.mutation(internal.relationshipJobs.cleanup_expired_relationship_content, {});
    // The snapshot never counts against the purge and is never queued for deletion.
    const asset = await t.run((ctx) => ctx.db.query("media_assets").first());
    expect(asset?.storage_delete_status).toBe("none");
    const result = await t.mutation(internal.relationshipJobs.purge_deleted_relationship_content, {});
    expect(result[0]).toMatchObject({ media_rows_deleted: 0 });
    expect(await t.run((ctx) => ctx.db.query("media_assets").collect())).toHaveLength(1);
  });
});
