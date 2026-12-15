import { afterEach, beforeEach, expect, test, vi } from "vitest";
import { api } from "./_generated/api";
import { encryptedPair } from "./encryption.testHelpers";
import { newUuid } from "./lib/ids";
import { op, setMediaEnv } from "./media.testing";
import { protectedUpload, type ProtectedPair } from "./mediaEncryption.testing";

beforeEach(() => {
  setMediaEnv();
  vi.useFakeTimers();
});
afterEach(() => vi.useRealTimers());

const place = (name: string) => JSON.stringify({ name, latitude: 60.39, longitude: 5.32 });

async function visitMemory(author: ProtectedPair["alice"], visit: string, title: string, note: string) {
  const operation = op();
  const id = newUuid();
  const revision = operation.p_client_operation_id;
  return {
    ...operation, p_memory_id: id, p_memory_date: "2026-06-30", p_visit_id: visit,
    p_title: await author.seal("memory_title", id, revision, title),
    p_note_body: await author.seal("memory_note", id, revision, note),
  };
}

async function collision(note = "Rain") {
  const pair = await encryptedPair();
  const visit = newUuid();
  const first = await visitMemory(pair.bob, visit, "Trip", "Sunshine");
  await pair.bob.as.mutation(api.memories.create_memory, first);
  const waiting = await visitMemory(pair.alice, visit, "Bergen", note);
  const p_place = await pair.alice.seal(
    "memory_place", waiting.p_memory_id, waiting.p_client_operation_id, place("Bryggen"),
  );
  return { pair, first, second: { ...waiting, p_place } };
}

test("a retried visit join keeps the Live Photo and both partners can read the follow-up note and place", async () => {
  const { pair, first, second } = await collision();
  const { t, alice, bob } = pair;
  const photo = { kind: "memory_media", purpose: "memory_photo" } as const;
  const still = await protectedUpload(pair, { ...photo, description: "Wooden houses" });
  const clip = await protectedUpload(pair, { ...photo, parentId: still.parentId, type: "video" });
  await still.finish();
  await clip.finish();
  const create = () => alice.as.mutation(api.memories.create_memory, {
    ...second, p_media_asset_ids: [still.assetId], p_motion_asset_ids: [clip.assetId],
  });
  const joined = await create();
  expect(joined).toBe(first.p_memory_id);
  expect(await create()).toBe(joined);
  const [before] = await alice.as.query(api.memories.get_memories, {});
  expect(before).toMatchObject({ own_note_body: null, partner_note_body: first.p_note_body, place: null });
  expect(before).not.toHaveProperty("sealed_place");

  const write = op();
  const note = await alice.seal("memory_note", joined, write.p_client_operation_id, "Bergen\n\nRain");
  await alice.as.mutation(api.memories.upsert_memory_note, {
    ...write, p_memory_id: joined, p_expected_revision: 0, p_body: note,
  });
  const pin = op();
  const location = await alice.seal("memory_place", joined, pin.p_client_operation_id, place("Bryggen"));
  await alice.as.mutation(api.memories.set_memory_place, {
    ...pin, p_memory_id: joined, p_only_if_absent: true, p_place: location,
  });
  expect(await create()).toBe(joined);
  for (const viewer of [alice, bob]) {
    const rows = await viewer.as.query(api.memories.get_memories, {});
    expect(rows).toHaveLength(1);
    expect(rows[0]).toMatchObject({
      memory_id: joined, visit_id: first.p_visit_id, title: first.p_title, title_revision: first.p_client_operation_id,
      sealed_place: location, place_revision: pin.p_client_operation_id, place: null,
      own_note_body: viewer === alice ? note : first.p_note_body,
      own_note_body_revision: viewer === alice ? write.p_client_operation_id : first.p_client_operation_id,
      partner_note_body: viewer === alice ? first.p_note_body : note,
      partner_note_body_revision: viewer === alice ? first.p_client_operation_id : write.p_client_operation_id,
      partner_note_user_id: viewer === alice ? bob.userId : alice.userId,
      memory_media_ids: [still.parentId], media_asset_ids: [still.assetId],
      memory_media_states: [{
        memory_media_id: still.parentId, media_asset_id: still.assetId, motion_media_asset_id: clip.assetId,
        owner_user_id: alice.userId, accessibility_text: still.reserve.p_accessibility_text,
      }],
    });
    for (const file of [still, clip]) {
      const [grant] = await viewer.as.mutation(api.media.get_media_signed_url, { p_media_asset_id: file.assetId });
      expect(grant.media).toMatchObject({
        id: file.assetId, reserved_parent_id: still.parentId, encrypted_descriptor: file.descriptor,
        reserved_by_client_operation_id: file.reserveId, owner_user_id: alice.userId,
      });
      const url = new URL(grant.signed_url);
      const response = await t.fetch(url.pathname + url.search);
      expect(new Uint8Array(await response.arrayBuffer())).toEqual(file.bytes);
    }
  }
});

test("a place chosen on the joined memory while the other phone was offline wins", async () => {
  const { pair: { alice, bob }, first, second } = await collision();
  const joined = await alice.as.mutation(api.memories.create_memory, second);
  expect(joined).toBe(first.p_memory_id);
  const pin = op();
  const current = await bob.seal("memory_place", joined, pin.p_client_operation_id, place("Fløyen"));
  await bob.as.mutation(api.memories.set_memory_place, { ...pin, p_memory_id: joined, p_place: current });
  const queued = op();
  await alice.as.mutation(api.memories.set_memory_place, {
    ...queued, p_memory_id: joined, p_only_if_absent: true,
    p_place: await alice.seal("memory_place", joined, queued.p_client_operation_id, place("Bryggen")),
  });
  const [row] = await alice.as.query(api.memories.get_memories, {});
  expect(row).toMatchObject({ sealed_place: current, place_revision: pin.p_client_operation_id });
});

test.each([
  { reason: "the author already has a note", keepSeparate: false },
  { reason: "the title and note would exceed the limit", keepSeparate: true },
])(
  "the second memory stays separate when $reason",
  async ({ keepSeparate }) => {
    const { pair: { alice, bob }, first, second } = await collision(keepSeparate ? "x".repeat(4_000) : "Rain");
    let earlier: string | null = null;
    if (!keepSeparate) {
      const prior = op();
      earlier = await alice.seal("memory_note", first.p_memory_id, prior.p_client_operation_id, "Earlier");
      await alice.as.mutation(api.memories.upsert_memory_note, {
        ...prior, p_memory_id: first.p_memory_id, p_expected_revision: 0, p_body: earlier,
      });
    }
    const saved = await alice.as.mutation(api.memories.create_memory, {
      ...second, ...(keepSeparate && { p_keep_separate: true }),
    });
    expect(saved).toBe(second.p_memory_id);
    const rows = await bob.as.query(api.memories.get_memories, {});
    expect(rows).toHaveLength(2);
    expect(rows.find(row => row.memory_id === first.p_memory_id)).toMatchObject({
      title: first.p_title, own_note_body: first.p_note_body, partner_note_body: earlier,
    });
    expect(rows.find(row => row.memory_id === second.p_memory_id)).toMatchObject({
      visit_id: first.p_visit_id, title: second.p_title, partner_note_body: second.p_note_body,
      sealed_place: second.p_place,
    });
  },
);
