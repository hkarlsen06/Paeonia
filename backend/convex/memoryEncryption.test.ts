import { describe, expect, test } from "vitest";
import { api } from "./_generated/api";
import { encryptedPair } from "./encryption.testHelpers";
import { getByUuid } from "./lib/db";
import { newUuid } from "./lib/ids";
import { nowIso } from "./lib/time";
import { op } from "./media.testing";
import { protectedUpload } from "./mediaEncryption.testing";

// Encrypted memories, notes, places, countdowns, visits, the together list and call plans. Each test
// sends distinct canaries and then reads every row the write could have touched.

type Pair = Awaited<ReturnType<typeof encryptedPair>>;

const place = (name: string) => JSON.stringify({ name, latitude: 59.91, longitude: 10.75, city: "Oslo", country_code: "NO" });
const tomorrow = () => new Date(Date.now() + 86_400_000).toISOString().slice(0, 10);

/** Every table a package C write touches, plus the queues that could hold a copy. */
async function everything(t: Pair["t"]) {
  return await t.run(async (ctx) => Promise.all([
    ctx.db.query("memories").collect(), ctx.db.query("memory_notes").collect(), ctx.db.query("countdowns").collect(),
    ctx.db.query("visits").collect(), ctx.db.query("together_list_items").collect(), ctx.db.query("call_plans").collect(),
    ctx.db.query("client_operations").collect(), ctx.db.query("notification_outbox").collect(),
    ctx.db.query("couple_activity_events").collect(), ctx.db.system.query("_scheduled_functions").collect(),
  ]));
}

async function newMemory(pair: Pair, marker: string) {
  const { alice } = pair;
  const memoryId = newUuid();
  const operation = op();
  const revision = operation.p_client_operation_id;
  const args = {
    ...operation,
    p_memory_id: memoryId,
    p_memory_date: "2026-06-01",
    p_title: await alice.seal("memory_title", memoryId, revision, `title-${marker}`),
    p_note_body: await alice.seal("memory_note", memoryId, revision, `note-${marker}`),
    p_place: await alice.seal("memory_place", memoryId, revision, place(`place-${marker}`)),
  };
  return { memoryId, revision, args, create: () => alice.as.mutation(api.memories.create_memory, args) };
}

describe("encrypted memories", () => {
  test("a replacement call photo uses the signed operation id when the shared memory was hidden", async () => {
    const pair = await encryptedPair();
    const { alice, bob } = pair;
    const id = newUuid();
    const callId = newUuid();
    await alice.as.mutation(api.calls.start_call, { p_call_id: callId, p_device_id: newUuid(), p_video: true });
    async function addPhoto() {
      const image = await protectedUpload(pair, { purpose: "memory_photo", kind: "memory_media" });
      await image.finish();
      const write = op();
      const revision = write.p_client_operation_id;
      const title = await alice.seal("memory_title", id, revision, "Call");
      const submit = () => alice.as.mutation(api.memories.create_memory, {
        ...write, p_memory_id: id, p_memory_date: "2026-06-01", p_title: title,
        p_media_asset_ids: [image.assetId], p_call_id: callId,
      });
      return { result: await submit(), submit, title, revision };
    }
    expect((await addPhoto()).result).toBe(id);
    await alice.as.mutation(api.memories.hide_memory, { ...op(), p_memory_id: id, p_expected_revision: 1 });
    const replacement = await addPhoto();
    expect(replacement.result).toBe(replacement.revision);
    expect(await replacement.submit()).toBe(replacement.result);
    const rows = await bob.as.query(api.memories.get_memories, {});
    expect(rows.find(row => row.memory_id === replacement.result)).toMatchObject({
      title: replacement.title, title_object: id, title_revision: replacement.revision,
    });
  });

  test("store and serve only envelopes with their bindings, and replay without a second row", async () => {
    const pair = await encryptedPair();
    const { t, alice, bob } = pair;
    const marker = newUuid();
    const memory = await newMemory(pair, marker);
    expect(await memory.create()).toBe(memory.memoryId);
    expect(await memory.create()).toBe(memory.memoryId);

    const [row] = await bob.as.query(api.memories.get_memories, {});
    expect(row).toMatchObject({
      title: memory.args.p_title, title_revision: memory.revision, title_object: null,
      place: null, sealed_place: memory.args.p_place, place_revision: memory.revision,
      partner_note_body: memory.args.p_note_body, partner_note_body_revision: memory.revision,
      partner_note_user_id: alice.userId,
    });
    const stored = await everything(t);
    expect(stored[0]).toHaveLength(1);
    expect(stored[1]).toHaveLength(1);
    expect(stored[0][0].place).toBeUndefined();
    expect(JSON.stringify([row, stored])).not.toContain(marker);
  });

  test("refuse plaintext, another row's envelope, a wrong kind or revision, a partner's signature and a revoked device", async () => {
    const pair = await encryptedPair();
    const { t, alice, bob } = pair;
    const memory = await newMemory(pair, "x");
    const send = (change: Record<string, unknown>) =>
      alice.as.mutation(api.memories.create_memory, { ...memory.args, ...change });
    const other = newUuid();
    for (const change of [
      { p_title: "readable title" },
      { p_note_body: "readable note" },
      { p_place: { name: "Oslo", latitude: 59.91, longitude: 10.75 } },
      { p_title: await alice.seal("memory_title", other, memory.revision, "t") },
      { p_title: await alice.seal("memory_note", memory.memoryId, memory.revision, "t") },
      { p_title: await alice.seal("memory_title", memory.memoryId, newUuid(), "t") },
      { p_title: await alice.seal("memory_title", memory.memoryId, memory.revision, "t", "p") },
      { p_title: await bob.seal("memory_title", memory.memoryId, memory.revision, "t") },
      { p_title: await alice.seal("memory_title", memory.memoryId, memory.revision, "x".repeat(641)) },
      { p_place: await alice.seal("memory_title", memory.memoryId, memory.revision, place("p")) },
    ]) {
      await expect(send(change)).rejects.toThrow();
    }
    await t.run(async (ctx) => {
      const device = await getByUuid(ctx, "encryption_devices", alice.deviceId);
      await ctx.db.patch(device!._id, { revoked_at: nowIso() });
    });
    await expect(memory.create()).rejects.toThrow();
    expect(await t.run((ctx) => ctx.db.query("memories").collect())).toEqual([]);
  });

  test("edits, places, notes and photo descriptions take envelopes for their own operation only", async () => {
    const pair = await encryptedPair();
    const { t, alice, bob } = pair;
    const memory = await newMemory(pair, "first");
    await memory.create();
    const marker = newUuid();

    const edit = op();
    const title = await bob.seal("memory_title", memory.memoryId, edit.p_client_operation_id, `edit-${marker}`);
    const update = (p_title: string) => bob.as.mutation(api.memories.update_memory, {
      ...edit, p_memory_id: memory.memoryId, p_expected_revision: 1, p_title, p_memory_date: "2026-06-02",
    });
    await expect(update("plain edit")).rejects.toThrow();
    await expect(update(memory.args.p_title)).rejects.toThrow();
    await update(title);

    const move = op();
    const sealedPlace = await bob.seal("memory_place", memory.memoryId, move.p_client_operation_id, place(`moved-${marker}`));
    const setPlace = (p_place: unknown) =>
      bob.as.mutation(api.memories.set_memory_place, { ...move, p_memory_id: memory.memoryId, p_place: p_place as string });
    await expect(setPlace({ name: "Bergen", latitude: 60.39, longitude: 5.32 })).rejects.toThrow();
    await setPlace(sealedPlace);

    const write = op();
    const note = await bob.seal("memory_note", memory.memoryId, write.p_client_operation_id, `bob-${marker}`);
    const upsert = (p_body: string) => bob.as.mutation(api.memories.upsert_memory_note, {
      ...write, p_memory_id: memory.memoryId, p_expected_revision: 0, p_body,
    });
    await expect(upsert("plain note")).rejects.toThrow();
    await expect(upsert(await bob.seal("memory_note", newUuid(), write.p_client_operation_id, "moved"))).rejects.toThrow();
    await upsert(note);

    const [row] = await alice.as.query(api.memories.get_memories, {});
    expect(row).toMatchObject({
      title, title_revision: edit.p_client_operation_id, sealed_place: sealedPlace,
      place_revision: move.p_client_operation_id, place: null,
      own_note_body_revision: memory.revision, partner_note_body: note,
      partner_note_body_revision: write.p_client_operation_id,
    });
    expect(JSON.stringify([row, await everything(t)])).not.toContain(marker);

    const cleared = op();
    await bob.as.mutation(api.memories.set_memory_place, { ...cleared, p_memory_id: memory.memoryId, p_place: null });
    const [after] = await alice.as.query(api.memories.get_memories, {});
    expect(after.place).toBeNull();
    expect(after).not.toHaveProperty("sealed_place");
  });

  test("a visit's second memory joins with its photos only, so no envelope lands on another memory", async () => {
    const pair = await encryptedPair();
    const { t, bob } = pair;
    const visitId = newUuid();
    const first = await newMemory(pair, "a");
    await pair.alice.as.mutation(api.memories.create_memory, { ...first.args, p_visit_id: visitId });
    const memoryId = newUuid();
    const operation = op();
    const revision = operation.p_client_operation_id;
    const joined = await bob.as.mutation(api.memories.create_memory, {
      ...operation, p_memory_id: memoryId, p_memory_date: "2026-06-01", p_visit_id: visitId,
      p_title: await bob.seal("memory_title", memoryId, revision, "bob title"),
      p_note_body: await bob.seal("memory_note", memoryId, revision, "bob note"),
      p_place: await bob.seal("memory_place", memoryId, revision, place("bob place")),
    });
    expect(joined).toBe(first.memoryId);
    const [memories, notes] = await everything(t);
    expect(memories).toHaveLength(1);
    expect(memories[0].sealed_place).toBe(first.args.p_place);
    expect(notes.map((note) => note.user_id)).toEqual([pair.alice.userId]);
  });
});

describe("encrypted plans", () => {
  test("countdown titles are envelopes and the reminder date stays", async () => {
    const { t, alice, bob } = await encryptedPair();
    const id = newUuid();
    const operation = op();
    const marker = newUuid();
    const p_title = await alice.seal("countdown_title", id, operation.p_client_operation_id, `trip-${marker}`);
    const save = (title: string) => alice.as.mutation(api.countdowns.save_countdown, {
      ...operation, p_countdown_id: id, p_title: title, p_target_date: tomorrow(), p_repeats: null,
    });
    await expect(save("Trip to Bergen")).rejects.toThrow();
    await expect(save(await alice.seal("countdown_title", newUuid(), operation.p_client_operation_id, "x"))).rejects.toThrow();
    expect(await save(p_title)).toMatchObject({ title: p_title, title_revision: operation.p_client_operation_id });
    const { countdowns } = await bob.as.query(api.countdowns.get_countdowns, {});
    expect(countdowns).toEqual([expect.objectContaining({ title: p_title, target_date: tomorrow() })]);
    expect(JSON.stringify(await everything(t))).not.toContain(marker);
  });

  test("visit places are envelopes and a dates-only edit keeps the sealed place", async () => {
    const { t, alice, bob } = await encryptedPair();
    const visitId = newUuid();
    const operation = op();
    const marker = newUuid();
    const p_place = await alice.seal("visit_place", visitId, operation.p_client_operation_id, place(`cabin-${marker}`));
    const save = (value: unknown) => alice.as.mutation(api.visits.save_visit, {
      ...operation, p_visit_id: visitId, p_start_date: tomorrow(), p_end_date: tomorrow(), p_place: value as string,
    });
    await expect(save({ name: "Cabin", latitude: 61, longitude: 9 })).rejects.toThrow();
    await expect(save(await alice.seal("visit_place", visitId, newUuid(), place("x")))).rejects.toThrow();
    await save(p_place);
    await bob.as.mutation(api.visits.save_visit, { ...op(), p_visit_id: visitId, p_end_date: tomorrow() });
    const { visits } = await bob.as.query(api.visits.get_visits, {});
    expect(visits).toEqual([expect.objectContaining({
      place: null, sealed_place: p_place, place_revision: operation.p_client_operation_id,
    })]);
    expect(JSON.stringify(await everything(t))).not.toContain(marker);
  });

  test("a list item is sealed for its own id, and its tick may carry the same envelope first", async () => {
    const { t, alice, bob } = await encryptedPair();
    const itemId = newUuid();
    const marker = newUuid();
    const p_title = await alice.seal("together_item", itemId, itemId, `swim-${marker}`);
    await expect(alice.as.mutation(api.visits.set_together_item_done, {
      ...op(), p_item_id: itemId, p_title: "Swim", p_done: true,
    })).rejects.toThrow();
    await expect(alice.as.mutation(api.visits.save_together_item, {
      ...op(), p_item_id: itemId, p_title: await alice.seal("together_item", newUuid(), itemId, "x"),
    })).rejects.toThrow();
    await alice.as.mutation(api.visits.set_together_item_done, { ...op(), p_item_id: itemId, p_title, p_done: true });
    await alice.as.mutation(api.visits.save_together_item, { ...op(), p_item_id: itemId, p_title });
    const { items } = await bob.as.query(api.visits.get_visits, {});
    expect(items).toEqual([expect.objectContaining({ id: itemId, title: p_title, added_by_user_id: alice.userId })]);
    expect(JSON.stringify(await everything(t))).not.toContain(marker);
  });

  test("call plan titles need their own revision and never reach the reminder", async () => {
    const { t, alice, bob } = await encryptedPair();
    const planId = newUuid();
    const revision = newUuid();
    const marker = newUuid();
    const p_title = await alice.seal("call_plan_title", planId, revision, `sunday-${marker}`);
    const plan = { p_plan_id: planId, p_repeat: "weekly" as const, p_local_time: "20:00", p_time_zone_id: "Europe/Oslo", p_weekday: 0 };
    await expect(alice.as.mutation(api.callPlans.save_call_plan, { ...plan, p_title: "Sunday call" })).rejects.toThrow();
    await expect(alice.as.mutation(api.callPlans.save_call_plan, { ...plan, p_title })).rejects.toThrow();
    await expect(alice.as.mutation(api.callPlans.save_call_plan, { ...plan, p_title, p_title_revision: newUuid() })).rejects.toThrow();
    expect(await alice.as.mutation(api.callPlans.save_call_plan, { ...plan, p_title, p_title_revision: revision }))
      .toMatchObject({ title: p_title, title_revision: revision });
    const { plans } = await bob.as.query(api.callPlans.get_call_plans, {});
    expect(plans).toEqual([expect.objectContaining({ title: p_title, title_revision: revision })]);
    const untitled = await alice.as.mutation(api.callPlans.save_call_plan, { ...plan, p_title: null });
    expect(untitled.title).toBeNull();
    expect(untitled).not.toHaveProperty("title_revision");
    expect(JSON.stringify(await everything(t))).not.toContain(marker);
  });
});
