import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api, internal } from "./_generated/api";
import { enrollPair } from "./encryption.testHelpers";
import { newUuid } from "./lib/ids";
import { failure, op } from "./media.testing";
import { addDevice, createCouple, newTest, type TestConvex, type TestUser } from "./test.setup";

// Letters hidden during a visit. The couple is in Oslo from Friday 26 to Sunday 28 March 2027. The
// clocks there go from UTC+1 to UTC+2 in the night before that Sunday, so 21:15 is 20:15 UTC on
// Saturday and 19:15 UTC from Sunday. Every expected time is worked out by hand from that.
const FRIDAY_NOON = "2027-03-26T11:00:00.000Z";
const SUNDAY_EVENING = "2027-03-28T19:15:00.000Z";
const TUESDAY_EVENING = "2027-03-30T19:15:00.000Z";
const OSLO = "Europe/Oslo";

beforeEach(() => {
  vi.useFakeTimers();
  vi.setSystemTime(new Date(FRIDAY_NOON));
});
afterEach(() => {
  vi.useRealTimers();
});

const saveVisit = (user: TestUser, id: string, start?: string, end?: string) =>
  user.as.mutation(api.visits.save_visit, {
    p_visit_id: id, ...(start ? { p_start_date: start } : {}), ...(end ? { p_end_date: end } : {}), ...op(),
  });

/** A couple on a visit until `end`, where `first` can hide a letter. */
async function onVisit(end = "2027-03-28") {
  const t = newTest();
  const couple = await createCouple(t, { timeZones: [OSLO, OSLO] });
  const { alice: first, bob: second } = await enrollPair(t, couple);
  await addDevice(t, second.userId);
  const visitId = newUuid();
  await saveVisit(first, visitId, "2027-03-26", end);
  await runJobs(t);

  type Goodbye = { visit_ids: string[]; last_day: string; time_zone: string; author_time_zone: string };
  /** Saves the letter as the app does. `goodbye` is null from an app that doesn't know hidden letters. */
  const save = async (options: {
    at?: string; kind?: "at" | "now"; letterId?: string; edit?: boolean; goodbye?: Partial<Goodbye> | null; operation?: ReturnType<typeof op>;
  } = {}) => {
    const { at = SUNDAY_EVENING, kind = "at", edit = false, operation = op() } = options;
    const letterId = options.letterId ?? newUuid();
    const revision = operation.p_client_operation_id;
    const intent = [letterId, edit ? "edit" : "send", kind, kind === "at" ? Date.parse(at) : "-", "-"].join(":");
    const letter = await first.as.mutation(edit ? api.letters.edit_letter : api.letters.send_letter, {
      p_letter_id: letterId,
      p_template_key: await first.seal("letter_template", letterId, revision, "miss_you".padEnd(16), "g"),
      p_body: await first.seal("letter_body", letterId, revision, "Look under your pillow", "g"),
      p_delivery_proof: await first.seal("letter_delivery", intent, revision, "1", "g"),
      p_delivery_kind: kind,
      ...(kind === "at" ? { p_deliver_at: at } : {}),
      ...(options.goodbye === null ? {} : {
        p_goodbye: { visit_ids: [visitId], last_day: end, time_zone: OSLO, author_time_zone: OSLO, ...options.goodbye },
      }),
      ...operation,
    });
    return letter!;
  };
  const row = () => t.run(async (ctx) => (await ctx.db.query("letters").collect())[0]);
  return { t, first, second, coupleId: couple.coupleId, visitId, save, row };
}

/** Runs what was scheduled to start at once, such as the job a changed visit starts. */
async function runJobs(t: TestConvex) {
  await vi.advanceTimersByTimeAsync(1);
  await t.finishInProgressScheduledFunctions();
}
async function runUntil(t: TestConvex, iso: string) {
  await vi.advanceTimersByTimeAsync(Date.parse(iso) - Date.now());
  await t.finishInProgressScheduledFunctions();
}
const pushes = async (t: TestConvex) =>
  (await t.run((ctx) => ctx.db.query("notification_outbox").collect())).filter((push) => push.kind === "letter_arrived");
const waitingDeliveries = (t: TestConvex) =>
  t.run(async (ctx) => (await ctx.db.system.query("_scheduled_functions").collect())
    .filter((job) => job.name.includes("deliver_letter") && job.state.kind === "pending")
    .map((job) => new Date(job.scheduledTime).toISOString()));

describe("a hidden letter waits for the end of the visit", () => {
  test.each(["first", "second"] as const)("when the %s of the two extends it", async (who) => {
    const visiting = await onVisit();
    const { t, first, second, visitId } = visiting;
    expect(await visiting.save()).toMatchObject({ deliver_at: SUNDAY_EVENING });
    // An extension names only the last day, as the app sends it.
    await saveVisit(visiting[who], visitId, undefined, "2027-03-30");
    await runJobs(t);

    const [sent] = (await first.as.query(api.letters.get_letters, {})).sent.letters;
    expect(sent).toMatchObject({ deliver_at: TUESDAY_EVENING, asked_deliver_at: SUNDAY_EVENING, state: "sealed" });
    expect(await waitingDeliveries(t)).toEqual([TUESDAY_EVENING]);
    await runUntil(t, "2027-03-30T19:14:00.000Z");
    expect((await second.as.query(api.letters.get_letters, {})).waiting).toEqual([]);
    await runUntil(t, "2027-03-30T19:16:00.000Z");
    expect((await second.as.query(api.letters.get_letters, {})).waiting).toHaveLength(1);
    expect(await pushes(t)).toHaveLength(1);
    expect((await visiting.row()).goodbye).toBeUndefined();
  });

  test.each([
    { visit: "starts the day after", dates: ["2027-03-29", "2027-04-02"], at: "2027-04-02T19:15:00.000Z" },
    { visit: "overlaps", dates: ["2027-03-27", "2027-03-29"], at: "2027-03-29T19:15:00.000Z" },
    { visit: "starts two days after", dates: ["2027-03-30", "2027-04-02"], at: SUNDAY_EVENING },
  ])("a second visit that $visit", async ({ dates: [start, end], at }) => {
    const { t, second, visitId, save, row } = await onVisit();
    await save();
    const nextId = newUuid();
    await saveVisit(second, nextId, start, end);
    await runJobs(t);
    expect((await row()).deliver_at).toBe(at);

    // The first one is tidied away and the other goes on for longer.
    if (at === SUNDAY_EVENING) return;
    await second.as.mutation(api.visits.delete_visit, { p_visit_id: visitId, ...op() });
    await saveVisit(second, nextId, undefined, "2027-04-04");
    await runJobs(t);
    expect((await row()).deliver_at).toBe("2027-04-04T19:15:00.000Z");
  });

  test("a visit that ends sooner, moves earlier or is cancelled never brings it forward", async () => {
    const { t, second, visitId, save, row } = await onVisit();
    await save();
    await saveVisit(second, visitId, undefined, "2027-03-27");
    await runJobs(t);
    expect((await row()).deliver_at).toBe(SUNDAY_EVENING);
    await saveVisit(second, visitId, undefined, "2027-03-30");
    await saveVisit(second, visitId, "2027-03-20", "2027-03-26");
    await runJobs(t);
    // The two saves ran before the job, so the letter never moved.
    expect((await row()).deliver_at).toBe(SUNDAY_EVENING);

    await saveVisit(second, visitId, "2027-03-26", "2027-03-30");
    await runJobs(t);
    await saveVisit(second, visitId, undefined, "2027-03-29");
    await runJobs(t);
    expect((await row()).deliver_at).toBe(TUESDAY_EVENING);
    await second.as.mutation(api.visits.delete_visit, { p_visit_id: visitId, ...op() });
    await runUntil(t, "2027-03-30T19:14:00.000Z");
    expect((await row()).state).toBe("sealed");
    await runUntil(t, "2027-03-30T19:16:00.000Z");
    expect((await row()).state).toBe("delivered");
  });

  test.each([
    // Tuesday 10:00 is after a visit that ends on Monday, and comes the morning after one that ends that Tuesday.
    { asked: "2027-03-30T08:00:00.000Z", end: "2027-03-29", at: "2027-03-30T08:00:00.000Z" },
    { asked: "2027-03-30T08:00:00.000Z", end: "2027-03-30", at: "2027-03-31T08:00:00.000Z" },
    // Sunday 14:00 was picked for the day they part, so it follows to the new one.
    { asked: "2027-03-28T12:00:00.000Z", end: "2027-03-30", at: "2027-03-30T12:00:00.000Z" },
    // Hidden late on Sunday for Monday 21:15, while the visit then lasts through Monday.
    { asked: "2027-03-29T19:15:00.000Z", end: "2027-03-29", at: "2027-03-29T19:15:00.000Z" },
  ])("a time the author picked, $asked, with a visit that now ends on $end", async ({ asked, end, at }) => {
    const { t, second, visitId, save, row } = await onVisit();
    await save({ at: asked });
    await saveVisit(second, visitId, undefined, end);
    await runJobs(t);
    expect((await row()).deliver_at).toBe(at);
  });

  test("keeps the same clock time over a change to summer time", async () => {
    const { t, second, visitId, save, row } = await onVisit("2027-03-27");
    await save({ at: "2027-03-27T20:15:00.000Z" });
    await saveVisit(second, visitId, undefined, "2027-03-28");
    await runJobs(t);
    expect((await row()).deliver_at).toBe(SUNDAY_EVENING);
  });

  test.each([
    // 21:15 in New York (UTC-4) on the day they part is 03:15 in Oslo the night after.
    { zone: "America/New_York", asked: "2027-03-29T01:15:00.000Z", at: "2027-03-31T01:15:00.000Z" },
    // The first 21:15 in Auckland (UTC+13) after they part is 10:15 in Oslo the morning after.
    { zone: "Pacific/Auckland", asked: "2027-03-29T08:15:00.000Z", at: "2027-03-31T08:15:00.000Z" },
  ])("follows the evening in $zone when it was set for that", async ({ zone, asked, at }) => {
    const { t, second, visitId, save, row } = await onVisit();
    await save({ at: asked, goodbye: { time_zone: zone } });
    await saveVisit(second, visitId, undefined, "2027-03-30");
    await runJobs(t);
    expect((await row()).deliver_at).toBe(at);
  });

  test("an ordinary letter with the same time keeps it", async () => {
    const { t, second, visitId, save, row } = await onVisit();
    await save({ goodbye: null });
    await saveVisit(second, visitId, undefined, "2027-03-30");
    await runUntil(t, "2027-03-28T19:16:00.000Z");
    expect(await row()).toMatchObject({ state: "delivered", deliver_at: SUNDAY_EVENING });
  });

  test("one that arrived stays as it is, and one that was unsent stays unsent", async () => {
    const arrived = await onVisit();
    await arrived.save();
    await runUntil(arrived.t, "2027-03-28T19:16:00.000Z");
    const before = await arrived.row();
    expect(before.state).toBe("delivered");
    await saveVisit(arrived.second, arrived.visitId, undefined, "2027-03-30");
    await runUntil(arrived.t, "2027-03-31T12:00:00.000Z");
    expect(await arrived.row()).toEqual(before);
    expect(await pushes(arrived.t)).toHaveLength(1);

    vi.setSystemTime(new Date(FRIDAY_NOON));
    const unsent = await onVisit();
    const { id } = await unsent.save();
    await unsent.first.as.mutation(api.letters.delete_letter, { p_letter_id: id, p_unsend: true, ...op() });
    await saveVisit(unsent.second, unsent.visitId, undefined, "2027-03-30");
    await runUntil(unsent.t, "2027-03-31T12:00:00.000Z");
    expect(await unsent.row()).toMatchObject({ state: "sealed", deleted_at: expect.any(String) });
    expect((await unsent.row()).goodbye).toBeUndefined();
    expect(await pushes(unsent.t)).toEqual([]);
  });

  test.each(["deliver_letter", "deliver_due_letters"] as const)("%s looks at the visit again before it delivers", async (job) => {
    const { t, second, visitId, save, row } = await onVisit();
    const { id } = await save();
    await saveVisit(second, visitId, undefined, "2027-03-30");
    // The job that follows the visit is lost, and so is the letter's own.
    await t.run(async (ctx) => {
      for (const { _id } of await ctx.db.system.query("_scheduled_functions").collect()) await ctx.scheduler.cancel(_id);
    });
    await runUntil(t, "2027-03-28T19:20:00.000Z");
    const deliver = () => job === "deliver_letter"
      ? t.mutation(internal.letters.deliver_letter, { letter_id: id }) : t.mutation(internal.letters.deliver_due_letters, {});
    await deliver();
    expect(await row()).toMatchObject({ state: "sealed", deliver_at: TUESDAY_EVENING });
    expect(await waitingDeliveries(t)).toEqual([TUESDAY_EVENING]);
    await runUntil(t, "2027-03-30T19:20:00.000Z");
    await deliver();
    await runJobs(t);
    expect((await row()).state).toBe("delivered");
    expect(await pushes(t)).toHaveLength(1);
  });

  test("a save from a phone that doesn't know of the longer visit gets the later time back", async () => {
    const { t, second, visitId, save, row } = await onVisit();
    await saveVisit(second, visitId, undefined, "2027-03-30");
    const operation = op();
    const saved = await save({ operation, goodbye: { visit_ids: [visitId, newUuid()] } });
    expect(saved).toMatchObject({ deliver_at: TUESDAY_EVENING, asked_deliver_at: SUNDAY_EVENING });

    // Its time also passes while the save is on its way.
    await runUntil(t, "2027-03-29T08:00:00.000Z");
    expect(await save({ letterId: saved.id, edit: true })).toMatchObject({ deliver_at: TUESDAY_EVENING, state: "sealed" });
    expect(await pushes(t)).toEqual([]);
    expect((await row()).state).toBe("sealed");
  });

  test("an app that knows no hidden letters can't bring it into the visit, but can send it now", async () => {
    const { t, second, visitId, save, row } = await onVisit();
    const { id } = await save();
    await saveVisit(second, visitId, undefined, "2027-03-30");
    await runJobs(t);
    // Monday 10:00 is after the Sunday the letter was hidden for, so it comes the morning after they part.
    const changed = await save({ letterId: id, edit: true, goodbye: null, at: "2027-03-29T08:00:00.000Z" });
    expect(changed.deliver_at).toBe("2027-03-31T08:00:00.000Z");
    expect((await save({ letterId: id, edit: true, goodbye: null, kind: "now" })).state).toBe("delivered");
    expect((await row()).goodbye).toBeUndefined();
  });

  test("the author can choose an earlier time after the visit got shorter again", async () => {
    const { t, second, visitId, save } = await onVisit();
    const { id } = await save();
    await saveVisit(second, visitId, undefined, "2027-03-30");
    await runJobs(t);
    await saveVisit(second, visitId, undefined, "2027-03-28");
    await runJobs(t);
    expect(await save({ letterId: id, edit: true })).toMatchObject({ deliver_at: SUNDAY_EVENING });
    expect(await waitingDeliveries(t)).toEqual([SUNDAY_EVENING]);
  });

  // Sunday afternoon, before the letter's 21:15.
  test.each(["first", "second"] as const)("stays when the %s edits the visit into the next meeting", async (who) => {
    const visiting = await onVisit();
    const { t, visitId, save, row } = visiting;
    await save();
    await runUntil(t, "2027-03-28T13:00:00.000Z");
    await saveVisit(visiting[who], visitId, "2027-06-11", "2027-06-14");
    await runJobs(t);
    expect(await row()).toMatchObject({ state: "sealed", deliver_at: SUNDAY_EVENING });
    await runUntil(t, "2027-03-28T19:16:00.000Z");
    expect(await row()).toMatchObject({ state: "delivered", deliver_at: SUNDAY_EVENING });
    expect(await pushes(t)).toHaveLength(1);
  });

  test("stays when a visit that began the day after is postponed", async () => {
    const { t, second, save, row } = await onVisit();
    await save();
    const nextId = newUuid();
    await saveVisit(second, nextId, "2027-03-29", "2027-04-02");
    await runJobs(t);
    expect((await row()).deliver_at).toBe("2027-04-02T19:15:00.000Z");
    await saveVisit(second, nextId, "2027-06-11", "2027-06-14");
    await runJobs(t);
    expect((await row()).deliver_at).toBe("2027-04-02T19:15:00.000Z");
  });

  test("follows a longer visit made in place of the one it was hidden during", async () => {
    const { t, second, visitId, save, row } = await onVisit();
    await save();
    await second.as.mutation(api.visits.delete_visit, { p_visit_id: visitId, ...op() });
    await runJobs(t);
    expect((await row()).deliver_at).toBe(SUNDAY_EVENING);
    await saveVisit(second, newUuid(), "2027-03-26", "2027-03-30");
    await runJobs(t);
    expect((await row()).deliver_at).toBe(TUESDAY_EVENING);
  });

  test("visits in a row for years take it along at most a year at a time", async () => {
    const { t, second, save, row } = await onVisit();
    await save();
    await saveVisit(second, newUuid(), "2027-03-29", "2028-03-20");
    await saveVisit(second, newUuid(), "2028-03-21", "2029-03-20");
    await runJobs(t);
    // Still winter time in Oslo.
    expect((await row()).deliver_at).toBe("2028-03-20T20:15:00.000Z");
  });

  // Hidden for Sunday 20:00 and moved to Tuesday 20:00. `GoodbyeNotesTests` has the same times.
  test.each([
    { app: "one that knows no hidden letters", goodbye: null },
    { app: "one that knows of the longer visit", goodbye: { last_day: "2027-03-30" } },
    { app: "one that doesn't know of it yet", goodbye: {} },
  ])("new words from $app leave a moved letter's time alone", async ({ goodbye }) => {
    const { t, second, visitId, save, row } = await onVisit();
    const { id } = await save({ at: "2027-03-28T18:00:00.000Z" });
    await saveVisit(second, visitId, undefined, "2027-03-30");
    await runJobs(t);
    const moved = "2027-03-30T18:00:00.000Z";
    expect((await row()).deliver_at).toBe(moved);
    for (let change = 0; change < 2; change += 1) {
      expect(await save({ letterId: id, edit: true, goodbye, at: moved })).toMatchObject({ deliver_at: moved });
    }
    expect(await waitingDeliveries(t)).toEqual([moved]);
    await saveVisit(second, visitId, undefined, "2027-04-01");
    await runJobs(t);
    expect((await row()).deliver_at).toBe("2027-04-01T18:00:00.000Z");
  });

  test("new words written on their next visit make a later letter wait for that one", async () => {
    const { t, second, save, row } = await onVisit();
    const later = "2027-04-04T18:00:00.000Z";
    const { id } = await save({ at: later });
    const nextId = newUuid();
    await saveVisit(second, nextId, "2027-03-30", "2027-04-01");
    await save({ letterId: id, edit: true, at: later, goodbye: { visit_ids: [nextId], last_day: "2027-04-01" } });
    expect((await row()).deliver_at).toBe(later);
    // Sunday 20:00 was picked for after the visit, so it comes the evening after they part on Monday.
    await saveVisit(second, nextId, undefined, "2027-04-05");
    await runJobs(t);
    expect((await row()).deliver_at).toBe("2027-04-06T18:00:00.000Z");
  });

  test("the author's data download has it without the clock it was told on, and the partner's has nothing", async () => {
    const { t, first, second, visitId, coupleId, save } = await onVisit();
    await save({ goodbye: { time_zone: "America/New_York" } });
    const download = (user: TestUser) => t.query(internal.dataExport.export_rows, {
      user_id: user.userId, table: "letters", scope_value: coupleId, cursor: null,
    });
    expect((await download(first)).rows).toMatchObject([{ deliver_at: SUNDAY_EVENING }]);
    expect((await download(first)).rows[0]!.goodbye).toEqual({
      visit_ids: [visitId], last_day: "2027-03-28", asked_at: SUNDAY_EVENING, author_time_zone: OSLO,
    });
    expect((await download(second)).rows).toEqual([]);
  });

  test("only a letter with a set time can wait for a visit", async () => {
    const { save } = await onVisit();
    expect((await failure(save({ kind: "now", goodbye: {} }))).code).toBe("23514");
    expect((await failure(save({ goodbye: { visit_ids: [] } }))).code).toBe("23514");
  });

  test("the partner sees the same whether a letter waits or not", async () => {
    /** Everything the partner's phone gets back or is sent when they extend the visit. */
    const extended = async (hidden: boolean) => {
      vi.setSystemTime(new Date(FRIDAY_NOON));
      const { t, first, second, visitId, save } = await onVisit();
      if (hidden) await save();
      await runJobs(t);
      const mail = await second.as.query(api.letters.get_letters, {});
      const jobsBefore = (await t.run((ctx) => ctx.db.system.query("_scheduled_functions").collect())).length;
      vi.setSystemTime(new Date("2027-03-26T12:00:00.000Z"));
      const saved = await saveVisit(second, visitId, undefined, "2027-03-30");
      const jobs = (await t.run((ctx) => ctx.db.system.query("_scheduled_functions").collect())).slice(jobsBefore).map((job) => job.name);
      await runJobs(t);
      expect(await second.as.query(api.letters.get_letters, {})).toEqual(mail);
      const visits = await second.as.query(api.visits.get_visits, {});
      const sent = (await t.run((ctx) => ctx.db.query("notification_outbox").collect()))
        .filter((push) => push.recipient_user_id === second.userId).map((push) => push.kind);
      // The two couples have their own random ids.
      const ids = [visitId, first.userId, second.userId, visits.couple_id];
      return ids.reduce((text, id, index) => text.replaceAll(id, `id ${index}`), JSON.stringify({ saved, jobs, visits, sent }));
    };
    expect(await extended(true)).toBe(await extended(false));
  });
});
