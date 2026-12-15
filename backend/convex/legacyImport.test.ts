import { expect, test } from "vitest";
import { api } from "./_generated/api";
import { encryptedPair } from "./encryption.testHelpers";
import { encryptionAccount, sealedHeader } from "./lib/encryption";
import { newUuid } from "./lib/ids";
import { nowIso } from "./lib/time";
import { op } from "./media.testing";

async function fixture() {
  const { t, alice, bob, coupleId } = await encryptedPair();
  const marker = "older-" + newUuid();
  const profile = await t.run(async (ctx) => {
    const account = await encryptionAccount(ctx, alice.userId);
    await ctx.db.patch(account!._id, { import_phase: "offered" });
    const own = await ctx.db.query("profiles").withIndex("by_user_id", q => q.eq("user_id", alice.userId)).unique();
    await ctx.db.patch(own!._id, { display_name: marker });
    await ctx.db.insert("couple_notes", { couple_id: coupleId, user_id: alice.userId, created_at: nowIso(), text: marker });
    await ctx.db.insert("couple_notes", { couple_id: coupleId, user_id: bob.userId, created_at: nowIso(), text: "other" });
    return own!._id;
  });
  const proof = (action: string, at = Date.now()) => alice.seal("legacy_import", action, String(at), "");
  const read = async () => alice.as.query(api.legacyImport.read_page, { proof: await proof("read") });
  const start = async () => alice.as.mutation(api.legacyImport.begin, { proof: await proof("begin") });
  const write = async (stamp: string, values: string[]) =>
    alice.as.mutation(api.legacyImport.commit_page, { stamp, values, proof: await proof("commit:" + stamp) });
  return { t, alice, bob, profile, marker, proof, read, start, write };
}

test("a signed page requires informed enrollment and the same active device, owner and couple", async () => {
  const { read, proof, start, alice, bob } = await fixture();
  await expect(read()).rejects.toThrow();
  await expect(alice.as.mutation(api.legacyImport.begin, { proof: await proof("read") })).rejects.toThrow();
  await expect(alice.as.mutation(api.legacyImport.begin, { proof: await proof("begin", Date.now() - 360_000) })).rejects.toThrow();
  await expect(alice.as.mutation(api.legacyImport.begin, {
    proof: await bob.seal("legacy_import", "begin", String(Date.now()), ""),
  })).rejects.toThrow();
  await start();
  await expect(bob.as.query(api.legacyImport.read_page, { proof: await proof("read") })).rejects.toThrow();
  await expect(alice.as.query(api.legacyImport.read_page, { proof: "not signed" })).rejects.toThrow();
});

test("imports verify the exact old snapshot, provenance and replacement before discarding a readable value", async () => {
  const { t, start, read, marker, alice, profile, write } = await fixture();
  await start();
  const page = await read();
  const [field] = page.fields;
  expect(field).toMatchObject({ value: marker, kind: "profile_name", object: alice.userId, audience: "p" });
  const regular = await alice.seal(field!.kind, field!.object, field!.revision, field!.value, "p");
  const value = await alice.seal(field!.kind, field!.object, field!.revision, field!.value, "p", true);
  await expect(write(page.stamp, [regular])).rejects.toThrow();
  await expect(write(page.stamp, [await alice.seal("profile_name", alice.userId, newUuid(), marker, "p", true)])).rejects.toThrow();
  await expect(write(page.stamp, [])).rejects.toThrow();
  await t.run(async ctx => ctx.db.patch(profile, { display_name: "Changed" }));
  await expect(write(page.stamp, [value])).rejects.toThrow();
  expect((await t.run(ctx => ctx.db.get(profile)))!.display_name).toBe("Changed");
  await t.run(async ctx => ctx.db.patch(profile, { display_name: marker }));
  await write(page.stamp, [value]);
  await expect(write(page.stamp, [value])).rejects.toThrow();
  const row = await t.run(ctx => ctx.db.get(profile));
  expect(row?.sealed_display_name).toBe(value);
  expect(row?.display_name).toBeUndefined();
  expect(sealedHeader(value).imported).toBe(true);
  const current = await alice.as.mutation(api.identity.ensure_current_user, {});
  expect(current?.display_name).toBe(value);
  // A signature over the imported bytes cannot authorize an ordinary write.
  await expect(alice.as.mutation(api.identity.update_own_profile, {
    p_display_name: value, p_name_revision: field!.revision,
  })).rejects.toThrow();
});

test("a resumed scan preserves the other author's note and retires the readable transport", async () => {
  const { t, start, read, marker, alice, bob, proof, write } = await fixture();
  await start();
  await expect(alice.as.mutation(api.legacyImport.finish, {
    proof: await proof("finish:0"), unavailable_files: 0,
  })).rejects.toThrow();
  let fields = 0;
  for (let i = 0; i < 100; ++i) {
    const page = await read();
    const replacement: string[] = [];
    if (page.done) break;
    if (i === 1) {
      await start();
      expect(await read()).toEqual(page);
    }
    for (const cell of page.fields) {
      expect(cell.value).toBe(marker);
      replacement.push(await alice.seal(cell.kind, cell.object, cell.revision, cell.value, cell.audience, true));
      ++fields;
    }
    await write(page.stamp, replacement);
  }
  expect(fields).toBe(2);
  await alice.as.mutation(api.legacyImport.finish, { proof: await proof("finish:0"), unavailable_files: 0 });
  await expect(read()).rejects.toThrow();
  await expect(start()).rejects.toThrow();
  const saved = await t.run(ctx => ctx.db.query("couple_notes").collect());
  const imported = saved.find(row => row.user_id === alice.userId)!;
  expect(imported.text.startsWith("p1.is.")).toBe(true);
  expect(saved.find(row => row.user_id === bob.userId)?.text).toBe("other");
  expect((await bob.as.query(api.stories.get_stories, {})).notes.some(row => row.text === imported.text)).toBe(true);
  await expect(alice.as.mutation(api.stories.set_note, {
    ...op(), p_client_operation_id: imported.text_revision!, p_text: imported.text,
  })).rejects.toThrow();
  expect(JSON.stringify(await t.run(ctx => ctx.db.query("client_operations").collect()))).not.toContain(marker);
});
