import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api, internal } from "./_generated/api";
import { provision } from "./encryptionTrust.testing";
import { sha256Hex } from "./lib/crypto";
import { newUuid } from "./lib/ids";
import { setMediaEnv, uploadAsset } from "./media.testing";
import { hashPairingInviteCode } from "./pairing";
import {
  createCouple, createSignedInUser, drainRateLimit, grantLifetime, newTest, relationshipStateOf,
  revokeInvite, transactionClock, type TestConvex, type TestUser,
} from "./test.setup";

const NOW = "2026-10-10T12:00:00.000Z";

beforeEach(() => {
  vi.useFakeTimers();
  vi.setSystemTime(new Date(NOW));
  process.env.INVITE_CODE_PEPPER = "test-pepper-value-for-pairing-invite-hashes";
});
afterEach(() => {
  vi.useRealTimers();
  delete process.env.INVITE_CODE_PEPPER;
});

async function expectFail(promise: Promise<unknown>, code: string, message?: string) {
  const error = (await promise.then(
    () => null,
    (caught) => caught,
  )) as { data?: { code: string; message: string } } | null;
  expect(error?.data?.code).toBe(code);
  if (message) expect(error?.data?.message).toContain(message);
}

let sequence = 0;
const operation = (clientId = newUuid()) => ({
  p_client_operation_id: newUuid(),
  p_client_id: clientId,
  p_client_sequence: ++sequence,
  p_local_created_at: NOW,
});
const inDays = (days: number) => new Date(Date.parse(NOW) + days * 86_400_000).toISOString();

async function inviter(t: TestConvex, name = "Inviter"): Promise<TestUser> {
  const user = await createSignedInUser(t, { name });
  await grantLifetime(t, user.userId);
  return user;
}

async function createInvite(user: TestUser, expiresAt = inDays(7)) {
  return await user.as.mutation(api.pairing.create_pairing_invite, { ...operation(), p_expires_at: expiresAt });
}

/** Saves a first day answer and drawing for the user. The drawing has no media asset, because the preview only asks whether one waits. */
async function saveFirstDayGifts(t: TestConvex, user: TestUser) {
  await t.run(async (ctx) => {
    await ctx.db.insert("first_day_drafts", {
      user_id: user.userId,
      answer: { body: "The night we met", answered_at: NOW },
      drawing: {
        media_asset_id: newUuid(),
        revision_id: newUuid(),
        payload_bytes: 10,
        uncompressed_bytes: 10,
        compression: "none",
        sha256: "00",
        client_decode_validated_at: NOW,
        client_renderer_version: "1",
        client_validation_version: "1",
        saved_at: NOW,
      },
      created_at: NOW,
      updated_at: NOW,
    });
  });
}

describe("invite code hash", () => {
  test("accepts only six characters from the invite alphabet and hashes with the pepper", async () => {
    const hash = await hashPairingInviteCode("ABC123");
    expect(hash).toMatch(/^[0-9a-f]{64}$/);
    expect(await hashPairingInviteCode("ABC123")).toBe(hash);
    expect(await hashPairingInviteCode("ABC124")).not.toBe(hash);
    for (const bad of ["abc123", "ABC12", "ABC1234", "ABCDEI", "ABCDEL", "ABCDEO", "ABCDEU", "", null]) {
      await expect(hashPairingInviteCode(bad)).rejects.toMatchObject({ data: { code: "23514", message: "invalid invite code" } });
    }
    process.env.INVITE_CODE_PEPPER = "";
    await expect(hashPairingInviteCode("ABC123")).rejects.toMatchObject({ data: { code: "22023" } });
  });
});

describe("create_pairing_invite", () => {
  test("makes the code, stores only its hash, and replays the same code by operation id", async () => {
    const t = newTest();
    const user = await inviter(t);
    const args = { ...operation(), p_expires_at: inDays(7) };
    const created = await user.as.mutation(api.pairing.create_pairing_invite, args);
    expect(created.invite_code).toMatch(/^[0-9ABCDEFGHJKMNPQRSTVWXYZ]{6}$/);
    expect(await user.as.mutation(api.pairing.create_pairing_invite, args)).toEqual(created);
    const rows = await t.run(async (ctx) => ({
      invites: await ctx.db.query("pairing_invites").collect(),
      secrets: await ctx.db.query("pairing_invite_secrets").collect(),
      operations: await ctx.db.query("client_operations").collect(),
    }));
    expect(rows.invites).toHaveLength(1);
    expect(rows.invites[0]).toMatchObject({ id: created.invite_id, created_by_user_id: user.userId, status: "pending", expires_at: inDays(7) });
    expect(rows.secrets).toEqual([
      expect.objectContaining({ invite_id: created.invite_id, code_hash: await hashPairingInviteCode(created.invite_code) }),
    ]);
    expect(JSON.stringify(rows)).not.toContain(created.invite_code);
  });

  test("a missing expiry defaults to thirty days and survives a retry", async () => {
    const t = newTest();
    const user = await inviter(t);
    const args = operation();
    const created = await user.as.mutation(api.pairing.create_pairing_invite, args);
    const timestamp = await transactionClock(t);
    vi.setSystemTime(new Date("2026-10-10T12:00:05.000Z"));
    expect(await user.as.mutation(api.pairing.create_pairing_invite, args)).toEqual(created);
    const invite = await t.run((ctx) => ctx.db.query("pairing_invites").first());
    expect(invite?.expires_at).toBe(timestamp(inDays(30)));
  });

  test("rejects out of range expiry, missing entitlement, and users who are already paired", async () => {
    const t = newTest();
    const user = await inviter(t);
    await expectFail(createInvite(user, NOW), "23514", "invite expiration is out of range");
    await expectFail(createInvite(user, inDays(32)), "23514", "invite expiration is out of range");
    // The app asks for 30 calendar days, which is an hour longer across the end of summer time.
    const thirtyCalendarDays = new Date(Date.parse(inDays(30)) + 3_600_000).toISOString();
    expect((await createInvite(user, thirtyCalendarDays)).invite_id).toMatch(/^[0-9a-f-]{36}$/);

    const unentitled = await createSignedInUser(t, {});
    await expectFail(createInvite(unentitled), "42501", "direct entitlement is required to create an invite");
    await expectFail(t.mutation(api.pairing.create_pairing_invite, operation()), "42501", "authenticated user required");

    const couple = await createCouple(t);
    await expectFail(createInvite(couple.first), "23505", "user already has an active couple");
  });

  test("a new invite revokes the inviter's earlier pending ones and gets a code of its own", async () => {
    const t = newTest();
    const user = await inviter(t);
    const other = await inviter(t, "Other");
    const othersInvite = await createInvite(other);
    const created = [await createInvite(user), await createInvite(user), await createInvite(user)];
    const invites = await t.run((ctx) => ctx.db.query("pairing_invites").collect());
    const statusOf = (id: string) => invites.find((invite) => invite.id === id)?.status;
    expect(created.map((invite) => statusOf(invite.invite_id))).toEqual(["revoked", "revoked", "pending"]);
    expect(statusOf(othersInvite.invite_id)).toBe("pending");
    expect(new Set([othersInvite, ...created].map((invite) => invite.invite_code)).size).toBe(4);
  });

  test("two devices opening the invite screen share one code and its original expiry", async () => {
    const t = newTest({ enforceLimits: true });
    const owner = await provision(t);
    const guest = await provision(t);
    await grantLifetime(t, owner.userId);
    const load = (days: number) => owner.as.mutation(api.pairing.create_pairing_invite, {
      ...operation(), p_reuse_pending: true, p_expires_at: inDays(days),
    });
    const [phone, tablet] = await Promise.all([load(7), load(9)]);
    expect(tablet).toEqual(phone);
    const rows = await t.run((ctx) => ctx.db.query("pairing_invites").collect());
    expect(rows).toHaveLength(1);
    expect(phone).toMatchObject({ expires_at: rows[0].expires_at });
    expect(await load(30)).toEqual(phone);
    const preview = await guest.as.mutation(api.pairing.preview_pairing_invite, { p_invite_code: phone.invite_code });
    expect(preview).toMatchObject([{ invite_id: phone.invite_id, expires_at: rows[0].expires_at }]);
    expect(await guest.as.mutation(api.pairing.accept_pairing_invite, {
      ...operation(), p_invite_code: phone.invite_code, p_private_invite_id: phone.invite_id,
    })).toEqual({ couple_id: expect.any(String), refusal: null });
    for (const person of [owner, guest]) {
      expect((await person.as.query(api.encryption.directory_state, {})).private_invite).toEqual({
        id: phone.invite_id, inviter_id: owner.userId, joiner_id: guest.userId, expires_at: rows[0].expires_at,
      });
    }
    await expectFail(load(7), "23505", "already has an active couple");
  });

  test("a device can load a legacy invite, replay its own receipt, and pick up an explicit replacement", async () => {
    const t = newTest();
    const owner = await inviter(t);
    const legacy = operation();
    const first = await owner.as.mutation(api.pairing.create_pairing_invite, legacy);
    expect(first).toEqual({ invite_id: expect.any(String), invite_code: expect.any(String) });
    const args = { ...operation(), p_reuse_pending: true };
    const load = () => owner.as.mutation(api.pairing.create_pairing_invite, args);
    const original = await load();
    expect(original).toEqual({ ...first, expires_at: (await transactionClock(t))(inDays(30)) });
    const next = await owner.as.mutation(api.pairing.rotate_pairing_invite, {
      ...operation(), p_current_invite_id: first.invite_id, p_expires_at: inDays(4),
    });
    expect(next.invite_id).not.toBe(first.invite_id);
    expect(await load()).toEqual(original);
    expect(await owner.as.mutation(api.pairing.create_pairing_invite, legacy)).toEqual(first);
    for (const change of [{ ...legacy, p_reuse_pending: true }, { ...args, p_reuse_pending: false }]) {
      await expectFail(owner.as.mutation(api.pairing.create_pairing_invite, change), "23505", "replay hash mismatch");
    }
    const current = await owner.as.mutation(api.pairing.create_pairing_invite, { ...operation(), p_reuse_pending: true });
    expect(current).toEqual({ ...next, expires_at: inDays(4) });
    const receipts = await t.run((ctx) => ctx.db.query("client_operations").collect());
    const stored = (id: string) => receipts.find((row) => row.client_operation_id === id)?.stored_response;
    expect(stored(legacy.p_client_operation_id)).toEqual({ invite_id: first.invite_id });
    expect(stored(args.p_client_operation_id)).toEqual({ invite_id: first.invite_id, expires_at: original.expires_at });
    await drainRateLimit(t, "pairingInviteCreate", owner.userId);
    await expectFail(owner.as.mutation(api.pairing.create_pairing_invite, {
      ...operation(), p_reuse_pending: true,
    }), "53300", "pairingInviteCreate");
  });

  test("an expired invite is never reused even before the hourly cleanup", async () => {
    const t = newTest();
    const owner = await inviter(t);
    const old = await createInvite(owner, inDays(1));
    vi.setSystemTime(new Date(inDays(2)));
    const current = await owner.as.mutation(api.pairing.create_pairing_invite, {
      ...operation(), p_reuse_pending: true, p_expires_at: inDays(9),
    });
    expect(current.invite_id).not.toBe(old.invite_id);
    expect(current).toMatchObject({ expires_at: inDays(9) });
  });

  test("loading an invite on a second device preserves a pending restore and keeps it private", async () => {
    const t = newTest();
    const { first, second, coupleId } = await createCouple(t);
    await first.as.mutation(api.relationship.leave_relationship, operation());
    const invite = await createInvite(first);
    expect(await second.as.mutation(api.pairing.accept_pairing_invite, {
      ...operation(), p_invite_code: invite.invite_code, p_restore: true,
    })).toEqual({ couple_id: null, refusal: null });
    const loaded = await first.as.mutation(api.pairing.create_pairing_invite, { ...operation(), p_reuse_pending: true });
    expect(loaded).toEqual({ ...invite, expires_at: inDays(7) });
    const other = await inviter(t, "Other");
    const own = await other.as.mutation(api.pairing.create_pairing_invite, { ...operation(), p_reuse_pending: true });
    expect(own.invite_id).not.toBe(invite.invite_id);
    const code = { p_invite_code: loaded.invite_code };
    expect(await other.as.mutation(api.pairing.preview_pairing_invite, code)).toEqual([]);
    expect(await other.as.mutation(api.pairing.accept_pairing_invite, { ...operation(), ...code }))
      .toMatchObject({ couple_id: null, refusal: "pairing invite is not available" });
    expect(await first.as.mutation(api.pairing.answer_relationship_restore, {
      ...operation(), p_invite_id: invite.invite_id, p_requester_user_id: second.userId, p_restore: true,
    })).toEqual({ couple_id: coupleId, restored: true });
  });
});

describe("preview_pairing_invite", () => {
  test("shows the inviter to another user", async () => {
    const t = newTest();
    const owner = await inviter(t, "Ada");
    const { invite_id: id, invite_code: code } = await createInvite(owner);
    const guest = await createSignedInUser(t, {});
    const rows = await guest.as.mutation(api.pairing.preview_pairing_invite, { p_invite_code: code });
    expect(rows).toEqual([
      {
        invite_id: id,
        inviter_user_id: owner.userId,
        inviter_display_name: "Ada",
        inviter_photo_url: null,
        expires_at: inDays(7),
        has_safety_warning: false,
        can_restore: false,
        restore_requested: false,
        first_day_gifts: [],
      },
    ]);
  });

  test("names the first day drawing and answer that wait for the joiner, not what they hold", async () => {
    const t = newTest();
    const owner = await inviter(t, "Ada");
    const { invite_id: id, invite_code: code } = await createInvite(owner);
    await saveFirstDayGifts(t, owner);
    const guest = await createSignedInUser(t, {});
    const rows = await guest.as.mutation(api.pairing.preview_pairing_invite, { p_invite_code: code });
    expect(rows).toEqual([
      {
        invite_id: id,
        inviter_user_id: owner.userId,
        inviter_display_name: "Ada",
        inviter_photo_url: null,
        expires_at: inDays(7),
        has_safety_warning: false,
        can_restore: false,
        restore_requested: false,
        first_day_gifts: ["drawing", "answer"],
      },
    ]);
  });

  test("signs a short link to the inviter's profile photo", async () => {
    setMediaEnv();
    const t = newTest();
    const owner = await inviter(t, "Ada");
    const { invite_code: code } = await createInvite(owner);
    const photo = await uploadAsset(t, owner, {
      kind: "profile_photo",
      purpose: "profile_photo",
      mediaType: "image",
      extension: "jpg",
      mime: "image/jpeg",
      parentId: owner.userId,
    });
    await t.run(async (ctx) => {
      const profile = await ctx.db
        .query("profiles")
        .withIndex("by_user_id", (q) => q.eq("user_id", owner.userId))
        .unique();
      await ctx.db.patch(profile!._id, { profile_photo_asset_id: photo.assetId });
    });
    const guest = await createSignedInUser(t, {});
    const [row] = await guest.as.mutation(api.pairing.preview_pairing_invite, { p_invite_code: code });
    const url = new URL(row.inviter_photo_url!);
    expect(url.pathname).toBe("/media");
    expect(url.searchParams.get("asset")).toBe(photo.assetId);
    const expiresAt = Number(url.searchParams.get("exp"));
    expect(expiresAt).toBeGreaterThan(Date.parse(NOW) / 1000);
    expect(expiresAt).toBeLessThanOrEqual(Date.parse(NOW) / 1000 + 3600);
    // A code that matches no invite shows nothing.
    expect(await guest.as.mutation(api.pairing.preview_pairing_invite, { p_invite_code: "ZZZZZZ" })).toEqual([]);
  });

  test("hides unknown, expired, revoked, and blocked invites and a hidden inviter name", async () => {
    const t = newTest();
    const owner = await inviter(t);
    const { invite_id: id, invite_code: code } = await createInvite(owner);
    const guest = await createSignedInUser(t, {});

    expect(await guest.as.mutation(api.pairing.preview_pairing_invite, { p_invite_code: "ZZZZZZ" })).toEqual([]);

    await t.run(async (ctx) => {
      const profile = await ctx.db
        .query("profiles")
        .withIndex("by_user_id", (q) => q.eq("user_id", owner.userId))
        .unique();
      await ctx.db.patch(profile!._id, { moderation_status: "hidden" });
    });
    const hidden = await guest.as.mutation(api.pairing.preview_pairing_invite, { p_invite_code: code });
    expect(hidden[0].inviter_display_name).toBeNull();

    // An active block between the two hides the invite.
    await t.run(async (ctx) => {
      const [low, high] = owner.userId < guest.userId ? [owner.userId, guest.userId] : [guest.userId, owner.userId];
      const pairId = newUuid();
      await ctx.db.insert("relationship_pairs", { id: pairId, user_low_id: low, user_high_id: high, created_at: NOW });
      await ctx.db.insert("relationship_blocks", {
        id: newUuid(),
        pair_id: pairId,
        blocked_by_user_id: guest.userId,
        blocked_user_id: owner.userId,
        created_at: NOW,
      });
    });
    expect(await guest.as.mutation(api.pairing.preview_pairing_invite, { p_invite_code: code })).toEqual([]);

    await revokeInvite(t, id);
    expect(await guest.as.mutation(api.pairing.preview_pairing_invite, { p_invite_code: code })).toEqual([]);
  });

  test.each([
    { reporter: "guest", warned: true },
    // A warning would tell the reported person that the invite's owner reported them.
    { reporter: "owner", warned: false },
  ] as const)("warns the person who reported about a safety flag: reporter $reporter", async ({ reporter, warned }) => {
    const t = newTest();
    const owner = await inviter(t);
    const { invite_code: code } = await createInvite(owner);
    await saveFirstDayGifts(t, owner);
    const guest = await createSignedInUser(t, {});
    const [from, about] = reporter === "guest" ? [guest, owner] : [owner, guest];
    await t.run(async (ctx) => {
      const [low, high] = owner.userId < guest.userId ? [owner.userId, guest.userId] : [guest.userId, owner.userId];
      const pairId = newUuid();
      const reportId = newUuid();
      await ctx.db.insert("relationship_pairs", { id: pairId, user_low_id: low, user_high_id: high, created_at: NOW });
      await ctx.db.insert("content_reports", {
        id: reportId,
        reporter_user_id: from.userId,
        reported_user_id: about.userId,
        couple_id: newUuid(),
        pair_id: pairId,
        reason: "harassment",
        status: "submitted",
        block_requested: false,
        leave_requested: true,
        created_at: NOW,
        updated_at: NOW,
      });
      await ctx.db.insert("pair_safety_warning_flags", { id: newUuid(), pair_id: pairId, source_report_id: reportId, created_at: NOW });
    });
    const rows = await guest.as.mutation(api.pairing.preview_pairing_invite, { p_invite_code: code });
    expect(rows[0].has_safety_warning).toBe(warned);
    // A warned invite must not look inviting, so it names nothing that waits.
    expect(rows[0].first_day_gifts).toEqual(warned ? [] : ["drawing", "answer"]);
  });

  test("throttles a user after ten misses on one code and twenty misses in a day", async () => {
    const t = newTest();
    const guest = await createSignedInUser(t, {});
    const preview = (code: string) => guest.as.mutation(api.pairing.preview_pairing_invite, { p_invite_code: code });
    for (let attempt = 0; attempt < 10; attempt += 1) {
      expect(await preview("ZZZZZZ")).toEqual([]);
    }
    await expectFail(preview("ZZZZZZ"), "53300", "too many invite attempts for this code");
    // Different codes keep counting against the day's twenty misses.
    for (let attempt = 0; attempt < 10; attempt += 1) {
      expect(await preview(`Q${String(attempt).padStart(5, "0")}`)).toEqual([]);
    }
    await expectFail(preview("WWWWWW"), "53300", "too many invite attempts");
    // Ten minutes bring back the tries on one code, but not the day's misses.
    vi.setSystemTime(new Date("2026-10-10T12:11:00.000Z"));
    await expectFail(preview("WWWWWW"), "53300", "too many invite attempts");
    vi.setSystemTime(new Date("2026-10-11T12:11:00.000Z"));
    expect(await preview("WWWWWW")).toEqual([]);
    expect(await preview("ZZZZZZ")).toEqual([]);
  });

  test("throttles a user after thirty tries in ten minutes, hits included", async () => {
    const t = newTest();
    const owner = await inviter(t);
    const { invite_code: code } = await createInvite(owner);
    const guest = await createSignedInUser(t, {});
    const preview = () => guest.as.mutation(api.pairing.preview_pairing_invite, { p_invite_code: code });
    for (let attempt = 0; attempt < 30; attempt += 1) {
      expect(await preview()).toHaveLength(1);
    }
    await expectFail(preview(), "53300", "too many invite attempts");
    vi.setSystemTime(new Date("2026-10-10T12:11:00.000Z"));
    expect(await preview()).toHaveLength(1);
  });

  test("only misses count toward the limit for one code", async () => {
    const t = newTest();
    const owner = await inviter(t);
    const { invite_code: code } = await createInvite(owner);
    const guest = await createSignedInUser(t, {});
    for (let attempt = 0; attempt < 15; attempt += 1) {
      expect(await guest.as.mutation(api.pairing.preview_pairing_invite, { p_invite_code: code })).toHaveLength(1);
    }
  });

  test("an App Review demo code returns the seeded partner", async () => {
    const t = newTest();
    const partner = await createSignedInUser(t, { name: "Demo Partner" });
    const reviewer = await createSignedInUser(t, {});
    const codeId = newUuid();
    await t.run(async (ctx) => {
      await ctx.db.insert("review_access_codes", {
        id: codeId,
        code_hash: await sha256Hex("RVW123"),
        seeded_partner_user_id: partner.userId,
        scenario: "pre_paired_entitled",
        status: "active",
        max_redemptions: 5,
        redemption_count: 0,
        created_at: NOW,
      });
    });
    const rows = await reviewer.as.mutation(api.pairing.preview_pairing_invite, { p_invite_code: "RVW123" });
    const timestamp = await transactionClock(t);
    expect(rows).toEqual([
      {
        invite_id: codeId,
        inviter_user_id: partner.userId,
        inviter_display_name: "Demo Partner",
        inviter_photo_url: null,
        expires_at: timestamp(inDays(1)),
        has_safety_warning: false,
        can_restore: false,
        restore_requested: false,
        // The demo couple starts with the partner's drawing and answer (reviewDemo.ts).
        first_day_gifts: ["drawing", "answer"],
      },
    ]);
  });

  test("an account out of misses cannot try an App Review demo code", async () => {
    const t = newTest();
    const partner = await createSignedInUser(t, { name: "Demo Partner" });
    await t.mutation(internal.review.issue_review_access_code, { p_code: "RVW123", p_seeded_partner_user_id: partner.userId });
    const guesser = await createSignedInUser(t, {});
    for (let attempt = 0; attempt < 20; attempt += 1) {
      const code = `Q${String(attempt).padStart(5, "0")}`;
      expect(await guesser.as.mutation(api.pairing.preview_pairing_invite, { p_invite_code: code })).toEqual([]);
    }
    await expectFail(guesser.as.mutation(api.pairing.preview_pairing_invite, { p_invite_code: "RVW123" }), "53300");
    await expectFail(guesser.as.mutation(api.pairing.accept_pairing_invite, { p_invite_code: "RVW123", ...operation() }), "53300");
    expect(await t.run((ctx) => ctx.db.query("couples").collect())).toHaveLength(0);
  });

  test("a call that fails before its attempt is counted fails the same way for an App Review demo code", async () => {
    const t = newTest();
    const partner = await createSignedInUser(t, { name: "Demo Partner" });
    await t.mutation(internal.review.issue_review_access_code, { p_code: "RVW123", p_seeded_partner_user_id: partner.userId });
    const guesser = await createSignedInUser(t, {});
    await expectFail(
      guesser.as.mutation(api.pairing.accept_pairing_invite, { p_invite_code: "RVW123", ...operation(), p_started_on: "not-a-date" }),
      "22007",
    );
    const used = operation();
    await guesser.as.mutation(api.pairing.accept_pairing_invite, { p_invite_code: "Q00000", ...used });
    await expectFail(guesser.as.mutation(api.pairing.accept_pairing_invite, { p_invite_code: "RVW123", ...used }), "23505");
    expect(await t.run((ctx) => ctx.db.query("couples").collect())).toHaveLength(0);
  });
});

describe("accept_pairing_invite", () => {
  test("a wrong code sent straight to accept counts toward the limits", async () => {
    const t = newTest();
    const guest = await createSignedInUser(t, {});
    const accept = (code: string) => guest.as.mutation(api.pairing.accept_pairing_invite, { p_invite_code: code, ...operation() });
    for (let attempt = 0; attempt < 10; attempt += 1) {
      expect(await accept("ZZZZZZ")).toEqual({ couple_id: null, refusal: "pairing invite is not available" });
    }
    await expectFail(accept("ZZZZZZ"), "53300", "too many invite attempts for this code");
    for (let attempt = 0; attempt < 10; attempt += 1) {
      expect((await accept(`Q${String(attempt).padStart(5, "0")}`)).refusal).toBe("pairing invite is not available");
    }
    await expectFail(accept("WWWWWW"), "53300", "too many invite attempts");
  });

  test("a guesser who is out of misses cannot join an invite they then hit", async () => {
    const t = newTest();
    const owner = await inviter(t);
    const { invite_code: code } = await createInvite(owner);
    const guest = await createSignedInUser(t, {});
    const accept = (code: string) => guest.as.mutation(api.pairing.accept_pairing_invite, { p_invite_code: code, ...operation() });
    for (let attempt = 0; attempt < 20; attempt += 1) {
      await accept(`Q${String(attempt).padStart(5, "0")}`);
    }
    await expectFail(accept(code), "53300", "too many invite attempts");
    expect(await t.run((ctx) => ctx.db.query("couples").collect())).toHaveLength(0);
  });

  test("creates the couple, both members, an accepted invite, and refresh events", async () => {
    const t = newTest();
    const owner = await inviter(t);
    const guest = await createSignedInUser(t, {});
    const { invite_id: inviteId, invite_code: code } = await createInvite(owner);
    const op = operation();
    const joined = await guest.as.mutation(api.pairing.accept_pairing_invite, { p_invite_code: code, ...op, p_started_on: "2024-02-29" });
    const coupleId = joined.couple_id;
    expect(joined.refusal).toBeNull();
    expect(await guest.as.mutation(api.pairing.accept_pairing_invite, { p_invite_code: code, ...op, p_started_on: "2024-02-29" })).toEqual(joined);

    const rows = await t.run(async (ctx) => ({
      couples: await ctx.db.query("couples").collect(),
      members: await ctx.db.query("couple_members").collect(),
      invite: await ctx.db.query("pairing_invites").first(),
      pairs: await ctx.db.query("relationship_pairs").collect(),
      events: await ctx.db.query("relationship_sync_events").collect(),
    }));
    expect(rows.couples).toHaveLength(1);
    expect(rows.couples[0]).toMatchObject({ id: coupleId, status: "active", started_on: "2024-02-29", created_by_user_id: owner.userId });
    expect(rows.pairs).toHaveLength(1);
    expect(rows.members.map((member) => [member.user_id, member.role, member.status]).sort()).toEqual(
      [
        [owner.userId, "creator", "active"],
        [guest.userId, "partner", "active"],
      ].sort(),
    );
    expect(rows.invite).toMatchObject({ id: inviteId, status: "accepted", accepted_by_user_id: guest.userId, couple_id: coupleId });
    expect(rows.events).toHaveLength(2);
    expect(rows.events[0]).toMatchObject({
      event_kind: "relationship_started",
      reason: "pairing_invite_accepted",
      initiated_by_user_id: guest.userId,
      local_purge_scope: { relationship: "refresh", entitlement: "refresh" },
    });

    const state = await relationshipStateOf(guest);
    expect(state).toMatchObject({ couple_id: coupleId, partner_user_id: owner.userId, started_on: "2024-02-29" });
  });

  test("rejects unknown codes, your own invite, closed invites, and expired invites", async () => {
    const t = newTest();
    const owner = await inviter(t);
    const guest = await createSignedInUser(t, {});
    const { invite_id: inviteId, invite_code: code } = await createInvite(owner);
    const accept = (user: TestUser, inviteCode = code) =>
      user.as.mutation(api.pairing.accept_pairing_invite, { p_invite_code: inviteCode, ...operation() });

    expect((await accept(guest, "ZZZZZZ")).refusal).toBe("pairing invite is not available");
    await expectFail(accept(owner), "23514", "users cannot accept their own invite");
    await expectFail(accept(guest, "bad"), "23514", "invalid invite code");
    await expectFail(
      t.mutation(api.pairing.accept_pairing_invite, { p_invite_code: code, ...operation() }),
      "42501",
      "authenticated user required",
    );

    vi.setSystemTime(new Date(inDays(8)));
    expect((await accept(guest)).refusal).toBe("pairing invite is expired");
    vi.setSystemTime(new Date(NOW));

    await revokeInvite(t, inviteId);
    expect((await accept(guest)).refusal).toBe("pairing invite is not pending");
    expect(await t.run((ctx) => ctx.db.query("couples").collect())).toHaveLength(0);
  });

  test("rejects when either user already has an active couple", async () => {
    const t = newTest();
    const owner = await inviter(t);
    const { invite_code: code } = await createInvite(owner);
    const paired = await createCouple(t, { entitled: false });
    expect(
      (await paired.first.as.mutation(api.pairing.accept_pairing_invite, { p_invite_code: code, ...operation() })).refusal,
    ).toBe("one of the users already has an active couple");

    // The inviter paired with someone else after creating the invite.
    const t2 = newTest();
    const second = await createCouple(t2);
    const guest = await createSignedInUser(t2, {});
    await t2.run(async (ctx) => {
      const invite = {
        id: newUuid(),
        created_by_user_id: second.first.userId,
        status: "pending" as const,
        expires_at: inDays(3),
        created_at: NOW,
        updated_at: NOW,
      };
      await ctx.db.insert("pairing_invites", invite);
      await ctx.db.insert("pairing_invite_secrets", { invite_id: invite.id, code_hash: await hashPairingInviteCode("MMMMMM"), created_at: NOW });
    });
    expect(
      (await guest.as.mutation(api.pairing.accept_pairing_invite, { p_invite_code: "MMMMMM", ...operation() })).refusal,
    ).toBe("one of the users already has an active couple");
  });

  test("refuses to pair a blocked pair, and works again after the block is lifted", async () => {
    const t = newTest();
    const owner = await inviter(t);
    const guest = await createSignedInUser(t, {});
    const { invite_code: code } = await createInvite(owner);
    await t.run(async (ctx) => {
      const [low, high] = owner.userId < guest.userId ? [owner.userId, guest.userId] : [guest.userId, owner.userId];
      const pairId = newUuid();
      await ctx.db.insert("relationship_pairs", { id: pairId, user_low_id: low, user_high_id: high, created_at: NOW });
      await ctx.db.insert("relationship_blocks", {
        id: newUuid(),
        pair_id: pairId,
        blocked_by_user_id: owner.userId,
        blocked_user_id: guest.userId,
        created_at: NOW,
      });
    });
    expect(
      (await guest.as.mutation(api.pairing.accept_pairing_invite, { p_invite_code: code, ...operation() })).refusal,
    ).toBe("pairing invite is not available");
    await t.run(async (ctx) => {
      const block = (await ctx.db.query("relationship_blocks").first())!;
      await ctx.db.delete(block._id);
    });
    const joined = await guest.as.mutation(api.pairing.accept_pairing_invite, { p_invite_code: code, ...operation() });
    expect(joined).toEqual({ couple_id: expect.any(String), refusal: null });
  });

  test("an accepted invite cannot be used a second time", async () => {
    const t = newTest();
    const owner = await inviter(t);
    const guest = await createSignedInUser(t, {});
    const other = await createSignedInUser(t, {});
    const { invite_code: code } = await createInvite(owner);
    await guest.as.mutation(api.pairing.accept_pairing_invite, { p_invite_code: code, ...operation() });
    expect(
      (await other.as.mutation(api.pairing.accept_pairing_invite, { p_invite_code: code, ...operation() })).refusal,
    ).toBe("pairing invite is not pending");
  });
});

describe("validate and rotate", () => {
  test("validate_my_pairing_invite reports the status and expires stale invites", async () => {
    const t = newTest();
    const owner = await inviter(t);
    const other = await createSignedInUser(t, {});
    const { invite_id: id, invite_code: code } = await createInvite(owner);
    const notFound = [{ invite_id: null, status: "not_found", expires_at: null }];

    expect(await owner.as.query(api.pairing.validate_my_pairing_invite, { p_invite_id: id, p_invite_code: code })).toEqual([
      { invite_id: id, status: "pending", expires_at: inDays(7) },
    ]);
    expect(await other.as.query(api.pairing.validate_my_pairing_invite, { p_invite_id: id, p_invite_code: code })).toEqual(notFound);
    expect(await owner.as.query(api.pairing.validate_my_pairing_invite, { p_invite_id: id, p_invite_code: "ZZZZZZ" })).toEqual(notFound);
    expect(await owner.as.query(api.pairing.validate_my_pairing_invite, { p_invite_id: null, p_invite_code: code })).toEqual(notFound);
    expect(await owner.as.query(api.pairing.validate_my_pairing_invite, { p_invite_id: id, p_invite_code: "  " })).toEqual(notFound);
    await expectFail(owner.as.query(api.pairing.validate_my_pairing_invite, { p_invite_id: id, p_invite_code: "bad" }), "23514");

    vi.setSystemTime(new Date(inDays(8)));
    expect(await owner.as.query(api.pairing.validate_my_pairing_invite, { p_invite_id: id, p_invite_code: code })).toEqual([
      { invite_id: id, status: "expired", expires_at: inDays(7) },
    ]);
    // The query does not write. The expiry cron persists the status.
    expect(await t.run((ctx) => ctx.db.query("pairing_invites").first())).toMatchObject({ status: "pending" });
    expect(await t.mutation(internal.pairing.expire_stale_pairing_invites, {})).toBe(1);
    expect(await t.run((ctx) => ctx.db.query("pairing_invites").first())).toMatchObject({ status: "expired" });
    expect(await owner.as.query(api.pairing.validate_my_pairing_invite, { p_invite_id: id, p_invite_code: code })).toEqual([
      { invite_id: id, status: "expired", expires_at: inDays(7) },
    ]);
  });

  test("rotate_pairing_invite issues a new invite with a new code and revokes the old one", async () => {
    const t = newTest();
    const owner = await inviter(t);
    const other = await inviter(t, "Other");
    const old = await createInvite(owner);
    const args = { p_current_invite_id: old.invite_id, ...operation(), p_expires_at: inDays(5) };
    const rotated = await owner.as.mutation(api.pairing.rotate_pairing_invite, args);
    expect(rotated.invite_id).not.toBe(old.invite_id);
    expect(rotated.invite_code).not.toBe(old.invite_code);
    expect(await owner.as.mutation(api.pairing.rotate_pairing_invite, args)).toEqual(rotated);

    const invites = await t.run((ctx) => ctx.db.query("pairing_invites").collect());
    const byId = Object.fromEntries(invites.map((invite) => [invite.id, invite]));
    const timestamp = await transactionClock(t);
    expect(byId[old.invite_id]).toMatchObject({ status: "revoked", revoked_at: timestamp(NOW) });
    expect(byId[rotated.invite_id]).toMatchObject({ status: "pending", expires_at: inDays(5) });
    expect(await owner.as.query(api.pairing.validate_my_pairing_invite, { p_invite_id: rotated.invite_id, p_invite_code: rotated.invite_code })).toEqual([
      { invite_id: rotated.invite_id, status: "pending", expires_at: inDays(5) },
    ]);

    await expectFail(
      other.as.mutation(api.pairing.rotate_pairing_invite, { p_current_invite_id: rotated.invite_id, ...operation(), p_expires_at: inDays(5) }),
      "22023",
      "current invite is not available",
    );
    await expectFail(
      owner.as.mutation(api.pairing.rotate_pairing_invite, { p_current_invite_id: null, ...operation() }),
      "23514",
      "current invite id is required",
    );
  });
});

describe("cleanup", () => {
  test("expire_stale_pairing_invites expires only pending invites past their expiry", async () => {
    const t = newTest();
    const owner = await inviter(t);
    await createInvite(owner, inDays(1));
    expect(await t.mutation(internal.pairing.expire_stale_pairing_invites, {})).toBe(0);
    expect(await t.mutation(internal.pairing.expire_stale_pairing_invites, { p_now: inDays(2) })).toBe(1);
    expect(await t.mutation(internal.pairing.expire_stale_pairing_invites, { p_now: inDays(2) })).toBe(0);
    expect((await t.run((ctx) => ctx.db.query("pairing_invites").first()))?.status).toBe("expired");
    await expectFail(t.mutation(internal.pairing.expire_stale_pairing_invites, { p_limit: 0 }), "23514", "expiry limit is out of range");
  });
});
