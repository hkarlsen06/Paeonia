import { describe, expect, test } from "vitest";
import { api } from "./_generated/api";
import { encryptedPair } from "./encryption.testHelpers";
import { getByUuid } from "./lib/db";
import { newUuid } from "./lib/ids";
import { nowIso } from "./lib/time";
import { op } from "./media.testing";

describe("encrypted notes", () => {
  test("refuses old clients once either person is enrolled", async () => {
    const { alice } = await encryptedPair();
    await expect(alice.as.mutation(api.stories.set_note, { ...op(), p_text: "clear note" })).rejects.toThrow();
  });

  test("stores only sealed content and replays the same operation without rewriting the note", async () => {
    const { t, alice, bob } = await encryptedPair();
    const operation = op();
    const marker = "note-canary-" + newUuid();
    const sealed = await alice.seal("note", alice.userId, operation.p_client_operation_id, marker);
    const write = () => alice.as.mutation(api.stories.set_note, { ...operation, p_text: sealed });
    const original = await write();
    expect(await write()).toEqual(original);
    const page = await bob.as.query(api.stories.get_stories, {});
    expect(page.notes[0]).toMatchObject({ text: sealed, text_revision: operation.p_client_operation_id, user_id: alice.userId });
    const stored = await t.run(async (ctx) => Promise.all([
      ctx.db.query("couple_notes").collect(), ctx.db.query("client_operations").collect(),
      ctx.db.query("notification_outbox").collect(),
    ]));
    expect(JSON.stringify([page, stored])).not.toContain(marker);
    expect(stored[0]).toHaveLength(1);
    expect(stored[1]).toHaveLength(1);
  });

  test("refuses substitutions and an offline operation after revocation", async () => {
    const { t, alice, bob } = await encryptedPair();
    const operation = op();
    const revision = operation.p_client_operation_id;
    const send = (p_text: string) => alice.as.mutation(api.stories.set_note, { ...operation, p_text });
    const value = await alice.seal("note", alice.userId, revision, "test");
    for (const changed of [
      await alice.seal("note", bob.userId, revision, "test"),
      await alice.seal("note", alice.userId, newUuid(), "test"),
      await alice.seal("note", alice.userId, revision, "test", "p"),
      await bob.seal("note", alice.userId, revision, "test"),
      value.replace(/^p1/, "p0"), value.slice(0, -6) + "aaaa==",
    ]) {
      await expect(send(changed)).rejects.toThrow();
    }
    await t.run(async (ctx) => {
      const device = await getByUuid(ctx, "encryption_devices", alice.deviceId);
      await ctx.db.patch(device!._id, { revoked_at: nowIso() });
    });
    await expect(send(value)).rejects.toThrow();
    expect(await t.run((ctx) => ctx.db.query("couple_notes").collect())).toEqual([]);
  });
});
