import { afterEach, beforeEach, describe, expect, test, vi } from "vitest";
import { api, internal } from "./_generated/api";
import type { Doc } from "./_generated/dataModel";
import { newUuid } from "./lib/ids";
import { isFreeTrialPayload } from "./lib/storekit";
import { deliverDuePushes } from "./push.testing";
import { seedProducts, storekitArgs } from "./storekit.testHelpers";
import { addDevice, createCouple, createSignedInUser, newTest, transactionClock, type TestConvex, type TestUser } from "./test.setup";

const NOW = new Date("2026-10-10T12:00:00.000Z");
const hoursFromNow = (hours: number) => new Date(NOW.getTime() + hours * 3_600_000).toISOString();

beforeEach(() => {
  vi.useFakeTimers();
  vi.setSystemTime(NOW);
});
afterEach(() => {
  vi.useRealTimers();
  vi.unstubAllEnvs();
});

async function tokenFor(user: TestUser): Promise<string> {
  return await user.as.mutation(api.access.get_or_create_app_account_token, { p_user_id: user.userId });
}

async function transactions(t: TestConvex) {
  return await t.run((ctx) => ctx.db.query("storekit_transactions").collect());
}

describe("record_verified_storekit_transaction", () => {
  test("stores the payload and an active transaction that entitles the user", async () => {
    const t = newTest();
    await seedProducts(t);
    const user = await createSignedInUser(t);
    const token = await tokenFor(user);

    const result = await t.mutation(
      internal.storekit.record_verified_storekit_transaction,
      storekitArgs({ userId: user.userId, token, expiresAt: hoursFromNow(72) }),
    );

    expect(result).toMatchObject({ ok: true });
    const rows = await transactions(t);
    expect(rows).toHaveLength(1);
    expect(rows[0]).toMatchObject({
      user_id: user.userId,
      app_account_token: token,
      status: "active",
      environment: "sandbox",
    });
    expect(result).toMatchObject({ productId: rows[0].product_id, transactionId: rows[0].id, payloadId: rows[0].raw_payload_id });

    const snapshot = await user.as.query(api.access.get_access_snapshot, {});
    expect(snapshot[0].user_entitlement).toMatchObject({ is_entitled: true, source: "storekit", status: "active" });
  });

  test("rejects a missing user, a missing token, and another user's token", async () => {
    const t = newTest();
    await seedProducts(t);
    const alice = await createSignedInUser(t);
    const bob = await createSignedInUser(t);
    const aliceToken = await tokenFor(alice);
    const record = (args: Parameters<typeof storekitArgs>[0]) =>
      t.mutation(internal.storekit.record_verified_storekit_transaction, storekitArgs(args));

    expect(await record({ userId: null, token: aliceToken })).toEqual({ ok: false, error: "Invalid user", status: 401 });
    expect(await record({ userId: alice.userId, token: null })).toEqual({
      ok: false,
      error: "Apple transaction is missing appAccountToken",
      status: 403,
    });
    expect(await record({ userId: bob.userId, token: aliceToken })).toEqual({
      ok: false,
      error: "Apple transaction belongs to a different user",
      status: 403,
    });
    expect(await transactions(t)).toHaveLength(0);
  });

  test("rejects a transaction id already owned by another user", async () => {
    const t = newTest();
    await seedProducts(t);
    const alice = await createSignedInUser(t);
    const bob = await createSignedInUser(t);
    await t.mutation(
      internal.storekit.record_verified_storekit_transaction,
      storekitArgs({ userId: alice.userId, token: await tokenFor(alice), transactionId: "shared-1" }),
    );

    const result = await t.mutation(
      internal.storekit.record_verified_storekit_transaction,
      storekitArgs({ userId: bob.userId, token: await tokenFor(bob), transactionId: "shared-1" }),
    );
    expect(result).toEqual({ ok: false, error: "Apple transaction belongs to a different user", status: 403 });
    expect((await transactions(t))[0].user_id).toBe(alice.userId);
  });

  test("rejects a product that is unknown or inactive", async () => {
    const t = newTest();
    await seedProducts(t);
    const user = await createSignedInUser(t);
    const token = await tokenFor(user);
    const unknown = await t.mutation(
      internal.storekit.record_verified_storekit_transaction,
      storekitArgs({ userId: user.userId, token, productId: "no.paeonia.unknown" }),
    );
    expect(unknown).toEqual({ ok: false, error: "Apple product is not active in Paeonia", status: 400 });

    await t.run(async (ctx) => {
      const product = await ctx.db
        .query("subscription_products")
        .withIndex("by_apple_product_id", (q) => q.eq("apple_product_id", "no.paeonia.couple"))
        .unique();
      await ctx.db.patch(product!._id, { is_active: false });
    });
    const inactive = await t.mutation(
      internal.storekit.record_verified_storekit_transaction,
      storekitArgs({ userId: user.userId, token }),
    );
    expect(inactive).toMatchObject({ ok: false, status: 400 });
  });

  test("one paying partner unlocks the couple for both, and outsiders see nothing", async () => {
    const t = newTest();
    await seedProducts(t);
    const couple = await createCouple(t, { entitled: false });
    const outsider = await createSignedInUser(t);
    const [first, second] = [couple.first, couple.second];

    expect((await second.as.query(api.access.get_access_snapshot, {}))[0].couple_entitlement).toMatchObject({ is_entitled: false });

    await t.mutation(
      internal.storekit.record_verified_storekit_transaction,
      storekitArgs({ userId: first.userId, token: await tokenFor(first), expiresAt: hoursFromNow(72) }),
    );

    const [snapshot] = await second.as.query(api.access.get_access_snapshot, {});
    expect(snapshot.user_entitlement?.is_entitled).toBe(false);
    expect(snapshot.couple_entitlement).toMatchObject({ couple_id: couple.coupleId, is_entitled: true, covering_user_id: first.userId });
    expect(snapshot.relationship_state).toMatchObject({ couple_id: couple.coupleId, partner_user_id: first.userId });

    expect((await outsider.as.query(api.access.get_access_snapshot, {}))[0].couple_entitlement).toBeNull();
    expect((await outsider.as.query(api.access.get_access_snapshot, {}))[0].user_entitlement).toMatchObject({ is_entitled: false });
  });
});

describe("record_storekit_server_notification", () => {
  async function setup() {
    const t = newTest();
    await seedProducts(t);
    const user = await createSignedInUser(t);
    return { t, user, token: await tokenFor(user) };
  }
  const base = (overrides: Record<string, unknown> = {}) => ({
    p_notification_uuid: newUuid(),
    p_notification_type: "DID_RENEW",
    p_subtype: null,
    p_environment: "sandbox",
    p_original_transaction_id: "orig-1",
    p_transaction_id: "tx-1",
    p_apple_product_id: "no.paeonia.couple",
    p_status: "active",
    p_expires_at: hoursFromNow(72),
    p_signed_notification_payload: "signed-notification",
    p_signed_transaction_info: "signed-transaction",
    p_payload_json: { notification: { notificationType: "DID_RENEW" } },
    ...overrides,
  });

  test("a notification without transaction info is accepted but not processed", async () => {
    const { t } = await setup();
    const result = await t.mutation(
      internal.storekit.record_storekit_server_notification,
      base({ p_original_transaction_id: null, p_transaction_id: null }),
    );
    expect(result).toEqual({ ok: true, duplicate: false, processed: false, status: 202 });
    const events = await t.run((ctx) => ctx.db.query("storekit_notification_events").collect());
    expect(events[0].processing_error).toBe("Apple notification did not include transaction info");
  });

  test("a renewal without a token finds the owner through the original transaction", async () => {
    const { t, user, token } = await setup();
    await t.mutation(
      internal.storekit.record_verified_storekit_transaction,
      storekitArgs({ userId: user.userId, token, transactionId: "tx-0", originalTransactionId: "orig-1" }),
    );
    const result = await t.mutation(
      internal.storekit.record_storekit_server_notification,
      base({ p_app_account_token: token, p_transaction_id: "tx-1" }),
    );
    expect(result).toMatchObject({ ok: true, processed: true, transaction: { ok: true } });
    expect((await transactions(t)).map((row) => row.transaction_id).sort()).toEqual(["tx-0", "tx-1"]);
  });

  test("a token that disagrees with the stored owner is a conflict", async () => {
    const { t, user, token } = await setup();
    const other = await createSignedInUser(t);
    await t.mutation(
      internal.storekit.record_verified_storekit_transaction,
      storekitArgs({ userId: user.userId, token, transactionId: "tx-1", originalTransactionId: "orig-1" }),
    );
    const result = await t.mutation(
      internal.storekit.record_storekit_server_notification,
      base({ p_app_account_token: await tokenFor(other) }),
    );
    expect(result).toEqual({
      ok: false,
      error: "Apple notification purchase owner does not match existing transaction owner",
      status: 409,
    });
  });

  test("rejects bad input as values", async () => {
    const { t } = await setup();
    const call = (overrides: Record<string, unknown>) =>
      t.mutation(internal.storekit.record_storekit_server_notification, base(overrides));
    expect(await call({ p_notification_uuid: null })).toEqual({ ok: false, error: "Invalid notification UUID", status: 400 });
    expect(await call({ p_notification_type: "  " })).toEqual({ ok: false, error: "Invalid notification type", status: 400 });
    expect(await call({ p_environment: "xcode" })).toEqual({ ok: false, error: "Invalid StoreKit environment", status: 400 });
    expect(await call({ p_payload_json: [] })).toEqual({ ok: false, error: "Invalid notification payload", status: 400 });
  });

});

/** A broken streak of five days that can be bought back now, for a couple of ten days. */
async function brokenStreakSetup() {
  const t = newTest();
  await seedProducts(t);
  const couple = await createCouple(t, { timeZones: ["Europe/Oslo", "Europe/Oslo"] });
  await t.run(async (ctx) => {
    await ctx.db.insert("streak_states", {
      couple_id: couple.coupleId,
      current_count: 0,
      longest_count: 5,
      restorable_count: 5,
      restorable_through_date: "2026-10-08",
      // The free save day is over, so the paid restore is open.
      save_deadline: hoursFromNow(-1),
      restore_deadline: hoursFromNow(24),
      updated_at: NOW.toISOString(),
    });
    for (const member of await ctx.db.query("couple_members").collect()) {
      await ctx.db.patch(member._id, { joined_at: hoursFromNow(-240) });
    }
  });
  return { t, couple, token: await tokenFor(couple.first) };
}
const restoreArgs = (userId: string | null, token: string | null, transactionId = "restore-1") => ({
  p_user_id: userId,
  p_app_account_token: token,
  p_apple_product_id: "no.paeonia.streak.restore",
  p_environment: "sandbox",
  p_original_transaction_id: transactionId,
  p_transaction_id: transactionId,
  p_purchased_at: NOW.toISOString(),
  p_signed_payload: "signed",
  p_payload_json: { transactionInfo: {} },
});

describe("streak restore recording", () => {
  test("restores the shared streak once and replays safely", async () => {
    const { t, couple, token } = await brokenStreakSetup();
    const first = await t.mutation(internal.storekit.record_verified_streak_restore, restoreArgs(couple.first.userId, token));
    expect(first).toEqual({ ok: true, restoredCount: 5, replayed: false });
    const again = await t.mutation(internal.storekit.record_verified_streak_restore, restoreArgs(couple.first.userId, token));
    expect(again).toEqual({ ok: true, restoredCount: 5, replayed: true });

    const [restoration] = await t.run((ctx) => ctx.db.query("streak_restorations").collect());
    expect(restoration).toMatchObject({ couple_id: couple.coupleId, purchaser_user_id: couple.first.userId, status: "applied" });
    expect(await t.mutation(internal.storekit.mark_streak_restore_refunded, { p_environment: "sandbox", p_transaction_id: "restore-1" })).toBe(true);
    expect(await t.mutation(internal.storekit.mark_streak_restore_refunded, { p_environment: "sandbox", p_transaction_id: "restore-1" })).toBe(false);
    const [refunded] = await t.run((ctx) => ctx.db.query("streak_restorations").collect());
    expect(refunded.status).toBe("refunded");
  });

  test("fails with the Edge Function messages", async () => {
    const { t, couple, token } = await brokenStreakSetup();
    const call = (args: ReturnType<typeof restoreArgs>) => t.mutation(internal.storekit.record_verified_streak_restore, args);
    expect(await call(restoreArgs(null, token))).toEqual({ ok: false, error: "Invalid user", status: 401 });
    expect(await call(restoreArgs(couple.first.userId, null))).toEqual({
      ok: false,
      error: "Apple transaction is missing appAccountToken",
      status: 403,
    });
    expect(await call(restoreArgs(couple.first.userId, newUuid()))).toEqual({
      ok: false,
      error: "Apple appAccountToken is not registered",
      status: 403,
    });
    expect(await call(restoreArgs(couple.second.userId, token))).toEqual({
      ok: false,
      error: "Apple transaction belongs to a different user",
      status: 403,
    });
    expect(await call({ ...restoreArgs(couple.first.userId, token), p_apple_product_id: "no.paeonia.couple" })).toEqual({
      ok: false,
      error: "Apple product is not active in Paeonia",
      status: 400,
    });
    // Nothing is stored for failed attempts.
    expect(await t.run((ctx) => ctx.db.query("storekit_payloads").collect())).toHaveLength(0);
  });

  test("needs an entitled couple, and a streak that can be restored", async () => {
    const { t, couple, token } = await brokenStreakSetup();
    await t.run(async (ctx) => {
      const grants = await ctx.db.query("entitlement_grants").collect();
      for (const grant of grants) await ctx.db.patch(grant._id, { status: "revoked" });
    });
    expect(await t.mutation(internal.storekit.record_verified_streak_restore, restoreArgs(couple.first.userId, token))).toEqual({
      ok: false,
      error: "No entitled couple for this user",
      status: 403,
    });

    await t.run(async (ctx) => {
      const grants = await ctx.db.query("entitlement_grants").collect();
      for (const grant of grants) await ctx.db.patch(grant._id, { status: "active" });
      const state = await ctx.db.query("streak_states").first();
      await ctx.db.patch(state!._id, { restore_deadline: hoursFromNow(-1) });
    });
    expect(await t.mutation(internal.storekit.record_verified_streak_restore, restoreArgs(couple.first.userId, token))).toEqual({
      ok: false,
      error: "No streak is available to restore",
      status: 409,
    });
  });
});

describe("streak restore recording from an app that closes a payment it can't use", () => {
  test("says why a payment can never be used, also when the couple has no subscription", async () => {
    const { t, couple, token } = await brokenStreakSetup();
    const pay = (transactionId: string, purchasedAt: string) =>
      t.mutation(internal.storekit.record_verified_streak_restore, {
        ...restoreArgs(couple.first.userId, token, transactionId),
        p_closes_unused: true,
        p_purchased_at: purchasedAt,
      });
    const setGrants = (status: "active" | "revoked") =>
      t.run(async (ctx) => {
        for (const grant of await ctx.db.query("entitlement_grants").collect()) await ctx.db.patch(grant._id, { status });
      });
    const paidLate = hoursFromNow(25);
    vi.setSystemTime(new Date(hoursFromNow(26)));
    await setGrants("revoked");
    const late = { ok: false, error: "This payment came after the time to restore the streak", status: 409 };
    expect(await pay("late", paidLate)).toEqual(late);
    // One made in time still waits for the couple to renew.
    expect(await pay("in-time", NOW.toISOString())).toEqual({ ok: false, error: "No entitled couple for this user", status: 403 });

    await setGrants("active");
    expect(await pay("in-time", NOW.toISOString())).toMatchObject({ ok: true, restoredCount: 5 });
    await setGrants("revoked");
    expect(await pay("twice", NOW.toISOString())).toEqual({
      ok: false,
      error: "This payment's streak was already restored",
      status: 409,
    });
  });

  test("a payment is never used on another relationship, and one that was used stays used", async () => {
    const { t, couple, token } = await brokenStreakSetup();
    const pay = (transactionId: string, extra: Record<string, unknown> = {}) =>
      t.mutation(internal.storekit.record_verified_streak_restore, { ...restoreArgs(couple.first.userId, token, transactionId),
        p_closes_unused: true, ...extra });
    expect(await pay("used")).toMatchObject({ ok: true, restoredCount: 5 });

    // They break up. Their next partner's streak could be bought back at the very time of the payment.
    await t.run(async (ctx) => {
      for (const row of await ctx.db.query("couples").collect()) await ctx.db.patch(row._id, { status: "ended" });
      for (const row of await ctx.db.query("couple_members").collect()) await ctx.db.patch(row._id, { status: "left" });
    });
    const otherCouple = { ok: false, error: "This payment was for another relationship", status: 409 };
    expect(await pay("late")).toEqual(otherCouple);
    const next = await createCouple(t, { timeZones: ["Europe/Oslo", "Europe/Oslo"] });
    await t.run(async (ctx) => {
      const mine = (await ctx.db.query("couple_members").collect()).find((row) => row.user_id === next.first.userId)!;
      await ctx.db.patch(mine._id, { user_id: couple.first.userId });
      await ctx.db.insert("streak_states", {
        couple_id: next.coupleId,
        current_count: 0,
        longest_count: 9,
        restorable_count: 9,
        restorable_through_date: "2026-10-08",
        save_deadline: hoursFromNow(-1),
        restore_deadline: hoursFromNow(24),
        updated_at: NOW.toISOString(),
      });
    });
    expect(await pay("late")).toEqual(otherCouple);
    const untouched = await t.run((ctx) => ctx.db.query("streak_states").collect());
    expect(untouched.find((row) => row.couple_id === next.coupleId)).toMatchObject({ current_count: 0, restorable_count: 9 });

    // The first payment did its work, and a refund from Apple is told as a refund.
    expect(await pay("used")).toEqual({ ok: true, restoredCount: 5, replayed: true });
    expect(await pay("refunded", { p_revoked_at: NOW.toISOString() })).toEqual({
      ok: false,
      error: "Apple refunded this streak restore",
      status: 409,
    });
  });

  test("a new streak that breaks while the couple has no subscription leaves the payment waiting", async () => {
    const { t, couple, token } = await brokenStreakSetup();
    const pay = () =>
      t.mutation(internal.storekit.record_verified_streak_restore, {
        ...restoreArgs(couple.first.userId, token),
        p_closes_unused: true,
      });
    const setGrants = (status: "active" | "revoked") =>
      t.run(async (ctx) => {
        for (const grant of await ctx.db.query("entitlement_grants").collect()) await ctx.db.patch(grant._id, { status });
      });
    const waits = { ok: false, error: "No entitled couple for this user", status: 403 };
    await t.run(async (ctx) => {
      const state = await ctx.db.query("streak_states").first();
      await ctx.db.patch(state!._id, {
        current_count: 1,
        last_qualified_date: "2026-10-10",
        next_activity_deadline_at: hoursFromNow(30),
      });
    });
    await setGrants("revoked");
    expect(await pay()).toEqual(waits);

    vi.setSystemTime(new Date(hoursFromNow(31)));
    expect(await pay()).toEqual(waits);
    expect(await t.run((ctx) => ctx.db.query("streak_states").first())).toMatchObject({ current_count: 0 });
    await setGrants("active");
    expect(await pay()).toMatchObject({ ok: true, restoredCount: 5 });
  });

  describe("a couple with one app that closes payments and one that doesn't", () => {
    async function couplePays() {
      const { t, couple, token } = await brokenStreakSetup();
      const pay = (userId: string, payToken: string, transactionId: string, closes: boolean) =>
        t.mutation(internal.storekit.record_verified_streak_restore, {
          ...restoreArgs(userId, payToken, transactionId),
          ...(closes ? { p_closes_unused: true } : {}),
        });
      const secondToken = await tokenFor(couple.second);
      /** The next streak broke, and can be bought back now. */
      const breakAgain = () =>
        t.run(async (ctx) => {
          const state = await ctx.db.query("streak_states").first();
          await ctx.db.patch(state!._id, {
            current_count: 0,
            last_qualified_date: "2026-10-15",
            restorable_count: 6,
            restorable_through_date: "2026-10-15",
            save_deadline: hoursFromNow(167),
            restore_deadline: hoursFromNow(215),
            next_activity_deadline_at: hoursFromNow(143),
          });
        });
      return {
        t,
        breakAgain,
        oldApp: (transactionId: string) => pay(couple.first.userId, token, transactionId, false),
        newApp: (transactionId: string) => pay(couple.second.userId, secondToken, transactionId, true),
        updatedApp: (transactionId: string) => pay(couple.first.userId, token, transactionId, true),
      };
    }
    const waits = { ok: false, error: "No streak is available to restore", status: 409 };
    const alreadyBack = { ok: false, error: "This payment's streak was already restored", status: 409 };

    test("both pay for one streak: the first brings it back, and only the new app closes the other", async () => {
      const oldFirst = await couplePays();
      expect(await oldFirst.oldApp("old")).toMatchObject({ ok: true, restoredCount: 5 });
      expect(await oldFirst.newApp("new")).toEqual(alreadyBack);

      const newFirst = await couplePays();
      expect(await newFirst.newApp("new")).toMatchObject({ ok: true, restoredCount: 5 });
      expect(await newFirst.oldApp("old")).toEqual(waits);
    });

    test("the old app's payment that waited brings back the next streak, as it always did", async () => {
      const { newApp, oldApp, updatedApp, breakAgain } = await couplePays();
      expect(await newApp("new")).toMatchObject({ ok: true });
      expect(await oldApp("old")).toEqual(waits);
      vi.setSystemTime(new Date(hoursFromNow(170)));
      await breakAgain();
      expect(await oldApp("old")).toMatchObject({ ok: true, restoredCount: 6, replayed: false });
      expect(await updatedApp("old")).toEqual({ ok: true, restoredCount: 6, replayed: true });
    });

    test("someone who updates the app gets the payment that waited closed, and can pay again", async () => {
      const { t, newApp, oldApp, updatedApp, breakAgain } = await couplePays();
      expect(await newApp("new")).toMatchObject({ ok: true });
      expect(await oldApp("old")).toEqual(waits);
      vi.setSystemTime(new Date(hoursFromNow(170)));
      await breakAgain();
      expect(await updatedApp("old")).toMatchObject({ ok: false, status: 409 });
      expect(await t.run((ctx) => ctx.db.query("streak_states").first())).toMatchObject({ restorable_count: 6 });
    });
  });
});

describe("expire_stale_entitlements", () => {
  test("expires lapsed transactions and grants and tells a couple that lost its last entitlement", async () => {
    const t = newTest();
    await seedProducts(t);
    const couple = await createCouple(t, { entitled: false });
    await t.mutation(
      internal.storekit.record_verified_storekit_transaction,
      storekitArgs({ userId: couple.first.userId, token: await tokenFor(couple.first), expiresAt: hoursFromNow(1) }),
    );
    await t.run(async (ctx) => {
      await ctx.db.insert("entitlement_grants", {
        id: newUuid(),
        user_id: couple.second.userId,
        grant_kind: "test",
        status: "active",
        scope: "user",
        reason: "test",
        granted_by: "test",
        granted_at: NOW.toISOString(),
        expires_at: hoursFromNow(1),
        created_at: NOW.toISOString(),
        updated_at: NOW.toISOString(),
      });
    });

    // Nothing is stale yet.
    expect(await t.mutation(internal.storekit.expire_stale_entitlements, {})).toEqual([
      { storekit_transactions_expired: 0, storekit_transactions_in_billing_retry: 0, entitlement_grants_expired: 0 },
    ]);

    vi.setSystemTime(new Date(NOW.getTime() + 2 * 3_600_000));
    expect(await t.mutation(internal.storekit.expire_stale_entitlements, {})).toEqual([
      { storekit_transactions_expired: 1, storekit_transactions_in_billing_retry: 0, entitlement_grants_expired: 1 },
    ]);
    expect((await transactions(t))[0].status).toBe("expired");
    const events = await t.run((ctx) => ctx.db.query("relationship_sync_events").collect());
    expect(events.map((event) => event.user_id).sort()).toEqual([couple.first.userId, couple.second.userId].sort());
    expect(events[0]).toMatchObject({
      couple_id: couple.coupleId,
      event_kind: "entitlement_lost",
      reason: "entitlement_expired",
      relationship_status: "active",
      member_status: "active",
      local_purge_scope: { entitlement: "refresh", relationship_content: "hide", media_cache: "purge", widget_cache: "purge" },
    });
  });

  test("stays quiet while another member still has access", async () => {
    const t = newTest();
    await seedProducts(t);
    const couple = await createCouple(t, { entitled: true });
    await t.mutation(
      internal.storekit.record_verified_storekit_transaction,
      storekitArgs({ userId: couple.second.userId, token: await tokenFor(couple.second), expiresAt: hoursFromNow(1) }),
    );
    vi.setSystemTime(new Date(NOW.getTime() + 2 * 3_600_000));
    await t.mutation(internal.storekit.expire_stale_entitlements, {});
    expect(await t.run((ctx) => ctx.db.query("relationship_sync_events").collect())).toHaveLength(0);
  });

  test("queries report a lapsed row as not entitled before the expiry job runs", async () => {
    const t = newTest();
    await seedProducts(t);
    const couple = await createCouple(t, { entitled: false });
    await t.mutation(
      internal.storekit.record_verified_storekit_transaction,
      storekitArgs({ userId: couple.first.userId, token: await tokenFor(couple.first), expiresAt: hoursFromNow(1) }),
    );
    vi.setSystemTime(new Date(NOW.getTime() + 2 * 3_600_000));
    expect((await couple.first.as.query(api.access.get_access_snapshot, {}))[0].user_entitlement?.is_entitled).toBe(false);
    expect((await transactions(t))[0].status).not.toBe("expired");
    await t.mutation(internal.storekit.expire_stale_entitlements, {});
    expect((await transactions(t))[0].status).toBe("expired");
  });

  test("leaves a failed renewal to Apple for 60 days, then expires it", async () => {
    const t = newTest();
    await seedProducts(t);
    const user = await createSignedInUser(t);
    const token = await tokenFor(user);
    const record = (transactionId: string, status: string, expiresInHours: number) =>
      t.mutation(
        internal.storekit.record_verified_storekit_transaction,
        storekitArgs({ userId: user.userId, token, transactionId, status, expiresAt: hoursFromNow(expiresInHours) }),
      );
    await record("ended", "active", -1);
    await record("retrying", "billing_retry", -24);
    await record("given-up", "billing_retry", -61 * 24);

    expect(await t.mutation(internal.storekit.expire_stale_entitlements, {})).toEqual([
      { storekit_transactions_expired: 2, storekit_transactions_in_billing_retry: 0, entitlement_grants_expired: 0 },
    ]);
    const statuses = Object.fromEntries((await transactions(t)).map((row) => [row.transaction_id, row.status]));
    expect(statuses).toEqual({ ended: "expired", retrying: "billing_retry", "given-up": "expired" });
  });

  test("works through a backlog over several runs, 50 rows each, and a cron start waits for that run", async () => {
    const t = newTest();
    await t.run(async (ctx) => {
      for (let index = 0; index < 120; index += 1) {
        await ctx.db.insert("entitlement_grants", {
          id: newUuid(),
          user_id: newUuid(),
          grant_kind: "test",
          status: "active",
          scope: "user",
          reason: "test",
          granted_by: "test",
          granted_at: NOW.toISOString(),
          expires_at: hoursFromNow(-1),
          created_at: NOW.toISOString(),
          updated_at: NOW.toISOString(),
        });
      }
    });
    const zero = { storekit_transactions_expired: 0, storekit_transactions_in_billing_retry: 0, entitlement_grants_expired: 0 };
    expect(await t.mutation(internal.storekit.expire_stale_entitlements, {})).toEqual([{ ...zero, entitlement_grants_expired: 50 }]);
    expect(await t.mutation(internal.storekit.expire_stale_entitlements, {})).toEqual([zero]);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    const grants = await t.run((ctx) => ctx.db.query("entitlement_grants").collect());
    expect(grants.filter((grant) => grant.status === "expired")).toHaveLength(120);
  });

  test("an old failed renewal that expires sends no entitlement_lost event", async () => {
    const t = newTest();
    await seedProducts(t);
    const couple = await createCouple(t, { entitled: false });
    await t.mutation(
      internal.storekit.record_verified_storekit_transaction,
      storekitArgs({
        userId: couple.first.userId,
        token: await tokenFor(couple.first),
        status: "billing_retry",
        expiresAt: hoursFromNow(-61 * 24),
      }),
    );
    await t.mutation(internal.storekit.expire_stale_entitlements, {});
    expect((await transactions(t))[0].status).toBe("expired");
    expect(await t.run((ctx) => ctx.db.query("relationship_sync_events").collect())).toHaveLength(0);
  });

});

describe("queue_subscription_trial_reminders", () => {
  beforeEach(() => vi.stubEnv("PAEONIA_TEST_SUBSCRIPTION_NOTIFICATIONS", "true"));
  type Seed = { id: string; userId: string; user: TestUser };

  async function trial(
    t: TestConvex,
    name: string,
    options: {
      expiresInHours: number;
      discount?: string;
      transactionId?: string;
      devices?: string[];
    },
  ): Promise<Seed> {
    const user = await createSignedInUser(t, { name });
    for (const locale of options.devices ?? ["en"]) {
      await addDevice(t, user.userId, { locale, token: `${name}-${locale}` });
    }
    const id = await t.run(async (ctx) => {
      const product = await ctx.db
        .query("subscription_products")
        .withIndex("by_apple_product_id", (q) => q.eq("apple_product_id", "no.paeonia.couple.year"))
        .unique();
      const now = NOW.toISOString();
      await ctx.db.insert("storekit_payloads", {
        id: newUuid(),
        payload_kind: "transaction",
        environment: "sandbox",
        original_transaction_id: name,
        transaction_id: options.transactionId ?? name,
        payload_json: { transactionInfo: { offerType: 1, offerDiscountType: options.discount ?? "FREE_TRIAL" } },
        received_at: now,
        created_at: now,
      });
      const payload = (await ctx.db.query("storekit_payloads").order("desc").first())!;
      const id = newUuid();
      await ctx.db.insert("storekit_transactions", {
        id,
        user_id: user.userId,
        product_id: product!.id,
        environment: "sandbox",
        original_transaction_id: name,
        transaction_id: options.transactionId ?? name,
        status: "active",
        purchased_at: hoursFromNow(-12 * 24),
        expires_at: hoursFromNow(options.expiresInHours),
        is_free_trial: (options.discount ?? "FREE_TRIAL") === "FREE_TRIAL" ? true : undefined,
        raw_payload_id: payload.id,
        created_at: now,
        updated_at: now,
      });
      return id;
    });
    return { id, userId: user.userId, user };
  }

  async function reminders(t: TestConvex): Promise<Doc<"notification_outbox">[]> {
    return (await t.run((ctx) => ctx.db.query("notification_outbox").collect())).filter(
      (row) => row.kind === "subscription_trial_reminder",
    );
  }

  test.each(["sandbox", "xcode", "production"] as const)("%s trial warnings follow the environment and test opt-in at send time too", async (environment) => {
    const t = newTest();
    await seedProducts(t);
    const subscription = await trial(t, "test-trial", { expiresInHours: 24 });
    await t.run(async (ctx) => {
      const tx = (await ctx.db.query("storekit_transactions").collect()).find((row) => row.id === subscription.id)!;
      await ctx.db.patch(tx._id, { environment });
    });
    vi.stubEnv("PAEONIA_TEST_SUBSCRIPTION_NOTIFICATIONS", "");
    const runCron = () => t.mutation(internal.storekit.queue_subscription_trial_reminders, {});
    expect(await runCron()).toBe(environment === "production" ? 1 : 0);
    vi.stubEnv("PAEONIA_TEST_SUBSCRIPTION_NOTIFICATIONS", "true");
    await runCron();
    expect(await reminders(t)).toHaveLength(1);
    vi.stubEnv("PAEONIA_TEST_SUBSCRIPTION_NOTIFICATIONS", "");
    expect(await deliverDuePushes(t)).toHaveLength(environment === "production" ? 1 : 0);
  });

  test("queues verified free trials per device, in pages of a bounded size, once", async () => {
    const t = newTest();
    await seedProducts(t);
    const one = await trial(t, "trial-one", { expiresInHours: 48.5, devices: ["en", "nb-NO"] });
    const paid = await trial(t, "paid-intro", { expiresInHours: 48.6, discount: "PAY_AS_YOU_GO" });
    const two = await trial(t, "trial-two", { expiresInHours: 48.7 });
    const nonInitial = await trial(t, "noninitial-original", { expiresInHours: 48.3, transactionId: "noninitial-second" });
    const future = await trial(t, "future-trial", { expiresInHours: 96 });
    const noDevice = await trial(t, "no-device-trial", { expiresInHours: 48.2, devices: [] });

    // Each page reads one trial and schedules the next.
    await t.mutation(internal.storekit.queue_subscription_trial_reminders, { p_batch_size: 1 });
    await t.finishAllScheduledFunctions(vi.runAllTimers);
    let rows = (await reminders(t)).filter((row) => row.recipient_user_id === one.userId);
    expect(rows).toHaveLength(2);
    expect(rows.every((row) => row.redaction_level === "generic" && !row.title && !row.body)).toBe(true);
    expect(rows[0].payload).toMatchObject({
      deeplink: "paeonia://settings/subscription",
      subscription_id: one.id,
      route: "subscription",
      days_left: 2,
    });
    expect(Math.abs(Date.parse(rows[0].scheduled_for) - (NOW.getTime() + 0.5 * 3_600_000))).toBeLessThan(1000);

    for (const skipped of [paid, nonInitial, future, noDevice]) {
      expect(rows.some((row) => row.recipient_user_id === skipped.userId)).toBe(false);
    }

    expect((await reminders(t)).some((row) => row.recipient_user_id === two.userId)).toBe(true);
    expect(await reminders(t)).toHaveLength(3);
    expect(await t.mutation(internal.storekit.queue_subscription_trial_reminders, {})).toBe(0);

    // An expiry change from Apple removes the stale reminder, through the write helper.
    const { patchStorekitTransaction } = await import("./lib/storekit");
    await t.run(async (ctx) => {
      const tx = await ctx.db.query("storekit_transactions").withIndex("by_uuid", (q) => q.eq("id", one.id)).unique();
      await patchStorekitTransaction(ctx, tx!, { expires_at: hoursFromNow(72) });
    });
    rows = await reminders(t);
    expect(rows.some((row) => row.recipient_user_id === one.userId)).toBe(false);
    expect(rows).toHaveLength(1);

    await t.run(async (ctx) => {
      const tx = await ctx.db.query("storekit_transactions").withIndex("by_uuid", (q) => q.eq("id", two.id)).unique();
      await patchStorekitTransaction(ctx, tx!, { status: "expired" });
    });
    expect(await reminders(t)).toHaveLength(0);
    expect(await t.mutation(internal.storekit.queue_subscription_trial_reminders, {})).toBe(0);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("a trial found with less than a day left says one day, and goes out now", async () => {
    const t = newTest();
    await seedProducts(t);
    await trial(t, "late-trial", { expiresInHours: 10 });
    expect(await t.mutation(internal.storekit.queue_subscription_trial_reminders, {})).toBe(1);
    const [row] = await reminders(t);
    expect(row.payload).toMatchObject({ days_left: 1 });
    const timestamp = await transactionClock(t);
    expect(row.scheduled_for).toBe(timestamp(NOW.toISOString()));
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("skips a trial whose renewal is off, and drops a queued reminder when renewal turns off", async () => {
    const t = newTest();
    await seedProducts(t);
    const { patchStorekitTransaction } = await import("./lib/storekit");
    const setRenewalOff = (seed: Seed, value: true | undefined) =>
      t.run(async (ctx) => {
        const tx = await ctx.db.query("storekit_transactions").withIndex("by_uuid", (q) => q.eq("id", seed.id)).unique();
        await patchStorekitTransaction(ctx, tx!, { auto_renew_off: value });
      });
    const queue = () => t.mutation(internal.storekit.queue_subscription_trial_reminders, {});
    const off = await trial(t, "renewal-off", { expiresInHours: 48.5 });
    const on = await trial(t, "renewal-on", { expiresInHours: 48.5 });
    await setRenewalOff(off, true);
    expect(await queue()).toBe(1);
    expect((await reminders(t)).map((row) => row.recipient_user_id)).toEqual([on.userId]);

    // Turned off after it was queued: the write removes it, and turning renewal back on queues it again.
    await setRenewalOff(on, true);
    expect(await reminders(t)).toEqual([]);
    expect(await queue()).toBe(0);
    await setRenewalOff(on, undefined);
    expect(await queue()).toBe(1);

    // A queued reminder whose renewal is off by the send is dropped there too.
    await t.run(async (ctx) => {
      const tx = await ctx.db.query("storekit_transactions").withIndex("by_uuid", (q) => q.eq("id", on.id)).unique();
      await ctx.db.patch(tx!._id, { auto_renew_off: true });
    });
    vi.setSystemTime(new Date(hoursFromNow(1)));
    expect(await deliverDuePushes(t)).toEqual([]);
    expect((await reminders(t)).map((row) => row.last_error)).toEqual(["notification is out of date"]);
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });

  test("tells a payer who still waits for their partner, as it stands when the push goes out", async () => {
    vi.stubEnv("INVITE_CODE_PEPPER", "test-pepper-value-for-pairing-invite-hashes");
    const t = newTest();
    await seedProducts(t);
    let sequence = 0;
    const operation = () => ({
      p_client_operation_id: newUuid(),
      p_client_id: newUuid(),
      p_client_sequence: ++sequence,
      p_local_created_at: new Date().toISOString(),
    });
    const invite = async (payer: Seed) =>
      await payer.user.as.mutation(api.pairing.create_pairing_invite, { ...operation(), p_expires_at: hoursFromNow(24 * 30) });
    const partnerJoins = async (payer: Seed) => {
      const { invite_code: code } = await invite(payer);
      const partner = await createSignedInUser(t, { name: "Partner" });
      await partner.as.mutation(api.pairing.accept_pairing_invite, { p_invite_code: code, ...operation() });
    };
    const invited = await trial(t, "invited", { expiresInHours: 10, devices: ["en", "nb-NO"] });
    const noInvite = await trial(t, "no-invite", { expiresInHours: 48.5 });
    const paired = await trial(t, "paired", { expiresInHours: 48.5 });
    const joinsLater = await trial(t, "joins-later", { expiresInHours: 48.5 });
    const left = await trial(t, "left", { expiresInHours: 48.5 });
    await invite(invited);
    await partnerJoins(paired);
    await partnerJoins(left);
    expect(await t.mutation(internal.storekit.queue_subscription_trial_reminders, {})).toBe(6);
    // This partner joins after the reminder was queued, before it goes out.
    await partnerJoins(joinsLater);
    // This payer's partner joined, and then the payer left. Nobody is on the way.
    await left.user.as.mutation(api.relationship.leave_relationship, operation());

    vi.setSystemTime(new Date(hoursFromNow(1)));
    const recipientOf = new Map((await reminders(t)).map((row) => [row.target_device_id, row.recipient_user_id]));
    const sent = (await deliverDuePushes(t))
      .filter((push) => push.payload.type === "subscription_trial_reminder")
      .map((push) => [recipientOf.get(push.target_device_id), push.title, push.body]);
    expect(sent).toHaveLength(6);
    expect(sent).toEqual(
      expect.arrayContaining([
        [
          invited.userId,
          "Your free trial ends soon",
          "1 day left, and your partner hasn't joined yet. Review your subscription in the App Store.",
        ],
        [
          invited.userId,
          "Prøveperioden avsluttes snart",
          "1 dag igjen, og partneren din har ikke blitt med ennå. Se over abonnementet ditt i App Store.",
        ],
        [paired.userId, "Your free trial ends soon", "2 days left. Review your subscription in the App Store."],
        [joinsLater.userId, "Your free trial ends soon", "2 days left. Review your subscription in the App Store."],
        [noInvite.userId, "Your free trial ends soon", "2 days left. Review your subscription in the App Store."],
        [left.userId, "Your free trial ends soon", "2 days left. Review your subscription in the App Store."],
      ]),
    );
    await t.finishAllScheduledFunctions(vi.runAllTimers);
  });
});

describe("isFreeTrialPayload", () => {
  test("accepts only the free trial offer", () => {
    expect(isFreeTrialPayload({ transactionInfo: { offerType: 1, offerDiscountType: "FREE_TRIAL" } })).toBe(true);
    expect(isFreeTrialPayload({ transactionInfo: { offerType: "1", offerDiscountType: "free_trial" } })).toBe(true);
    expect(isFreeTrialPayload({ transactionInfo: { offerType: 1, offerDiscountType: "PAY_AS_YOU_GO" } })).toBe(false);
    expect(isFreeTrialPayload({ transactionInfo: { offerType: 2, offerDiscountType: "FREE_TRIAL" } })).toBe(false);
    expect(isFreeTrialPayload({ transactionInfo: {} })).toBe(false);
    expect(isFreeTrialPayload(null)).toBe(false);
  });
});
