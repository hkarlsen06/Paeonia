import { describe, expect, test } from "vitest";
import { createSignedInUser, newTest } from "../test.setup";
import { ensureCurrentUser, getCurrentUserId, requireUserId } from "./auth";

describe("auth", () => {
  test("signed-out callers have no user id and requireUserId fails with 42501", async () => {
    const t = newTest();
    expect(await t.run((ctx) => getCurrentUserId(ctx))).toBeNull();
    await expect(t.run((ctx) => requireUserId(ctx))).rejects.toThrow(/42501.*authenticated user required/);
    await expect(t.run((ctx) => ensureCurrentUser(ctx))).rejects.toThrow(/authenticated user required/);
  });

  test("a signed-in but unprovisioned user has no user id", async () => {
    const t = newTest();
    const as = t.withIdentity({ subject: "user_unprovisioned" });
    expect(await as.run((ctx) => getCurrentUserId(ctx))).toBeNull();
  });

  test("first call creates the user, profile, and private notification preferences", async () => {
    const t = newTest();
    const user = await createSignedInUser(t, {
      subject: "user_ada",
      name: "  Ada Lovelace  ",
      claims: { auth_provider: "apple", email: "ada@example.com" },
    });
    const rows = await t.run(async (ctx) => ({
      user: await ctx.db.query("users").first(),
      profile: await ctx.db.query("profiles").first(),
      preferences: await ctx.db.query("notification_preferences").first(),
    }));
    expect(rows.user).toMatchObject({
      id: user.userId,
      clerk_user_id: "user_ada",
      auth_provider: "apple",
    });
    expect(rows.profile).toMatchObject({ user_id: user.userId, revision: 1 });
    expect(JSON.stringify(rows)).not.toContain("Ada Lovelace");
    expect(rows.preferences).toMatchObject({ user_id: user.userId, lock_screen_detail_level: "private" });
    expect(await user.as.run((ctx) => requireUserId(ctx))).toBe(user.userId);
  });

  test("is idempotent", async () => {
    const t = newTest();
    const user = await createSignedInUser(t, { subject: "user_repeat", name: "Repeat" });
    expect(await user.as.run((ctx) => ensureCurrentUser(ctx))).toBe(user.userId);
    expect(await t.run(async (ctx) => (await ctx.db.query("profiles").collect()).length)).toBe(1);
  });

  test("keeps no copy of the provider name, however it arrives or changes", async () => {
    const t = newTest();
    const given = t.withIdentity({ subject: "user_given", givenName: "Grace", familyName: "Hopper" });
    await given.run((ctx) => ensureCurrentUser(ctx));
    const first = t.withIdentity({ subject: "user_rename", name: "Old Name" });
    const userId = await first.run((ctx) => ensureCurrentUser(ctx));
    await t.withIdentity({ subject: "user_rename", name: "New Name" }).run((ctx) => ensureCurrentUser(ctx));
    const profile = await t.run((ctx) =>
      ctx.db.query("profiles").withIndex("by_user_id", (q) => q.eq("user_id", userId)).unique(),
    );
    expect(profile).toMatchObject({ revision: 1 });
    const stored = JSON.stringify(await t.run(async (ctx) => [
      await ctx.db.query("profiles").collect(), await ctx.db.query("users").collect(),
    ]));
    for (const name of ["Grace", "Hopper", "Old Name", "New Name"]) expect(stored).not.toContain(name);
  });

  test("provider comes from the auth_provider claim, then the picture URL, then unknown", async () => {
    const t = newTest();
    const google = t.withIdentity({ subject: "g", pictureUrl: "https://lh3.googleusercontent.com/a/x" });
    const none = t.withIdentity({ subject: "n" });
    await google.run((ctx) => ensureCurrentUser(ctx));
    await none.run((ctx) => ensureCurrentUser(ctx));
    const providers = await t.run(async (ctx) =>
      Object.fromEntries((await ctx.db.query("users").collect()).map((u) => [u.clerk_user_id, u.auth_provider])),
    );
    expect(providers).toEqual({ g: "google", n: "unknown" });
  });
});
