import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api, internal } from "./_generated/api";
import { answerIdOf, answeredRound, seedQuestion } from "./dailyChat.setup";
import { jsonOf, readTransport, textOf } from "./dataExport.testHelpers";
import type { WorkId } from "@convex-dev/workpool";
import { encryptedPair } from "./encryption.testHelpers";
import { sha256Hex } from "./lib/crypto";
import { dataExportWorkpool } from "./lib/dataExportWorkpool";
import { newUuid } from "./lib/ids";
import { deliverDuePushes } from "./push.testing";
import { failure, op, photo, setMediaEnv, uploadAsset } from "./media.testing";
import { addDevice, createCouple, createSignedInUser, newTest, type TestConvex, type TestUser } from "./test.setup";

beforeEach(() => {
  setMediaEnv();
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-10-21T08:30:00.000Z"));
});
afterEach(() => {
  vi.useRealTimers();
  delete process.env.PAEONIA_EXPORT_PART_LIMIT_BYTES;
  delete process.env.PAEONIA_EXPORT_CHUNK_BYTES;
  delete process.env.PAEONIA_EXPORT_COLLECT_BUDGET_MS;
});

// Builds run on a workpool whose worker keeps a two minute watch timer. `vi.runAllTimers` fires it
// on every step and moves the clock hours over one build, past the hour a download link lasts, so
// the clock moves a minute a step instead. Shorter steps let convex-test run the pool's loop before its
// scheduled time, and its wake-up then cancels the loop it runs in, which Convex 1.50 and later reject.
const run = (t: TestConvex, maxIterations?: number) =>
  t.finishAllScheduledFunctions(() => vi.advanceTimersByTime(60_000), maxIterations);
const pathOf = (url: string) => {
  const parsed = new URL(url);
  return `${parsed.pathname}${parsed.search}`;
};

// The phone proves it asked for a link with a random secret. The server only ever sees its hash.
const PROOF = "7e".repeat(32);
const linkArgs = async (exportId: string) => ({ p_export_id: exportId, p_proof_hash: await sha256Hex(PROOF) });
const createLinks = async (user: TestUser, exportId: string) =>
  await user.as.mutation(api.dataExport.create_data_export_download_links, await linkArgs(exportId));
const fetchPart = (t: TestConvex, url: string) => t.fetch(pathOf(url), { headers: { "X-Paeonia-Export-Proof": PROOF } });

async function requestExport(t: TestConvex, user: TestUser, includeFiles = true, maxIterations?: number) {
  const requested = await user.as.mutation(api.dataExport.request_data_export, {
    p_include_files: includeFiles,
    p_language: "en",
  });
  await run(t, maxIterations);
  return { requested, status: (await user.as.query(api.dataExportStatus.get_data_export, {}))! };
}

/** Downloads every part of a ready export through its signed links, like the app does, and reads each one. */
async function downloadParts(t: TestConvex, user: TestUser, exportId: string) {
  const links = await createLinks(user, exportId);
  const zips: Map<string, Uint8Array>[] = [];
  for (const link of links) {
    const response = await fetchPart(t, link.url);
    expect(response.status).toBe(200);
    expect(response.headers.get("Content-Type")).toBe("application/octet-stream");
    zips.push(await readTransport(new Uint8Array(await response.arrayBuffer())));
  }
  return { links, zips };
}

const allJsonText = (zips: Map<string, Uint8Array>[]) =>
  zips
    .flatMap((zip) => [...zip.entries()])
    .filter(([name]) => name.endsWith(".json") || name.endsWith(".md"))
    .map(([, data]) => new TextDecoder().decode(data))
    .join("\n");

const sameBytes = (a: Uint8Array, b: Uint8Array) => a.length === b.length && a.every((byte, index) => byte === b[index]);
const hasFileWith = (zips: Map<string, Uint8Array>[], bytes: Uint8Array) =>
  zips.some((zip) => [...zip.values()].some((data) => sameBytes(data, bytes)));

const mediaDescription = async (t: TestConvex, assetId: string) =>
  await t.run(async (ctx) => {
    const asset = await ctx.db.query("media_assets").withIndex("by_uuid", (q) => q.eq("id", assetId)).unique();
    return asset!.accessibility_text!;
  });

test("a media description goes only with its author's export", async () => {
  const { t, alice, bob, coupleId } = await encryptedPair();
  const roundId = newUuid();
  const uploaded = await uploadAsset(t, alice, {
    ...photo(coupleId, "guess_my_spot_round", "guess_my_spot_photo"),
    parentId: roundId, accessibilityText: "A blue boat beside a wooden pier.",
  });
  const description = await mediaDescription(t, uploaded.assetId);
  const owner = await requestExport(t, alice, false);
  expect(allJsonText((await downloadParts(t, alice, owner.status.id)).zips)).toContain(description);
  const partner = await requestExport(t, bob, false);
  expect(allJsonText((await downloadParts(t, bob, partner.status.id)).zips)).not.toContain(description);
});

type Pair = Awaited<ReturnType<typeof encryptedPair>>;

/**
 * An encrypted couple with a memory, photos, chat, a daily answer, a location and a device for each
 * partner. Every private field is sealed the way the phone seals it, so the export carries the sealed
 * values and the tests look for those.
 */
async function fillCouple(pair: Pair, marker: string) {
  const { t, alice, bob, coupleId, pairId } = pair;
  const at = new Date().toISOString();
  const photoBytes = new TextEncoder().encode(`${marker}-first-photo`.padEnd(64, "-"));
  const partnerPhotoBytes = new TextEncoder().encode(`${marker}-second-photo`.padEnd(64, "-"));
  const mine = await uploadAsset(t, alice, {
    ...photo(coupleId), parentId: newUuid(), bytes: photoBytes, accessibilityText: `${marker} first photo description`,
  });
  const partnerPhoto = await uploadAsset(t, bob, {
    ...photo(coupleId), parentId: newUuid(), bytes: partnerPhotoBytes, accessibilityText: `${marker} second photo description`,
  });
  const memoryId = newUuid();
  const titleRevision = newUuid();
  const sealed = {
    title: await alice.seal("memory_title", memoryId, titleRevision, `${marker} memory title`),
    firstNote: await alice.seal("memory_note", memoryId, newUuid(), `${marker} first note`),
    secondNote: await bob.seal("memory_note", memoryId, newUuid(), `${marker} second note`),
    firstMessage: await alice.seal("thread_body", newUuid(), newUuid(), `${marker} first message`),
    secondMessage: await bob.seal("thread_body", newUuid(), newUuid(), `${marker} second message`),
    firstAnswer: await alice.seal("daily_text", newUuid(), newUuid(), `${marker} first answer`, "g"),
    secondAnswer: await bob.seal("daily_text", newUuid(), newUuid(), `${marker} second answer`, "g"),
    firstPhoto: await mediaDescription(t, mine.assetId),
    secondPhoto: await mediaDescription(t, partnerPhoto.assetId),
    firstFix: await alice.seal("location_fix", coupleId, newUuid(), `59.1,10.5,${marker}`),
    secondFix: await bob.seal("location_fix", coupleId, newUuid(), `61.2,10.5,${marker}`),
  };
  const threadId = newUuid();
  await t.run(async (ctx) => {
    const common = { created_at: at, updated_at: at, moderation_status: "visible" as const };
    await ctx.db.insert("memories", {
      id: memoryId, couple_id: coupleId, title: sealed.title, title_revision: titleRevision, memory_date: "2026-10-01",
      created_by_user_id: alice.userId, last_edited_by_user_id: alice.userId, revision: 1, ...common,
    });
    for (const [user, body] of [[alice, sealed.firstNote], [bob, sealed.secondNote]] as const) {
      await ctx.db.insert("memory_notes", { id: newUuid(), memory_id: memoryId, user_id: user.userId, body, revision: 1, ...common });
    }
    await ctx.db.insert("conversation_threads", {
      id: threadId, couple_id: coupleId, kind: "memory", created_by_user_id: alice.userId, ...common,
    });
    for (const [user, sealed_body] of [[alice, sealed.firstMessage], [bob, sealed.secondMessage]] as const) {
      await ctx.db.insert("thread_messages", {
        id: newUuid(), thread_id: threadId, couple_id: coupleId, sender_user_id: user.userId, sealed_body, ...common,
      });
    }
    for (const [user, sealed_fix] of [[alice, sealed.firstFix], [bob, sealed.secondFix]] as const) {
      await ctx.db.insert("latest_partner_locations", {
        couple_id: coupleId, user_id: user.userId, sealed_fix, captured_at: at, received_at: at, updated_at: at,
        source: "foreground_open", client_operation_id: newUuid(), client_id: newUuid(), client_sequence: 1,
      });
    }
  });
  const instanceId = await answeredRound(t, { coupleId, pairId, first: alice, second: bob }, await seedQuestion(t));
  for (const [user, sealed_text] of [[alice, sealed.firstAnswer], [bob, sealed.secondAnswer]] as const) {
    const id = await answerIdOf(t, instanceId, user);
    await t.run(async (ctx) => {
      const answer = await ctx.db.query("daily_question_answers").withIndex("by_uuid", (q) => q.eq("id", id)).unique();
      await ctx.db.patch(answer!._id, { sealed_text });
    });
  }
  for (const [user, token] of [[alice, "first"], [bob, "second"]] as const) await addDevice(t, user.userId, { token: `${marker}-device-${token}` });
  return { memoryId, threadId, photoBytes, partnerPhotoBytes, assetId: mine.assetId, sealed };
}

/** Rows of a second couple in the same database. None of it may show up in anybody else's export. */
async function fillOtherCouple(t: TestConvex, marker: string) {
  const other = await createCouple(t);
  const at = new Date().toISOString();
  const memoryId = newUuid();
  const threadId = newUuid();
  await t.run(async (ctx) => {
    const common = { created_at: at, updated_at: at, moderation_status: "visible" as const };
    await ctx.db.insert("memories", {
      id: memoryId, couple_id: other.coupleId, title: `${marker} memory title`, memory_date: "2026-10-01",
      created_by_user_id: other.first.userId, last_edited_by_user_id: other.first.userId, revision: 1, ...common,
    });
    await ctx.db.insert("memory_notes", {
      id: newUuid(), memory_id: memoryId, user_id: other.first.userId, body: `${marker} note`, revision: 1, ...common,
    });
    await ctx.db.insert("conversation_threads", {
      id: threadId, couple_id: other.coupleId, kind: "memory", created_by_user_id: other.first.userId, ...common,
    });
    await ctx.db.insert("thread_messages", {
      id: newUuid(), thread_id: threadId, couple_id: other.coupleId, sender_user_id: other.first.userId,
      sealed_body: `${marker} message`, ...common,
    });
  });
  return { ...other, memoryId };
}

describe("Download my data", () => {
  test("holds the person's own data and the shared things, and nothing of the partner's or another couple's", async () => {
    const pair = await encryptedPair();
    const { t, alice, bob, coupleId } = pair;
    const other = await fillOtherCouple(t, "ZZZ");
    const mine = await fillCouple(pair, "AAA");
    // A field added to an existing table needs no change to the export.
    await t.run((ctx) =>
      ctx.db.insert("location_sharing_preferences", {
        couple_id: coupleId,
        user_id: alice.userId,
        is_enabled: true,
        source: "settings_toggle",
        updates_while_closed: false,
        paused_until: "2026-10-21T20:00:00.000Z",
        created_at: new Date().toISOString(),
        updated_at: new Date().toISOString(),
      }),
    );

    const { requested, status } = await requestExport(t, alice);
    expect(requested.status).toBe("preparing");
    expect(status).toMatchObject({ id: requested.id, status: "ready", progress: 1, part_count: 1, file_count: 1, skipped_file_count: 0 });

    const { zips } = await downloadParts(t, alice, status.id);
    expect(zips).toHaveLength(1);
    const zip = zips[0]!;
    const text = allJsonText(zips);
    const { sealed } = mine;

    // Mine, in full.
    expect(text).toContain(sealed.firstMessage);
    expect(text).toContain(sealed.firstNote);
    expect(text).toContain(sealed.firstAnswer);
    expect(jsonOf(zip, "daily-questions/question_version_localizations.json")).toHaveLength(2);
    expect(text).toMatch(/q_[0-9a-f]{8} prompt en/);
    expect(jsonOf(zip, "account/users.json")).toMatchObject([{ id: alice.userId }]);
    expect(jsonOf(zip, "chat/thread_messages.json")).toHaveLength(1);
    expect(jsonOf(zip, "location/location_sharing_preferences.json")).toMatchObject([{ paused_until: "2026-10-21T20:00:00.000Z" }]);
    expect(jsonOf(zip, "location/latest_partner_locations.json")).toMatchObject([{ user_id: alice.userId, sealed_fix: sealed.firstFix }]);
    // Shared by both, while they are together.
    expect(text).toContain(sealed.title);
    expect(jsonOf(zip, "relationship/couples.json")).toMatchObject([{ id: coupleId }]);
    // My photo is in the archive, byte for byte, and the media list points to it.
    const files = [...zip.keys()].filter((name) => name.startsWith("files/") && !name.endsWith(".json"));
    expect(files).toHaveLength(1);
    const mediaRows = jsonOf<{ id: string; file: string | null; owner_user_id: string }[]>(zip, "files/media_assets.json");
    expect(mediaRows.every((row) => row.owner_user_id === alice.userId)).toBe(true);
    const photoRow = mediaRows.find((row) => row.id === mine.assetId)!;
    expect(zip.get(photoRow.file!)).toEqual(mine.photoBytes);
    expect(text).toContain(sealed.firstPhoto);
    expect(text).not.toContain(sealed.secondPhoto);

    // Not the partner's text, files, location, devices or secrets.
    for (const hidden of [sealed.secondMessage, sealed.secondNote, sealed.secondAnswer, sealed.secondFix, "61.2"]) {
      expect(text).not.toContain(hidden);
    }
    expect(text).not.toContain("AAA-device");
    expect(text).not.toContain("push_token");
    expect(hasFileWith(zips, mine.partnerPhotoBytes)).toBe(false);

    // Nothing at all from another couple.
    for (const marker of ["ZZZ", other.coupleId, other.pairId, other.first.userId, other.second.userId, other.memoryId]) {
      expect(text, `leaked ${marker}`).not.toContain(marker);
    }
    expect(bob.userId).not.toBe(alice.userId);

    // The README and the manifest explain it.
    expect(textOf(zip, "README.md")).toContain("Datatilsynet");
    const manifest = jsonOf<{ files: { path: string }[]; not_included: { table: string; reason: string }[] }>(zip, "manifest.json");
    expect(manifest.files.map((file) => file.path)).toContain("chat/thread_messages.json");
    expect(manifest.not_included.map((entry) => entry.table)).toContain("client_operations");
  });

  test("a person without a partner or a subscription can download their data", async () => {
    const t = newTest();
    const alone = await createSignedInUser(t, { name: "Alone" });
    const { status } = await requestExport(t, alone);
    expect(status.status).toBe("ready");
    const { zips } = await downloadParts(t, alone, status.id);
    expect(jsonOf(zips[0]!, "account/users.json")).toMatchObject([{ id: alone.userId }]);
    expect(jsonOf(zips[0]!, "account/profiles.json")).toHaveLength(1);
  });

  test("the partner's game on the Lock Screen comes only from the rows where the person is the viewer", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    const row = (viewer: TestUser, partner: TestUser) => ({
      id: newUuid(),
      couple_id: couple.coupleId,
      viewer_user_id: viewer.userId,
      partner_user_id: partner.userId,
      game_kind: "mind_meld" as const,
      turn: "none" as const,
      pushed_at: new Date().toISOString(),
      alerted_at: new Date().toISOString(),
    });
    const mine = row(couple.first, couple.second);
    // What shows on the partner's phone.
    const theirs = row(couple.second, couple.first);
    await t.run(async (ctx) => {
      await ctx.db.insert("game_live_activities", mine);
      await ctx.db.insert("game_live_activities", theirs);
    });

    const { status } = await requestExport(t, couple.first, false);
    const text = allJsonText((await downloadParts(t, couple.first, status.id)).zips);
    expect(text).toContain(mine.id);
    expect(text).not.toContain(theirs.id);
  });

  test("leaving the files out gives data only", async () => {
    const pair = await encryptedPair();
    const { t, alice } = pair;
    await fillCouple(pair, "AAA");
    const { status } = await requestExport(t, alice, false);
    const { zips } = await downloadParts(t, alice, status.id);
    expect([...zips[0]!.keys()].filter((name) => /^files\/.+\/.+/.test(name))).toEqual([]);
    expect(jsonOf<{ file: string | null }[]>(zips[0]!, "files/media_assets.json").every((row) => row.file === null)).toBe(true);
    expect(textOf(zips[0]!, "README.md")).toContain("You chose to leave out");
  });

  test("a recap holds only the person's own hearts, and a recap still being counted is left out", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    const recap = (anniversary: string) => ({
      couple_id: couple.coupleId,
      anniversary_date: anniversary,
      years: 1,
      period_start: "2025-01-01",
      period_end: anniversary,
      since_joined: false,
      counts: {
        answered_together: 3, drawings: 0, memories: 0, memory_photos: 0, stories: 0, letters: 0, visits: 0,
        visit_days: 0, game_days: 0, calls: 0, call_seconds: 0, longest_streak_all_time: 4,
      },
      hearts_sent: [{ user_id: couple.first.userId, count: 40 }, { user_id: couple.second.userId, count: 2 }],
      counted_on: anniversary,
      highlights: [],
      created_at: "2026-01-01T09:00:00.000Z",
    });
    await t.run(async (ctx) => {
      await ctx.db.insert("anniversary_recaps", recap("2026-01-01"));
      await ctx.db.insert("anniversary_recaps", {
        ...recap("2027-01-01"),
        counting: {
          member_ids: [couple.first.userId, couple.second.userId],
          time_zone: "UTC",
          source: 1,
          part: 0,
          cursor: null,
          answered: [],
          answered_by_both: [],
          memories: [],
          visits: [],
          questions: [],
          drawings: [],
        },
      });
    });
    const { status } = await requestExport(t, couple.second);
    const { zips } = await downloadParts(t, couple.second, status.id);
    expect(jsonOf(zips[0]!, "relationship/anniversary_recaps.json")).toEqual([
      expect.objectContaining({ anniversary_date: "2026-01-01", hearts_sent: [{ user_id: couple.second.userId, count: 2 }] }),
    ]);
  });

  test("a relationship that ended keeps only the person's own things", async () => {
    const pair = await encryptedPair();
    const { t, alice, coupleId } = pair;
    const { sealed } = await fillCouple(pair, "AAA");
    await t.run(async (ctx) => {
      const member = await ctx.db
        .query("couple_members")
        .withIndex("by_couple_id_user_id", (q) => q.eq("couple_id", coupleId).eq("user_id", alice.userId))
        .unique();
      await ctx.db.patch(member!._id, { status: "left" });
      const row = await ctx.db.query("couples").withIndex("by_uuid", (q) => q.eq("id", coupleId)).unique();
      await ctx.db.patch(row!._id, { status: "ended" });
    });
    const { status } = await requestExport(t, alice);
    const { zips } = await downloadParts(t, alice, status.id);
    const text = allJsonText(zips);
    expect(text).toContain(sealed.firstMessage);
    expect(text).toContain(sealed.firstNote);
    expect(text).not.toContain(sealed.title);
    for (const hidden of [sealed.secondMessage, sealed.secondNote, sealed.secondAnswer]) expect(text).not.toContain(hidden);
  });

  test("a large download is split into zip files that all open and hold every file once", async () => {
    process.env.PAEONIA_EXPORT_PART_LIMIT_BYTES = "150";
    const { t, alice, coupleId } = await encryptedPair();
    const bytes = [1, 2, 3].map((n) => new Uint8Array(100).fill(n));
    for (const data of bytes) await uploadAsset(t, alice, { ...photo(coupleId), bytes: data });
    const { status } = await requestExport(t, alice);
    // With a limit this small, every data file and every photo gets a zip of its own.
    expect(status.part_count).toBeGreaterThan(4);
    const { links, zips } = await downloadParts(t, alice, status.id);
    expect(links.map((link) => link.part_number)).toEqual(links.map((_, index) => index + 1));
    expect(links[1]!.file_name).toMatch(new RegExp(`-part-2-of-${status.part_count}\\.zip$`));
    const found = zips.flatMap((zip) => [...zip.entries()].filter(([name]) => name.startsWith("files/") && !name.endsWith(".json")));
    expect(found).toHaveLength(3);
    expect(found.map(([, data]) => data[0]).sort()).toEqual([1, 2, 3]);
    expect(zips[0]!.has("README.md")).toBe(true);
    expect(zips.slice(1).some((zip) => zip.has("README.md"))).toBe(false);
    expect(textOf(zips[0]!, "README.md")).toContain(`-part-${status.part_count}-of-${status.part_count}.zip`);
    // Every data file is in exactly one zip, and the manifest says which.
    const names = zips.flatMap((zip) => [...zip.keys()]);
    expect(new Set(names).size).toBe(names.length);
    const manifest = jsonOf<{ files: { path: string; zip_file: string }[] }>(zips[0]!, "manifest.json");
    for (const file of manifest.files) {
      const zipIndex = links.findIndex((link) => link.file_name === file.zip_file);
      expect(zips[zipIndex]!.has(file.path), file.path).toBe(true);
    }
  });

  test("a big table is cut into numbered data files, across parts and across build actions", async () => {
    process.env.PAEONIA_EXPORT_CHUNK_BYTES = "500";
    process.env.PAEONIA_EXPORT_PART_LIMIT_BYTES = "2000000";
    // Every table is its own action.
    process.env.PAEONIA_EXPORT_COLLECT_BUDGET_MS = "0";
    const pair = await encryptedPair();
    const { t, alice, coupleId } = pair;
    const content = await fillCouple(pair, "AAA");
    const bulk: string[] = [];
    for (let n = 1; n <= 5; n += 1) {
      bulk.push(await alice.seal("thread_body", newUuid(), newUuid(), `AAA bulk message ${n} ${"x".repeat(300)}`));
    }
    await t.run(async (ctx) => {
      const at = new Date().toISOString();
      for (const sealed_body of bulk) {
        await ctx.db.insert("thread_messages", {
          id: newUuid(), thread_id: content.threadId, couple_id: coupleId, sender_user_id: alice.userId, sealed_body,
          created_at: at, updated_at: at, moderation_status: "visible",
        });
      }
    });
    // One action per table, each a job of the pool that takes a few scheduler steps.
    const { status } = await requestExport(t, alice, true, 400);
    expect(status.status).toBe("ready");
    const { zips } = await downloadParts(t, alice, status.id);
    const names = zips.flatMap((zip) => [...zip.keys()]);
    expect(new Set(names).size).toBe(names.length);
    const messageFiles = names.filter((name) => /^chat\/thread_messages(-\d{3})?\.json$/.test(name)).sort();
    expect(messageFiles.length).toBeGreaterThan(1);
    expect(messageFiles.every((name) => /-\d{3}\.json$/.test(name))).toBe(true);
    const rows = messageFiles.flatMap((name) => {
      const zip = zips.find((candidate) => candidate.has(name))!;
      return jsonOf<{ sealed_body: string }[]>(zip, name);
    });
    expect(rows).toHaveLength(6);
    expect(rows.filter((row) => bulk.includes(row.sealed_body))).toHaveLength(5);
    expect(status.row_count).toBeGreaterThan(rows.length);
    // A table that fits in one file keeps its plain name, and nothing is left waiting in storage.
    expect(names).toContain("relationship/couples.json");
    expect(await t.run((ctx) => ctx.db.query("data_export_chunks").collect())).toHaveLength(0);
    // The photo and its list still match.
    const mediaRows = zips.flatMap((zip) => (zip.has("files/media_assets.json") ? jsonOf<{ id: string; file: string }[]>(zip, "files/media_assets.json") : []));
    const photoRow = mediaRows.find((row) => row.id === content.assetId)!;
    expect(zips.find((zip) => zip.has(photoRow.file))!.get(photoRow.file)).toEqual(content.photoBytes);
  });

  test("a build that fails leaves no data files in storage", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    const requested = await couple.first.as.mutation(api.dataExport.request_data_export, { p_include_files: false, p_language: "en" });
    await t.action(internal.dataExportBuild.collect_data, { export_id: requested.id, table_index: 0 });
    expect((await t.run((ctx) => ctx.db.system.query("_storage").collect())).length).toBeGreaterThan(0);
    // A second row for part 1 makes the part build fail.
    await t.run(async (ctx) => {
      const [part] = await ctx.db.query("data_export_parts").collect();
      const { _id, _creationTime, ...copy } = part!;
      await ctx.db.insert("data_export_parts", { ...copy, id: newUuid() });
    });
    await t.action(internal.dataExportBuild.build_part, { export_id: requested.id, part_number: 1 });
    expect((await couple.first.as.query(api.dataExportStatus.get_data_export, {}))?.status).toBe("failed");
    expect(await t.run((ctx) => ctx.db.system.query("_storage").collect())).toHaveLength(0);
    expect(await t.run((ctx) => ctx.db.query("data_export_chunks").collect())).toHaveLength(0);
  });

  test("the couple's questions come with the export, and the partner's answers never do", async () => {
    const pair = await encryptedPair();
    const { t, alice, bob, coupleId, pairId } = pair;
    const couple = { coupleId, pairId, first: alice, second: bob };
    const both = await seedQuestion(t);
    const partnerOnly = await seedQuestion(t);
    const answeredHere = await answeredRound(t, couple, both);
    // A question only the partner has answered so far is the couple's question too.
    const waiting = await answeredRound(t, couple, partnerOnly, { answeredBy: [bob] });

    const sealed: Record<string, { text: string; transcript: string }> = {};
    await t.run(async (ctx) => {
      for (const answer of await ctx.db.query("daily_question_answers").collect()) {
        const author = answer.user_id === alice.userId ? alice : bob;
        const text = await author.seal(
          "daily_text", answer.id, newUuid(), `${author === alice ? "my" : "their"} answer ${answer.instance_id}`, "g",
        );
        const transcript = await author.seal(
          "media_description", answer.id, newUuid(),
          author === alice ? "MY authored transcript" : "THEIR private transcript", "g",
        );
        sealed[answer.id] = { text, transcript };
        await ctx.db.patch(answer._id, { sealed_text: text, media_accessibility_text: transcript });
      }
    });
    const { status } = await requestExport(t, alice);
    const { zips } = await downloadParts(t, alice, status.id);
    const ownAnswer = await t.run(async (ctx) =>
      (await ctx.db.query("daily_question_answers").collect()).filter((answer) => answer.user_id === alice.userId));
    const theirs = await t.run(async (ctx) =>
      (await ctx.db.query("daily_question_answers").collect()).filter((answer) => answer.user_id === bob.userId));
    const text = allJsonText(zips);
    for (const answer of ownAnswer) {
      expect(text).toContain(sealed[answer.id]!.text);
      expect(text).toContain(sealed[answer.id]!.transcript);
    }
    for (const answer of theirs) {
      expect(text).not.toContain(sealed[answer.id]!.text);
      expect(text).not.toContain(sealed[answer.id]!.transcript);
    }
    const zip = zips[0]!;
    const instances = jsonOf<{ id: string }[]>(zip, "daily-questions/daily_question_instances.json").map((row) => row.id);
    expect(instances).toEqual(expect.arrayContaining([answeredHere, waiting]));
    const versions = jsonOf<{ question_version_id: string }[]>(zip, "daily-questions/question_version_localizations.json").map((row) => row.question_version_id);
    expect(versions).toEqual(expect.arrayContaining([both.versionId, partnerOnly.versionId]));
  });

  test("a visit says only whether the person hid its photo card, never whether the partner did", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    const hiddenByPartner = newUuid();
    const hiddenByMe = newUuid();
    for (const visitId of [hiddenByPartner, hiddenByMe]) {
      await couple.first.as.mutation(api.visits.save_visit, {
        ...op(), p_visit_id: visitId, p_start_date: "2026-10-01", p_end_date: "2026-10-05",
      });
    }
    await couple.second.as.mutation(api.visits.dismiss_visit_memory_prompt, { ...op(), p_visit_id: hiddenByPartner });
    await couple.first.as.mutation(api.visits.dismiss_visit_memory_prompt, { ...op(), p_visit_id: hiddenByMe });

    const { status } = await requestExport(t, couple.first, false);
    const { zips } = await downloadParts(t, couple.first, status.id);
    const visits = jsonOf<Record<string, unknown>[]>(zips[0]!, "relationship/visits.json");
    expect(Object.fromEntries(visits.map((visit) => [visit.id, visit.you_hid_the_photo_card]))).toEqual({
      [hiddenByPartner]: false,
      [hiddenByMe]: true,
    });
    expect(allJsonText(zips)).not.toContain("memory_prompt_dismissed_user_ids");
    expect(JSON.stringify(visits)).not.toContain(couple.second.userId);
  });

  test("a file that is gone from storage is left out and counted", async () => {
    const { t, alice, coupleId } = await encryptedPair();
    const gone = await uploadAsset(t, alice, photo(coupleId));
    await uploadAsset(t, alice, photo(coupleId));
    await t.run((ctx) => ctx.storage.delete(gone.storageId as never));
    const { status } = await requestExport(t, alice);
    expect(status).toMatchObject({ status: "ready", file_count: 1, skipped_file_count: 1 });
    const { zips } = await downloadParts(t, alice, status.id);
    const rows = jsonOf<{ id: string; file: string | null }[]>(zips[0]!, "files/media_assets.json");
    expect(rows.find((row) => row.id === gone.assetId)?.file).toBeNull();
  });

  test("tells the person with a push when it is ready", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    await addDevice(t, couple.first.userId, { locale: "nb-NO" });
    await addDevice(t, couple.second.userId);
    await requestExport(t, couple.first);
    const rows = await t.run((ctx) => ctx.db.query("notification_outbox").collect());
    expect(rows).toMatchObject([
      {
        recipient_user_id: couple.first.userId,
        kind: "data_export_ready",
        redaction_level: "generic",
        payload: { deeplink: "paeonia://settings/data-export" },
      },
    ]);
    expect(rows[0]!.title ?? null).toBeNull();
    expect(rows[0]!.body ?? null).toBeNull();
    // It passes the send-time checks, and it names no content.
    const delivered = await deliverDuePushes(t);
    expect(delivered).toHaveLength(1);
    expect(delivered[0]).toMatchObject({
      title: "Dataene dine er klare",
      payload: { type: "data_export_ready", deeplink: "paeonia://settings/data-export" },
    });
  });
});

describe("who can ask, download and delete", () => {
  test("a signed-out caller is refused everywhere", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    const { status } = await requestExport(t, couple.first);
    for (const call of [
      () => t.mutation(api.dataExport.request_data_export, { p_include_files: true, p_language: "en" }),
      () => t.query(api.dataExportStatus.get_data_export, {}),
      async () => t.mutation(api.dataExport.create_data_export_download_links, await linkArgs(status.id)),
      () => t.mutation(api.dataExport.delete_data_export, { p_export_id: status.id }),
    ]) {
      expect((await failure(call())).code).toBe("42501");
    }
  });

  test("a banned person can still ask for, download and delete their data", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    await t.mutation(internal.admin.operator_ban_user, { p_user_id: couple.first.userId, p_reason: "test", p_operator: "test" });
    expect((await failure(couple.first.as.query(api.analytics.get_usage_sharing, {}))).code).toBe("42501");

    const { status } = await requestExport(t, couple.first, false);
    expect(status.status).toBe("ready");
    const { zips } = await downloadParts(t, couple.first, status.id);
    expect(zips.length).toBeGreaterThan(0);
    expect(await couple.first.as.mutation(api.dataExport.delete_data_export, { p_export_id: status.id })).toBe(true);
  });

  test("another person cannot see, download or delete someone else's download", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    const { status } = await requestExport(t, couple.first);
    expect(await couple.second.as.query(api.dataExportStatus.get_data_export, {})).toBeNull();
    expect((await failure(couple.second.as.mutation(api.dataExport.create_data_export_download_links, await linkArgs(status.id)))).code).toBe("42501");
    expect(await couple.second.as.mutation(api.dataExport.delete_data_export, { p_export_id: status.id })).toBe(false);
    expect((await couple.first.as.query(api.dataExportStatus.get_data_export, {}))?.status).toBe("ready");
  });

  test("a link works only with its own signature, and only for an hour", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    const { status } = await requestExport(t, couple.first);
    const [link] = await createLinks(couple.first, status.id);
    const good = pathOf(link!.url);
    const get = (path: string) => t.fetch(path, { headers: { "X-Paeonia-Export-Proof": PROOF } });
    expect((await get(good)).status).toBe(200);
    // Change one character of the signature, and of the part id (which is signed too).
    const flip = (value: string) => (value.startsWith("0") ? "1" : "0") + value.slice(1);
    expect((await get(good.replace(/sig=([0-9a-f]+)/, (_, sig: string) => `sig=${flip(sig)}`))).status).toBe(403);
    expect((await get(good.replace(/part=([0-9a-f-]+)/, (_, id: string) => `part=${flip(id)}`))).status).toBe(403);
    expect((await t.fetch("/data-export?part=nope&exp=1&sig=2")).status).toBe(400);
    const expiration = Date.parse(link!.expires_at);
    expect(expiration).toBe((Math.floor(Date.now() / 1000) + 3600) * 1000);
    vi.setSystemTime(expiration - 1);
    expect((await get(good)).status).toBe(200);
    vi.setSystemTime(expiration);
    expect((await get(good)).status).toBe(403);
  });

  test("a new download replaces the last one, and a build in progress is not started twice", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    const first = await couple.first.as.mutation(api.dataExport.request_data_export, { p_include_files: true, p_language: "en" });
    const again = await couple.first.as.mutation(api.dataExport.request_data_export, { p_include_files: false, p_language: "en" });
    expect(again.id).toBe(first.id);
    await run(t);
    const [firstLink] = await createLinks(couple.first, first.id);
    expect((await fetchPart(t, firstLink!.url)).status).toBe(200);

    const second = await couple.first.as.mutation(api.dataExport.request_data_export, { p_include_files: true, p_language: "en" });
    expect(second.id).not.toBe(first.id);
    // Replacement must revoke the old part immediately. Draining the next build can advance the
    // fake clock past the link's hour, when even a valid signature must be refused with 403.
    expect(Date.now()).toBeLessThan(Date.parse(firstLink!.expires_at));
    expect((await fetchPart(t, firstLink!.url)).status).toBe(404);
    vi.setSystemTime(Date.parse(firstLink!.expires_at));
    await run(t);
    expect((await fetchPart(t, firstLink!.url)).status).toBe(403);
    const parts = await t.run((ctx) => ctx.db.query("data_export_parts").collect());
    expect(parts.map((part) => part.export_id)).toEqual([second.id]);
    expect((await couple.first.as.query(api.dataExportStatus.get_data_export, {}))?.status).toBe("ready");
  });

  test("builds one download at a time, however many people ask", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    for (const user of [couple.first, couple.second]) {
      await user.as.mutation(api.dataExport.request_data_export, { p_include_files: true, p_language: "en" });
    }
    const states = new Set<string>();
    for (let step = 0; step < 400; step += 1) {
      vi.advanceTimersByTime(1_000);
      await t.finishInProgressScheduledFunctions();
      const running = await t.run(async (ctx) => {
        const rows = await ctx.db.query("data_exports").collect();
        const live = rows.filter((row) => row.status === "preparing");
        const statuses = await Promise.all(live.map((row) => dataExportWorkpool.status(ctx, row.build_work_id as WorkId)));
        for (const status of statuses) states.add(status.state);
        return statuses.filter((status) => status.state === "running").length;
      });
      expect(running).toBeLessThanOrEqual(1);
      if ((await t.run((ctx) => ctx.db.query("data_exports").collect())).every((row) => row.status === "ready")) break;
    }
    // Both finished, and one waited while the other ran.
    expect((await t.run((ctx) => ctx.db.query("data_exports").collect())).map((row) => row.status)).toEqual(["ready", "ready"]);
    expect(states).toContain("running");
    expect(states).toContain("pending");
  });

  test("is limited to three a day", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    for (let attempt = 0; attempt < 3; attempt += 1) await requestExport(t, couple.first);
    const refused = await failure(couple.first.as.mutation(api.dataExport.request_data_export, { p_include_files: true, p_language: "en" }));
    expect(refused.code).toBe("53300");
    // The limit is per person.
    expect(await couple.second.as.mutation(api.dataExport.request_data_export, { p_include_files: true, p_language: "en" })).toBeTruthy();
    vi.setSystemTime(new Date(Date.now() + 25 * 3600 * 1000));
    await requestExport(t, couple.first);
  });

  test("is refused while the account is being deleted", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    await t.mutation(internal.accountDeletion.begin_account_deletion, { clerk_user_id: couple.first.subject });
    expect((await failure(couple.first.as.mutation(api.dataExport.request_data_export, { p_include_files: true, p_language: "en" }))).code).toBe("42501");
  });
});

describe("how long a download lives", () => {
  test("the person can delete it early", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    const { status } = await requestExport(t, couple.first);
    expect(await couple.first.as.mutation(api.dataExport.delete_data_export, { p_export_id: status.id })).toBe(true);
    expect((await couple.first.as.query(api.dataExportStatus.get_data_export, {}))?.status).toBe("expired");
    expect(await t.run((ctx) => ctx.db.query("data_export_parts").collect())).toHaveLength(0);
    expect((await failure(createLinks(couple.first, status.id))).code).toBe("42501");
  });

  test("the hourly job deletes the files after three days and forgets the row after a month", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    const { status } = await requestExport(t, couple.first);
    const storageIds = (await t.run((ctx) => ctx.db.query("data_export_parts").collect())).map((part) => part.storage_id!);

    vi.setSystemTime(new Date(Date.now() + 2 * 86_400_000));
    await t.mutation(internal.dataExport.expire_data_exports, {});
    expect((await couple.first.as.query(api.dataExportStatus.get_data_export, {}))?.status).toBe("ready");

    vi.setSystemTime(new Date(Date.now() + 2 * 86_400_000));
    await t.mutation(internal.dataExport.expire_data_exports, {});
    expect((await couple.first.as.query(api.dataExportStatus.get_data_export, {}))?.status).toBe("expired");
    for (const id of storageIds) expect(await t.run(async (ctx) => (await ctx.storage.get(id)) === null)).toBe(true);
    expect((await failure(createLinks(couple.first, status.id))).code).toBe("42501");

    vi.setSystemTime(new Date(Date.now() + 31 * 86_400_000));
    await t.mutation(internal.dataExport.expire_data_exports, {});
    expect(await couple.first.as.query(api.dataExportStatus.get_data_export, {})).toBeNull();
  });

  test("a build that stopped is given up on, but not while its step waits in the queue", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    const requested = await couple.first.as.mutation(api.dataExport.request_data_export, { p_include_files: true, p_language: "en" });
    vi.setSystemTime(new Date(Date.now() + 3 * 3_600_000));
    await t.mutation(internal.dataExport.expire_data_exports, {});
    expect((await couple.first.as.query(api.dataExportStatus.get_data_export, {}))?.status).toBe("preparing");

    // The step ends without queueing the next one, as when its action dies.
    await t.run(async (ctx) => {
      const row = await ctx.db.query("data_exports").first();
      await dataExportWorkpool.cancel(ctx, row!.build_work_id as WorkId);
    });
    await run(t);
    await t.mutation(internal.dataExport.expire_data_exports, {});
    expect(await couple.first.as.query(api.dataExportStatus.get_data_export, {})).toMatchObject({ id: requested.id, status: "failed", error_code: "export_timed_out" });
    await run(t);
    expect((await couple.first.as.query(api.dataExportStatus.get_data_export, {}))?.status).toBe("failed");
    expect(await t.run((ctx) => ctx.db.query("data_export_parts").collect())).toHaveLength(0);
  });

  test("a zip is not swept away as an orphan file", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    await requestExport(t, couple.first);
    vi.setSystemTime(new Date(Date.now() + 26 * 3_600_000));
    await t.mutation(internal.media.sweep_orphan_storage, {});
    const [part] = await t.run((ctx) => ctx.db.query("data_export_parts").collect());
    expect(await t.run(async (ctx) => (await ctx.storage.get(part!.storage_id!)) !== null)).toBe(true);
  });

  test("deleting the account removes the downloads and their files", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    await requestExport(t, couple.first);
    const [part] = await t.run((ctx) => ctx.db.query("data_export_parts").collect());
    await t.mutation(internal.accountDeletion.begin_account_deletion, { clerk_user_id: couple.first.subject });
    expect(await t.run((ctx) => ctx.db.query("data_exports").collect())).toHaveLength(0);
    expect(await t.run((ctx) => ctx.db.query("data_export_parts").collect())).toHaveLength(0);
    expect(await t.run(async (ctx) => (await ctx.storage.get(part!.storage_id!)) === null)).toBe(true);
  });
});
