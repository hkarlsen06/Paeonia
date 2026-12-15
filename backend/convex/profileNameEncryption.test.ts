import { describe, expect, test } from "vitest";
import { api } from "./_generated/api";
import { encryptedPair } from "./encryption.testHelpers";
import { newUuid } from "./lib/ids";
import { nameForViewer } from "./lib/partnerNames";
import { endRelationshipForPair } from "./lib/relationshipEnd";
import { op } from "./media.testing";
import { createSignedInUser, grantLifetime, relationshipStateOf } from "./test.setup";

type Pair = Awaited<ReturnType<typeof encryptedPair>>;
type Member = Pair["alice"];

async function sealName(member: Member, name: string, revision = newUuid()) {
  return { revision, value: await member.seal("profile_name", member.userId, revision, name, "p") };
}

async function setName(pair: Pair, member: Member, name: string) {
  const sealed = await sealName(member, name);
  await member.as.mutation(api.identity.update_own_profile, {
    p_display_name: sealed.value, p_name_revision: sealed.revision,
  });
  return sealed;
}

async function share(pair: Pair, member: Member, name: string, revision: string) {
  const shared = await member.seal("shared_profile_name", member.userId, `${revision}:${pair.epoch}`, name);
  await member.as.mutation(api.identity.share_profile_name, { p_name_revision: revision, p_shared_display_name: shared });
  return shared;
}

async function stored(pair: Pair) {
  return await pair.t.run(async (ctx) => JSON.stringify(await Promise.all([
    ctx.db.query("profiles").collect(), ctx.db.query("users").collect(), ctx.db.query("couple_members").collect(),
    ctx.db.query("notification_outbox").collect(),
  ])));
}

describe("encrypted profile names", () => {
  test("refuse plaintext and keep only sealed names, never a leftover plaintext copy", async () => {
    const pair = await encryptedPair();
    const { alice } = pair;
    await expect(alice.as.mutation(api.identity.update_own_profile, { p_display_name: "Ada" })).rejects.toThrow();
    const launchBefore = await alice.as.mutation(api.identity.launch, {});
    // The fixture signed up while legacy and still holds "First Partner" in plaintext.
    expect(launchBefore.profile).toMatchObject({ display_name: null, name_revision: null });

    const marker = "name-canary-" + newUuid().slice(0, 8);
    const { value, revision } = await setName(pair, alice, marker);
    const launch = await alice.as.mutation(api.identity.launch, {});
    expect(launch.profile).toMatchObject({ display_name: value, name_revision: revision });
    expect(await alice.as.mutation(api.identity.ensure_current_user, {})).toMatchObject({ display_name: value });
    expect(await stored(pair)).not.toContain(marker);
    expect(await stored(pair)).not.toContain("First Partner");
  });

  test("refuse an envelope for another kind, object, audience or revision", async () => {
    const pair = await encryptedPair();
    const { alice, bob } = pair;
    const revision = newUuid();
    const update = (p_display_name: string, p_name_revision = revision) =>
      alice.as.mutation(api.identity.update_own_profile, { p_display_name, p_name_revision });
    for (const value of [
      await alice.seal("note", alice.userId, revision, "Ada", "p"),
      await alice.seal("profile_name", bob.userId, revision, "Ada", "p"),
      await alice.seal("profile_name", alice.userId, revision, "Ada", "s"),
      await alice.seal("profile_name", alice.userId, newUuid(), "Ada", "p"),
      await bob.seal("profile_name", alice.userId, revision, "Ada", "p"),
      await alice.seal("profile_name", alice.userId, revision, "A".repeat(321), "p"),
    ]) {
      await expect(update(value)).rejects.toThrow();
    }
    await expect(update(await alice.seal("profile_name", alice.userId, revision, "Ada", "p"), "not-a-uuid")).rejects.toThrow();
  });

  test("the partner sees only the copy for the current epoch and name", async () => {
    const pair = await encryptedPair();
    const { alice, bob, t } = pair;
    const { revision } = await setName(pair, alice, "Ada");
    expect(await relationshipStateOf(bob)).toMatchObject({ partner_account_name: null, partner_name_revision: null });
    expect(await alice.as.query(api.identity.get_profile_name_share, {})).toMatchObject({ shared: false });

    await expect(alice.as.mutation(api.identity.share_profile_name, {
      p_name_revision: revision,
      p_shared_display_name: await alice.seal("shared_profile_name", alice.userId, `${revision}:${newUuid()}`, "Ada"),
    })).rejects.toThrow();
    await expect(alice.as.mutation(api.identity.share_profile_name, {
      p_name_revision: revision,
      p_shared_display_name: await alice.seal("shared_profile_name", alice.userId, `${revision}:${pair.epoch}`, "Ada", "p"),
    })).rejects.toThrow();
    const shared = await share(pair, alice, "Ada", revision);
    expect(await relationshipStateOf(bob)).toMatchObject({ partner_account_name: shared, partner_name_revision: revision });
    expect(await alice.as.query(api.identity.get_profile_name_share, {})).toMatchObject({ shared: true });

    // A stale share for an old name is refused, and a new name drops the old copy.
    await setName(pair, alice, "Ada Lovelace");
    await expect(share(pair, alice, "Ada", revision)).rejects.toThrow("profile name changed");
    expect(await relationshipStateOf(bob)).toMatchObject({ partner_account_name: null });
    expect(await t.run((ctx) => nameForViewer(ctx, bob.userId, alice.userId))).toBeNull();
  });

  test("a name and its shared copy can be written together", async () => {
    const pair = await encryptedPair();
    const { alice, bob } = pair;
    const { value, revision } = await sealName(alice, "Ada");
    const shared = await alice.seal("shared_profile_name", alice.userId, `${revision}:${pair.epoch}`, "Ada");
    await alice.as.mutation(api.identity.update_own_profile, {
      p_display_name: value, p_name_revision: revision, p_shared_display_name: shared,
    });
    expect(await relationshipStateOf(bob)).toMatchObject({ partner_account_name: shared });
  });

  test("seeding never replaces a sealed name", async () => {
    const pair = await encryptedPair();
    const { alice } = pair;
    const first = await sealName(alice, "Ada");
    const seed = (sealed: { value: string; revision: string }) => alice.as.mutation(api.identity.set_profile_name, {
      p_display_name: sealed.value, p_name_revision: sealed.revision, p_if_absent: true,
    });
    expect((await seed(first))[0]).toMatchObject({ display_name: first.value });
    expect((await seed(await sealName(alice, "Other")))[0]).toMatchObject({ display_name: first.value });
    await expect(alice.as.mutation(api.identity.set_profile_name, { p_display_name: "Ada", p_if_absent: true }))
      .rejects.toThrow();
  });

  test("nicknames are personal envelopes bound to the couple", async () => {
    const pair = await encryptedPair();
    const { alice, bob, coupleId } = pair;
    const set = (p_nickname: string | null, p_nickname_revision?: string) =>
      alice.as.mutation(api.partnerNickname.set_partner_nickname, { p_nickname, p_nickname_revision });
    await expect(set("Bobby")).rejects.toThrow();
    const revision = newUuid();
    await expect(set(await alice.seal("partner_nickname", newUuid(), revision, "Bobby", "p"), revision)).rejects.toThrow();
    await expect(set(await alice.seal("partner_nickname", coupleId, revision, "Bobby", "s"), revision)).rejects.toThrow();
    const marker = "nick-" + newUuid().slice(0, 8);
    const nickname = await alice.seal("partner_nickname", coupleId, revision, marker, "p");
    expect(await set(nickname, revision)).toEqual({ partner_nickname: nickname, nickname_revision: revision });
    expect(await set(nickname, revision)).toEqual({ partner_nickname: nickname, nickname_revision: revision });
    expect(await relationshipStateOf(alice)).toMatchObject({
      partner_nickname: nickname, partner_nickname_revision: revision,
    });
    expect(await relationshipStateOf(bob)).toMatchObject({ partner_nickname: null });
    expect(await stored(pair)).not.toContain(marker);
    expect(await set(null)).toEqual({ partner_nickname: null, nickname_revision: null });
  });

  test("ending the relationship drops shared copies and nicknames", async () => {
    const pair = await encryptedPair();
    const { alice, t, coupleId, pairId } = pair;
    const { revision } = await setName(pair, alice, "Ada");
    await share(pair, alice, "Ada", revision);
    const nickRevision = newUuid();
    await alice.as.mutation(api.partnerNickname.set_partner_nickname, {
      p_nickname: await alice.seal("partner_nickname", coupleId, nickRevision, "Bobby", "p"),
      p_nickname_revision: nickRevision,
    });
    await t.run((ctx) => endRelationshipForPair(ctx, pairId, alice.userId, "user_left"));
    const rows = await t.run(async (ctx) => ({
      profile: await ctx.db.query("profiles").withIndex("by_user_id", (q) => q.eq("user_id", alice.userId)).unique(),
      members: await ctx.db.query("couple_members").collect(),
    }));
    expect(rows.profile?.shared_display_name).toBeUndefined();
    expect(rows.profile?.display_name).toBeUndefined();
    expect(rows.profile?.sealed_display_name).toMatch(/^p1\.p\./);
    expect(rows.members.every((member) => !member.partner_nickname && !member.nickname_revision)).toBe(true);
  });

  test("no name reaches previews, pushes or provider copies of an encrypted account", async () => {
    const pair = await encryptedPair();
    const { alice, bob, t } = pair;
    const { revision } = await setName(pair, alice, "Ada");
    await share(pair, alice, "Ada", revision);
    expect(await t.run((ctx) => nameForViewer(ctx, bob.userId, alice.userId))).toBeNull();

    // A later sign-in with a provider name must not copy it back.
    const again = t.withIdentity({ subject: alice.subject, issuer: "https://clerk.test", name: "Provider Name" });
    await again.mutation(api.identity.ensure_current_user, {});
    expect(await stored(pair)).not.toContain("Provider Name");

    const legacy = process.env.PAEONIA_LEGACY_UNENROLLED;
    delete process.env.PAEONIA_LEGACY_UNENROLLED;
    try {
      const fresh = await createSignedInUser(t, { name: "Brand New" });
      const profile = await fresh.as.mutation(api.identity.ensure_current_user, {});
      expect(profile).toMatchObject({ display_name: null });
      expect(await stored(pair)).not.toContain("Brand New");
    } finally {
      process.env.PAEONIA_LEGACY_UNENROLLED = legacy;
    }
  });

  test("an invite preview names no encrypted inviter, and still names a legacy one", async () => {
    const pair = await encryptedPair();
    const { t } = pair;
    process.env.INVITE_CODE_PEPPER = "test-pepper-value-for-pairing-invite-hashes";
    const guest = await createSignedInUser(t, { name: "Guest" });
    const preview = async (enrolled: boolean) => {
      const inviter = await createSignedInUser(t, { name: "Inviter Name" });
      await grantLifetime(t, inviter.userId);
      if (enrolled) {
        await t.run((ctx) => ctx.db.insert("encryption_accounts", {
          user_id: inviter.userId, archive_id: newUuid(), signing_key: "fixture", agreement_key: "fixture",
          generation: 1, predecessor: "-", backup: "fixture", signature: "fixture", created_at: new Date().toISOString(),
        }));
      }
      const invite = await inviter.as.mutation(api.pairing.create_pairing_invite, {
        ...op(), p_expires_at: new Date(Date.now() + 86_400_000).toISOString(),
      });
      const [row] = await guest.as.mutation(api.pairing.preview_pairing_invite, { p_invite_code: invite.invite_code });
      return row?.inviter_display_name;
    };
    try {
      expect(await preview(true)).toBeNull();
      expect(await preview(false)).toBe("Inviter Name");
    } finally {
      delete process.env.INVITE_CODE_PEPPER;
    }
  });
});
