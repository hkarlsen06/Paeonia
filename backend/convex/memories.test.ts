import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { getFunctionName, type FunctionReference } from "convex/server";
import { api } from "./_generated/api";
import { enrollPair, unsealed } from "./encryption.testHelpers";
import { endCouple, failure, op, photo, sealedReservation, setMediaEnv, uploadAsset, video } from "./media.testing";
import { sealedSend } from "./sealedChat.testHelpers";
import { newUuid } from "./lib/ids";
import { rateLimiter } from "./lib/rateLimits";
import { addDevice, createCouple, createSignedInUser, endSubscriptions, newTest, rateLimitValue, transactionClock, type TestConvex, type TestCouple, type TestUser } from "./test.setup";

beforeEach(() => {
  setMediaEnv();
  vi.useFakeTimers();
  vi.setSystemTime(new Date("2026-10-10T12:00:00.000Z"));
});
afterEach(() => {
  vi.useRealTimers();
});

const tick = (seconds = 60) => vi.setSystemTime(new Date(Date.now() + seconds * 1000));

type Sealer = Awaited<ReturnType<typeof enrollPair>>["alice"];
const isPlain = (value: unknown): value is string => typeof value === "string" && !value.startsWith("p1.");

/** A retry sends the very envelopes the first send did. */
const sent = new Map<string, string>();

/**
 * A partner whose phone seals what the app seals: the title, note and place of a memory and the
 * description of a photo. A call sends them as plain words and this puts each in its envelope, for
 * the memory and this operation. Everything else goes through unchanged.
 */
function sealing(user: Sealer) {
  const sealOnce = async (field: string, kind: string, object: string, revision: string, text: string, audience?: "g") => {
    const key = [user.userId, field, kind, object, revision, text].join("|");
    if (!sent.has(key)) sent.set(key, await user.seal(kind, object, revision, text, audience));
    return sent.get(key)!;
  };
  const sealArgs = async (name: string, args: Record<string, unknown>) => {
    const revision = args.p_client_operation_id as string | undefined;
    const object = args.p_memory_id as string | undefined;
    if (!revision || !object) return args;
    const out = { ...args };
    if (isPlain(args.p_title) && ["memories:create_memory", "memories:update_memory"].includes(name)) {
      out.p_title = await sealOnce("title", "memory_title", object, revision, args.p_title);
    }
    if (isPlain(args.p_note_body) && name === "memories:create_memory") {
      out.p_note_body = await sealOnce("note", "memory_note", object, revision, args.p_note_body);
    }
    if (isPlain(args.p_body) && name === "memories:upsert_memory_note") {
      out.p_body = await sealOnce("note", "memory_note", object, revision, args.p_body);
    }
    if (args.p_place && typeof args.p_place === "object" && ["memories:create_memory", "memories:set_memory_place"].includes(name)) {
      out.p_place = await sealOnce("place", "memory_place", object, revision, JSON.stringify(args.p_place));
    }
    if (Array.isArray(args.p_photo_descriptions) && name === "memories:update_memory") {
      out.p_photo_descriptions = await Promise.all((args.p_photo_descriptions as { media_asset_id: string; text: string }[])
        .map(async (item) => item.text === "" || !isPlain(item.text) ? item : {
          ...item, text: await sealOnce(`photo:${item.media_asset_id}`, "media_description", item.media_asset_id, revision, item.text, "g"),
        }));
    }
    return out;
  };
  const mutation = (fn: FunctionReference<"mutation">, args: Record<string, unknown>) =>
    sealArgs(getFunctionName(fn), args).then((sealed) =>
      (user.as.mutation as unknown as (fn: unknown, args: unknown) => Promise<unknown>)(fn, sealed));
  return { ...user, as: { ...user.as, mutation } as unknown as Sealer["as"], rawAs: user.as };
}


/** A couple whose partners have keys, as every hosted account has. */
async function newCouple(t: TestConvex, options?: Parameters<typeof createCouple>[1]) {
  const couple = await createCouple(t, options);
  const pair = await enrollPair(t, couple);
  return { ...couple, first: sealing(pair.alice), second: sealing(pair.bob) };
}

/** A memory row as the phone opens it: the place and the words it sealed. */
const shownMemory = <T extends { title?: unknown; sealed_place?: unknown; own_note_body?: unknown; partner_note_body?: unknown }>(row: T) => ({
  ...row,
  title: unsealed(row.title),
  own_note_body: unsealed(row.own_note_body),
  partner_note_body: unsealed(row.partner_note_body),
  place: typeof row.sealed_place === "string" ? JSON.parse(unsealed(row.sealed_place)) : null,
  ...("memory_media_states" in row && Array.isArray(row.memory_media_states) ? {
    memory_media_states: (row.memory_media_states as { accessibility_text: string | null }[])
      .map((state) => ({ ...state, accessibility_text: unsealed(state.accessibility_text) })),
  } : {}),
});

function newMemory(user: TestUser, overrides: Record<string, unknown> = {}) {
  const memoryId = newUuid();
  const operation = op();
  const call = () =>
    user.as.mutation(api.memories.create_memory, {
      ...operation,
      p_memory_id: memoryId,
      p_title: "Beach weekend",
      p_memory_date: "2026-10-01",
      p_note_body: "Warm sand",
      p_media_asset_ids: [],
      ...overrides,
    });
  return { memoryId, call };
}

async function createMemory(user: TestUser, overrides: Record<string, unknown> = {}) {
  const memory = newMemory(user, overrides);
  await memory.call();
  return memory.memoryId;
}

const getMemories = async (user: TestUser, args: Record<string, unknown> = {}) =>
  (await user.as.query(api.memories.get_memories, args)).map(shownMemory);
const memoryRow = async (t: TestConvex, id: string) => {
  const row = await t.run((ctx) => ctx.db.query("memories").withIndex("by_uuid", (q) => q.eq("id", id)).unique());
  return row && { ...row, title: unsealed(row.title), place: row.sealed_place ? JSON.parse(unsealed(row.sealed_place)) : undefined };
};
const outbox = (t: TestConvex) => t.run((ctx) => ctx.db.query("notification_outbox").collect());

describe("create_memory", () => {
  test("creates the memory and its note and returns the memory id", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const memoryId = newUuid();
    const result = await couple.first.as.mutation(api.memories.create_memory, {
      ...op(),
      p_memory_id: memoryId.toUpperCase(),
      p_title: "Beach weekend",
      p_memory_date: "2026-10-01",
      p_note_body: "Warm sand",
      p_media_asset_ids: null,
    });
    expect(result).toBe(memoryId);
    expect(await memoryRow(t, memoryId)).toMatchObject({
      couple_id: couple.coupleId,
      title: "Beach weekend",
      memory_date: "2026-10-01",
      created_by_user_id: couple.first.userId,
      last_edited_by_user_id: couple.first.userId,
      revision: 1,
      moderation_status: "visible",
    });
    const notes = await t.run((ctx) => ctx.db.query("memory_notes").collect());
    expect(notes.map((note) => ({ ...note, body: unsealed(note.body) }))).toMatchObject([
      { memory_id: memoryId, user_id: couple.first.userId, body: "Warm sand", revision: 1 },
    ]);
  });

  test("a replay returns the same id without creating anything twice", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const memory = newMemory(couple.first);
    expect(await memory.call()).toBe(memory.memoryId);
    expect(await memory.call()).toBe(memory.memoryId);
    expect(await t.run((ctx) => ctx.db.query("memories").collect())).toHaveLength(1);

    const args = { ...op(), p_memory_id: newUuid(), p_title: "A", p_memory_date: "2026-10-01", p_note_body: "x" };
    await couple.first.as.mutation(api.memories.create_memory, args);
    expect(await failure(couple.first.as.mutation(api.memories.create_memory, { ...args, p_title: "B" }))).toEqual({
      code: "23505",
      message: "client operation replay hash mismatch",
    });
  });

  test("reusing a memory id under a new operation is a duplicate key error", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const memoryId = await createMemory(couple.first);
    const error = await failure(createMemory(couple.first, { p_memory_id: memoryId }));
    expect(error).toEqual({ code: "23505", message: 'duplicate key value violates unique constraint "memories_pkey"' });
  });

  test.each([
    ["no note and no media", { p_note_body: null }, "23514", "memory must include a note or media"],
    ["a bad date", { p_memory_date: "2026-02-30" }, "22007", 'invalid input syntax for type date: "2026-02-30"'],
  ])("rejects %s", async (_name, overrides, code, message) => {
    const t = newTest();
    const couple = await newCouple(t);
    expect(await failure(newMemory(couple.first, overrides).call())).toEqual({ code, message });
  });

  test("refuses plain words, words sealed for another memory or operation, and words over the limit", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const refused = { code: "42501", message: "verified encryption required" };
    const memoryId = newUuid();
    const operation = op();
    const revision = operation.p_client_operation_id;
    const seal = (kind: string, object: string, rev: string, text: string) => couple.first.seal(kind, object, rev, text);
    // `rawAs` sends exactly these fields, where `as` would seal plain words for the memory.
    const send = async (fields: Record<string, unknown>) =>
      await failure(couple.first.rawAs.mutation(api.memories.create_memory, {
        ...operation, p_memory_id: memoryId, p_memory_date: "2026-10-01",
        p_title: await seal("memory_title", memoryId, revision, "Beach weekend"),
        p_note_body: await seal("memory_note", memoryId, revision, "Warm sand"),
        ...fields,
      }));
    expect(await send({ p_title: "Beach weekend" })).toEqual(refused);
    expect(await send({ p_note_body: "Warm sand" })).toEqual(refused);
    expect(await send({ p_title: await seal("memory_title", newUuid(), revision, "Beach weekend") })).toEqual(refused);
    expect(await send({ p_title: await seal("memory_title", memoryId, newUuid(), "Beach weekend") })).toEqual(refused);
    expect(await send({ p_title: await seal("memory_title", memoryId, revision, "x".repeat(641)) })).toEqual(refused);
    expect(await send({ p_note_body: await seal("memory_note", memoryId, newUuid(), "Warm sand") })).toEqual(refused);
    expect(await send({ p_note_body: await seal("memory_note", memoryId, revision, "x".repeat(16_001)) })).toEqual(refused);
    expect(await send({ p_place: JSON.stringify(bryggen) })).toEqual(refused);
    expect(await send({ p_place: await seal("memory_place", memoryId, newUuid(), JSON.stringify(bryggen)) })).toEqual(refused);
    expect(await t.run((ctx) => ctx.db.query("memories").collect())).toEqual([]);
  });

  test("rejects a signed-out caller", async () => {
    const t = newTest();
    await createCouple(t);
    expect(
      await failure(
        t.mutation(api.memories.create_memory, {
          ...op(),
          p_memory_id: newUuid(),
          p_title: "A",
          p_memory_date: "2026-10-01",
          p_note_body: "x",
        }),
      ),
    ).toEqual({ code: "42501", message: "authenticated user required" });
  });
});

describe("memory created notifications", () => {
  async function setup() {
    const t = newTest();
    const couple = await newCouple(t);
    await addDevice(t, couple.second.userId, { locale: "en", token: "a" });
    await addDevice(t, couple.second.userId, { locale: "nb-NO", token: "b" });
    await addDevice(t, couple.first.userId, { locale: "en", token: "c" });
    return { t, couple };
  }

  test("queues one alert per partner device without the memory content", async () => {
    const { t, couple } = await setup();
    const memoryId = await createMemory(couple.first, { p_title: "Private beach weekend", p_note_body: "Private note" });
    const rows = await outbox(t);
    expect(rows).toHaveLength(2);
    expect(new Set(rows.map((row) => row.recipient_user_id))).toEqual(new Set([couple.second.userId]));
    // The stored row names nobody, and its payload only says where the push opens.
    expect(rows.every((row) => row.redaction_level === "generic" && row.title === undefined && row.body === undefined)).toBe(true);
    expect(rows[0].payload).toMatchObject({ type: "memory_created" });
    expect(rows.every((row) => row.dedupe_key?.startsWith(`memory_created:${memoryId}:`))).toBe(true);
    expect(JSON.stringify(rows)).not.toContain("Private");
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("editing the memory does not notify again, and a disabled preference suppresses the alert", async () => {
    const { t, couple } = await setup();
    const memoryId = await createMemory(couple.first);
    tick();
    await couple.first.as.mutation(api.memories.update_memory, {
      ...op(),
      p_memory_id: memoryId,
      p_expected_revision: 1,
      p_title: "Edited",
      p_memory_date: "2026-10-02",
    });
    expect(await outbox(t)).toHaveLength(2);

    await t.run(async (ctx) => {
      const preference = await ctx.db.query("notification_preferences").withIndex("by_user_id", (q) => q.eq("user_id", couple.second.userId)).unique();
      await ctx.db.patch(preference!._id, { memories_enabled: false });
    });
    await createMemory(couple.first);
    expect(await outbox(t)).toHaveLength(2);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });
});

describe("memory media", () => {
  test("create_memory attaches uploaded media in order", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const a = await uploadAsset(t, couple.first, photo(couple.coupleId));
    const b = await uploadAsset(t, couple.first, photo(couple.coupleId));
    const memoryId = await createMemory(couple.first, { p_note_body: null, p_media_asset_ids: [a.assetId, b.assetId.toUpperCase()] });
    const links = await t.run((ctx) => ctx.db.query("memory_media").collect());
    expect(links.map((link) => [link.id, link.media_asset_id, link.sort_order, link.owner_user_id, link.memory_id])).toEqual([
      [a.parentId, a.assetId, 1, couple.first.userId, memoryId],
      [b.parentId, b.assetId, 2, couple.first.userId, memoryId],
    ]);
    const [row] = await getMemories(couple.second);
    expect(row.memory_media_ids).toEqual([a.parentId, b.parentId]);
    expect(row.media_asset_ids).toEqual([a.assetId, b.assetId]);
    expect(row.memory_media_states).toHaveLength(2);
    expect(row.memory_media_states[0]).toMatchObject({
      memory_media_id: a.parentId,
      owner_user_id: couple.first.userId,
      sort_order: 1,
      deleted_at: null,
      moderation_status: "visible",
      asset_deleted_at: null,
      asset_moderation_status: "visible",
      asset_storage_delete_status: "none",
    });
  });

  test("attach_memory_media appends after existing media and returns the new ids", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const first = await uploadAsset(t, couple.first, photo(couple.coupleId));
    const memoryId = await createMemory(couple.first, { p_media_asset_ids: [first.assetId] });
    const second = await uploadAsset(t, couple.first, photo(couple.coupleId));
    const partnerPhoto = await uploadAsset(t, couple.second, photo(couple.coupleId));

    const ids = await couple.first.as.mutation(api.memories.attach_memory_media, {
      ...op(),
      p_memory_id: memoryId,
      p_media_asset_ids: [second.assetId],
    });
    expect(ids).toEqual([second.parentId]);
    await couple.second.as.mutation(api.memories.attach_memory_media, {
      ...op(),
      p_memory_id: memoryId,
      p_media_asset_ids: [partnerPhoto.assetId],
    });
    const links = await t.run((ctx) => ctx.db.query("memory_media").collect());
    expect(links.map((link) => [link.media_asset_id, link.owner_user_id === couple.first.userId, link.sort_order])).toEqual([
      [first.assetId, true, 1],
      [second.assetId, true, 2],
      [partnerPhoto.assetId, false, 1],
    ]);
  });

  test("checks the media ids and lets each partner add any number of photos", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const memoryId = await createMemory(couple.first);
    const attach = (ids: string[]) =>
      couple.first.as.mutation(api.memories.attach_memory_media, { ...op(), p_memory_id: memoryId, p_media_asset_ids: ids });
    const photos = [];
    for (let i = 0; i < 25; i += 1) photos.push((await uploadAsset(t, couple.first, photo(couple.coupleId))).assetId);

    expect(await failure(attach([]))).toEqual({ code: "23514", message: "memory media asset ids are required" });
    expect(await failure(attach([photos[0], photos[0]]))).toEqual({ code: "23514", message: "memory media asset ids must be unique" });
    expect(await t.run((ctx) => ctx.db.query("memory_media").collect())).toHaveLength(0);

    await attach(photos.slice(0, 5));
    await attach(photos.slice(5));
    const [row] = await getMemories(couple.second);
    expect(row.media_asset_ids).toEqual(photos);
  });

  test("a memory carries videos, and each partner can add more than five photos and videos", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const clip = await uploadAsset(t, couple.first, video(couple.coupleId));
    const photos = [];
    for (let i = 0; i < 4; i += 1) photos.push((await uploadAsset(t, couple.first, photo(couple.coupleId))).assetId);
    const memoryId = await createMemory(couple.first, { p_media_asset_ids: [clip.assetId, ...photos] });

    const [row] = await getMemories(couple.second);
    expect(row.media_asset_ids).toEqual([clip.assetId, ...photos]);
    expect(row.memory_media_states[0]).toMatchObject({
      media_asset_id: clip.assetId,
      media_type: "video",
    });
    expect(row.memory_media_states[1]).toMatchObject({ media_type: "image", duration_ms: null });

    const sixth = await uploadAsset(t, couple.first, video(couple.coupleId));
    await couple.first.as.mutation(api.memories.attach_memory_media, { ...op(), p_memory_id: memoryId, p_media_asset_ids: [sixth.assetId] });
    const partnerClip = await uploadAsset(t, couple.second, video(couple.coupleId));
    await couple.second.as.mutation(api.memories.attach_memory_media, { ...op(), p_memory_id: memoryId, p_media_asset_ids: [partnerClip.assetId] });
    const [after] = await getMemories(couple.second);
    // Media group by owner, and owners order by their random ids.
    expect(after.media_asset_ids.filter((id: string) => id !== partnerClip.assetId)).toEqual([clip.assetId, ...photos, sixth.assetId]);
    expect(after.media_asset_ids).toContain(partnerClip.assetId);
  });

  test("rejects assets that are not the caller's finalized memory media", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const memoryId = await createMemory(couple.first);
    const partnerPhoto = await uploadAsset(t, couple.second, photo(couple.coupleId));
    const threadPhoto = await uploadAsset(t, couple.first, photo(couple.coupleId, "thread_message_media", "thread_media"));
    const [pending] = await couple.first.as.mutation(
      api.media.create_pending_media_upload, await sealedReservation(couple.first, couple.coupleId),
    );
    const unusable = { code: "23514", message: "memory media asset is not usable" };
    for (const id of [partnerPhoto.assetId, threadPhoto.assetId, pending.media_asset_id, newUuid()]) {
      expect(
        await failure(
          couple.first.as.mutation(api.memories.attach_memory_media, { ...op(), p_memory_id: memoryId, p_media_asset_ids: [id] }),
        ),
      ).toEqual(unusable);
    }
  });

  test("remove_memory_media deletes the link and queues the file for deletion", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const up = await uploadAsset(t, couple.first, photo(couple.coupleId));
    await createMemory(couple.first, { p_media_asset_ids: [up.assetId] });
    const remove = (user: TestUser, id: string) =>
      user.as.mutation(api.memories.remove_memory_media, { ...op(), p_memory_media_id: id });

    expect(await failure(remove(couple.second, up.parentId))).toEqual({ code: "42501", message: "memory media is not removable" });
    tick();
    expect(await remove(couple.first, up.parentId)).toBe(up.parentId);
    expect(await t.run((ctx) => ctx.db.query("memory_media").collect())).toEqual([]);
    const asset = await t.run((ctx) => ctx.db.query("media_assets").first());
    expect(asset).toMatchObject({ storage_delete_status: "pending", deleted_at: new Date().toISOString() });
    const [row] = await getMemories(couple.second);
    expect(row.memory_media_ids).toEqual([]);
    expect(row.memory_media_states).toEqual([]);
    expect(await failure(remove(couple.first, up.parentId))).toEqual({ code: "42501", message: "memory media is not removable" });
  });

  test("adding and removing photos again and again leaves only the shown ones", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const kept = await uploadAsset(t, couple.first, photo(couple.coupleId));
    const memoryId = await createMemory(couple.first, { p_media_asset_ids: [kept.assetId] });
    for (let i = 0; i < 3; i += 1) {
      const up = await uploadAsset(t, couple.first, photo(couple.coupleId));
      await couple.first.as.mutation(api.memories.attach_memory_media, { ...op(), p_memory_id: memoryId, p_media_asset_ids: [up.assetId] });
      await couple.first.as.mutation(api.memories.remove_memory_media, { ...op(), p_memory_media_id: up.parentId });
    }
    expect(await t.run((ctx) => ctx.db.query("memory_media").collect())).toHaveLength(1);
    const [row] = await getMemories(couple.second);
    expect(row.memory_media_ids).toEqual([kept.parentId]);
    expect(row.memory_media_states.map((state: { memory_media_id: string }) => state.memory_media_id)).toEqual([kept.parentId]);
  });
});

describe("Live Photos", () => {
  /** A photo and its clip, both reserved for the same memory_media row. */
  const livePhoto = async (t: TestConvex, user: TestUser, coupleId: string) => {
    const still = await uploadAsset(t, user, photo(coupleId));
    const motion = await uploadAsset(t, user, { ...video(coupleId), parentId: still.parentId, durationMs: 3000 });
    return { still, motion };
  };

  const expectPlayable = async (t: TestConvex, couple: TestCouple, still: string, motion: string) => {
    const [row] = await getMemories(couple.second);
    expect(row.media_asset_ids).toEqual([still]);
    expect(row.memory_media_states).toMatchObject([
      { media_asset_id: still, media_type: "image", motion_media_asset_id: motion },
    ]);
    const [signed] = await couple.second.as.mutation(api.media.get_media_signed_url, { p_media_asset_id: motion });
    const url = new URL(signed.signed_url);
    const response = await t.fetch(`${url.pathname}${url.search}`);
    expect(response.status).toBe(200);
    expect(response.headers.get("Content-Type")).toBe("application/octet-stream");
  };

  test("a memory keeps a photo's clip, and the partner reads and plays it", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const { still, motion } = await livePhoto(t, couple.first, couple.coupleId);
    await createMemory(couple.first, { p_media_asset_ids: [still.assetId], p_motion_asset_ids: [motion.assetId] });
    await expectPlayable(t, couple, still.assetId, motion.assetId);
  });

  test("attach_memory_media adds a Live Photo to a memory", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const memoryId = await createMemory(couple.first);
    const { still, motion } = await livePhoto(t, couple.first, couple.coupleId);
    const ids = await couple.first.as.mutation(api.memories.attach_memory_media, {
      ...op(),
      p_memory_id: memoryId,
      p_media_asset_ids: [still.assetId],
      p_motion_asset_ids: [motion.assetId],
    });
    expect(ids).toEqual([still.parentId]);
    await expectPlayable(t, couple, still.assetId, motion.assetId);
  });

  test("refuses a clip that is not this call's own clip of one of its photos, and writes nothing", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const stranger = await newCouple(t);
    const clipFor = async (user: TestUser, parentId: string, spec = video(couple.coupleId)) =>
      (await uploadAsset(t, user, { ...spec, parentId })).assetId;
    const cases: [string, (still: string) => Promise<string[]>][] = [
      ["a clip for another row", async () => [await clipFor(couple.first, newUuid())]],
      ["a photo as the clip", async (still) => [await clipFor(couple.first, still, photo(couple.coupleId))]],
      [
        "the partner's clip",
        async (still) => {
          const id = await clipFor(couple.first, still);
          await t.run(async (ctx) => {
            const asset = await ctx.db.query("media_assets").withIndex("by_uuid", (q) => q.eq("id", id)).unique();
            await ctx.db.patch(asset!._id, { owner_user_id: couple.second.userId });
          });
          return [id];
        },
      ],
      [
        "another couple's clip",
        async (still) => {
          const id = await clipFor(couple.first, still);
          await t.run(async (ctx) => {
            const asset = await ctx.db.query("media_assets").withIndex("by_uuid", (q) => q.eq("id", id)).unique();
            await ctx.db.patch(asset!._id, { couple_id: stranger.coupleId });
          });
          return [id];
        },
      ],
      ["two clips for one photo", async (still) => [await clipFor(couple.first, still), await clipFor(couple.first, still)]],
    ];
    for (const [name, motionIds] of cases) {
      const still = await uploadAsset(t, couple.first, photo(couple.coupleId));
      const error = await failure(
        createMemory(couple.first, {
          p_note_body: null,
          p_media_asset_ids: [still.assetId],
          p_motion_asset_ids: await motionIds(still.parentId),
        }),
      );
      // A clip sealed by someone else or for another couple is refused as a file the caller did not seal.
      expect(error, name).toEqual(["the partner's clip", "another couple's clip"].includes(name)
        ? { code: "42501", message: "verified encryption required" }
        : { code: "23514", message: "memory motion asset is not usable" });
      expect(await t.run((ctx) => ctx.db.query("memories").collect()), name).toEqual([]);
      expect(await t.run((ctx) => ctx.db.query("memory_media").collect()), name).toEqual([]);
    }
  });

  test("only the couple reads a clip, and only while its photo shows", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const stranger = await newCouple(t);
    const readClip = (user: TestUser, id: string) =>
      failure(user.as.mutation(api.media.get_media_signed_url, { p_media_asset_id: id }));
    const setStill = (assetId: string, patch: { moderation_status: "visible" | "hidden" }) =>
      t.run(async (ctx) => {
        const asset = await ctx.db.query("media_assets").withIndex("by_uuid", (q) => q.eq("id", assetId)).unique();
        await ctx.db.patch(asset!._id, patch);
      });

    const shown = await livePhoto(t, couple.first, couple.coupleId);
    const memoryId = await createMemory(couple.first, {
      p_media_asset_ids: [shown.still.assetId],
      p_motion_asset_ids: [shown.motion.assetId],
    });
    expect((await readClip(stranger.first, shown.motion.assetId)).code, "another couple").toBe("42501");

    await setStill(shown.still.assetId, { moderation_status: "hidden" });
    expect((await readClip(couple.second, shown.motion.assetId)).code, "photo hidden by a moderator").toBe("42501");
    const [row] = await getMemories(couple.second);
    expect(row.memory_media_states[0]).toMatchObject({ motion_media_asset_id: null });
    await setStill(shown.still.assetId, { moderation_status: "visible" });

    const removed = await livePhoto(t, couple.first, couple.coupleId);
    await couple.first.as.mutation(api.memories.attach_memory_media, {
      ...op(),
      p_memory_id: memoryId,
      p_media_asset_ids: [removed.still.assetId],
      p_motion_asset_ids: [removed.motion.assetId],
    });
    await couple.first.as.mutation(api.memories.remove_memory_media, { ...op(), p_memory_media_id: removed.still.parentId });
    expect((await readClip(couple.second, removed.motion.assetId)).code, "photo removed").toBe("42501");

    const [memory] = await getMemories(couple.first);
    await couple.first.as.mutation(api.memories.hide_memory, {
      ...op(),
      p_memory_id: memoryId,
      p_expected_revision: memory.revision,
    });
    expect((await readClip(couple.second, shown.motion.assetId)).code, "memory deleted").toBe("42501");
  });

  test("removing a Live Photo queues both files for deletion", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const { still, motion } = await livePhoto(t, couple.first, couple.coupleId);
    await createMemory(couple.first, { p_media_asset_ids: [still.assetId], p_motion_asset_ids: [motion.assetId] });
    await couple.first.as.mutation(api.memories.remove_memory_media, { ...op(), p_memory_media_id: still.parentId });
    const assets = await t.run((ctx) => ctx.db.query("media_assets").collect());
    expect(assets.map((asset) => [asset.id, asset.storage_delete_status])).toEqual(
      expect.arrayContaining([
        [still.assetId, "pending"],
        [motion.assetId, "pending"],
      ]),
    );
    // The removed photo's row is deleted, so the partner's copy of the memory lists no media.
    const [row] = await getMemories(couple.second);
    expect(row.memory_media_states).toEqual([]);
  });
});

describe("update_memory", () => {
  test("changes the title and date and bumps the revision", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const memoryId = await createMemory(couple.first);
    tick();
    const rows = await couple.second.as.mutation(api.memories.update_memory, {
      ...op(),
      p_memory_id: memoryId,
      p_expected_revision: 1,
      p_title: "New title",
      p_memory_date: "2026-09-30",
    });
    expect(rows).toEqual([{ memory_id: memoryId, revision: 2, updated_at: new Date().toISOString() }]);
    expect(await memoryRow(t, memoryId)).toMatchObject({
      title: "New title",
      memory_date: "2026-09-30",
      last_edited_by_user_id: couple.second.userId,
      revision: 2,
    });
  });

  test("a stale revision is a conflict and changes nothing", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const memoryId = await createMemory(couple.first);
    const update = (revision: number, title: string) =>
      couple.first.as.mutation(api.memories.update_memory, {
        ...op(),
        p_memory_id: memoryId,
        p_expected_revision: revision,
        p_title: title,
        p_memory_date: "2026-10-01",
      });
    await update(1, "Second");
    const error = await failure(update(1, "Third"));
    expect(error).toEqual({ code: "40001", message: "memory revision conflict" });
    expect((await memoryRow(t, memoryId))?.title).toBe("Second");
    expect(await failure(update(0, "Zero"))).toEqual({ code: "23514", message: "expected memory revision is required" });
  });

  test("a replay returns the first answer even after more edits", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const memoryId = await createMemory(couple.first);
    const args = { ...op(), p_memory_id: memoryId, p_expected_revision: 1, p_title: "Edit", p_memory_date: "2026-10-01" };
    const first = await couple.first.as.mutation(api.memories.update_memory, args);
    tick();
    await couple.first.as.mutation(api.memories.update_memory, { ...args, ...op(), p_expected_revision: 2, p_title: "Later" });
    expect(await couple.first.as.mutation(api.memories.update_memory, args)).toEqual(first);
    expect((await memoryRow(t, memoryId))?.title).toBe("Later");
  });
});

describe("taking back after the subscription ended", () => {
  const refused = { code: "42501", message: "active entitled memory access is required" };

  test("a person's own photo, note and memory go, and it counts nothing towards the streak", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const up = await uploadAsset(t, couple.first, photo(couple.coupleId));
    const memoryId = await createMemory(couple.first, { p_media_asset_ids: [up.assetId] });
    const activity = () => t.run(async (ctx) =>
      [(await ctx.db.query("couple_activity_events").collect()).length, (await ctx.db.query("couple_days").collect()).length]);
    const before = await activity();
    await endSubscriptions(t);
    tick(3 * 86_400);

    expect(await failure(couple.first.as.mutation(api.memories.upsert_memory_note, {
      ...op(), p_memory_id: memoryId, p_expected_revision: 1, p_body: "New words",
    }))).toEqual({ code: "42501", message: "active entitled couple access is required" });
    await couple.first.as.mutation(api.memories.remove_memory_media, { ...op(), p_memory_media_id: up.parentId });
    expect((await t.run((ctx) => ctx.db.query("media_assets").first()))?.storage_delete_status).toBe("pending");
    await couple.first.as.mutation(api.memories.delete_memory_note, { ...op(), p_memory_id: memoryId, p_expected_revision: 1 });
    expect(await t.run((ctx) => ctx.db.query("memory_notes").collect())).toEqual([]);
    const { revision } = (await memoryRow(t, memoryId))!;
    await couple.first.as.mutation(api.memories.hide_memory, { ...op(), p_memory_id: memoryId, p_expected_revision: revision });
    expect((await memoryRow(t, memoryId))!.deleted_at).toBeDefined();
    expect(await activity()).toEqual(before);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("the partner's memory and photo stay, and so does everything once the couple has ended", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const up = await uploadAsset(t, couple.first, photo(couple.coupleId));
    const memoryId = await createMemory(couple.first, { p_media_asset_ids: [up.assetId] });
    const hide = (user: TestUser) =>
      user.as.mutation(api.memories.hide_memory, { ...op(), p_memory_id: memoryId, p_expected_revision: 1 });
    await endSubscriptions(t);
    expect(await failure(hide(couple.second))).toEqual(refused);
    expect(await failure(couple.second.as.mutation(api.memories.remove_memory_media, { ...op(), p_memory_media_id: up.parentId })))
      .toEqual({ code: "42501", message: "memory media is not removable" });
    await endCouple(t, couple.coupleId, couple.first.userId);
    expect(await failure(hide(couple.first))).toEqual(refused);
    expect((await memoryRow(t, memoryId))!.deleted_at).toBeUndefined();
  });
});

describe("hide_memory", () => {
  test("soft deletes the memory and its thread and queues its media", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const up = await uploadAsset(t, couple.first, photo(couple.coupleId));
    const memoryId = await createMemory(couple.first, { p_media_asset_ids: [up.assetId] });
    await couple.first.as.mutation(api.threads.create_memory_thread_with_message, {
      ...(await sealedSend(couple.first, `memory:${memoryId}`)),
      p_memory_id: memoryId,
    });
    tick();
    const rows = await couple.second.as.mutation(api.memories.hide_memory, { ...op(), p_memory_id: memoryId, p_expected_revision: 1 });
    expect(rows).toEqual([{ memory_id: memoryId, revision: 2, updated_at: new Date().toISOString() }]);
    expect(await memoryRow(t, memoryId)).toMatchObject({ deleted_at: new Date().toISOString(), last_edited_by_user_id: couple.second.userId });
    const thread = await t.run((ctx) => ctx.db.query("conversation_threads").first());
    expect(thread?.deleted_at).toBe(new Date().toISOString());
    expect((await t.run((ctx) => ctx.db.query("media_assets").first()))?.storage_delete_status).toBe("pending");

    const [row] = await getMemories(couple.first);
    expect(row).toMatchObject({ memory_id: memoryId, title: null, own_note_body: null, partner_note_body: null, media_asset_ids: [] });
    expect(row.deleted_at).toBe(new Date().toISOString());
    expect(
      await failure(couple.first.as.mutation(api.memories.hide_memory, { ...op(), p_memory_id: memoryId, p_expected_revision: 2 })),
    ).toEqual({ code: "42501", message: "active entitled memory access is required" });
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("hides a large album and its whole chat at once, then finishes every page of cleanup", async () => {
    const t = newTest({ enforceLimits: true });
    const couple = await newCouple(t);
    const up = await uploadAsset(t, couple.first, photo(couple.coupleId));
    const memoryId = await createMemory(couple.first, { p_media_asset_ids: [up.assetId] });
    const [first] = await couple.first.as.mutation(api.threads.create_memory_thread_with_message, {
      ...(await sealedSend(couple.first, `memory:${memoryId}`)), p_memory_id: memoryId,
    });
    await t.run(async ctx => {
      const { _id, _creationTime, storage_id, ...asset } = (await ctx.db.query("media_assets").first())!;
      const now = new Date().toISOString();
      for (let i = 0; i < 250; i++) {
        const id = newUuid();
        const media = newUuid();
        await ctx.db.insert("media_assets", { ...asset, id: media, reserved_parent_id: id, storage_path: newUuid() });
        await ctx.db.insert("memory_media", {
          id, memory_id: memoryId, media_asset_id: media, owner_user_id: couple.first.userId, sort_order: i + 2,
          moderation_status: "visible", created_at: now, updated_at: now,
        });
      }
      for (let i = 0; i < 30; i++) {
        const id = newUuid();
        const media = newUuid();
        await ctx.db.insert("thread_messages", {
          id, thread_id: first.thread_id, sender_user_id: couple.first.userId, couple_id: couple.coupleId,
          moderation_status: "visible", created_at: now, updated_at: now,
        });
        await ctx.db.insert("reactions", {
          target_kind: "thread_message", target_id: id, couple_id: couple.coupleId, user_id: couple.second.userId,
          created_at: now, updated_at: now,
        });
        await ctx.db.insert("media_assets", {
          ...asset, id: media, reserved_parent_id: id, storage_path: newUuid(),
          reserved_parent_kind: "thread_message_media", upload_purpose: "thread_media",
        });
        await ctx.db.insert("thread_message_media", { message_id: id, media_asset_id: media, sort_order: 1 });
      }
    });
    await couple.second.as.mutation(api.memories.hide_memory, { ...op(), p_memory_id: memoryId, p_expected_revision: 1 });
    const hidden = await couple.first.as.query(api.threads.get_thread_messages, { p_thread_id: first.thread_id, p_limit: 40 });
    expect(hidden.messages.every(row => row.body === null && !row.media_asset_ids.length && !row.reactions.length)).toBe(true);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    expect(await t.run(ctx => ctx.db.query("reactions").first())).toBeNull();
    const assets = await t.run(ctx => ctx.db.query("media_assets").collect());
    expect(assets.filter(asset => asset.storage_delete_status === "pending")).toHaveLength(281);
  });

  /** The app deletes a chat message that never was, named after the operation (`MemoryGateway.useUp`). */
  describe("after the app used up the operation ID of a memory it tried to send", () => {
    const taken = { code: "23505", message: "client operation replay hash mismatch" };

    async function tryMemory(withPhoto: boolean) {
      const t = newTest();
      const couple = await newCouple(t);
      const media = withPhoto ? [(await uploadAsset(t, couple.first, photo(couple.coupleId))).assetId] : [];
      const operation = op();
      const memory = newMemory(couple.first, { ...operation, p_media_asset_ids: media });
      const useUp = () =>
        couple.first.as.mutation(api.threads.delete_thread_message, { ...operation, p_message_id: operation.p_client_operation_id });
      return { t, couple, ...memory, useUp };
    }

    test.each([false, true])("a memory that arrives after it makes nothing (with a photo: %s)", async (withPhoto) => {
      const { t, memoryId, call, useUp } = await tryMemory(withPhoto);
      await useUp();
      // The answer can get lost, and then the phone asks again.
      await useUp();
      expect(await failure(call())).toEqual(taken);
      expect(await memoryRow(t, memoryId)).toBeNull();
      expect(await outbox(t)).toEqual([]);
    });

    test.each([false, true])("it says that the memory is there, and leaves it to the real deletion (with a photo: %s)", async (withPhoto) => {
      const { t, couple, memoryId, call, useUp } = await tryMemory(withPhoto);
      await call();
      for (let ask = 0; ask < 2; ask++) expect(await failure(useUp())).toEqual(taken);
      expect(await memoryRow(t, memoryId)).toMatchObject({ title: "Beach weekend" });

      await couple.first.as.mutation(api.memories.hide_memory, { ...op(), p_memory_id: memoryId, p_expected_revision: 1 });
      // The replay of the first try does not bring it back.
      await call();
      expect(await memoryRow(t, memoryId)).toMatchObject({ deleted_at: expect.any(String) });
    });
  });

  test("a stale revision is a conflict", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const memoryId = await createMemory(couple.first);
    expect(
      await failure(couple.first.as.mutation(api.memories.hide_memory, { ...op(), p_memory_id: memoryId, p_expected_revision: 5 })),
    ).toEqual({ code: "40001", message: "memory revision conflict" });
    expect((await memoryRow(t, memoryId))?.deleted_at).toBeUndefined();
  });
});

describe("upsert_memory_note", () => {
  const upsert = (user: TestUser, memoryId: string, expected: number | null, body: string) =>
    user.as.mutation(api.memories.upsert_memory_note, { ...op(), p_memory_id: memoryId, p_expected_revision: expected, p_body: body });

  test("creates the note, then edits it with the current revision", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const memoryId = await createMemory(couple.first);
    const [created] = await upsert(couple.second, memoryId, null, "Me too");
    const timestamp = await transactionClock(t);
    expect(created).toMatchObject({ revision: 1, updated_at: timestamp(new Date().toISOString()) });
    tick();
    const [edited] = await upsert(couple.second, memoryId, 1, "Me three");
    expect(edited).toEqual({ note_id: created.note_id, revision: 2, updated_at: new Date().toISOString() });

    const [forFirst] = await getMemories(couple.first);
    expect(forFirst).toMatchObject({
      partner_note_id: created.note_id,
      partner_note_user_id: couple.second.userId,
      partner_note_body: "Me three",
      partner_note_revision: 2,
      own_note_body: "Warm sand",
    });
    const [forSecond] = await getMemories(couple.second);
    expect(forSecond).toMatchObject({ own_note_body: "Me three", partner_note_body: "Warm sand" });
  });

  test("reports revision conflicts", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const memoryId = await createMemory(couple.first);
    const conflict = { code: "40001", message: "memory note revision conflict" };
    expect(await failure(upsert(couple.first, memoryId, null, "no revision"))).toEqual(conflict);
    expect(await failure(upsert(couple.first, memoryId, 3, "wrong revision"))).toEqual(conflict);
    expect(await failure(upsert(couple.second, memoryId, 2, "new note, stale revision"))).toEqual(conflict);
    await upsert(couple.second, memoryId, 0, "first note");
    expect(await failure(upsert(couple.second, memoryId, 0, "again"))).toEqual(conflict);
  });

  test("validates the body and refuses a hidden note", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const memoryId = await createMemory(couple.first);
    const refused = { code: "42501", message: "verified encryption required" };
    const plain = { ...op(), p_memory_id: memoryId, p_expected_revision: 1, p_body: "plain words" };
    expect(await failure(couple.first.rawAs.mutation(api.memories.upsert_memory_note, plain))).toEqual(refused);
    const long = await couple.first.seal("memory_note", memoryId, plain.p_client_operation_id, "x".repeat(16_001));
    expect(await failure(couple.first.rawAs.mutation(api.memories.upsert_memory_note, { ...plain, p_body: long }))).toEqual(refused);
    await t.run(async (ctx) => {
      const note = await ctx.db.query("memory_notes").first();
      await ctx.db.patch(note!._id, { moderation_status: "hidden" });
    });
    expect(await failure(upsert(couple.first, memoryId, 1, "edit"))).toEqual({
      code: "42501",
      message: "memory note is not editable",
    });
  });
});

describe("delete_memory_note", () => {
  const remove = (user: TestUser, memoryId: string, expected: number) =>
    user.as.mutation(api.memories.delete_memory_note, { ...op(), p_memory_id: memoryId, p_expected_revision: expected });

  test("deletes only the caller's note, and they can write a new one later", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const memoryId = await createMemory(couple.first);
    await couple.second.as.mutation(api.memories.upsert_memory_note, {
      ...op(), p_memory_id: memoryId, p_expected_revision: 0, p_body: "Cold sea",
    });

    expect(await remove(couple.second, memoryId, 1)).toBeNull();
    expect(await remove(couple.second, memoryId, 1)).toBeNull();

    const [forFirst] = await getMemories(couple.first);
    expect(forFirst).toMatchObject({ memory_id: memoryId, deleted_at: null, own_note_body: "Warm sand", partner_note_body: null });
    expect((await getMemories(couple.second))[0]).toMatchObject({ own_note_body: null, partner_note_body: "Warm sand" });
    await couple.second.as.mutation(api.memories.upsert_memory_note, {
      ...op(), p_memory_id: memoryId, p_expected_revision: 0, p_body: "A new note",
    });
    expect((await getMemories(couple.first))[0]).toMatchObject({ partner_note_body: "A new note" });
  });

  test("refuses a note edited since, and leaves a hidden note alone", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const memoryId = await createMemory(couple.first);
    expect(await failure(remove(couple.first, memoryId, 2))).toEqual({ code: "40001", message: "memory note revision conflict" });
    await t.run(async (ctx) => {
      const note = await ctx.db.query("memory_notes").first();
      await ctx.db.patch(note!._id, { moderation_status: "hidden" });
    });
    expect(await remove(couple.first, memoryId, 1)).toBeNull();
    expect(await t.run((ctx) => ctx.db.query("memory_notes").collect())).toHaveLength(1);
  });

  test("a report of the note keeps its copy and loses the live link", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const memoryId = await createMemory(couple.first);
    const noteId = await t.run(async (ctx) => (await ctx.db.query("memory_notes").first())!.id);
    await t.run((ctx) => ctx.db.insert("content_report_targets", {
      report_id: newUuid(), target_kind: "memory_note", memory_note_id: noteId, created_at: "2026-10-10T11:00:00.000Z",
    }));

    await remove(couple.first, memoryId, 1);

    const target = await t.run((ctx) => ctx.db.query("content_report_targets").first());
    expect(target?.memory_note_id).toBeUndefined();
    expect(target?.live_target_deleted_at).toBeDefined();
  });
});

describe("get_memories", () => {
  test("pages by sync time and memory id", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const ids = [];
    for (let i = 0; i < 3; i += 1) {
      ids.push(await createMemory(couple.first, { p_title: `Memory ${i}` }));
      tick();
    }
    const all = await getMemories(couple.first, { p_limit: 200 });
    expect(all.map((row: { memory_id: string }) => row.memory_id)).toEqual(ids);
    const page = await getMemories(couple.first, { p_limit: 2 });
    expect(page).toHaveLength(2);
    const next = await getMemories(couple.first, {
      p_updated_after: page[1].sync_updated_at,
      p_cursor_memory_id: page[1].memory_id,
      p_limit: 2,
    });
    expect(next.map((row: { memory_id: string }) => row.memory_id)).toEqual([ids[2]]);
    expect(await getMemories(couple.first, { p_updated_after: all[2].sync_updated_at, p_cursor_memory_id: all[2].memory_id })).toEqual([]);
  });

  test("memories with the same sync time page by id without repeats or gaps", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const ids = [];
    for (let i = 0; i < 5; i += 1) ids.push(await createMemory(couple.first));
    const seen: string[] = [];
    let cursor: Record<string, unknown> = {};
    for (;;) {
      const page: { memory_id: string; sync_updated_at: string }[] = await getMemories(couple.first, { ...cursor, p_limit: 2 });
      if (page.length === 0) break;
      seen.push(...page.map((row) => row.memory_id));
      const last = page[page.length - 1];
      cursor = { p_updated_after: last.sync_updated_at, p_cursor_memory_id: last.memory_id };
    }
    expect(seen).toHaveLength(5);
    expect(new Set(seen)).toEqual(new Set(ids));
  });

  test("a note edit moves the memory in the sync order", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const first = await createMemory(couple.first);
    tick();
    const second = await createMemory(couple.first);
    tick();
    await couple.second.as.mutation(api.memories.upsert_memory_note, {
      ...op(),
      p_memory_id: first,
      p_expected_revision: null,
      p_body: "late",
    });
    const rows = await getMemories(couple.first);
    expect(rows.map((row: { memory_id: string }) => row.memory_id)).toEqual([second, first]);
  });

  test("memories with the most photos, the longest descriptions and the longest notes page within the read limits", async () => {
    const t = newTest({ enforceLimits: true });
    const couple = await newCouple(t);
    const description = "😀".repeat(2000);
    const note = "😀".repeat(4000);
    const ids: string[] = [];
    for (let m = 0; m < 5; m += 1) {
      const memoryId = newUuid();
      ids.push(memoryId);
      const at = new Date(Date.now() + m * 1000).toISOString();
      await t.run(async (ctx) => {
        await ctx.db.insert("memories", {
          id: memoryId, couple_id: couple.coupleId, title: "😀".repeat(160), memory_date: "2026-10-01",
          created_by_user_id: couple.first.userId, last_edited_by_user_id: couple.first.userId,
          revision: 1, moderation_status: "visible", created_at: at, updated_at: at,
        });
        for (const user of [couple.first, couple.second]) {
          await ctx.db.insert("memory_notes", {
            id: newUuid(), memory_id: memoryId, user_id: user.userId, body: note, revision: 1,
            moderation_status: "visible", created_at: at, updated_at: at,
          });
        }
        for (let index = 0; index < 500; index += 1) {
          const linkId = newUuid();
          const assetId = newUuid();
          await ctx.db.insert("media_assets", {
            id: assetId, owner_user_id: couple.first.userId, couple_id: couple.coupleId,
            reserved_parent_kind: "memory_media", reserved_parent_id: linkId, reserved_by_client_operation_id: newUuid(),
            bucket: "couple-media", storage_path: `couple/${assetId}.jpg`, media_type: "image", upload_purpose: "memory_photo",
            expected_media_type: "image", expected_bucket: "couple-media", mime_type: "image/jpeg", byte_size: 10,
            upload_status: "finalized", upload_expires_at: at, upload_finalized_at: at, moderation_status: "visible",
            storage_delete_status: "none", storage_delete_attempts: 0, accessibility_text: description, created_at: at, updated_at: at,
          });
          await ctx.db.insert("memory_media", {
            id: linkId, memory_id: memoryId, media_asset_id: assetId, owner_user_id: couple.first.userId,
            sort_order: index, moderation_status: "visible", created_at: at, updated_at: at,
          });
        }
      });
    }

    const seen: string[] = [];
    let cursor: Record<string, unknown> = {};
    for (let pages = 0; pages < 10; pages += 1) {
      const page: { memory_id: string; sync_updated_at: string; memory_media_states: { accessibility_text: string | null }[] }[] =
        await getMemories(couple.second, { ...cursor, p_limit: 200 });
      if (page.length === 0) break;
      expect(page.length).toBeLessThan(ids.length);
      for (const row of page) expect(row.memory_media_states.every((state) => state.accessibility_text === description)).toBe(true);
      seen.push(...page.map((row) => row.memory_id));
      const last = page[page.length - 1];
      cursor = { p_updated_after: last.sync_updated_at, p_cursor_memory_id: last.memory_id };
    }
    expect(seen).toEqual(ids);
  }, 180_000);

  test("rejects a limit outside 1 to 200", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    for (const limit of [0, 201]) {
      expect(await failure(getMemories(couple.first, { p_limit: limit }))).toEqual({
        code: "23514",
        message: "memory read limit is out of range",
      });
    }
  });

  test("get_memory reads one memory of the couple and hides other couples' memories", async () => {
    const t = newTest();
    const firstCouple = await newCouple(t);
    const otherCouple = await newCouple(t);
    const memoryId = await createMemory(firstCouple.first, { p_title: "Train ride" });

    const found = await firstCouple.second.as.query(api.memories.get_memory, { p_memory_id: memoryId });
    expect(found).toMatchObject({ memory_id: memoryId });
    expect(unsealed(found!.title)).toBe("Train ride");

    const foreign = await otherCouple.first.as.query(api.memories.get_memory, { p_memory_id: memoryId });
    expect(foreign).toBeNull();
  });
});

const bryggen = { name: "Bryggen", latitude: 60.3975, longitude: 5.3245, city: "Bergen", country_code: "NO" };

describe("memory places", () => {
  type Place = { name: string; latitude: number; longitude: number; city?: string | null; country_code?: string | null };
  const setPlace = (user: TestUser, memoryId: string, place: Place | null) =>
    user.as.mutation(api.memories.set_memory_place, { ...op(), p_memory_id: memoryId, p_place: place as never });

  test("either partner sets and clears the place without a revision bump", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const memoryId = await createMemory(couple.first);
    tick();
    const rows = await setPlace(couple.second, memoryId, bryggen);
    expect(rows).toEqual([{ memory_id: memoryId, revision: 1, updated_at: new Date().toISOString() }]);
    expect(await memoryRow(t, memoryId)).toMatchObject({
      place: bryggen,
      revision: 1,
      last_edited_by_user_id: couple.second.userId,
      updated_at: new Date().toISOString(),
    });

    tick();
    await setPlace(couple.first, memoryId, null);
    const cleared = await memoryRow(t, memoryId);
    expect(cleared?.place).toBeUndefined();
    expect(cleared?.revision).toBe(1);
    expect(cleared?.updated_at).toBe(new Date().toISOString());
  });

  test("a place change does not conflict with a title edit", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const memoryId = await createMemory(couple.first);
    await setPlace(couple.second, memoryId, bryggen);
    await couple.first.as.mutation(api.memories.update_memory, {
      ...op(),
      p_memory_id: memoryId,
      p_expected_revision: 1,
      p_title: "Rain all weekend",
      p_memory_date: "2026-10-01",
    });
    expect(await memoryRow(t, memoryId)).toMatchObject({ title: "Rain all weekend", place: bryggen, revision: 2 });
  });

  test("a replay with a different place is refused", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const memoryId = await createMemory(couple.first);
    const args = { ...op(), p_memory_id: memoryId, p_place: bryggen as never };
    await couple.first.as.mutation(api.memories.set_memory_place, args);
    await couple.first.as.mutation(api.memories.set_memory_place, args);
    expect(
      await failure(couple.first.as.mutation(api.memories.set_memory_place, { ...args, p_place: { ...bryggen, name: "Fløyen" } as never })),
    ).toEqual({ code: "23505", message: "client operation replay hash mismatch" });
  });

  test("refuses a plain place, and a place sealed for another memory, operation or size", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const memoryId = await createMemory(couple.first);
    const refused = { code: "42501", message: "verified encryption required" };
    const operation = op();
    const revision = operation.p_client_operation_id;
    const send = (p_place: string) =>
      failure(couple.first.rawAs.mutation(api.memories.set_memory_place, { ...operation, p_memory_id: memoryId, p_place }));
    const seal = (object: string, rev: string, text: string) => couple.first.seal("memory_place", object, rev, text);
    expect(await send(JSON.stringify(bryggen))).toEqual(refused);
    expect(await send(await seal(newUuid(), revision, JSON.stringify(bryggen)))).toEqual(refused);
    expect(await send(await seal(memoryId, newUuid(), JSON.stringify(bryggen)))).toEqual(refused);
    expect(await send(await seal(memoryId, revision, "x".repeat(1_025)))).toEqual(refused);
    expect((await memoryRow(t, memoryId))?.place).toBeUndefined();
  });

  test("a deleted memory hides its place and refuses a new one", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const memoryId = await createMemory(couple.first, { p_place: bryggen });
    await couple.first.as.mutation(api.memories.hide_memory, { ...op(), p_memory_id: memoryId, p_expected_revision: 1 });
    const [row] = await getMemories(couple.second);
    expect(row.place).toBeNull();
    expect(await failure(setPlace(couple.second, memoryId, bryggen))).toEqual({
      code: "42501",
      message: "active entitled memory access is required",
    });
  });
});

describe("access", () => {
  type Caller = { name: string; user: (couple: TestCouple, t: TestConvex) => Promise<TestUser> };
  const callers: Caller[] = [
    { name: "a stranger", user: async (_couple, t) => await createSignedInUser(t) },
    {
      name: "a former partner who left",
      user: async (couple, t) => {
        await endCouple(t, couple.coupleId, couple.first.userId);
        return couple.first;
      },
    },
    {
      name: "the partner of someone who left",
      user: async (couple, t) => {
        await endCouple(t, couple.coupleId, couple.first.userId);
        return couple.second;
      },
    },
  ];

  test.each(callers)("$name cannot read or change memories", async ({ user }) => {
    const t = newTest();
    const couple = await newCouple(t);
    const memoryId = await createMemory(couple.first);
    const photoAsset = await uploadAsset(t, couple.first, photo(couple.coupleId));
    const caller = await user(couple, t);
    const memoryDenied = { code: "42501", message: "active entitled memory access is required" };
    const denied = { code: "42501", message: "active entitled couple access is required" };

    // What is sealed for the couple is refused before the memory is looked up.
    expect(
      await failure(caller.as.mutation(api.memories.update_memory, { ...op(), p_memory_id: memoryId, p_expected_revision: 1, p_title: "x", p_memory_date: "2026-10-01" })),
    ).toEqual(denied);
    expect(
      await failure(caller.as.mutation(api.memories.hide_memory, { ...op(), p_memory_id: memoryId, p_expected_revision: 1 })),
    ).toEqual(memoryDenied);
    expect(
      await failure(caller.as.mutation(api.memories.upsert_memory_note, { ...op(), p_memory_id: memoryId, p_expected_revision: null, p_body: "x" })),
    ).toEqual(denied);
    expect(
      await failure(caller.as.mutation(api.memories.delete_memory_note, { ...op(), p_memory_id: memoryId, p_expected_revision: 1 })),
    ).toEqual(memoryDenied);
    expect(
      await failure(caller.as.mutation(api.memories.attach_memory_media, { ...op(), p_memory_id: memoryId, p_media_asset_ids: [photoAsset.assetId] })),
    ).toEqual(memoryDenied);
    expect(
      await failure(caller.as.mutation(api.memories.set_memory_place, { ...op(), p_memory_id: memoryId, p_place: JSON.stringify(bryggen) })),
    ).toEqual(denied);
    expect(await failure(getMemories(caller))).toEqual(denied);
    expect(await failure(newMemory(caller).call())).toEqual(denied);
    expect((await memoryRow(t, memoryId))?.revision).toBe(1);
    expect(await t.run((ctx) => ctx.db.query("memory_notes").collect())).toHaveLength(1);
  });

  test("an unentitled couple cannot use memories", async () => {
    const t = newTest();
    const couple = await newCouple(t, { entitled: false });
    const denied = { code: "42501", message: "active entitled couple access is required" };
    expect(await failure(newMemory(couple.first).call())).toEqual(denied);
    expect(await failure(getMemories(couple.second))).toEqual(denied);

    await t.run(async (ctx) => {
      const now = new Date().toISOString();
      await ctx.db.insert("memories", {
        id: "00000000-0000-4000-8000-000000000001",
        couple_id: couple.coupleId,
        title: "Old",
        memory_date: "2026-01-01",
        created_by_user_id: couple.first.userId,
        last_edited_by_user_id: couple.first.userId,
        revision: 1,
        moderation_status: "visible",
        created_at: now,
        updated_at: now,
      });
    });
    expect(
      await failure(
        couple.second.as.mutation(api.memories.hide_memory, { ...op(), p_memory_id: "00000000-0000-4000-8000-000000000001", p_expected_revision: 1 }),
      ),
    ).toEqual({ code: "42501", message: "active entitled memory access is required" });
  });

  test("a hidden memory cannot be edited by anyone", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const memoryId = await createMemory(couple.first);
    await t.run(async (ctx) => {
      const memory = await ctx.db.query("memories").first();
      await ctx.db.patch(memory!._id, { moderation_status: "hidden" });
    });
    expect(
      await failure(
        couple.first.as.mutation(api.memories.update_memory, { ...op(), p_memory_id: memoryId, p_expected_revision: 1, p_title: "x", p_memory_date: "2026-10-01" }),
      ),
    ).toEqual({ code: "42501", message: "active entitled memory access is required" });
  });
});

test("photo descriptions persist, are separately readable, and only their author can edit", async () => {
  const t = newTest();
  const couple = await newCouple(t);
  const outsider = await createSignedInUser(t);
  const uploaded = await uploadAsset(t, couple.first, photo(couple.coupleId));
  const memoryId = await createMemory(couple.first, { p_media_asset_ids: [uploaded.assetId] });
  const change = { p_memory_id: memoryId, p_expected_revision: 1, p_title: "Beach weekend",
    p_memory_date: "2026-10-01", p_photo_descriptions: [{ media_asset_id: uploaded.assetId, text: "Two red mugs on sand" }] };
  for (const user of [couple.second, outsider]) {
    expect((await failure(user.as.mutation(api.memories.update_memory, { ...change, ...op() }))).code).toBe("42501");
  }
  expect((await failure(outsider.as.query(api.memories.get_memories, {}))).code).toBe("42501");
  await couple.first.as.mutation(api.memories.update_memory, { ...change, ...op() });
  for (const user of [couple.first, couple.second]) {
    const rows = await getMemories(user);
    expect(rows[0]?.memory_media_states[0]?.accessibility_text).toBe("Two red mugs on sand");
    expect(rows[0]?.own_note_body ?? rows[0]?.partner_note_body).toBe("Warm sand");
  }
  await couple.first.as.mutation(api.memories.update_memory, { ...change, p_expected_revision: 2,
    p_photo_descriptions: [{ media_asset_id: uploaded.assetId, text: "" }], ...op() });
  expect((await getMemories(couple.second))[0]?.memory_media_states[0]?.accessibility_text).toBeNull();
});

test("photo descriptions must name each photo once and no more than a memory holds", async () => {
  const t = newTest();
  const couple = await newCouple(t);
  const uploaded = await uploadAsset(t, couple.first, photo(couple.coupleId));
  const memoryId = await createMemory(couple.first, { p_media_asset_ids: [uploaded.assetId] });
  const update = (descriptions: { media_asset_id: string; text: string }[]) =>
    failure(couple.first.as.mutation(api.memories.update_memory, { ...op(), p_memory_id: memoryId, p_expected_revision: 1,
      p_title: "Beach", p_memory_date: "2026-10-01", p_photo_descriptions: descriptions }));
  const one = { media_asset_id: uploaded.assetId, text: "x".repeat(2_000) };
  expect(await update([one, { ...one, media_asset_id: uploaded.assetId.toUpperCase() }])).toEqual({
    code: "23514", message: "photo descriptions must name each photo once",
  });
  expect(await update(Array.from({ length: 501 }, () => ({ media_asset_id: newUuid(), text: "" })))).toEqual({
    code: "23514", message: "too many photo descriptions",
  });
});

describe("memories of a call", () => {
  const startCall = async (couple: TestCouple) => {
    const callId = newUuid();
    await couple.first.as.mutation(api.calls.start_call, { p_call_id: callId, p_device_id: newUuid(), p_video: false });
    return callId;
  };
  /** A Live Photo from the call, as the app sends one: the still and its clip for the same row. */
  const callPhoto = async (t: TestConvex, user: TestUser, coupleId: string, memoryId: string, callId: string) => {
    const still = await uploadAsset(t, user, photo(coupleId));
    const motion = await uploadAsset(t, user, { ...video(coupleId), parentId: still.parentId, durationMs: 3000 });
    return await user.as.mutation(api.memories.create_memory, {
      ...op(),
      p_memory_id: memoryId,
      p_title: "Video call",
      p_memory_date: "2026-10-10",
      p_note_body: null,
      p_media_asset_ids: [still.assetId],
      p_motion_asset_ids: [motion.assetId],
      p_call_id: callId,
    });
  };

  test("both partners' photos of a call make one memory, with no memory push", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    await addDevice(t, couple.second.userId);
    const callId = await startCall(couple);
    const memoryId = newUuid();

    expect(await callPhoto(t, couple.first, couple.coupleId, memoryId, callId)).toBe(memoryId);
    expect(await callPhoto(t, couple.second, couple.coupleId, memoryId, callId)).toBe(memoryId);
    expect(await callPhoto(t, couple.second, couple.coupleId, newUuid(), callId)).toBe(memoryId);

    const [row] = await getMemories(couple.first);
    expect(row.memory_id).toBe(memoryId);
    expect(row.media_asset_ids).toHaveLength(3);
    // Each partner's photo keeps its own clip in the shared memory.
    expect(row.memory_media_states.map((state: { motion_media_asset_id: string | null }) => state.motion_media_asset_id))
      .not.toContain(null);
    expect(await outbox(t)).toEqual([]);
  });

  test("a call back within an hour keeps the earlier call's memory, and a call hours later makes its own", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const call = async (minutes: number) => {
      const callId = await startCall(couple);
      await couple.second.as.mutation(api.calls.answer_call, { p_call_id: callId, p_device_id: newUuid() });
      const memoryId = await callPhoto(t, couple.first, couple.coupleId, newUuid(), callId);
      tick(minutes * 60);
      await couple.first.as.mutation(api.calls.end_call, { p_call_id: callId });
      return memoryId;
    };
    const missedCall = async () => {
      const callId = await startCall(couple);
      await couple.first.as.mutation(api.calls.end_call, { p_call_id: callId });
    };

    const first = await call(20);
    tick(40 * 60);
    await missedCall();
    tick(10 * 60);
    expect(await call(30), "a call back 50 minutes later").toBe(first);
    tick(45 * 60);
    // The first call ended more than an hour ago, and the call back in between keeps the chain.
    expect(await call(5), "a third call 45 minutes after the second").toBe(first);
    tick(3 * 60 * 60);
    const later = await call(10);
    expect(later, "a call three hours later").not.toBe(first);

    const rows = await getMemories(couple.second);
    expect(rows.map((row) => [row.memory_id, row.media_asset_ids.length])).toEqual(
      expect.arrayContaining([
        [first, 3],
        [later, 1],
      ]),
    );
  });

  test("a photo that reaches the server after its call back's joins the call back's memory", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const answered = async () => {
      const callId = await startCall(couple);
      await couple.second.as.mutation(api.calls.answer_call, { p_call_id: callId, p_device_id: newUuid() });
      return callId;
    };
    const first = await answered();
    tick(10 * 60);
    await couple.first.as.mutation(api.calls.end_call, { p_call_id: first });
    tick(20 * 60);
    const callBack = await answered();
    const callBackMemory = await callPhoto(t, couple.second, couple.coupleId, newUuid(), callBack);

    // The first call's photo waited on the other phone and arrives while the call back runs, and after it.
    expect(await callPhoto(t, couple.first, couple.coupleId, newUuid(), first)).toBe(callBackMemory);
    tick(5 * 60);
    await couple.first.as.mutation(api.calls.end_call, { p_call_id: callBack });
    expect(await callPhoto(t, couple.first, couple.coupleId, newUuid(), first)).toBe(callBackMemory);
    expect(await getMemories(couple.first)).toHaveLength(1);
  });

  test("a call whose memory was deleted gets a new memory under a new id", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const callId = await startCall(couple);
    const memoryId = newUuid();
    await callPhoto(t, couple.first, couple.coupleId, memoryId, callId);
    await couple.first.as.mutation(api.memories.hide_memory, { ...op(), p_memory_id: memoryId, p_expected_revision: 1 });

    const next = await callPhoto(t, couple.second, couple.coupleId, memoryId, callId);
    expect(next).not.toBe(memoryId);
    expect((await getMemories(couple.first)).find((memory) => memory.memory_id === next)?.media_asset_ids).toHaveLength(1);
  });

  test("refuses a call of another couple, a note, and someone outside the couple or without access", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const callId = await startCall(couple);
    const stranger = await newCouple(t);
    const loner = await createSignedInUser(t, { name: "Loner" });
    const unentitled = await newCouple(t, { entitled: false });

    expect(await failure(newMemory(stranger.first, { p_call_id: callId }).call())).toMatchObject({ code: "22023" });
    expect(await failure(callPhoto(t, stranger.first, stranger.coupleId, newUuid(), callId))).toEqual({
      code: "42501",
      message: "call belongs to another couple",
    });
    const photoOnly = { p_call_id: callId, p_note_body: null, p_media_asset_ids: [newUuid()] };
    expect(await failure(newMemory(loner, photoOnly).call())).toMatchObject({ code: "42501" });
    expect(await failure(newMemory(unentitled.first, photoOnly).call())).toMatchObject({ code: "42501" });
    expect(await t.run((ctx) => ctx.db.query("memories").collect())).toEqual([]);
  });
});

describe("memories for a visit", () => {
  const planVisit = async (couple: TestCouple) => {
    const visitId = newUuid();
    await couple.first.as.mutation(api.visits.save_visit, {
      ...op(), p_visit_id: visitId, p_start_date: "2026-10-01", p_end_date: "2026-10-05",
    });
    return visitId;
  };
  const photos = async (t: TestConvex, user: TestUser, coupleId: string, count: number) => {
    const ids = [];
    for (let i = 0; i < count; i += 1) ids.push((await uploadAsset(t, user, photo(coupleId))).assetId);
    return ids;
  };
  const memories = (t: TestConvex) => t.run((ctx) => ctx.db.query("memories").collect());

  test("links the memory to the visit, and get_memories says which visit", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const visitId = await planVisit(couple);
    const memoryId = await createMemory(couple.first, { p_visit_id: visitId.toUpperCase() });
    const [row] = await getMemories(couple.second);
    expect(row).toMatchObject({ memory_id: memoryId, visit_id: visitId });
    await createMemory(couple.first);
    expect((await getMemories(couple.first)).map((memory) => memory.visit_id)).toContain(null);
  });

  test("refuses a visit of another couple, and someone outside the couple or without access", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const visitId = await planVisit(couple);
    const stranger = await newCouple(t);
    const loner = await createSignedInUser(t, { name: "Loner" });
    const unentitled = await newCouple(t, { entitled: false });

    expect(await failure(newMemory(stranger.first, { p_visit_id: visitId }).call())).toEqual({
      code: "42501",
      message: "visit belongs to another couple",
    });
    expect(await failure(newMemory(loner, { p_visit_id: visitId }).call())).toMatchObject({ code: "42501" });
    expect(await failure(newMemory(unentitled.first, { p_visit_id: visitId }).call())).toMatchObject({ code: "42501" });
    expect(await memories(t)).toEqual([]);
  });

  test("a second memory for the visit joins the first with the partner's photos, and the phone reseals the words", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const visitId = await planVisit(couple);
    const mine = await photos(t, couple.first, couple.coupleId, 2);
    const theirs = await photos(t, couple.second, couple.coupleId, 2);
    const first = await createMemory(couple.first, {
      p_visit_id: visitId, p_note_body: null, p_media_asset_ids: mine,
    });
    const second = newMemory(couple.second, {
      p_visit_id: visitId, p_title: "Oslo days", p_note_body: "Best ramen", p_media_asset_ids: theirs,
      p_place: { name: "Bryggen", latitude: 60.397, longitude: 5.324 },
    });

    expect(await second.call()).toBe(first);
    expect(await second.call()).toBe(first);
    expect(await memories(t)).toHaveLength(1);
    const [row] = await getMemories(couple.first);
    // The server cannot read a sealed title or note, so it keeps the first memory's words and adds none.
    expect(row).toMatchObject({ memory_id: first, title: "Beach weekend", partner_note_body: null, place: null });
    expect([...row.media_asset_ids].sort()).toEqual([...mine, ...theirs].sort());
  });

  test.each([false, true])("photos that joined a memory make no other one once the receipt is gone (deleted since: %s)", async (isDeleted) => {
    const t = newTest();
    const couple = await newCouple(t);
    const visitId = await planVisit(couple);
    const first = await createMemory(couple.first, { p_visit_id: visitId });
    const joining = newMemory(couple.second, {
      p_visit_id: visitId, p_media_asset_ids: await photos(t, couple.second, couple.coupleId, 1),
    });
    expect(await joining.call()).toBe(first);
    if (isDeleted) {
      await couple.first.as.mutation(api.memories.hide_memory, {
        ...op(), p_memory_id: first, p_expected_revision: (await memoryRow(t, first))!.revision,
      });
    }

    // The phone sends a new memory again however old it is, also when the first answer was lost.
    await t.run(async (ctx) => {
      for (const row of await ctx.db.query("client_operations").collect()) await ctx.db.delete(row._id);
    });
    await expect(joining.call()).rejects.toThrow();
    expect((await memories(t)).map((memory) => memory.id)).toEqual([first]);
  });

  test("a second memory that doesn't fit is saved on its own for the visit", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const visitId = await planVisit(couple);
    const first = await createMemory(couple.first, { p_visit_id: visitId });
    const sameAuthor = newMemory(couple.first, { p_visit_id: visitId, p_note_body: "Another note" });
    expect(await sameAuthor.call()).toBe(sameAuthor.memoryId);
    const manyPhotos = newMemory(couple.second, {
      p_visit_id: visitId, p_note_body: null, p_media_asset_ids: await photos(t, couple.second, couple.coupleId, 6),
    });
    expect(await manyPhotos.call()).toBe(first);

    const rows = await memories(t);
    expect(rows.map((memory) => [memory.id, memory.visit_id])).toEqual(
      expect.arrayContaining([[first, visitId], [sameAuthor.memoryId, visitId]]),
    );
  });

  test("a deleted visit, or one whose save hasn't arrived, still gets the memory", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const visitId = await planVisit(couple);
    await couple.second.as.mutation(api.visits.delete_visit, { ...op(), p_visit_id: visitId });
    const unsaved = newUuid();

    const forDeleted = await createMemory(couple.first, { p_visit_id: visitId });
    const forUnsaved = await createMemory(couple.first, { p_visit_id: unsaved });
    expect((await memoryRow(t, forDeleted))?.visit_id).toBe(visitId);
    expect((await memoryRow(t, forUnsaved))?.visit_id).toBe(unsaved);
  });
});

  test("attach_memory_media stores p_call_id on memory_media and refuses another couple's call or outsider", async () => {
    const t = newTest();
    const couple = await newCouple(t);
    const other = await newCouple(t);
    const stranger = await createSignedInUser(t);
    const ownCall = newUuid();
    await couple.first.as.mutation(api.calls.start_call, { p_call_id: ownCall, p_device_id: newUuid(), p_video: true });
    const otherCall = newUuid();
    await other.first.as.mutation(api.calls.start_call, { p_call_id: otherCall, p_device_id: newUuid(), p_video: true });

    const firstPhoto = await uploadAsset(t, couple.first, photo(couple.coupleId));
    const memoryId = await createMemory(couple.first, {
      p_note_body: null,
      p_media_asset_ids: [firstPhoto.assetId],
      p_call_id: ownCall,
    });
    const secondPhoto = await uploadAsset(t, couple.second, photo(couple.coupleId));
    const attachArgs = {
      ...op(),
      p_memory_id: memoryId,
      p_media_asset_ids: [secondPhoto.assetId],
      p_call_id: ownCall.toUpperCase(),
    };
    const [attachedId] = await couple.second.as.mutation(api.memories.attach_memory_media, attachArgs);
    expect(await couple.second.as.mutation(api.memories.attach_memory_media, attachArgs)).toEqual([attachedId]);

    const mediaRows = await t.run((ctx) =>
      ctx.db.query("memory_media").withIndex("by_call_id_created_at", (q) => q.eq("call_id", ownCall)).collect(),
    );
    expect(mediaRows.map((row) => row.media_asset_id)).toEqual([firstPhoto.assetId, secondPhoto.assetId]);

    const thirdPhoto = await uploadAsset(t, couple.first, photo(couple.coupleId));
    expect(
      await failure(
        couple.first.as.mutation(api.memories.attach_memory_media, {
          ...op(),
          p_memory_id: memoryId,
          p_media_asset_ids: [thirdPhoto.assetId],
          p_call_id: otherCall,
        }),
      ),
    ).toEqual({ code: "42501", message: "call belongs to another couple" });

    // Refuses an ended call of another couple too.
    await other.first.as.mutation(api.calls.end_call, { p_call_id: otherCall });
    expect(
      await failure(
        couple.first.as.mutation(api.memories.attach_memory_media, {
          ...op(),
          p_memory_id: memoryId,
          p_media_asset_ids: [thirdPhoto.assetId],
          p_call_id: otherCall,
        }),
      ),
    ).toEqual({ code: "42501", message: "call belongs to another couple" });

    expect(
      await failure(
        stranger.as.mutation(api.memories.attach_memory_media, {
          ...op(),
          p_memory_id: memoryId,
          p_media_asset_ids: [thirdPhoto.assetId],
          p_call_id: ownCall,
        }),
      ),
    ).toMatchObject({ code: "42501" });
  });

  test("edits to a memory share one hourly budget and an empty one changes nothing", async () => {
  const t = newTest();
  const couple = await newCouple(t);
  const memoryId = await createMemory(couple.first);
  await t.run(async (ctx) => {
    const key = { key: couple.first.userId };
    const count = Math.floor(await rateLimitValue(ctx, "contentEdit", key.key));
    expect((await rateLimiter.limit(ctx, "contentEdit", { ...key, count })).ok).toBe(true);
  });
  expect(await failure(couple.first.as.mutation(api.memories.update_memory, { ...op(), p_memory_id: memoryId,
    p_expected_revision: 1, p_title: "Renamed", p_memory_date: "2026-10-01" }))).toEqual({
    code: "53300", message: "too many requests: contentEdit",
  });
  expect((await memoryRow(t, memoryId))?.revision).toBe(1);
});
