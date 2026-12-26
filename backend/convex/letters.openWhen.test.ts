import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api, internal } from "./_generated/api";
import { attachProtectedFile, type EncryptedPair, type Member } from "./dailyEncryption.testHelpers";
import { encryptedPair } from "./encryption.testHelpers";
import { newUuid } from "./lib/ids";
import { LETTER_OCCASION_BYTES, MAX_LETTERS_FOR_LATER } from "./lib/letters";
import { failure, op, setMediaEnv } from "./media.testing";
import { deliverDuePushes } from "./push.testing";
import schema from "./schema";
import { addDevice } from "./test.setup";

const NOW = "2026-11-10T12:00:00.000Z";
const TOMORROW = "2026-11-11T12:00:00.000Z";

beforeEach(() => {
  setMediaEnv();
  vi.useFakeTimers();
  vi.setSystemTime(new Date(NOW));
});
afterEach(() => { vi.useRealTimers(); });

type Kind = "now" | "at" | "open_when";
type Options = { edit?: boolean; asset?: string; occasion?: string };

/** What an app that knows these letters sends. */
async function request(author: Member, id: string, delivery: Kind, options: Options = {}) {
  const operation = op();
  const revision = operation.p_client_operation_id;
  const intent = [
    id, options.edit ? "edit" : "send", delivery, delivery === "at" ? Date.parse(TOMORROW) : "-", options.asset ?? "-",
  ].join(":");
  return {
    ...operation, p_letter_id: id, p_delivery_kind: delivery, p_open_when: true,
    ...(delivery === "at" ? { p_deliver_at: TOMORROW } : {}),
    ...(options.asset ? { p_media_asset_id: options.asset } : {}),
    p_template_key: await author.seal("letter_template", id, revision, "good_night".padEnd(16), "g"),
    p_body: await author.seal("letter_body", id, revision, "letter test marker", "g"),
    p_delivery_proof: await author.seal("letter_delivery", intent, revision, "1", "g"),
    ...(delivery === "open_when"
      ? { p_occasion: await author.seal("letter_occasion", id, revision, (options.occasion ?? "occasion marker").padEnd(LETTER_OCCASION_BYTES)) }
      : {}),
  };
}

const mail = (user: Member) => user.as.query(api.letters.get_letters, { p_open_when: true });
/** What 1.0.0 and 1.0.1 ask for, which must never hold anything it can't read. */
const oldMail = (user: Member) => user.as.query(api.letters.get_letters, {});
const older = (user: Member, list: "received" | "sent", flag: { p_open_when?: boolean } = {}) =>
  user.as.query(api.letters.get_older_letters, {
    p_list: list, p_before_at: "2026-12-12T12:00:00.000Z", p_before_id: newUuid(), p_limit: 25, ...flag,
  });
const open = (user: Member, id: string) => user.as.mutation(api.letters.open_letter, { p_letter_id: id, p_open_when: true });
const image = (user: Member, id: string) => user.as.mutation(api.media.get_media_signed_url, { p_media_asset_id: id });
const options = (user: Member) => user.as.query(api.letters.get_letter_delivery_options, { p_now: NOW });
const rows = ({ t }: EncryptedPair) => t.run((ctx) => ctx.db.query("letters").collect());
const outbox = ({ t }: EncryptedPair) => t.run((ctx) => ctx.db.query("notification_outbox").collect());

async function device(pair: EncryptedPair, user: Member, isNew: boolean) {
  const added = await addDevice(pair.t, user.userId);
  await pair.t.run((ctx) => ctx.db.patch(added._id, isNew ? { takes_open_when: true } : {}));
  return added;
}

/**
 * What the phone sends each time it opens. An app before 1.0.2 doesn't say whether it shows these
 * letters. The version is the wrong way round, because nothing may go by it.
 */
const register = (user: Member, token: string, isNew: boolean) =>
  user.as.mutation(api.identity.register_user_device, {
    p_platform: "ios", p_push_token: token.padEnd(64, "0"), p_apns_environment: "sandbox", p_voip_push_token: null,
    p_app_version: isNew ? "1.0.0" : "9.9.9",
    ...(isNew ? { p_open_when: true } : {}),
  });

async function runJobs({ t }: EncryptedPair) {
  await vi.runOnlyPendingTimersAsync();
  await t.finishInProgressScheduledFunctions();
}

describe("an open_when letter", () => {
  test("shows only its envelope until it is opened, and arrives then", async () => {
    const pair = await encryptedPair();
    const { alice, bob } = pair;
    const id = newUuid();
    const media = await attachProtectedFile(pair, id, "letter_image");
    const args = await request(alice, id, "open_when", { asset: media.id });
    expect(await alice.as.mutation(api.letters.send_letter, args)).toMatchObject({
      state: "sealed", delivery_kind: "open_when", occasion: args.p_occasion, body: args.p_body, deliver_at: null,
    });

    const waiting = await mail(bob);
    expect(waiting.for_later).toEqual([{
      id, author_user_id: alice.userId, recipient_user_id: bob.userId, state: "sealed", delivery_kind: "open_when",
      occasion: args.p_occasion, content_revision: args.p_client_operation_id,
      template_key: null, body: null, media_asset_id: null, deliver_at: null, delivered_at: null, opened_at: null, created_at: null,
    }]);
    expect([waiting.waiting, waiting.received.letters]).toEqual([[], []]);
    expect((await mail(alice)).for_later).toEqual([]);
    expect((await failure(image(bob, media.id))).code).toBe("42501");
    // Nothing but its recipient brings it on.
    await pair.t.mutation(internal.letters.deliver_letter, { letter_id: id });
    await pair.t.mutation(internal.letters.deliver_due_letters, { p_now: "2027-12-01T12:00:00.000Z" });
    expect((await rows(pair))[0].state).toBe("sealed");
    expect((await failure(open(alice, id))).code).toBe("42501");

    vi.setSystemTime(new Date(TOMORROW));
    const opened = await open(bob, id);
    expect(opened).toMatchObject({
      state: "opened", opened_at: TOMORROW, delivered_at: TOMORROW, body: args.p_body, media_asset_id: media.id,
      occasion: args.p_occasion, delivery_kind: "open_when",
    });
    // The other phone, tapping the same envelope a moment later, gets the same letter.
    vi.setSystemTime(new Date("2026-11-12T12:00:00.000Z"));
    expect(await open(bob, id)).toEqual(opened);
    expect(await mail(bob)).toMatchObject({ for_later: [], waiting: [], received: { letters: [opened] } });
    expect((await image(bob, media.id))[0]).toMatchObject({ media: { encrypted_descriptor: media.descriptor } });
    expect((await failure(alice.as.mutation(api.letters.edit_letter, await request(alice, id, "open_when", { edit: true })))).code)
      .toBe("40001");
  });

  test("never reaches an app that doesn't know it, on either side, before it is opened", async () => {
    const pair = await encryptedPair();
    const { alice, bob } = pair;
    const id = newUuid();
    const args = await request(alice, id, "open_when");
    const before = [await oldMail(alice), await oldMail(bob)];
    await alice.as.mutation(api.letters.send_letter, args);
    expect([await oldMail(alice), await oldMail(bob)]).toEqual(before);
    expect([(await older(alice, "sent")).letters, (await older(bob, "received")).letters]).toEqual([[], []]);
    expect((await failure(bob.as.mutation(api.letters.open_letter, { p_letter_id: id }))).code).toBe("42501");
    expect((await rows(pair))[0].state).toBe("sealed");

    await open(bob, id);
    // Opened, it reads there like any opened letter, with no kind to trip over.
    for (const letter of [(await oldMail(alice)).sent.letters[0], (await oldMail(bob)).received.letters[0]]) {
      expect(letter).toMatchObject({ id, state: "opened", body: args.p_body, delivery_kind: null });
      expect(letter).not.toHaveProperty("occasion");
    }
    expect((await older(alice, "sent", { p_open_when: true })).letters[0]).toMatchObject({ delivery_kind: "open_when" });
  });

  test("is refused without a sealed envelope text of the one length that both partners can read", async () => {
    const { t, alice, bob } = await encryptedPair();
    const id = newUuid();
    const args = await request(alice, id, "open_when");
    const revision = args.p_client_operation_id;
    const text = "occasion marker".padEnd(LETTER_OCCASION_BYTES);
    for (const occasion of [
      undefined, "Open when you can't sleep",
      await alice.seal("letter_occasion", id, revision, "occasion marker"),
      await alice.seal("letter_occasion", id, revision, text, "g"),
      await alice.seal("letter_occasion", newUuid(), revision, text),
      await alice.seal("letter_occasion", id, newUuid(), text),
      await bob.seal("letter_occasion", id, revision, text),
    ]) {
      expect((await failure(alice.as.mutation(api.letters.send_letter, { ...args, p_occasion: occasion }))).code).toBe("42501");
    }
    const ordinary = await request(alice, id, "now");
    const labelled = { ...ordinary, p_occasion: await alice.seal("letter_occasion", id, ordinary.p_client_operation_id, text) };
    expect((await failure(alice.as.mutation(api.letters.send_letter, labelled))).code).toBe("42501");
    expect(await t.run((ctx) => ctx.db.query("letters").collect())).toEqual([]);
    await alice.as.mutation(api.letters.send_letter, args);
    const stored = JSON.stringify(await t.run((ctx) => Promise.all([
      ctx.db.query("letters").collect(), ctx.db.query("client_operations").collect(), ctx.db.query("notification_outbox").collect(),
    ])));
    expect(stored).not.toMatch(/occasion marker|letter test marker/);
  });

  test("can't be sent to a partner whose apps are all too old, and tells only the devices that show it", async () => {
    const pair = await encryptedPair();
    const { alice, bob } = pair;
    expect(await options(alice)).toMatchObject({ takes_open_when: true });
    await device(pair, bob, false);
    expect(await options(alice)).toMatchObject({ takes_open_when: false });
    const send = await request(alice, newUuid(), "open_when");
    expect((await failure(alice.as.mutation(api.letters.send_letter, send))).code).toBe("55000");
    const id = newUuid();
    await alice.as.mutation(api.letters.send_letter, await request(alice, id, "at"));
    const edit = await request(alice, id, "open_when", { edit: true });
    expect((await failure(alice.as.mutation(api.letters.edit_letter, edit))).code).toBe("55000");

    const updated = await device(pair, bob, true);
    expect(await options(alice)).toMatchObject({ takes_open_when: true });
    await alice.as.mutation(api.letters.edit_letter, edit);
    await runJobs(pair);
    const [push, ...others] = await outbox(pair);
    expect(others).toEqual([]);
    expect(push).toMatchObject({ kind: "letter_arrived", target_device_id: updated.id, payload: { for_later: true, letter_id: id } });
    expect(await deliverDuePushes(pair.t)).toMatchObject([
      { target_device_id: updated.id, title: "Your partner wrote you a letter to keep for later" },
    ]);
  });

  test("follows a change to and from another delivery", async () => {
    const pair = await encryptedPair();
    const { alice, bob } = pair;
    const id = newUuid();
    const edit = async (kind: Kind) =>
      alice.as.mutation(api.letters.edit_letter, await request(alice, id, kind, { edit: true }));
    await alice.as.mutation(api.letters.send_letter, await request(alice, id, "at"));
    expect((await mail(bob)).for_later).toEqual([]);

    await edit("open_when");
    const [row] = await rows(pair);
    expect([row.deliver_at, row.delivery_job_id]).toEqual([undefined, undefined]);
    vi.setSystemTime(new Date("2026-11-13T12:00:00.000Z"));
    await pair.t.mutation(internal.letters.deliver_due_letters, {});
    expect((await mail(bob)).for_later).toMatchObject([{ id }]);

    await edit("now");
    expect((await rows(pair))[0]).toMatchObject({ state: "delivered", delivery_kind: "now" });
    expect((await rows(pair))[0].occasion).toBeUndefined();
    expect(await mail(bob)).toMatchObject({ for_later: [], waiting: [{ id, delivery_kind: null }] });
  });

  test("goes from the partner's shelf, with its text, when its author unsends it", async () => {
    const pair = await encryptedPair();
    const { alice, bob } = pair;
    const id = newUuid();
    await alice.as.mutation(api.letters.send_letter, await request(alice, id, "open_when"));
    await alice.as.mutation(api.letters.delete_letter, { ...op(), p_letter_id: id });
    expect((await mail(bob)).for_later).toEqual([]);
    expect((await failure(open(bob, id))).code).toBe("P0002");
    expect(JSON.stringify(await rows(pair))).not.toContain("p1.");
  });

  test("follows what the partner's phone says when it registers, updates and goes back", async () => {
    const { alice, bob } = await encryptedPair();
    for (const [token, isNew] of [["a1", false], ["a1", true], ["a1", false], ["b2", true]] as const) {
      await register(bob, token, isNew);
      expect(await options(alice)).toMatchObject({ takes_open_when: isNew });
    }
  });

  test("goes by the phone the partner used last while they are signed out", async () => {
    const { alice, bob } = await encryptedPair();
    const signOut = (id: string) => bob.as.mutation(api.identity.disable_user_device, { p_device_id: id });
    await signOut(await register(bob, "a1", true));
    expect(await options(alice)).toMatchObject({ takes_open_when: true });
    vi.setSystemTime(new Date(TOMORROW));
    const old = await register(bob, "b2", false);
    await signOut(old);
    expect(await options(alice)).toMatchObject({ takes_open_when: false });
    const send = await request(alice, newUuid(), "open_when");
    expect((await failure(alice.as.mutation(api.letters.send_letter, send))).code).toBe("55000");
  });

  test("stays with the partner when they opened it before its author unsent it", async () => {
    const pair = await encryptedPair();
    const { alice, bob } = pair;
    for (const kind of ["open_when", "now"] as const) {
      const id = newUuid();
      await alice.as.mutation(api.letters.send_letter, await request(alice, id, kind));
      await open(bob, id);
      const unsend = { p_letter_id: id, p_unsend: true };
      expect((await failure(alice.as.mutation(api.letters.delete_letter, { ...op(), ...unsend }))).code).toBe("40001");
      expect((await mail(bob)).received.letters).toMatchObject([{ id, state: "opened" }]);
      // Deleting an opened letter for both is still the author's choice, and all that 1.0.0 and 1.0.1 can ask for.
      await alice.as.mutation(api.letters.delete_letter, { ...op(), p_letter_id: id });
      expect((await mail(bob)).received.letters).toEqual([]);
      await alice.as.mutation(api.letters.delete_letter, { ...op(), ...unsend });
    }
  });

  test("can't be sent while so many wait that the partner couldn't reach them all", async () => {
    const pair = await encryptedPair();
    const { alice, bob } = pair;
    const id = newUuid();
    await alice.as.mutation(api.letters.send_letter, await request(alice, id, "open_when"));
    await pair.t.run(async (ctx) => {
      const { _id, _creationTime, ...letter } = (await ctx.db.query("letters").first())!;
      for (let count = 1; count < MAX_LETTERS_FOR_LATER; count += 1) await ctx.db.insert("letters", { ...letter, id: newUuid() });
    });
    expect((await mail(bob)).for_later).toHaveLength(MAX_LETTERS_FOR_LATER);
    const next = await request(alice, newUuid(), "open_when");
    expect((await failure(alice.as.mutation(api.letters.send_letter, next))).code).toBe("54000");
    // One that already waits can still be changed.
    await alice.as.mutation(api.letters.edit_letter, await request(alice, id, "open_when", { edit: true }));
    await open(bob, id);
    await alice.as.mutation(api.letters.send_letter, next);
  });

  /**
   * `DataExportRows` in 1.0.0 and 1.0.1 opens the sealed fields it knows and then fails the whole
   * download at any other text that starts with "p1.". It knows a letter's `body` and `sealed_template`.
   */
  test("leaves nothing in the author's data download that stops 1.0.0 or 1.0.1", async () => {
    const pair = await encryptedPair();
    const { t, alice, bob, coupleId } = pair;
    const id = newUuid();
    const args = await request(alice, id, "open_when");
    await alice.as.mutation(api.letters.send_letter, args);
    const stops = (value: unknown): boolean => typeof value === "string"
      ? value.startsWith("p1.")
      : typeof value === "object" && value !== null && Object.values(value).some(stops);
    // A field that isn't listed here counts as sealed, so a new one fails the test until someone looks at it.
    const readable = new Set([
      "id", "couple_id", "author_user_id", "recipient_user_id", "content_revision", "media_asset_id", "delivery_kind",
      "deliver_at", "delivery_job_id", "waits_since", "state", "delivered_at", "opened_at", "moderation_status",
      "moderated_by", "moderated_at", "moderation_report_id", "created_at", "deleted_at",
      // Dates, times, zones and visit ids, none of them sealed.
      "goodbye",
    ]);
    const everySealedField = Object.keys(schema.tables.letters.validator.fields).filter((name) => !readable.has(name)).sort();

    for (const state of ["sealed", "opened"]) {
      if (state === "opened") await open(bob, id);
      const [stored] = await rows(pair);
      // A new sealed field on a letter must be in this letter too, or this test says nothing about it.
      expect(Object.entries(stored).filter(([, value]) => stops(value)).map(([name]) => name).sort()).toEqual(everySealedField);
      const { rows: [exported] } = await t.query(internal.dataExport.export_rows, {
        user_id: alice.userId, table: "letters", scope_value: coupleId, cursor: null,
      });
      const { body, sealed_template, ...rest } = exported as Record<string, unknown>;
      expect({ body, sealed_template, state: rest.state }).toEqual({ body: args.p_body, sealed_template: args.p_template_key, state });
      expect(stops(rest)).toBe(false);
      // Version 1.0.2 puts the prefix back (`DataExportRows.readLetter`).
      expect("p1." + rest.locked_occasion).toBe(args.p_occasion);
      expect(rest).not.toHaveProperty("unavailable_fields");
    }
  });
});
