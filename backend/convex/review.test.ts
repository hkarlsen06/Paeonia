import { readFileSync } from "node:fs";
import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api, internal } from "./_generated/api";
import type { Id } from "./_generated/dataModel";
import { seedCatalog } from "./daily.setup";
import { rulesFor } from "./lib/boardGameStore";
import { movers, replay, type BoardGameKind } from "./lib/boardGames";
import { getOrCreateTodayCoupleDay } from "./lib/coupleDays";
import { newUuid } from "./lib/ids";
import { applyStreakRestore } from "./lib/streaks";
import { REVIEW_DEMO_MEDIA, REVIEW_DEMO_MEDIA_KEYS, REVIEW_DEMO_PORTRAITS, type ReviewDemoMediaKey } from "./lib/reviewDemoMedia";
import { sweepOrphanStorage } from "./media";
import { failure, op, setMediaEnv, storeBlob } from "./media.testing";
import { seedProducts } from "./storekit.testHelpers";
import {
  createCouple,
  createSignedInUser,
  grantLifetime,
  newTest,
  transactionClock,
  type TestConvex,
  type TestUser,
} from "./test.setup";

const NOW = new Date("2026-10-10T12:00:00.000Z");

beforeEach(() => {
  setMediaEnv();
  process.env.INVITE_CODE_PEPPER = "test-pepper-value-for-pairing-invite-hashes";
  vi.useFakeTimers();
  vi.setSystemTime(NOW);
});
afterEach(() => {
  vi.useRealTimers();
  delete process.env.INVITE_CODE_PEPPER;
});

type StagedMedia = Record<ReviewDemoMediaKey, Id<"_storage">>;

const fixture = (key: ReviewDemoMediaKey) =>
  new Uint8Array(readFileSync(new URL(`../../${REVIEW_DEMO_MEDIA[key].path}`, import.meta.url)));

/** Uploads every demo file the way the mint script does. `bytes` replaces a file's contents. */
async function uploadDemoMedia(t: TestConvex, bytes: Partial<Record<ReviewDemoMediaKey, Uint8Array>> = {}): Promise<StagedMedia> {
  const media = {} as StagedMedia;
  for (const key of REVIEW_DEMO_MEDIA_KEYS) {
    media[key] = (await storeBlob(t, bytes[key] ?? fixture(key), REVIEW_DEMO_MEDIA[key].contentType)) as Id<"_storage">;
  }
  return media;
}

const stage = (t: TestConvex, media: StagedMedia, slot = 1) =>
  t.mutation(internal.review.stage_review_demo_media, { p_slot: slot, p_media: media });

const storedBlobCount = (t: TestConvex) => t.run(async (ctx) => (await ctx.db.system.query("_storage").collect()).length);

async function demoSetup(t: TestConvex, options: { maxRedemptions?: number; staged?: boolean } = {}) {
  await seedProducts(t);
  await seedCatalog(t, [{ key: "future_first_meal_together" }, { key: "another_question" }]);
  const partner = await createSignedInUser(t, { name: "demo-partner" });
  const reviewer = await createSignedInUser(t, { name: "reviewer" });
  await t.mutation(internal.review.register_review_demo_partner, {
    p_slot: 1,
    p_user_id: partner.userId,
    p_display_name: "Alex",
  });
  if (options.staged !== false) await stage(t, await uploadDemoMedia(t));
  const codeId = await t.mutation(internal.review.issue_review_access_code, {
    p_code: "ABC123",
    p_seeded_partner_user_id: partner.userId,
    ...(options.maxRedemptions ? { p_max_redemptions: options.maxRedemptions } : {}),
  });
  return { partner, reviewer, codeId };
}

const redeem = (t: TestConvex, codeId: string, reviewerId: string) =>
  t.mutation(internal.review.redeem_review_access, { p_code_id: codeId, p_reviewer_user_id: reviewerId });

/** The bytes behind a signed link the user asks for, as the app downloads them. */
async function signedFile(t: TestConvex, user: TestUser, assetId: string): Promise<Uint8Array> {
  const [row] = await user.as.mutation(api.media.get_media_signed_url, { p_media_asset_id: assetId });
  const url = new URL(row.signed_url);
  const response = await t.fetch(`${url.pathname}${url.search}`);
  expect(response.status).toBe(200);
  return new Uint8Array(await response.arrayBuffer());
}

describe("redeem_review_access", () => {
  test("never installs legacy fixtures on an encrypted deployment", async () => {
    const t = newTest();
    const { reviewer, codeId } = await demoSetup(t);
    vi.stubEnv("PAEONIA_LEGACY_UNENROLLED", undefined);
    try {
      await expect(redeem(t, codeId, reviewer.userId)).rejects.toThrow(/verified encryption/);
      expect(await t.run(ctx => ctx.db.query("latest_partner_locations").first())).toBeNull();
    } finally {
      vi.unstubAllEnvs();
    }
  });

  test("seeds a paired, paywalled demo couple", async () => {
    const t = newTest();
    const { partner, reviewer, codeId } = await demoSetup(t);
    const coupleId = await redeem(t, codeId, reviewer.userId);

    const state = await t.run(async (ctx) => ({
      members: await ctx.db.query("couple_members").collect(),
      couple: await ctx.db.query("couples").first(),
      streak: await ctx.db.query("streak_states").first(),
      locations: await ctx.db.query("latest_partner_locations").collect(),
      sharing: await ctx.db.query("location_sharing_preferences").collect(),
      sessions: await ctx.db.query("review_access_sessions").collect(),
      code: await ctx.db.query("review_access_codes").first(),
      events: await ctx.db.query("relationship_sync_events").collect(),
      transactions: await ctx.db.query("storekit_transactions").collect(),
    }));

    expect(state.members.filter((member) => member.status === "active")).toHaveLength(2);
    expect(state.members.find((member) => member.user_id === partner.userId)?.role).toBe("creator");
    expect(state.couple).toMatchObject({ id: coupleId, status: "active", created_by_user_id: partner.userId });
    expect(state.couple!.started_on! < "2026-10-10").toBe(true);
    // A broken streak the reviewer can restore.
    expect(state.streak).toMatchObject({ couple_id: coupleId, current_count: 0 });
    expect(state.streak!.restorable_count).toBeGreaterThan(0);
    expect(state.streak!.restore_deadline! > NOW.toISOString()).toBe(true);
    expect(state.locations).toHaveLength(1);
    expect(state.locations[0]).toMatchObject({ user_id: partner.userId });
    expect(state.sharing).toMatchObject([{ user_id: partner.userId, is_enabled: true, consent_version: "1" }]);
    expect(state.sessions).toMatchObject([
      { code_id: state.code!.id, user_id: reviewer.userId, couple_id: coupleId, seeded_partner_user_id: partner.userId },
    ]);
    expect(state.code!.redemption_count).toBe(1);
    expect(state.events.map((event) => event.event_kind)).toEqual(["relationship_started", "relationship_started"]);
    // The partner's lapsed subscription is what makes the reviewer see the paywall.
    expect(state.transactions).toMatchObject([
      { user_id: partner.userId, status: "expired", transaction_id: `review-demo-${coupleId}`, environment: "sandbox" },
    ]);

    const [snapshot] = await reviewer.as.query(api.access.get_access_snapshot, {});
    expect(snapshot.relationship_state).toMatchObject({ couple_id: coupleId, partner_user_id: partner.userId, partner_account_name: "Alex" });
    expect(snapshot.couple_entitlement).toMatchObject({ couple_id: coupleId, is_entitled: false });
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("the demo streak can be bought back", async () => {
    const t = newTest();
    const { reviewer, codeId } = await demoSetup(t);
    const coupleId = await redeem(t, codeId, reviewer.userId);

    const result = await t.run((ctx) =>
      applyStreakRestore(ctx, {
        couple_id: coupleId,
        purchaser_user_id: reviewer.userId,
        product_id: newUuid(),
        environment: "sandbox",
        transaction_id: "review-demo-restore",
      }),
    );
    expect(result).toEqual({ ok: true, restoredCount: 12, replayed: false });
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("the reviewer sees the demo partner's portrait and avatar decoration", async () => {
    const t = newTest();
    const { reviewer, codeId } = await demoSetup(t);
    const portrait = REVIEW_DEMO_PORTRAITS[1];
    const upload = async () =>
      (await storeBlob(
        t,
        new Uint8Array(readFileSync(new URL(`../../${portrait.path}`, import.meta.url))),
        portrait.contentType,
      )) as Id<"_storage">;
    await t.mutation(internal.review.set_review_demo_partner_portrait, { p_slot: 1, p_storage_id: await upload() });
    // A second mint replaces the photo.
    await t.mutation(internal.review.set_review_demo_partner_portrait, { p_slot: 1, p_storage_id: await upload() });
    await redeem(t, codeId, reviewer.userId);
    await grantLifetime(t, reviewer.userId);

    const [snapshot] = await reviewer.as.query(api.access.get_access_snapshot, {});
    expect(snapshot.relationship_state).toMatchObject({ partner_avatar_decoration: portrait.decoration });
    const photoId = snapshot.relationship_state!.partner_profile_photo_asset_id;
    expect(photoId).toEqual(expect.any(String));
    await expect(
      reviewer.as.mutation(api.media.get_media_signed_url, { p_media_asset_id: photoId!, p_expires_in_seconds: null }),
    ).resolves.toBeTruthy();
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("a demo portrait must be the slot's own file", async () => {
    const t = newTest();
    await demoSetup(t);
    const other = await storeBlob(t, fixture("beach_dunes"), "image/jpeg");
    await expect(
      t.mutation(internal.review.set_review_demo_partner_portrait, { p_slot: 1, p_storage_id: other as Id<"_storage"> }),
    ).rejects.toThrow(/is not scripts\/assets\/app-store\/portraits\/alex\.jpg/);
  });

  test("fills the couple with the partner's content, which the reviewer sees once they subscribe", async () => {
    const t = newTest();
    const { partner, reviewer } = await demoSetup(t);
    // The reviewer enters the code where the app takes an invite code.
    const joined = await reviewer.as.mutation(api.pairing.accept_pairing_invite, { p_invite_code: "ABC123", ...op() });
    const coupleId = joined.couple_id!;
    expect(coupleId).toBeTruthy();
    await grantLifetime(t, reviewer.userId);
    const as = reviewer.as;

    // The drawing on the widget is the partner's, and its file opens.
    const [canvas] = await as.query(api.widget.get_widget_canvas, {});
    expect(canvas.active_revision_author_user_id).toBe(partner.userId);
    const drawing = await signedFile(t, reviewer, canvas.payload_media_asset_id!);
    expect(drawing).toEqual(fixture("widget_drawing"));

    // Today's question has the partner's answer, hidden until the reviewer answers.
    const [snapshot] = await as.query(api.daily.get_today_daily_challenge_snapshot, {});
    expect(snapshot.questions[0]).toMatchObject({ question_key: "future_first_meal_together", is_current_day: true });
    expect(snapshot.answer_details).toMatchObject([
      { answer_user_id: partner.userId, can_view_answer: false, text_body: null, couple_day_id: snapshot.couple_day_id },
    ]);

    const memories = await as.query(api.memories.get_memories, {});
    expect(memories.length).toBeGreaterThan(0);
    for (const memory of memories) {
      expect(memory.created_by_user_id).toBe(partner.userId);
      expect(memory.memory_media_states.length).toBeGreaterThan(0);
      for (const state of memory.memory_media_states) {
        expect(state).toMatchObject({ owner_user_id: partner.userId, media_type: "image", asset_storage_delete_status: "none" });
        expect((await signedFile(t, reviewer, state.media_asset_id)).length).toBeGreaterThan(0);
      }
    }

    const { countdowns } = await as.query(api.countdowns.get_countdowns, {});
    expect(countdowns.length).toBeGreaterThan(0);
    expect(countdowns.every((row) => row.target_date > snapshot.local_date!)).toBe(true);

    // A letter that arrived and is still sealed for the reviewer.
    const letters = await as.query(api.letters.get_letters, {});
    expect(letters.waiting).toMatchObject([{ author_user_id: partner.userId, state: "delivered", body: null }]);

    const threads = await as.query(api.threads.get_conversation_threads, {});
    expect(threads).toMatchObject([{ kind: "couple", has_unread: true }]);

    // Every game waits for the reviewer.
    const overview = await as.query(api.games.get_games_overview, {});
    expect(overview.settings).toMatchObject({ updated_by_user_id: partner.userId, seen_by_user_ids: [partner.userId] });
    const piccante = await as.query(api.piccante.get_piccante, {});
    expect(piccante.game).toMatchObject({ turn_user_id: reviewer.userId, partner_hidden: true, my_chili: null });
    const boards = await as.query(api.boardGames.get_board_games, {});
    expect(boards.games.map((game) => [game.kind, game.turn_user_id])).toEqual([
      ["connect_four", reviewer.userId],
      ["ludo", reviewer.userId],
    ]);
    const mindMeld = await as.query(api.mindMeld.get_mind_meld, {});
    expect(mindMeld.current!.rounds).toMatchObject([{ state: "open", partner_locked: true, partner_word: null, my_word: null }]);
    const story = await as.query(api.storyChain.get_story_chain, {});
    expect(story.game).toMatchObject({ turn_user_id: reviewer.userId, state: "writing" });
    expect(story.current_story!.lines).toMatchObject([{ author_user_id: partner.userId }]);
    const consensio = await as.query(api.consensio.get_consensio, {});
    expect(consensio.game).toMatchObject({ turn_user_id: reviewer.userId });
    expect(consensio.current_round).toMatchObject({ placer_user_id: partner.userId, guesser_user_id: reviewer.userId });
    const drawAndGuess = await as.query(api.drawAndGuess.get_draw_and_guess, {});
    expect(drawAndGuess.game).toMatchObject({ state: "guessing", turn_user_id: reviewer.userId });
    expect(drawAndGuess.current_round).toMatchObject({ drawer_user_id: partner.userId });
    expect(await signedFile(t, reviewer, drawAndGuess.current_round!.drawing_media_asset_id!)).toEqual(fixture("guess_drawing"));

    const state = await t.run(async (ctx) => ({
      alerts: (await ctx.db.query("notification_outbox").collect()).filter(
        (row) => row.recipient_user_id === reviewer.userId && row.apns_push_type === "alert",
      ),
      activity: await ctx.db.query("couple_activity_events").collect(),
      streak: await ctx.db.query("streak_states").collect(),
      partnerRow: await ctx.db.query("review_demo_partners").first(),
    }));
    expect(state.alerts).toEqual([]);
    expect(state.activity.every((event) => event.user_id === partner.userId && event.couple_id === coupleId)).toBe(true);
    // Only the partner showed up today, so the broken streak keeps its restore offer.
    expect(state.streak).toMatchObject([{ current_count: 0 }]);
    expect(state.streak[0].last_qualified_date).toBeUndefined();
    expect(state.streak[0].restorable_count).toBeGreaterThan(0);
    // The files belong to the couple now.
    expect(state.partnerRow!.staged_media).toBeUndefined();
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("refuses a partner without staged media", async () => {
    const t = newTest();
    const { reviewer, codeId } = await demoSetup(t, { staged: false });
    await expect(redeem(t, codeId, reviewer.userId)).rejects.toThrow(/55000.*mint-review-codes/);
    expect(await t.run((ctx) => ctx.db.query("couples").collect())).toEqual([]);
  });

  test("is idempotent for the same reviewer even at the redemption ceiling", async () => {
    const t = newTest();
    const { reviewer, codeId } = await demoSetup(t);
    const coupleId = await redeem(t, codeId, reviewer.userId);
    expect(await redeem(t, codeId, reviewer.userId)).toBe(coupleId);
    const code = await t.run((ctx) => ctx.db.query("review_access_codes").first());
    expect(code!.redemption_count).toBe(1);
    expect(await t.run((ctx) => ctx.db.query("couples").collect())).toHaveLength(1);
  });

  test("a consumed code rejects a new reviewer", async () => {
    const t = newTest();
    const { codeId, reviewer } = await demoSetup(t);
    await redeem(t, codeId, reviewer.userId);
    const second = await createSignedInUser(t);
    await expect(redeem(t, codeId, second.userId)).rejects.toThrow(/22023.*review access code is not available/);
  });

  test("a revoked, expired, or unknown code cannot be redeemed, even as a replay", async () => {
    const t = newTest();
    const { codeId, reviewer } = await demoSetup(t);
    await redeem(t, codeId, reviewer.userId);
    expect(await t.mutation(internal.review.revoke_review_access_codes, {})).toBe(1);
    await expect(redeem(t, codeId, reviewer.userId)).rejects.toThrow(/22023/);
    await expect(redeem(t, newUuid(), reviewer.userId)).rejects.toThrow(/22023/);
    expect(await t.mutation(internal.review.revoke_review_access_codes, {})).toBe(0);
    const revoked = await t.run((ctx) => ctx.db.query("review_access_codes").first());
    const timestamp = await transactionClock(t);
    expect(revoked).toMatchObject({ status: "revoked", revoked_at: timestamp(NOW.toISOString()) });
  });

  test("refuses reviewers and partners that already have a couple", async () => {
    const t = newTest();
    const { partner, codeId, reviewer } = await demoSetup(t);
    await expect(redeem(t, codeId, partner.userId)).rejects.toThrow(/23514.*reviewer cannot be the seeded partner/);

    const busy = await createCouple(t, { entitled: false });
    await expect(redeem(t, codeId, busy.first.userId)).rejects.toThrow(/23505.*reviewer already has an active couple/);

    await redeem(t, codeId, reviewer.userId);
    const code2 = await t.mutation(internal.review.issue_review_access_code, {
      p_code: "SEC0ND",
      p_seeded_partner_user_id: partner.userId,
    });
    const another = await createSignedInUser(t);
    await expect(redeem(t, code2, another.userId)).rejects.toThrow(
      /23505.*seeded partner still has an active couple; run reset before minting/,
    );
  });

  test("refuses a pair with an active block", async () => {
    const t = newTest();
    const { partner, reviewer, codeId } = await demoSetup(t);
    await t.run(async (ctx) => {
      const [low, high] = [partner.userId, reviewer.userId].sort();
      const pairId = newUuid();
      await ctx.db.insert("relationship_pairs", { id: pairId, user_low_id: low, user_high_id: high, created_at: NOW.toISOString() });
      await ctx.db.insert("relationship_blocks", {
        id: newUuid(),
        pair_id: pairId,
        blocked_by_user_id: reviewer.userId,
        blocked_user_id: partner.userId,
        created_at: NOW.toISOString(),
      });
    });
    await expect(redeem(t, codeId, reviewer.userId)).rejects.toThrow(/42501.*review pair is blocked/);
  });
});

describe("stage_review_demo_media", () => {
  test("refuses a file that is not the manifest's and keeps the earlier files", async () => {
    const t = newTest();
    await demoSetup(t);
    const before = await t.run(async (ctx) => (await ctx.db.query("review_demo_partners").first())!.staged_media);

    const altered = fixture("widget_drawing");
    altered[0] ^= 0xff;
    const wrong = await uploadDemoMedia(t, { widget_drawing: altered });
    expect(await failure(stage(t, wrong))).toMatchObject({ code: "23514", message: expect.stringContaining("widget_drawing") });

    const { cabin_cocoa: _missing, ...incomplete } = await uploadDemoMedia(t);
    await expect(stage(t, incomplete as StagedMedia)).rejects.toThrow(/cabin_cocoa/);

    const shared = await uploadDemoMedia(t);
    await expect(stage(t, { ...shared, beach_ice_cream: shared.beach_dunes })).rejects.toThrow(/its own upload/);
    expect(await t.run(async (ctx) => (await ctx.db.query("review_demo_partners").first())!.staged_media)).toEqual(before);
  });

  test("the orphan file sweep keeps staged files", async () => {
    const t = newTest();
    await demoSetup(t);
    await storeBlob(t, new TextEncoder().encode("an upload nobody finalized"), "image/jpeg");
    const removed = await t.run(async (ctx) => (await sweepOrphanStorage(ctx, Date.now() + 60_000, 500, null)).removed);
    expect(removed).toBe(1);
    expect(await storedBlobCount(t)).toBe(REVIEW_DEMO_MEDIA_KEYS.length);
  });

  test("staging again deletes the files staged before", async () => {
    const t = newTest();
    await demoSetup(t);
    const second = await uploadDemoMedia(t);
    await stage(t, second);
    expect(await storedBlobCount(t)).toBe(REVIEW_DEMO_MEDIA_KEYS.length);
  });
});

describe("review code lookup", () => {
  test("finds only active, unexpired codes and hashes with SHA-256", async () => {
    const t = newTest();
    const { codeId } = await demoSetup(t);
    expect((await t.query(internal.review.find_active_review_access_code, { p_code: "ABC123" }))?.id).toBe(codeId);
    expect(await t.query(internal.review.find_active_review_access_code, { p_code: "ZZZZZZ" })).toBeNull();
    expect(await t.query(internal.review.hash_review_access_code, { p_code: "ABC123" })).toBe(
      "e0bebd22819993425814866b62701e2919ea26f1370499c1037b53b9d49c2c8a",
    );

    vi.setSystemTime(new Date(NOW.getTime() + 31 * 86_400_000));
    expect(await t.query(internal.review.find_active_review_access_code, { p_code: "ABC123" })).toBeNull();
  });

  test("issuing validates the code row", async () => {
    const t = newTest();
    const { partner } = await demoSetup(t);
    await expect(
      t.mutation(internal.review.issue_review_access_code, { p_code: "ABC123", p_seeded_partner_user_id: partner.userId }),
    ).rejects.toThrow(/23505.*review_access_codes_code_hash_unique/);
    await expect(
      t.mutation(internal.review.issue_review_access_code, { p_code: "N0PRTN", p_seeded_partner_user_id: null }),
    ).rejects.toThrow(/23514.*review_access_codes_prepaired_partner_check/);
    await expect(
      t.mutation(internal.review.issue_review_access_code, { p_code: "review-1", p_seeded_partner_user_id: partner.userId }),
    ).rejects.toThrow(/23514.*invalid invite code/);
    await expect(
      t.mutation(internal.review.issue_review_access_code, {
        p_code: "ZER000",
        p_seeded_partner_user_id: partner.userId,
        p_max_redemptions: 0,
      }),
    ).rejects.toThrow(/23514/);
    // The purchase-flow scenario needs no partner, and an explicit null never expires.
    await t.mutation(internal.review.issue_review_access_code, {
      p_code: "PAY000",
      p_seeded_partner_user_id: null,
      p_scenario: "purchase_flow_unentitled",
      p_expires_at: null,
    });
    const code = await t.query(internal.review.find_active_review_access_code, { p_code: "PAY000" });
    expect(code).toMatchObject({ scenario: "purchase_flow_unentitled", max_redemptions: 1, redemption_count: 0 });
    expect(code!.expires_at).toBeUndefined();
  });
});

describe("demo partners", () => {
  test("registers, lists, and re-registers a slot", async () => {
    const t = newTest();
    const first = await createSignedInUser(t, { name: "p1" });
    const second = await createSignedInUser(t, { name: "p2" });
    await t.mutation(internal.review.register_review_demo_partner, { p_slot: 2, p_user_id: second.userId, p_display_name: "Sam" });
    await t.mutation(internal.review.register_review_demo_partner, { p_slot: 1, p_user_id: first.userId, p_display_name: "Alex" });
    expect(await t.query(internal.review.list_review_demo_partners, {})).toEqual([
      { slot: 1, user_id: first.userId, display_name: "Alex" },
      { slot: 2, user_id: second.userId, display_name: "Sam" },
    ]);

    await t.mutation(internal.review.register_review_demo_partner, { p_slot: 1, p_user_id: first.userId, p_display_name: "Alexander" });
    expect((await t.query(internal.review.list_review_demo_partners, {}))[0].display_name).toBe("Alexander");
    const profile = await t.run((ctx) =>
      ctx.db.query("profiles").withIndex("by_user_id", (q) => q.eq("user_id", first.userId)).unique(),
    );
    expect(profile).toMatchObject({
      display_name: "Alexander",
      time_zone_id: "Europe/Oslo",
      moderation_status: "visible",
    });
    expect(profile!.onboarding_completed_at).toBeDefined();

    await expect(
      t.mutation(internal.review.register_review_demo_partner, { p_slot: 3, p_user_id: first.userId, p_display_name: "Dup" }),
    ).rejects.toThrow(/23505.*review_demo_partners_user_unique/);
    await expect(
      t.mutation(internal.review.register_review_demo_partner, { p_slot: 10, p_user_id: first.userId, p_display_name: "Far" }),
    ).rejects.toThrow(/23514/);
    await expect(
      t.mutation(internal.review.register_review_demo_partner, { p_slot: 4, p_user_id: newUuid(), p_display_name: "Ghost" }),
    ).rejects.toThrow(/23503/);
  });

  test("ensure_review_partner restores a hidden profile and keeps an existing time zone", async () => {
    const t = newTest();
    const user = await createSignedInUser(t, { timeZone: "Asia/Tokyo" });
    await t.run(async (ctx) => {
      const profile = await ctx.db.query("profiles").withIndex("by_user_id", (q) => q.eq("user_id", user.userId)).unique();
      await ctx.db.patch(profile!._id, { moderation_status: "hidden", deleted_at: NOW.toISOString() });
    });
    expect(await t.mutation(internal.review.ensure_review_partner, { p_user_id: user.userId, p_display_name: "Back" })).toBeNull();
    const profile = await t.run((ctx) =>
      ctx.db.query("profiles").withIndex("by_user_id", (q) => q.eq("user_id", user.userId)).unique(),
    );
    expect(profile).toMatchObject({ display_name: "Back", moderation_status: "visible", time_zone_id: "Asia/Tokyo" });
    expect(profile!.deleted_at).toBeUndefined();
  });
});

describe("reset_review_demo", () => {
  test("deletes the demo couple and its content and leaves real couples alone", async () => {
    const t = newTest();
    const { partner, reviewer, codeId } = await demoSetup(t);
    const demoCoupleId = await redeem(t, codeId, reviewer.userId);
    const real = await createCouple(t, { entitled: false });

    // Content the reviewer created while testing.
    await t.run(async (ctx) => {
      const dayId = await getOrCreateTodayCoupleDay(ctx, demoCoupleId);
      await ctx.db.insert("couple_activity_events", {
        id: newUuid(),
        couple_id: demoCoupleId,
        user_id: reviewer.userId,
        couple_day_id: dayId,
        activity_kind: "memory_created",
        occurred_at: NOW.toISOString(),
        dedupe_key: newUuid(),
        metadata: {},
        created_at: NOW.toISOString(),
      });
      await ctx.db.insert("conversation_threads", {
        id: newUuid(),
        couple_id: demoCoupleId,
        kind: "memory",
        created_by_user_id: reviewer.userId,
        created_at: NOW.toISOString(),
        updated_at: NOW.toISOString(),
        moderation_status: "visible",
      });
    });

    // The next cycle's files, staged before the reset.
    await stage(t, await uploadDemoMedia(t));
    expect(await storedBlobCount(t)).toBe(2 * REVIEW_DEMO_MEDIA_KEYS.length);

    expect(await t.mutation(internal.review.reset_review_demo, {})).toBe(1);

    const left = await t.run(async (ctx) => ({
      couples: await ctx.db.query("couples").collect(),
      members: await ctx.db.query("couple_members").collect(),
      sessions: await ctx.db.query("review_access_sessions").collect(),
      streaks: await ctx.db.query("streak_states").collect(),
      locations: await ctx.db.query("latest_partner_locations").collect(),
      sharing: await ctx.db.query("location_sharing_preferences").collect(),
      threads: await ctx.db.query("conversation_threads").collect(),
      events: await ctx.db.query("relationship_sync_events").collect(),
      days: await ctx.db.query("couple_days").collect(),
      activity: await ctx.db.query("couple_activity_events").collect(),
      transactions: await ctx.db.query("storekit_transactions").collect(),
      media: await ctx.db.query("media_assets").collect(),
      memories: await ctx.db.query("memories").collect(),
      letters: await ctx.db.query("letters").collect(),
      countdowns: await ctx.db.query("countdowns").collect(),
      answers: await ctx.db.query("daily_question_answers").collect(),
      revisions: await ctx.db.query("widget_drawing_revisions").collect(),
      boardGames: await ctx.db.query("board_games").collect(),
      drawings: await ctx.db.query("game_moves").collect(),
      settings: await ctx.db.query("game_settings").collect(),
      usage: await ctx.db.query("media_storage_usage").collect(),
      partnerRow: await ctx.db.query("review_demo_partners").first(),
    }));
    expect(left.couples.map((couple) => couple.id)).toEqual([real.coupleId]);
    expect(left.members.every((member) => member.couple_id === real.coupleId)).toBe(true);
    for (const rows of [
      left.sessions, left.streaks, left.locations, left.sharing, left.threads, left.events, left.days, left.activity,
      left.transactions, left.media, left.memories, left.letters, left.countdowns, left.answers, left.revisions,
      left.boardGames, left.drawings, left.settings, left.usage,
    ]) {
      expect(rows).toEqual([]);
    }
    // The couple's files and the staged ones are gone.
    expect(await storedBlobCount(t)).toBe(0);
    expect(left.partnerRow!.staged_media).toBeUndefined();

    // The partner is free to be redeemed again with a new code and new files.
    await stage(t, await uploadDemoMedia(t));
    const next = await t.mutation(internal.review.issue_review_access_code, {
      p_code: "AGA1NN",
      p_seeded_partner_user_id: partner.userId,
    });
    expect(await redeem(t, next, reviewer.userId)).not.toBe(demoCoupleId);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });
});

describe("the demo partner in the board games", () => {
  /** A reviewer in a demo couple with a subscription, so the games open. */
  async function reviewerInDemoCouple() {
    const t = newTest();
    const { partner, reviewer } = await demoSetup(t);
    await reviewer.as.mutation(api.pairing.accept_pairing_invite, { p_invite_code: "ABC123", ...op() });
    await grantLifetime(t, reviewer.userId);
    return { t, partner, reviewer };
  }

  const boardGame = async (user: TestUser, kind: BoardGameKind) =>
    (await user.as.query(api.boardGames.get_board_games, {})).games.find((game) => game.kind === kind)!;

  /** The reviewer plays the first move the rules accept until the turn passes to the partner. Returns the game then. */
  async function playUntilTurnPasses(reviewer: TestUser, kind: BoardGameKind) {
    const rules = rulesFor(kind);
    let game = await boardGame(reviewer, kind);
    while (game.turn_user_id === reviewer.userId) {
      const state = replay(rules, game.moves)!;
      const move = Array.from({ length: rules.moveLimit }, (_, index) => index).find((candidate) => rules.apply(state, candidate) !== null)!;
      await reviewer.as.mutation(api.boardGames.make_move, { ...op(), p_game_id: game.id, p_expected_version: game.version, p_move: move });
      game = await boardGame(reviewer, kind);
    }
    return game;
  }

  test.each(["connect_four", "ludo"] as const)("replies to the reviewer's move in %s", async (kind) => {
    const { t, partner, reviewer } = await reviewerInDemoCouple();
    const handed = await playUntilTurnPasses(reviewer, kind);
    expect(handed.turn_user_id).toBe(partner.userId);

    await t.finishAllScheduledFunctions(vi.runAllTimers);

    const after = await boardGame(reviewer, kind);
    expect(after.moves.slice(0, handed.moves.length)).toEqual(handed.moves);
    expect(after.moves.length).toBeGreaterThan(handed.moves.length);
    expect(after.turn_user_id).toBe(reviewer.userId);
    const reviewerPlayer = after.first_user_id === reviewer.userId ? 1 : 2;
    const players = movers(rulesFor(kind), after.moves)!;
    expect(players.slice(handed.moves.length).every((player) => player !== reviewerPlayer)).toBe(true);
  });

  test("a regular couple's partner is left to move on their own", async () => {
    const t = newTest();
    const couple = await createCouple(t);
    const { first, second } = couple;
    await first.as.mutation(api.games.set_game_settings, { p_play_style: "against", p_language: "en" });
    const game = await first.as.mutation(api.boardGames.ensure_board_game, { p_kind: "connect_four" });
    await first.as.mutation(api.boardGames.make_move, { ...op(), p_game_id: game.id, p_expected_version: game.version, p_move: 3 });

    await t.finishAllScheduledFunctions(vi.runAllTimers);

    const after = await boardGame(second, "connect_four");
    expect(after.moves).toEqual([3]);
    expect(after.turn_user_id).toBe(second.userId);
  });
});
