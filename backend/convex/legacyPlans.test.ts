import { expect, test } from "vitest";
import { api } from "./_generated/api";
import { encryptedPair } from "./encryption.testHelpers";
import { getByUuid } from "./lib/db";
import { requireSealed } from "./lib/encryption";
import { newUuid } from "./lib/ids";
import { planSources } from "./lib/legacyPlans";
import { noImports, unsupportedImport, type LegacySource } from "./lib/legacySource";

const dates = { created_at: "2025-04-13T00:30:00.000Z", updated_at: "2025-06-05T01:32:07.123Z" };
const place = { name: "Utsikten", latitude: 61.85, longitude: 6.42, city: "Førde", country_code: "NO" };

async function plans() {
  const { t, alice, bob, coupleId } = await encryptedPair();
  const scope = { userId: alice.userId, partnerId: bob.userId, coupleId };
  const edited = { ...dates, couple_id: coupleId, created_by_user_id: bob.userId, last_edited_by_user_id: alice.userId };
  const ids = await t.run(async ctx => {
    const memory = newUuid();
    return {
      memories: await ctx.db.insert("memories", {
        ...edited, id: memory, title: "Sommer", place, memory_date: "2025-04-12", moderation_status: "visible", revision: 9,
      }),
      memory_notes: await ctx.db.insert("memory_notes", {
        ...dates, id: newUuid(), memory_id: memory, user_id: alice.userId, body: "På tur 💛", moderation_status: "visible",
        revision: 3,
      }),
      visits: await ctx.db.insert("visits", {
        ...edited, id: newUuid(), start_date: "2025-04-10", end_date: "2025-04-15", together_from: "2025-04-10",
        first_day_set_at: dates.created_at, place,
      }),
      together_list_items: await ctx.db.insert("together_list_items", {
        ...dates, id: newUuid(), couple_id: coupleId, title: "Spise is", added_by_user_id: alice.userId,
        last_edited_by_user_id: bob.userId, done_by_user_id: bob.userId, done_at: dates.updated_at,
      }),
      countdowns: await ctx.db.insert("countdowns", {
        ...edited, id: newUuid(), title: "Neste tur", target_date: "2027-03-01", repeats: "yearly",
      }),
      call_plans: await ctx.db.insert("call_plans", {
        ...dates, id: newUuid(), couple_id: coupleId, title: "Kino", repeat: "weekly", local_time: "18:40",
        time_zone_id: "Europe/Oslo", weekday: 5, skipped_dates: ["2026-12-25"], created_by_user_id: bob.userId,
        saved_by_user_id: alice.userId, revision: 3,
      }),
    };
  });
  return { t, alice, bob, scope, ids };
}

test("signed plan imports retain original authors, editors, completion, dates and revisions", async () => {
  const { t, alice, bob, scope, ids } = await plans();
  const partner = { userId: scope.partnerId, partnerId: scope.userId, coupleId: scope.coupleId };
  const unpaired = { userId: scope.userId, partnerId: null, coupleId: null };
  const memory = await t.run(ctx => ctx.db.get(ids.memories));
  const json = JSON.stringify(place);
  const cases = [
    ["memories", [["memory_title", "Sommer", 640], ["memory_place", json, 1024]]],
    ["memory_notes", [["memory_note", "På tur 💛", 16_000]]],
    ["visits", [["visit_place", json, 1024]]],
    ["together_list_items", [["together_item", "Spise is", 320]]],
    ["countdowns", [["countdown_title", "Neste tur", 160]]],
    ["call_plans", [["call_plan_title", "Kino", 160]]],
  ] as const;
  for (const [table, expected] of cases) {
    const id = ids[table];
    const source: LegacySource = planSources[table];
    const revision = newUuid();
    const page = await t.run(ctx => source.scan(ctx, scope, null));
    expect(page.ids).toContain(id);
    expect(await t.run(ctx => source.scan(ctx, unpaired, null))).toEqual(noImports);
    await t.run(async ctx => {
      const before = await ctx.db.get(id);
      if (!before || !memory) throw new Error("missing fixture");
      expect(await source.read(ctx, partner, id, revision)).toBeNull();
      expect(await source.read(ctx, unpaired, id, revision)).toBeNull();
      expect(await source.read(ctx, { ...scope, partnerId: newUuid() }, id, revision)).toBeNull();
      const edit = await source.read(ctx, scope, id, revision);
      if (!edit || "unsupported" in edit) throw new Error("expected readable legacy " + table);
      expect(edit.fields).toEqual(expected.map(([kind, value, maxBytes]) => ({
        kind, value, maxBytes, audience: "s", object: table === "memory_notes" ? memory.id : before.id,
        revision: table === "together_list_items" ? before.id : revision,
      })));
      const sealed = [];
      for (const field of edit.fields) {
        const wire = await alice.seal(field.kind, field.object, field.revision, field.value, "s", true);
        await requireSealed(ctx, wire, { ...field, userId: scope.userId, coupleId: scope.coupleId, imported: true });
        sealed.push(wire);
      }
      await edit.apply(ctx, sealed);
      const updates = {
        memories: { title: sealed[0], title_revision: revision, place: undefined, sealed_place: sealed[1], place_revision: revision },
        memory_notes: { body: sealed[0], body_revision: revision },
        visits: { place: undefined, sealed_place: sealed[0], place_revision: revision },
        together_list_items: { title: sealed[0] },
        countdowns: { title: sealed[0], title_revision: revision },
        call_plans: { title: sealed[0], title_revision: revision },
      };
      expect(await ctx.db.get(id)).toEqual({ ...before, ...updates[table] });
      expect(await source.read(ctx, scope, id, newUuid())).toBeNull();
    });
  }
  const imported = expect.stringMatching(/^p1\.is\./);
  expect(await bob.as.query(api.memories.get_memories, {})).toMatchObject([{
    title: imported, sealed_place: imported, place: null, partner_note_body: imported, partner_note_user_id: scope.userId,
  }]);
  expect(await bob.as.query(api.visits.get_visits, {})).toMatchObject({
    items: [{ title: imported }], visits: [{ sealed_place: imported, place: null }],
  });
  expect(await bob.as.query(api.countdowns.get_countdowns, {})).toMatchObject({ countdowns: [{ title: imported }] });
  expect(await bob.as.query(api.callPlans.get_call_plans, {})).toMatchObject({ plans: [{ title: imported }] });
});

test("invalid and oversized data stays intact and is explicitly counted, without a partial memory edit", async () => {
  const { t, scope, ids } = await plans();
  await t.run(async ctx => {
    await ctx.db.patch(ids.memories, { place: { ...place, latitude: 91 } });
    await ctx.db.patch(ids.memory_notes, { body: "A".repeat(4001) });
    await ctx.db.patch(ids.visits, { place: { ...place, name: "🌱".repeat(160), city: "🌱".repeat(120) } });
    await ctx.db.patch(ids.together_list_items, { title: "🍵".repeat(81) });
    await ctx.db.patch(ids.countdowns, { title: "A".repeat(41) });
    await ctx.db.patch(ids.call_plans, { title: "A".repeat(41) });
    for (const table of Object.keys(ids) as (keyof typeof ids)[]) {
      const id = ids[table];
      const before = await ctx.db.get(id);
      expect(await planSources[table].read(ctx, scope, id, newUuid())).toEqual(unsupportedImport);
      expect(await ctx.db.get(id)).toEqual(before);
    }
  });
});

test("a hidden or deleted memory also excludes its note and stale ids stop working when the couple ends", async () => {
  const { t, scope, ids } = await plans();
  await t.run(async ctx => {
    for (const removed of [{ moderation_status: "hidden" } as const, { moderation_status: "visible", deleted_at: dates.updated_at } as const]) {
      await ctx.db.patch(ids.memories, removed);
      for (const table of ["memories", "memory_notes"] as const) {
        expect(await planSources[table].read(ctx, scope, ids[table], newUuid())).toBeNull();
      }
    }
    await ctx.db.patch(ids.memories, { deleted_at: undefined });
    const couple = await getByUuid(ctx, "couples", scope.coupleId);
    if (!couple) throw new Error("missing couple");
    await ctx.db.patch(couple._id, { status: "ended" });
    for (const table of Object.keys(ids) as (keyof typeof ids)[]) {
      expect(await planSources[table].read(ctx, scope, ids[table], newUuid())).toBeNull();
    }
  });
});

test("owner scans resume without losing or duplicating rows at a page boundary", async () => {
  const { t, scope, ids } = await plans();
  const more = await t.run(async ctx => {
    const keys = [];
    for (let i = 0; i < 12; i++) {
      keys.push(await ctx.db.insert("countdowns", {
        ...dates, couple_id: scope.coupleId, id: newUuid(), created_by_user_id: scope.userId,
        last_edited_by_user_id: scope.userId, title: "Tur " + i, target_date: "2027-03-04",
      }));
    }
    return keys;
  });
  const first = await t.run(ctx => planSources.countdowns.scan(ctx, scope, null));
  expect(first.ids).toHaveLength(12);
  expect(first.cursor).not.toBeNull();
  const second = await t.run(ctx => planSources.countdowns.scan(ctx, scope, first.cursor));
  expect(second.cursor).toBeNull();
  expect([...first.ids, ...second.ids].sort()).toEqual([ids.countdowns, ...more].sort());
});

test("a reserved text prefix without the required binding is not treated as an already migrated plan", async () => {
  const { t, scope, ids } = await plans();
  await t.run(async ctx => {
    const title = "p1. legacy text";
    for (const table of ["memories", "together_list_items", "countdowns", "call_plans"] as const) {
      await ctx.db.patch(ids[table], { title });
      expect(await planSources[table].read(ctx, scope, ids[table], newUuid())).toEqual(unsupportedImport);
    }
    await ctx.db.patch(ids.memory_notes, { body: title });
    expect(await planSources.memory_notes.read(ctx, scope, ids.memory_notes, newUuid())).toEqual(unsupportedImport);
  });
});

test("an already protected memory title survives an import limited to an unprotected place", async () => {
  const { t, scope, ids, alice } = await plans();
  const memory = await t.run(ctx => ctx.db.get(ids.memories));
  if (!memory) throw new Error("missing memory");
  const title_revision = newUuid();
  const title = await alice.seal("memory_title", memory.id, title_revision, "Ny tittel");
  const revision = newUuid();
  const placeWire = await alice.seal("memory_place", memory.id, revision, JSON.stringify(place), "s", true);
  await t.run(async ctx => {
    await ctx.db.patch(ids.memories, { title_revision, title });
    const edit = await planSources.memories.read(ctx, scope, ids.memories, revision);
    if (!edit || "unsupported" in edit) throw new Error("expected a place-only import");
    expect(edit.fields.map(f => f.kind)).toEqual(["memory_place"]);
    await requireSealed(ctx, placeWire, { ...scope, ...edit.fields[0], imported: true });
    await edit.apply(ctx, [placeWire]);
    expect(await ctx.db.get(ids.memories)).toEqual({
      ...memory, title, title_revision, place: undefined, sealed_place: placeWire, place_revision: revision,
    });
  });
});
