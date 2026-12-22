import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { addDevice, createCouple, newTest, transactionClock, type TestConvex } from "../test.setup";
import type { Doc } from "../_generated/dataModel";
import { newUuid } from "./ids";
import {
  enqueueMemoryCreatedNotification,
  enqueueNotificationForUser,
  enqueuePartnerNotification,
  enqueueWidgetPushForUser,
  enqueueWidgetUpdateAlert,
  memoryPushFollowsUp,
  notificationAlertBody,
  NOTIFICATION_KINDS,
  notificationLocaleLanguage,
  notificationPayloadIsSafe,
} from "./notifications";
import { deliverDuePushes } from "../push.testing";
import { enqueueDailyPartnerPush } from "./dailyPartnerPush";
import { enqueueGamePush } from "./games";
import { GAME_PUSH_COPY, notificationAlertTitle } from "./notificationCopy";

beforeEach(() => {
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-10-10T12:00:00.000Z"));
});
afterEach(() => {
  vi.useRealTimers();
});

async function outbox(t: TestConvex) {
  return await t.run((ctx) => ctx.db.query("notification_outbox").collect());
}

describe("notification copy", () => {
  test("locale language", () => {
    expect(notificationLocaleLanguage("nb-NO")).toBe("nb");
    expect(notificationLocaleLanguage("no_NO")).toBe("nb");
    expect(notificationLocaleLanguage("nn")).toBe("nb");
    expect(notificationLocaleLanguage("en-GB")).toBe("en");
    expect(notificationLocaleLanguage(null)).toBe("en");
    expect(notificationLocaleLanguage("  ")).toBe("en");
  });

  test("a trial reminder counts the days left in the recipient's language, and a location update has no body", () => {
    expect(notificationAlertBody("subscription_trial_reminder", { days_left: 1 }, "en")).toMatch(/^1 day left/);
    expect(notificationAlertBody("subscription_trial_reminder", { days_left: "3" }, "nb")).toMatch(/^3 dager igjen/);
    expect(notificationAlertBody("location_updated", {}, "en")).toBeNull();
  });

  describe("game pushes", () => {
    const pushKinds = ["game_turn_ready", "game_turn_reminder", "game_result", "game_invite"] as const;

    test("a push that names no known game gets a title naming the partner, and turn and result pushes use the reminder body", async () => {
      const t = newTest();
      const couple = await createCouple(t);
      for (const gameKind of ["not_a_game", "constructor", undefined]) {
        const payload = { game_kind: gameKind, actor_user_id: couple.first.userId };
        for (const kind of pushKinds) {
          expect(await t.run((ctx) => notificationAlertTitle(ctx, couple.second.userId, kind, payload, "en"))).toBe("Something new from your partner");
          expect(await t.run((ctx) => notificationAlertTitle(ctx, couple.second.userId, kind, payload, "nb"))).toBe("Noe nytt fra partneren din");
        }
        expect(notificationAlertBody("game_turn_ready", payload, "en")).toBe("Pick up where you left off.");
        expect(notificationAlertBody("game_result", payload, "nb")).toBe("Fortsett der dere slapp.");
        expect(notificationAlertBody("game_invite", payload, "en")).toBe("Join in when you're ready.");
      }
    });

    test("a step picks its own title and body, and any other push keeps the game's copy", async () => {
      // A stand-in for a game with steps. The table is restored after the test.
      const copy = GAME_PUSH_COPY.story_chain;
      GAME_PUSH_COPY.story_chain = {
        en: { name: "Story chain", steps: { last_line: { title: (actor) => `${actor} wrote the last line`, body: "Open Paeonia to name your story." } } },
        nb: { name: "Historiekjede", steps: { last_line: { title: (actor) => `${actor} skrev siste linje`, body: "Åpne Paeonia for å gi historien et navn." } } },
      };
      try {
        const t = newTest();
        const couple = await createCouple(t);
        await addDevice(t, couple.second.userId, { locale: "en-US" });
        await addDevice(t, couple.second.userId, { locale: "nb-NO" });
        const push = (step: string | undefined, key: string) =>
          t.run((ctx) =>
            enqueueGamePush(ctx, {
              kind: "game_turn_ready",
              game_kind: "story_chain",
              couple_id: couple.coupleId,
              actor_user_id: couple.first.userId,
              recipient_user_id: couple.second.userId,
              dedupe_key: key,
              step,
            }),
          );
        await push("last_line", "with-step");
        await push(undefined, "without-step");
        // A step the app does not know is refused when it is queued, so no push can carry its text.
        await expect(push("not_a_step", "unknown-step")).rejects.toThrow(/notification payload contains sensitive or unsupported fields/);
        const rows = await outbox(t);
        // The row keeps the step only. The copy is made when the push is sent.
        expect(rows.every((row) => row.title == null && row.body == null)).toBe(true);
        expect(rows.find((row) => (row.dedupe_key ?? "").startsWith("with-step:"))?.payload).toMatchObject({ step: "last_line" });
        const copyFor = async (step: string | undefined, locale: string) => {
          const payload = { game_kind: "story_chain", actor_user_id: couple.first.userId, ...(step ? { step } : {}) };
          return [
            await t.run((ctx) => notificationAlertTitle(ctx, couple.second.userId, "game_turn_ready", payload, locale)),
            notificationAlertBody("game_turn_ready", payload, locale),
          ];
        };
        expect(await copyFor("last_line", "nb")).toEqual(["Partneren din skrev siste linje", "Åpne Paeonia for å gi historien et navn."]);
        expect(await copyFor("last_line", "en")).toEqual(["Your partner wrote the last line", "Open Paeonia to name your story."]);
        expect(await copyFor(undefined, "nb")).toEqual(["Din tur i Historiekjede", "Fortsett der dere slapp."]);
        expect(await copyFor(undefined, "en")).toEqual(["Your turn in Story chain", "Pick up where you left off."]);
        await t.finishAllScheduledFunctions(vi.runAllTimers);
      } finally {
        GAME_PUSH_COPY.story_chain = copy;
      }
    });

    test("without a partner name the result title says 'Your partner'", async () => {
      const t = newTest();
      const payload = { game_kind: "draw_and_guess", actor_user_id: newUuid() };
      expect(await t.run((ctx) => notificationAlertTitle(ctx, newUuid(), "game_result", payload, "en"))).toBe("Your partner guessed your drawing");
      expect(await t.run((ctx) => notificationAlertTitle(ctx, newUuid(), "game_invite", payload, "nb"))).toBe("Partneren din vil spille Tegn og gjett med deg");
    });
  });

  test("no kind of push can carry answer or note text, media URLs, invite codes, locations or report details", () => {
    const sensitive: Record<string, unknown>[] = [
      { answer_text: "I miss you" },
      { answer: "I miss you" },
      { note: "Dinner at 8?" },
      { note_text: "Dinner at 8?" },
      { media_url: "https://actions.paeonia.no/media?asset=a&sig=b" },
      { photo_url: "https://actions.paeonia.no/media?asset=a&sig=b" },
      { invite_code: "PEONY-4821" },
      { code: "PEONY-4821" },
      { lat: 59.91, lng: 10.75 },
      { location: { latitude: 59.91, longitude: 10.75 } },
      { report_details: "They kept messaging me" },
      { reason_text: "They kept messaging me" },
    ];
    for (const kind of NOTIFICATION_KINDS) {
      expect(notificationPayloadIsSafe(kind, { type: kind }), kind).toBe(true);
      for (const fields of sensitive) {
        expect(notificationPayloadIsSafe(kind, { type: kind, ...fields }), `${kind} ${Object.keys(fields)}`).toBe(false);
      }
      // A field the kind may carry still cannot hold an object.
      expect(notificationPayloadIsSafe(kind, { type: { answer_text: "I miss you" } })).toBe(false);
    }
  });

  test("payload safety refuses unknown kinds, fields of another kind, non-objects, and oversize payloads", () => {
    expect(notificationPayloadIsSafe("memory_created", { type: "memory_created", route: "memories" })).toBe(true);
    expect(notificationPayloadIsSafe("partner_answered", { type: "partner_answered", instance_ids: [newUuid()] })).toBe(true);
    expect(notificationPayloadIsSafe("partner_answered", { type: "partner_answered", instance_ids: [{ text: "x" }] })).toBe(false);
    expect(notificationPayloadIsSafe("memory_created", { type: "memory_created", message_id: newUuid() })).toBe(false);
    expect(notificationPayloadIsSafe("something_new", { type: "something_new" })).toBe(false);
    expect(notificationPayloadIsSafe("memory_created", [])).toBe(false);
    expect(notificationPayloadIsSafe("memory_created", null)).toBe(false);
    expect(notificationPayloadIsSafe("memory_created", { type: "x".repeat(5000) })).toBe(false);
  });
});

describe("enqueueNotificationForUser", () => {
  test("queues one alert per active device with localized copy and the actor name", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    await addDevice(t, couple.second.userId, { locale: "nb-NO" });
    await addDevice(t, couple.second.userId, { locale: "en-US" });
    const disabled = await addDevice(t, couple.second.userId);
    await t.run((ctx) => ctx.db.patch(disabled._id, { disabled_at: "2026-10-10T11:00:00.000Z" }));

    const queued = await t.run((ctx) =>
      enqueueNotificationForUser(ctx, {
        recipient_user_id: couple.second.userId,
        kind: "memory_created",
        payload: { type: "memory_created", actor_user_id: couple.first.userId },
        dedupe_key: "memory_created:abc",
        apns_collapse_id: " memory:abc ",
      }),
    );
    expect(queued).toBe(2);
    const rows = (await outbox(t)).sort((a, b) => (a.target_device_id ?? "").localeCompare(b.target_device_id ?? ""));
    // The server stores no copy. Each phone's language and the partner's name come at send time.
    expect(rows.map((row) => [row.title, row.body])).toEqual([[undefined, undefined], [undefined, undefined]]);
    expect(await t.run((ctx) => notificationAlertTitle(ctx, couple.second.userId, "memory_created", {}, "nb-NO"))).toBe("Partneren din la til et minne");
    expect(await t.run((ctx) => notificationAlertTitle(ctx, couple.second.userId, "memory_created", {}, "en-US"))).toBe("Your partner added a memory");
    expect(notificationAlertBody("memory_created", {}, "nb-NO")).toBe("Se det blant minnene deres.");
    const timestamp = await transactionClock(t);
    expect(rows[0]).toMatchObject({
      kind: "memory_created",
      redaction_level: "generic",
      apns_push_type: "alert",
      payload_version: 1,
      scheduled_for: timestamp("2026-10-10T12:00:00.000Z"),
    });
    expect(rows[0].dedupe_key).toBe(`memory_created:abc:${rows[0].target_device_id}`);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("a repeated dedupe key queues nothing", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    await addDevice(t, couple.second.userId);
    const args = {
      recipient_user_id: couple.second.userId,
      kind: "memory_created",
      payload: { type: "memory_created" },
      dedupe_key: "same-key",
    };
    expect(await t.run((ctx) => enqueueNotificationForUser(ctx, args))).toBe(1);
    expect(await t.run((ctx) => enqueueNotificationForUser(ctx, args))).toBe(0);
    expect(await outbox(t)).toHaveLength(1);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("respects preferences, including location updates being on by default", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    await addDevice(t, couple.second.userId);
    await t.run(async (ctx) => {
      const preference = await ctx.db
        .query("notification_preferences")
        .withIndex("by_user_id", (q) => q.eq("user_id", couple.second.userId))
        .unique();
      await ctx.db.patch(preference!._id, { memories_enabled: false });
    });
    const memory = await t.run((ctx) =>
      enqueueNotificationForUser(ctx, { recipient_user_id: couple.second.userId, kind: "memory_created", payload: { type: "memory_created" } }),
    );
    const location = await t.run((ctx) =>
      enqueueNotificationForUser(ctx, { recipient_user_id: couple.second.userId, kind: "location_updated", payload: { type: "location_updated" } }),
    );
    const streak = await t.run((ctx) =>
      enqueueNotificationForUser(ctx, { recipient_user_id: couple.second.userId, kind: "streak_reminder", payload: { type: "streak_reminder" } }),
    );
    expect([memory, location, streak]).toEqual([0, 1, 1]);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("message copy never names the sender", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    await addDevice(t, couple.second.userId, { locale: "en" });
    expect(
      await t.run((ctx) => notificationAlertTitle(ctx, couple.second.userId, "thread_message_sent", { sender_user_id: newUuid() }, "en")),
    ).toBe("Your partner");
    await t.run((ctx) =>
      enqueueNotificationForUser(ctx, {
        recipient_user_id: couple.second.userId,
        kind: "thread_message_sent",
        payload: { type: "thread_message_sent", actor_user_id: couple.first.userId },
      }),
    );
    const [row] = await outbox(t);
    // The row holds no copy. The service extension shows "Your partner" until the app has the name.
    expect([row.title, row.body]).toEqual([undefined, undefined]);
    expect(await t.run((ctx) => notificationAlertTitle(ctx, couple.second.userId, "thread_message_sent", {}, "en"))).toBe("Your partner");
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("validates recipient, kind, redaction, and payload", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    const base = { recipient_user_id: couple.second.userId, kind: "memory_created", payload: { type: "x" } };
    await expect(t.run((ctx) => enqueueNotificationForUser(ctx, { ...base, recipient_user_id: null }))).rejects.toThrow(
      /23514.*notification recipient is required/,
    );
    await expect(t.run((ctx) => enqueueNotificationForUser(ctx, { ...base, kind: "nope" }))).rejects.toThrow(
      /notification kind is not supported/,
    );
    await expect(t.run((ctx) => enqueueNotificationForUser(ctx, { ...base, redaction_level: "generic" }))).rejects.toThrow(
      /only private notification payloads are supported for MVP/,
    );
    await expect(t.run((ctx) => enqueueNotificationForUser(ctx, { ...base, payload: { longitude: 1 } }))).rejects.toThrow(
      /notification payload contains sensitive or unsupported fields/,
    );
    await expect(
      t.run((ctx) => enqueueNotificationForUser(ctx, { ...base, payload: { type: "memory_created", note: "Dinner at 8?" } })),
    ).rejects.toThrow(/notification payload contains sensitive or unsupported fields/);
  });

  test("a payload changed after it was queued is checked again before it goes out", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    await addDevice(t, couple.second.userId);
    const payload = { type: "memory_created", couple_id: couple.coupleId, actor_user_id: couple.first.userId };
    await t.run((ctx) =>
      enqueueNotificationForUser(ctx, { recipient_user_id: couple.second.userId, kind: "memory_created", payload }),
    );
    await t.run(async (ctx) => {
      const row = (await ctx.db.query("notification_outbox").first())!;
      await ctx.db.patch(row._id, { payload: { ...payload, note: "Dinner at 8?" } });
    });
    expect(await deliverDuePushes(t)).toEqual([]);
    expect(await outbox(t)).toEqual([
      expect.objectContaining({ last_error: "notification payload contains sensitive or unsupported fields" }),
    ]);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("partner notifications skip the actor", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    await addDevice(t, couple.first.userId);
    await addDevice(t, couple.second.userId);
    const queued = await t.run((ctx) =>
      enqueuePartnerNotification(ctx, {
        couple_id: couple.coupleId,
        actor_user_id: couple.first.userId,
        kind: "memory_created",
        payload: { type: "memory_created" },
      }),
    );
    expect(queued).toBe(1);
    expect((await outbox(t))[0].recipient_user_id).toBe(couple.second.userId);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });
});

describe("while the partners are together", () => {
  async function togetherCouple() {
    const t = newTest();
    const couple = await createCouple(t, { timeZones: ["UTC", "UTC"] });
    await addDevice(t, couple.first.userId, { locale: "en" });
    await addDevice(t, couple.second.userId, { locale: "en" });
    await t.run((ctx) =>
      ctx.db.insert("together_days", {
        couple_id: couple.coupleId,
        start_date: "2026-10-10",
        end_date: "2026-10-10",
        source: "location",
        created_at: "2026-10-10T09:00:00.000Z",
        updated_at: "2026-10-10T09:00:00.000Z",
      }),
    );
    return { t, couple };
  }

  test("a question time reminder is queued", async () => {
    const { t, couple } = await togetherCouple();
    await t.run(async (ctx) => {
      const preference = await ctx.db
        .query("notification_preferences")
        .withIndex("by_user_id", (q) => q.eq("user_id", couple.second.userId))
        .unique();
      await ctx.db.patch(preference!._id, { question_time_enabled: true });
    });
    const remind = () =>
      t.run((ctx) =>
        enqueueNotificationForUser(ctx, {
          recipient_user_id: couple.second.userId,
          kind: "question_time_reminder",
          payload: { type: "question_time_reminder", couple_id: couple.coupleId },
          dedupe_key: `question_time_reminder:${newUuid()}`,
        }),
      );
    expect(await remind()).toBe(1);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("a push about the partner's answer still goes out", async () => {
    const { t, couple } = await togetherCouple();
    const dayId = newUuid();
    const instanceId = newUuid();
    await t.run(async (ctx) => {
      const now = new Date().toISOString();
      await ctx.db.insert("couple_days", {
        id: dayId, couple_id: couple.coupleId, local_date: "2026-10-10", anchor_time_zone_id: "UTC",
        starts_at: "2026-10-10T00:00:00.000Z", ends_at: "2026-10-11T00:00:00.000Z", created_at: now,
      });
      await ctx.db.insert("daily_question_instances", {
        id: instanceId, couple_day_id: dayId, couple_id: couple.coupleId, question_id: newUuid(), question_version_id: newUuid(),
        status: "active", created_at: now,
      });
    });
    const answer = (userId: string) =>
      t.run(async (ctx) => {
        const now = new Date().toISOString();
        const id = await ctx.db.insert("daily_question_answers", {
          id: newUuid(), instance_id: instanceId, user_id: userId, created_at: now, updated_at: now, moderation_status: "visible",
        });
        const instance = await ctx.db.query("daily_question_instances").withIndex("by_uuid", (q) => q.eq("id", instanceId)).unique();
        await enqueueDailyPartnerPush(ctx, (await ctx.db.get(id))!, instance!);
      });
    await answer(couple.second.userId);
    await answer(couple.first.userId);
    vi.setSystemTime(new Date("2026-10-10T12:05:00.000Z"));
    const delivered = await deliverDuePushes(t);
    expect(delivered.map((push) => [push.payload.type, push.title])).toEqual(
      expect.arrayContaining([["partner_answered", "Your partner answered too"]]),
    );
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });
});

describe("trigger helpers", () => {
  test("memory created notifies the partner once and skips hidden memories", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    await addDevice(t, couple.second.userId, { locale: "en" });
    const memoryId = newUuid();
    const memory = await t.run(async (ctx) => {
      const now = new Date().toISOString();
      const id = await ctx.db.insert("memories", {
        id: memoryId,
        couple_id: couple.coupleId,
        title: "Trip",
        memory_date: "2026-10-01",
        created_by_user_id: couple.first.userId,
        last_edited_by_user_id: couple.first.userId,
        revision: 1,
        moderation_status: "visible",
        created_at: now,
        updated_at: now,
      });
      return (await ctx.db.get(id))!;
    });
    await t.run((ctx) => enqueueMemoryCreatedNotification(ctx, memory));
    await t.run((ctx) => enqueueMemoryCreatedNotification(ctx, memory));
    await t.run((ctx) => enqueueMemoryCreatedNotification(ctx, { ...memory, moderation_status: "hidden" }));
    const rows = await outbox(t);
    expect(rows).toHaveLength(1);
    expect(rows[0]).toMatchObject({
      recipient_user_id: couple.second.userId,
    });
    expect(rows[0].title).toBeUndefined();
    expect(rows[0].payload).toEqual({
      type: "memory_created",
      couple_id: couple.coupleId,
      memory_id: memoryId,
      actor_user_id: couple.first.userId,
      memory_count: 1,
      route: "memories",
      deeplink: `paeonia://memories/memory?memoryId=${memoryId}`,
    });

    // More memories in one sitting replace that alert without a sound, and count up.
    const addAt = async (ms: number) => {
      vi.setSystemTime(Date.now() + ms);
      await t.run((ctx) => enqueueMemoryCreatedNotification(ctx, { ...memory, id: newUuid() }));
      return (await outbox(t)).at(-1)!;
    };
    const quietly = (row: Doc<"notification_outbox">) => t.run((ctx) => memoryPushFollowsUp(ctx, row));
    expect(await quietly(rows[0])).toBe(false);
    const second = await addAt(2 * 60_000);
    const third = await addAt(9 * 60_000);
    expect([second, third].map((row) => row.payload.memory_count)).toEqual([2, 3]);
    expect([await quietly(second), await quietly(third)]).toEqual([true, true]);
    expect(new Set([rows[0], second, third].map((row) => row.apns_collapse_id))).toEqual(new Set([`memory:${couple.coupleId}`]));
    expect(await t.run((ctx) => notificationAlertTitle(ctx, couple.second.userId, "memory_created", third.payload, "en")))
      .toBe("Your partner added 3 memories");
    // Later is a new moment, so it rings and starts over.
    const later = await addAt(11 * 60_000);
    expect([later.payload.memory_count, await quietly(later)]).toEqual([1, false]);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("each answer tells the partner: answered first, then answered too", async () => {
    const t = newTest();
    const couple = await createCouple(t, { timeZones: ["UTC", "UTC"] });
    await addDevice(t, couple.first.userId, { locale: "en" });
    await addDevice(t, couple.second.userId, { locale: "en" });
    const dayId = newUuid();
    const instanceId = newUuid();
    const insertAnswer = (userId: string) =>
      t.run(async (ctx) => {
        const now = new Date().toISOString();
        const id = await ctx.db.insert("daily_question_answers", {
          id: newUuid(), instance_id: instanceId, user_id: userId, created_at: now, updated_at: now, moderation_status: "visible",
        });
        return (await ctx.db.get(id))!;
      });
    await t.run(async (ctx) => {
      const now = new Date().toISOString();
      await ctx.db.insert("couple_days", {
        id: dayId, couple_id: couple.coupleId, local_date: "2026-10-10", anchor_time_zone_id: "UTC",
        starts_at: "2026-10-10T00:00:00.000Z", ends_at: "2026-10-11T00:00:00.000Z", created_at: now,
      });
      await ctx.db.insert("daily_question_instances", {
        id: instanceId, couple_day_id: dayId, couple_id: couple.coupleId, question_id: newUuid(), question_version_id: newUuid(),
        status: "active", created_at: now,
      });
    });
    const instance = async () =>
      (await t.run((ctx) => ctx.db.query("daily_question_instances").withIndex("by_uuid", (q) => q.eq("id", instanceId)).unique()))!;
    const firstAnswer = await insertAnswer(couple.first.userId);
    const firstInstance = await instance();
    await t.run((ctx) => enqueueDailyPartnerPush(ctx, firstAnswer, firstInstance));
    expect((await outbox(t)).map((row) => [row.kind, row.recipient_user_id, row.title])).toEqual([
      ["daily_challenge_completed", couple.second.userId, undefined],
    ]);
    const secondAnswer = await insertAnswer(couple.second.userId);
    await t.run((ctx) => enqueueDailyPartnerPush(ctx, secondAnswer, firstInstance));
    const rows = (await outbox(t)).filter((row) => row.recipient_user_id === couple.first.userId);
    expect(rows).toHaveLength(1);
    const timestamp = await transactionClock(t);
    expect(rows[0]).toMatchObject({
      recipient_user_id: couple.first.userId,
      kind: "partner_answered",
      redaction_level: "generic",
      // The push waits in the recipient's daily lane, so more answers right after join it.
      scheduled_for: timestamp("2026-10-10T12:00:10.000Z"),
    });
    expect(rows[0].payload).toMatchObject({
      instance_ids: [instanceId],
      deeplink: `paeonia://daily/reveal?instanceId=${instanceId}&coupleDayId=${dayId}`,
    });
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("widget update alert is queued once and carries no copy", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    await addDevice(t, couple.second.userId, { locale: "nb" });
    const args = { couple_id: couple.coupleId, author_user_id: couple.first.userId, canvas_id: newUuid(), revision_id: newUuid() };
    expect(await t.run((ctx) => enqueueWidgetUpdateAlert(ctx, args))).toBe(1);
    expect(await t.run((ctx) => enqueueWidgetUpdateAlert(ctx, args))).toBe(0);
    const [row] = await outbox(t);
    expect(row).toMatchObject({ kind: "widget_updated", redaction_level: "generic" });
    expect([row.title, row.body]).toEqual([undefined, undefined]);
    expect(await t.run((ctx) => notificationAlertTitle(ctx, couple.second.userId, "widget_updated", {}, "nb"))).toBe("Partneren din");
    expect(notificationAlertBody("widget_updated", {}, "nb")).toBe("Tegnet noe til deg");
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });
});

describe("widget pushes", () => {
  test("queues for active PaeoniaWidget devices and dedupes pending rows", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    await t.run(async (ctx) => {
      const now = new Date().toISOString();
      const device = (widget_kind: string) => ({
        id: newUuid(),
        user_id: couple.second.userId,
        widget_kind,
        widget_push_token: "w".repeat(24),
        widget_push_token_hash: widget_kind.padEnd(64, "0"),
        apns_environment: "sandbox" as const,
        last_seen_at: now,
        revision: 1,
        created_at: now,
        updated_at: now,
      });
      await ctx.db.insert("widget_push_devices", device("PaeoniaWidget"));
      await ctx.db.insert("widget_push_devices", device("OtherWidget"));
    });
    const args = { recipient_user_id: couple.second.userId, kind: "widget_updated", payload: { type: "widget_updated", revision_id: newUuid() }, dedupe_key: "rev-1" };
    expect(await t.run((ctx) => enqueueWidgetPushForUser(ctx, args))).toBe(1);
    expect(await t.run((ctx) => enqueueWidgetPushForUser(ctx, args))).toBe(0);
    await expect(t.run((ctx) => enqueueWidgetPushForUser(ctx, { ...args, kind: "other" }))).rejects.toThrow(
      /unsupported widget push kind/,
    );
    // A sent row no longer blocks a new one.
    await t.run(async (ctx) => {
      const row = await ctx.db.query("widget_push_outbox").first();
      await ctx.db.patch(row!._id, { sent_at: "2026-10-10T12:00:00.000Z" });
    });
    expect(await t.run((ctx) => enqueueWidgetPushForUser(ctx, args))).toBe(1);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });
});
