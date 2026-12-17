import { describe, expect, test } from "vitest";
import { api } from "./_generated/api";
import { encryptedPair } from "./encryption.testHelpers";
import { newUuid } from "./lib/ids";
import { createCouple, createSignedInUser, newTest } from "./test.setup";

// The sealed nickname itself (envelope kind, object, audience, privacy from the partner, and removal when the
// relationship ends) is covered in profileNameEncryption.test.ts.
describe("set_partner_nickname", () => {
  test("refuses someone without a couple, without an entitled couple, and signed out", async () => {
    const { t, alice, coupleId } = await encryptedPair();
    const revision = newUuid();
    const nickname = await alice.seal("partner_nickname", coupleId, revision, "Babe", "p");
    const alone = await createSignedInUser(t);
    await expect(alone.as.mutation(api.partnerNickname.set_partner_nickname, {
      p_nickname: nickname, p_nickname_revision: revision,
    })).rejects.toThrow(/42501/);
    await expect(t.mutation(api.partnerNickname.set_partner_nickname, {
      p_nickname: nickname, p_nickname_revision: revision,
    })).rejects.toThrow();

    await t.run(async (ctx) => {
      for (const grant of await ctx.db.query("entitlement_grants").collect()) await ctx.db.delete(grant._id);
    });
    await expect(alice.as.mutation(api.partnerNickname.set_partner_nickname, {
      p_nickname: nickname, p_nickname_revision: revision,
    })).rejects.toThrow(/42501/);
  });

  test("refuses a plaintext nickname, and stores nothing", async () => {
    const t = newTest();
    const { first } = await createCouple(t);
    await expect(first.as.mutation(api.partnerNickname.set_partner_nickname, { p_nickname: "Babe" })).rejects.toThrow(/42501/);
    const members = await t.run((ctx) => ctx.db.query("couple_members").collect());
    expect(members.every((member) => member.partner_nickname === undefined)).toBe(true);
  });
});
