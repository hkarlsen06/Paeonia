import { afterEach, beforeEach, expect, test, vi } from "vitest";
import { api, internal } from "./_generated/api";
import { attachProtectedFile, type EncryptedPair, type Member } from "./dailyEncryption.testHelpers";
import { encryptedPair } from "./encryption.testHelpers";
import { sha256Hex } from "./lib/crypto";
import { getByUuid } from "./lib/db";
import { newUuid } from "./lib/ids";
import { piccanteObject } from "./lib/piccanteProtection";
import { releasedHistoryPage } from "./lib/releasedHistory";
import { nowIso } from "./lib/time";
import { failure, op, setMediaEnv } from "./media.testing";
import { protectedUpload } from "./mediaEncryption.testing";

beforeEach(() => {
  setMediaEnv();
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-11-10T12:00:00.000Z"));
});
afterEach(() => { vi.useRealTimers(); });

type Options = { coupleId?: string; approver?: Member; requester?: Member; cursor?: string | null };

test("a posted story releases only its description, and never a deleted story or a view-once attachment", async () => {
  const pair = await encryptedPair();
  const { alice, bob, coupleId } = pair;
  const photo = await protectedUpload(pair, { description: "Synthetic alt text" });
  await photo.finish();
  expect((await history(pair)).envelopes).toEqual([]);
  await alice.as.mutation(api.stories.post_story, { ...op(), p_media_asset_id: photo.assetId, p_story_id: photo.parentId });
  const once = await protectedUpload(pair, {
    kind: "thread_message_media", purpose: "thread_media", audience: "g", description: "Synthetic view-once alt",
  });
  await once.finish();
  const write = op();
  const binding = await sha256Hex([`couple:${coupleId}`, once.parentId, await sha256Hex("|" + once.assetId + "|1"), "-"].join("|"));
  await alice.as.mutation(api.threads.create_couple_thread_with_message, {
    ...write, p_couple_id: coupleId, p_media_asset_ids: [once.assetId], p_body: null, p_view_once: true,
    p_message_auth: await alice.seal("thread_send", binding, write.p_client_operation_id, "1"),
  });
  for (const options of [{ approver: alice, requester: bob }, { approver: bob, requester: alice }]) {
    const visible = (await history(pair, options)).envelopes;
    expect(visible).toEqual([photo.reserve.p_accessibility_text]);
    expect(visible).not.toContain(once.reserve.p_accessibility_text);
    expect(visible).not.toContain(once.descriptor);
  }
  await alice.as.mutation(api.stories.delete_story, { ...op(), p_story_id: photo.parentId });
  expect((await history(pair)).envelopes).toEqual([]);
});

function page(pair: EncryptedPair, options: Options = {}) {
  return pair.t.run((ctx) => releasedHistoryPage(ctx, {
    coupleId: options.coupleId ?? pair.coupleId, approverId: (options.approver ?? pair.bob).userId,
    requesterId: (options.requester ?? pair.alice).userId, cursor: options.cursor ?? null,
  }));
}

async function history(pair: EncryptedPair, options: Options = {}) {
  const envelopes: string[] = [];
  let cursor: string | null = null;
  let pages = 0;
  do {
    const next = await page(pair, { ...options, cursor });
    envelopes.push(...next.envelopes);
    cursor = next.cursor;
    pages += 1;
  } while (cursor !== null && pages < 100);
  expect(cursor).toBeNull();
  return { envelopes, pages };
}

const stamps = () => ({ created_at: nowIso(), updated_at: nowIso() });

async function dailyInstance(pair: EncryptedPair, coupleId = pair.coupleId) {
  const id = newUuid();
  await pair.t.run((ctx) => ctx.db.insert("daily_question_instances", {
    id, couple_id: coupleId, question_id: newUuid(), question_version_id: newUuid(), status: "active", created_at: nowIso(),
  }));
  return id;
}

async function answer(pair: EncryptedPair, author: Member, instanceId: string, fields: { text?: string; option?: string } = {}) {
  const id = newUuid();
  const revision = newUuid();
  const object = `${id}:${instanceId}`;
  const row = {
    id, instance_id: instanceId, user_id: author.userId, answer_revision: revision, moderation_status: "visible" as const,
    sealed_text: fields.text ?? await author.seal("daily_text", object, revision, `${author.userId} answer`, "g"),
    ...(fields.option ? { sealed_option_choice: fields.option } : {}), ...stamps(),
  };
  await pair.t.run((ctx) => ctx.db.insert("daily_question_answers", row));
  return { id, revision, object, text: row.sealed_text };
}

async function mindMeldRound(pair: EncryptedPair, state: "open" | "revealed") {
  const round = { id: newUuid(), game_id: newUuid() };
  const words: string[] = [];
  for (const member of [pair.alice, pair.bob]) {
    const revision = newUuid();
    const sealed = await member.seal("mind_meld_word", round.id, revision, "word".padEnd(32), "g");
    words.push(sealed);
    await pair.t.run((ctx) => ctx.db.insert("mind_meld_words", {
      round_id: round.id, game_id: round.game_id, couple_id: pair.coupleId, user_id: member.userId,
      sealed_word: sealed, word_revision: revision, word_tags: undefined, locked_at: nowIso(),
    }));
  }
  await pair.t.run((ctx) => ctx.db.insert("mind_meld_rounds", {
    ...round, couple_id: pair.coupleId, round_number: 1, state, ...stamps(),
  }));
  return words;
}

test("refuses an approver or requester outside the current pair, another couple and a blocked or ended relationship", async () => {
  const pair = await encryptedPair();
  const { t, alice, bob, pairId, coupleId } = pair;
  expect((await page(pair)).envelopes).toEqual([]);
  for (const options of [
    { approver: alice, requester: alice }, { coupleId: newUuid() },
    { approver: { ...bob, userId: newUuid() } }, { requester: { ...alice, userId: newUuid() } },
  ]) {
    expect((await failure(page(pair, options))).code).toBe("42501");
  }
  await t.run((ctx) => ctx.db.insert("relationship_blocks", {
    id: newUuid(), pair_id: pairId, blocked_by_user_id: bob.userId, blocked_user_id: alice.userId, created_at: nowIso(),
  }));
  expect((await failure(page(pair))).code).toBe("42501");
  await t.run(async (ctx) => {
    for (const block of await ctx.db.query("relationship_blocks").collect()) await ctx.db.delete(block._id);
    const couple = await getByUuid(ctx, "couples", coupleId);
    await ctx.db.patch(couple!._id, { status: "ended" });
  });
  expect((await failure(page(pair))).code).toBe("42501");
});

test("withholds a daily answer until both answered, then returns both and nothing another author or audience wrote into the row", async () => {
  const pair = await encryptedPair();
  const { alice, bob } = pair;
  const instance = await dailyInstance(pair);
  const own = await answer(pair, alice, instance);
  expect((await history(pair)).envelopes).toEqual([]);

  const otherRevision = newUuid();
  const reply = await answer(pair, bob, instance, {
    option: await bob.seal("daily_option", `${own.id}:${instance}`, otherRevision, "a", "g"),
  });
  const released = (await history(pair)).envelopes;
  expect(released).toContain(own.text);
  expect(released).toContain(reply.text);
  // Bob's option envelope names Alice's answer and another revision: it is not bound to his row.
  expect(released).toHaveLength(2);

  const mixed = await dailyInstance(pair);
  const a = newUuid();
  const r = newUuid();
  const forged = [
    await bob.seal("daily_text", `${a}:${mixed}`, r, "partner wrote into alice's row", "g"),
    await alice.seal("daily_text", `${a}:${mixed}`, r, "shared audience", "s"),
    await alice.seal("daily_text", `${a}:${mixed}`, r, "personal", "p"),
    await alice.seal("daily_partner", `${a}:${mixed}`, r, "wrong kind", "g"),
    await alice.seal("daily_text", `${newUuid()}:${mixed}`, r, "another answer", "g"),
    await alice.seal("daily_text", `${a}:${mixed}`, newUuid(), "another revision", "g"),
    "plaintext legacy answer",
  ];
  // The server does not verify signatures here, so a rewritten header must still fail on its epoch and archive.
  const sample = await alice.seal("daily_text", `${a}:${mixed}`, r, "rebound", "g");
  forged.push(sample.replace(pair.epoch, newUuid()), sample.replace(alice.archiveId, bob.archiveId));
  const control = await alice.seal("daily_text", `${a}:${mixed}`, r, "control", "g");
  for (const text of [control, ...forged]) {
    await pair.t.run((ctx) => ctx.db.insert("daily_question_answers", {
      id: a, instance_id: mixed, user_id: alice.userId, answer_revision: r, moderation_status: "visible", sealed_text: text, ...stamps(),
    }));
    await answer(pair, bob, mixed);
    const output = (await history(pair)).envelopes;
    expect(output.includes(text)).toBe(text === control);
    await pair.t.run(async (ctx) => {
      for (const row of await ctx.db.query("daily_question_answers").collect()) {
        if (row.instance_id === mixed) await ctx.db.delete(row._id);
      }
    });
  }
  // The same rows read through other couples' instances never appear.
  const elsewhere = await dailyInstance(pair, newUuid());
  const stray = await answer(pair, alice, elsewhere);
  await answer(pair, bob, elsewhere);
  expect((await history(pair)).envelopes).not.toContain(stray.text);
});

test("hands an unopened letter and its image only to its author, to both once opened, and never a deleted one", async () => {
  const pair = await encryptedPair();
  const { alice, bob } = pair;
  const id = newUuid();
  const arrives = "2026-11-11T12:00:00.000Z";
  const media = await attachProtectedFile(pair, id, "letter_image");
  const operation = op();
  const revision = operation.p_client_operation_id;
  const args = {
    ...operation, p_letter_id: id, p_delivery_kind: "at", p_deliver_at: arrives, p_media_asset_id: media.id,
    p_template_key: await alice.seal("letter_template", id, revision, "miss_you".padEnd(16), "g"),
    p_body: await alice.seal("letter_body", id, revision, "letter marker", "g"),
    p_delivery_proof: await alice.seal("letter_delivery", [id, "send", "at", Date.parse(arrives), media.id].join(":"), revision, "1", "g"),
  };
  await alice.as.mutation(api.letters.send_letter, args);
  // Bob reads the page when he approves Alice's phone, so her letter to him must not be on it yet.
  const seenBy = async (approver: Member) =>
    [...new Set((await history(pair, { approver, requester: approver === alice ? bob : alice })).envelopes)].sort();
  const whole = [args.p_body, args.p_template_key, media.descriptor].sort();
  expect(await seenBy(bob)).toEqual([]);
  expect(await seenBy(alice)).toEqual(whole);
  vi.setSystemTime(new Date(arrives));
  await pair.t.mutation(internal.letters.deliver_letter, { letter_id: id });
  expect(await seenBy(bob)).toEqual([]);
  expect(await seenBy(alice)).toEqual(whole);

  await bob.as.mutation(api.letters.open_letter, { p_letter_id: id });
  expect(await seenBy(bob)).toEqual(whole);
  expect(await seenBy(alice)).toEqual(whole);

  await alice.as.mutation(api.letters.delete_letter, { ...op(), p_letter_id: id });
  expect(await seenBy(alice)).toEqual([]);
});

/** A letter with an image from Alice to Bob that waits for the next meeting, written straight to the table. */
async function waitingLetter(pair: EncryptedPair) {
  const { alice, bob, coupleId } = pair;
  const id = newUuid();
  const revision = newUuid();
  const media = await attachProtectedFile(pair, id, "letter_image");
  const row = {
    id, couple_id: coupleId, author_user_id: alice.userId, recipient_user_id: bob.userId, content_revision: revision,
    body: await alice.seal("letter_body", id, revision, "marker", "g"), media_asset_id: media.id,
    delivery_kind: "together" as const, waits_since: nowIso(), state: "sealed" as const,
    moderation_status: "visible" as const, created_at: nowIso(),
  };
  return { media, row, letter: await pair.t.run((ctx) => ctx.db.insert("letters", row)) };
}

test("still lists a letter that is opened while the approver's phone reads the pages", async () => {
  const pair = await encryptedPair();
  const { t, alice, bob } = pair;
  const { media, row, letter } = await waitingLetter(pair);
  await t.run((ctx) => ctx.db.patch(letter, { state: "delivered", delivered_at: nowIso() }));
  const listed: string[] = [];
  let cursor: string | null = null;
  do {
    const next = await page(pair, { approver: alice, requester: bob, cursor });
    listed.push(...next.envelopes);
    cursor = next.cursor;
    // The opened letters and the files are read. Bob opens the letter on a phone he still has.
    if (cursor === "rh1.4.-") {
      expect(listed).toEqual([]);
      await bob.as.mutation(api.letters.open_letter, { p_letter_id: row.id });
    }
  } while (cursor);
  expect(new Set(listed)).toEqual(new Set([row.body, media.descriptor]));
});

test("hands over a letter's image only while its letter is visible and the image is that letter's own", async () => {
  const pair = await encryptedPair();
  const { t, alice, bob } = pair;
  const { media, row, letter } = await waitingLetter(pair);
  const listed = async () => (await history(pair, { approver: alice, requester: bob })).envelopes.sort();
  const whole = [row.body, media.descriptor].sort();
  expect(await listed()).toEqual(whole);

  await t.run((ctx) => ctx.db.patch(letter, { moderation_status: "removed" }));
  expect(await listed()).toEqual([]);
  await t.run((ctx) => ctx.db.patch(letter, { moderation_status: "visible" }));

  // The image names a letter to someone else that shows it too, so only the parent check can refuse it.
  const other = { ...row, id: newUuid(), recipient_user_id: newUuid() };
  await t.run((ctx) => ctx.db.insert("letters", other));
  for (const change of [
    { reserved_parent_id: other.id, encrypted_descriptor: await alice.seal("media_letter_image", `${media.id}:${other.id}:image`,
      media.descriptor.split(".")[9]!, "descriptor", "g") },
    { couple_id: newUuid() }, { owner_user_id: bob.userId },
  ]) {
    const before = await t.run(async (ctx) => {
      const asset = (await getByUuid(ctx, "media_assets", media.id))!;
      await ctx.db.patch(asset._id, change);
      return asset;
    });
    expect(await listed(), Object.keys(change)[0]).toEqual([row.body]);
    await t.run((ctx) => ctx.db.replace(before._id, before));
  }
  expect(await listed()).toEqual(whole);
});

test("leaves out an unopened letter of another couple, a hidden one, and one someone else signed or bound", async () => {
  const pair = await encryptedPair();
  const { t, alice, bob, coupleId } = pair;
  const seenByAuthor = async () => (await history(pair, { approver: alice, requester: bob })).envelopes;
  const sealed = async (author: Member, id: string, revision: string, audience: "g" | "s" | "p" = "g") =>
    author.seal("letter_body", id, revision, "marker", audience);
  const id = newUuid();
  const revision = newUuid();
  const row = {
    id, couple_id: coupleId, author_user_id: alice.userId, recipient_user_id: bob.userId, content_revision: revision,
    body: await sealed(alice, id, revision), delivery_kind: "together" as const, waits_since: nowIso(),
    state: "sealed" as const, moderation_status: "visible" as const, created_at: nowIso(),
  };
  const letter = await t.run((ctx) => ctx.db.insert("letters", row));
  expect(await seenByAuthor()).toEqual([row.body]);
  for (const change of [
    { couple_id: newUuid() }, { recipient_user_id: newUuid() }, { author_user_id: newUuid() },
    { moderation_status: "removed" as const }, { body: "plaintext" }, { body: await sealed(bob, id, revision) },
    { body: await sealed(alice, newUuid(), revision) }, { body: await sealed(alice, id, newUuid()) },
    { body: await sealed(alice, id, revision, "s") }, { body: await sealed(alice, id, revision, "p") },
  ]) {
    await t.run((ctx) => ctx.db.patch(letter, change));
    expect(await seenByAuthor(), JSON.stringify(Object.keys(change))).toEqual([]);
    await t.run((ctx) => ctx.db.patch(letter, row));
  }
  expect(await seenByAuthor()).toEqual([row.body]);
});

test("returns game choices only once revealed, and never openings, commitments or tags", async () => {
  const pair = await encryptedPair();
  const { t, alice, bob, coupleId } = pair;
  const hidden = await mindMeldRound(pair, "open");
  const consensio = { id: newUuid(), revision: newUuid() };
  const spot = await alice.seal("consensio_spot", consensio.id, consensio.revision, "7", "g");
  await t.run((ctx) => ctx.db.insert("consensio_rounds", {
    id: consensio.id, game_id: newUuid(), couple_id: coupleId, round_number: 1, placer_user_id: alice.userId,
    guesser_user_id: bob.userId, sealed_spot: spot, content_revision: consensio.revision, spot_table: ["x"],
    placed_at: nowIso(), ...stamps(),
  }));
  const game = { id: newUuid(), number: 3 };
  const object = piccanteObject(game.id, game.number);
  const hide = async (member: Member) => {
    const revision = newUuid();
    return {
      user_id: member.userId,
      sealed: {
        revision, commitments: ["c".repeat(64)],
        openings: [await member.seal("piccante_tile", `${object}:0`, revision, "opening", "g")],
        chili: await member.seal("piccante_chili", object, revision, "chili", "g"),
        note: await member.seal("piccante_note", object, revision, "note", "g"),
      },
    };
  };
  const chilis = [await hide(alice), await hide(bob)];
  const state = {
    game_number: game.number, starter_user_id: alice.userId, partner_user_id: bob.userId, phase: "biting" as const,
    sealed: true, chilis, sniffs: [], bites: [], started_at: nowIso(),
  };
  const result = await t.run((ctx) => ctx.db.insert("piccante_results", {
    id: newUuid(), game_id: game.id, couple_id: coupleId, game_number: game.number, state,
    seen_by_user_ids: [], finished_at: nowIso(),
  }));
  expect((await history(pair)).envelopes).toEqual([]);

  const revealed = await mindMeldRound(pair, "revealed");
  await t.run(async (ctx) => {
    const round = await getByUuid(ctx, "consensio_rounds", consensio.id);
    await ctx.db.patch(round!._id, { guessed_at: nowIso(), sealed_guess: "guess", guess_revision: newUuid() });
    await ctx.db.patch(result, { state: { ...state, phase: "finished" } });
  });
  const output = (await history(pair)).envelopes;
  expect(new Set(output)).toEqual(new Set([
    ...revealed, spot, ...chilis.flatMap(({ sealed }) => [sealed.chili, sealed.note]),
  ]));
  for (const value of [...hidden, ...chilis.flatMap(({ sealed }) => sealed.openings)]) expect(output).not.toContain(value);
  expect(JSON.stringify(output)).not.toMatch(/"x"|c{64}/);
});

test("pages deterministically to the end, refuses a forged cursor and picks up rows added later", async () => {
  const pair = await encryptedPair();
  const expected: string[] = [];
  for (let index = 0; index < 20; index += 1) expected.push(...await mindMeldRound(pair, "revealed"));
  const first = await history(pair);
  expect(first.envelopes).toHaveLength(40);
  expect(new Set(first.envelopes)).toEqual(new Set(expected));
  expect(first.pages).toBeGreaterThan(9);
  expect((await history(pair)).envelopes).toEqual(first.envelopes);

  for (const cursor of ["rh1.99.-", "rh1.01.-", "rh2.0.-", "garbage", "rh1.-1.-", `rh1.0.${"a".repeat(5000)}`]) {
    expect((await failure(page(pair, { cursor }))).code).toBe("42501");
  }
  // Jumping straight to a later source skips rows but can't widen them.
  const jumped = await page(pair, { cursor: "rh1.4.-" });
  for (const value of jumped.envelopes) expect(expected).toContain(value);

  const later = await mindMeldRound(pair, "revealed");
  const second = await history(pair);
  expect(second.envelopes).toHaveLength(42);
  for (const value of later) expect(second.envelopes).toContain(value);
});
