/// <reference types="vite/client" />
// Shared test helpers. The two dots in the file name keep Convex from bundling this file.
import presence from "@convex-dev/presence/test";
import workpool from "@convex-dev/workpool/test";
import { getFunctionName, type FunctionReference } from "convex/server";
import { convexTest } from "convex-test";
import { onTestFinished, vi } from "vitest";
import { api, internal } from "./_generated/api";
import type { Doc } from "./_generated/dataModel";
import type { MutationCtx } from "./_generated/server";
import { ensureCurrentUser } from "./lib/auth";
import { scheduleDailyReminders } from "./lib/reminderTimes";
import { refreshStreakAfterDeviceTimeZoneChange, refreshStreakAfterProfileTimeZoneChange } from "./lib/streaks";
import { newUuid } from "./lib/ids";
import { LIMITS, rateLimiter, type RateLimitName } from "./lib/rateLimits";
import { knownMemberTimeZone } from "./lib/streakDeadlines";
import { nowIso } from "./lib/time";
import schema from "./schema";

export const modules = import.meta.glob(["./**/*.{ts,js}", "!./**/*.*.*"]);

/**
 * `enforceLimits` makes every function fail where Convex would refuse it, such as a mutation that
 * writes too much. An object sets lower limits, so a test can show that a job's reads stay bounded.
 */
export function newTest({
  enforceLimits = false,
}: { enforceLimits?: boolean | { documentsRead?: number; databaseQueries?: number } } = {}) {
  const t = convexTest({ schema, modules, transactionLimits: enforceLimits });
  // Names match convex.config.ts.
  workpool.register(t, "backgroundWorkpool");
  workpool.register(t, "analyticsWorkpool");
  workpool.register(t, "dataExportWorkpool");
  presence.register(t);
  return t;
}
export type TestConvex = ReturnType<typeof newTest>;

export type TestUser = {
  userId: string;
  subject: string;
  /** A handle that runs `run`, `mutation`, and `query` as this signed-in user. */
  as: ReturnType<TestConvex["withIdentity"]>;
};

/** The `relationship_state` part of `get_access_snapshot`, or null when the user has no current relationship. */
export async function relationshipStateOf(user: TestUser) {
  const [row] = await user.as.query(api.access.get_access_snapshot, {});
  return row.relationship_state;
}

/**
 * Signs in a user through Clerk-style identity claims and provisions them with
 * `ensureCurrentUser`, like the app does on first launch.
 */
export async function createSignedInUser(
  t: TestConvex,
  options: {
    subject?: string;
    name?: string;
    timeZone?: string;
    claims?: Record<string, string>;
  } = {},
): Promise<TestUser> {
  const subject = options.subject ?? `user_${newUuid()}`;
  const as = t.withIdentity({
    subject,
    issuer: "https://clerk.test",
    ...(options.name ? { name: options.name } : {}),
    ...options.claims,
  });
  const userId = await as.run((ctx) => ensureCurrentUser(ctx));
  if (options.timeZone) {
    await setTimeZone(t, userId, options.timeZone);
  }
  return { userId, subject, as };
}

/** Sets the onboarding time zone on a user's profile. */
export async function setTimeZone(t: TestConvex, userId: string, timeZone: string): Promise<void> {
  await t.run(async (ctx) => {
    const profile = await ctx.db
      .query("profiles")
      .withIndex("by_user_id", (q) => q.eq("user_id", userId))
      .unique();
    if (!profile) throw new Error("profile missing");
    await ctx.db.patch(profile._id, { time_zone_id: timeZone, time_zone_updated_at: nowIso() });
    await refreshStreakAfterProfileTimeZoneChange(ctx, userId, profile.time_zone_id, timeZone);
  });
}

/** Registers an active push device for a user. */
export async function addDevice(
  t: TestConvex,
  userId: string,
  options: { timeZone?: string; locale?: string; lastSeenAt?: string; token?: string } = {},
): Promise<Doc<"user_devices">> {
  return await t.run(async (ctx) => {
    const now = nowIso();
    const token = options.token ?? `token-${newUuid()}`;
    const id = await ctx.db.insert("user_devices", {
      id: newUuid(),
      user_id: userId,
      platform: "ios",
      push_token: token.padEnd(20, "x"),
      push_token_hash: token.padEnd(64, "0").slice(0, 64),
      apns_environment: "sandbox",
      locale: options.locale,
      time_zone_id: options.timeZone,
      last_seen_at: options.lastSeenAt ?? now,
      revision: 1,
      created_at: now,
      updated_at: now,
    });
    const device = (await ctx.db.get(id))!;
    await refreshStreakAfterDeviceTimeZoneChange(ctx, userId, device);
    return device;
  });
}

/** Sets whether `userId` shares their battery, as the profile row holds it. A missing choice means private. */
export async function setSharesBattery(t: TestConvex, userId: string, shares: boolean) {
  await t.run(async (ctx) => {
    const profile = await ctx.db.query("profiles").withIndex("by_user_id", (q) => q.eq("user_id", userId)).unique();
    await ctx.db.patch(profile!._id, { shares_battery: shares });
  });
}

/** Sets how `userId` shares their location in the couple: off, on, or on and paused for an hour, as the app's own choice leaves it. */
export async function setLocationSharing(t: TestConvex, coupleId: string, userId: string, state: "off" | "on" | "paused") {
  await t.run(async (ctx) => {
    const existing = await ctx.db
      .query("location_sharing_preferences")
      .withIndex("by_couple_id_user_id", (q) => q.eq("couple_id", coupleId).eq("user_id", userId))
      .unique();
    if (existing) await ctx.db.delete(existing._id);
    const now = nowIso();
    await ctx.db.insert("location_sharing_preferences", {
      couple_id: coupleId,
      user_id: userId,
      is_enabled: state !== "off",
      source: "settings_toggle",
      updates_while_closed: false,
      paused_until: state === "paused" ? new Date(Date.now() + 3_600_000).toISOString() : undefined,
      paused_time_zone_id: state === "paused" ? (await knownMemberTimeZone(ctx, userId)) ?? undefined : undefined,
      created_at: now,
      updated_at: now,
    });
  });
}

export type TestCouple = {
  coupleId: string;
  pairId: string;
  first: TestUser;
  second: TestUser;
};

/**
 * Creates two signed-in users who are active members of one active couple.
 * `entitled` (default true) gives the first user a lifetime grant.
 */
export async function createCouple(
  t: TestConvex,
  options: { timeZones?: [string, string]; entitled?: boolean } = {},
): Promise<TestCouple> {
  const first = await createSignedInUser(t, { name: "First Partner", timeZone: options.timeZones?.[0] });
  const second = await createSignedInUser(t, { name: "Second Partner", timeZone: options.timeZones?.[1] });
  const pairId = newUuid();
  const coupleId = newUuid();
  await t.run(async (ctx) => {
    const now = nowIso();
    const [low, high] = first.userId < second.userId ? [first.userId, second.userId] : [second.userId, first.userId];
    await ctx.db.insert("relationship_pairs", { id: pairId, user_low_id: low, user_high_id: high, created_at: now });
    await ctx.db.insert("couples", {
      id: coupleId,
      pair_id: pairId,
      status: "active",
      created_by_user_id: first.userId,
      created_at: now,
      updated_at: now,
    });
    for (const [user, role] of [
      [first, "creator"],
      [second, "partner"],
    ] as const) {
      await ctx.db.insert("couple_members", {
        couple_id: coupleId,
        user_id: user.userId,
        role,
        status: "active",
        joined_at: now,
        updated_at: now,
      });
    }
    for (const user of [first, second]) await scheduleDailyReminders(ctx, user.userId, now);
  });
  if (options.entitled !== false) {
    await grantLifetime(t, first.userId);
  }
  return { coupleId, pairId, first, second };
}

/** Ends what `grantLifetime` gave, so nobody has a subscription. */
export async function endSubscriptions(t: TestConvex): Promise<void> {
  await t.run(async (ctx) => {
    for (const grant of await ctx.db.query("entitlement_grants").collect()) await ctx.db.delete(grant._id);
  });
}

/** Creates an active lifetime entitlement grant for a user. */
export async function grantLifetime(t: TestConvex, userId: string): Promise<void> {
  await t.mutation(internal.entitlementGrants.create_entitlement_grant, {
    p_user_id: userId,
    p_grant_kind: "lifetime",
    p_reason: "test",
    p_granted_by: "test.setup.ts",
  });
}

/** Marks an invite revoked, as `rotate_pairing_invite` and account deletion leave an old one. */
export async function revokeInvite(t: TestConvex, inviteId: string): Promise<void> {
  await t.run(async (ctx) => {
    const invite = await ctx.db.query("pairing_invites").withIndex("by_uuid", (q) => q.eq("id", inviteId)).unique();
    await ctx.db.patch(invite!._id, { status: "revoked", revoked_at: nowIso() });
  });
}

type CronPageArgs = { p_now?: string | null; cursor?: string | null };

/**
 * Runs one start of a cron job that pages through its work, and every page it schedules, and
 * returns how many documents the pages read together. Each page is its own transaction, as on the
 * server, and the count includes the mutations a page runs for each of its items.
 */
export async function documentsReadByCronRun(
  t: TestConvex,
  job: FunctionReference<"mutation", "internal", CronPageArgs, number>,
  args: CronPageArgs,
): Promise<number> {
  const name = getFunctionName(job);
  let reads = 0;
  for (let page: CronPageArgs | null = args; page !== null; ) {
    const pageArgs: CronPageArgs = page;
    reads += await t.run(async (ctx) => {
      await ctx.runMutation(job, pageArgs);
      return (await ctx.meta.getTransactionMetrics()).documentsRead.used;
    });
    page = await t.run(async (ctx) => {
      const next = (await ctx.db.system.query("_scheduled_functions").collect()).find(
        (scheduled) => scheduled.name === name && scheduled.state.kind === "pending",
      );
      if (!next) return null;
      await ctx.scheduler.cancel(next._id);
      return next.args[0] as CronPageArgs;
    });
  }
  return reads;
}

/** Convex pins Date inside a transaction and may advance it beyond a frozen wall clock. */
export async function transactionNow(t: TestConvex): Promise<number> {
  return await t.run(async () => Date.now());
}

export async function transactionIso(t: TestConvex, offsetMs = 0): Promise<string> {
  return new Date((await transactionNow(t)) + offsetMs).toISOString();
}

/** Maps a scenario's wall-clock dates to the clock pinned by its current database transaction. */
export async function transactionClock(t: TestConvex) {
  const offset = (await transactionNow(t)) - Date.now();
  return (wallTime: string | number | Date = Date.now()) =>
    new Date(new Date(wallTime).getTime() + offset).toISOString();
}

/**
 * Empties a bucket, as if its owner had just sent a whole burst. Freeze the clock first so nothing
 * refills. A sharded limit takes from two shards it picks at random, so this pins `Math.random`
 * for the rest of the test: every call then picks shards 0 and 1, and the next call after this
 * one is refused.
 */
export async function drainRateLimit(t: TestConvex, name: RateLimitName, key: string): Promise<void> {
  const config: { rate: number; capacity?: number; shards?: number } = LIMITS[name];
  const shards = config.shards ?? 1;
  if (shards > 1) {
    const random = vi.spyOn(Math, "random").mockReturnValue(0);
    onTestFinished(() => random.mockRestore());
  }
  // The largest count one call accepts: two shards' worth, or the whole bucket when unsharded.
  const capacity = config.capacity ?? config.rate;
  let count = Math.floor(shards > 2 ? (2 * capacity) / shards : capacity);
  await t.run(async (ctx) => {
    for (; count >= 1; count = Math.floor(count / 2)) {
      while ((await rateLimiter.limit(ctx, name, { key, count })).ok);
    }
  });
}

/** The tokens left in an unsharded bucket as last stored, or its capacity before its first use. */
export async function rateLimitValue(ctx: MutationCtx, name: RateLimitName, key?: string): Promise<number> {
  const row = await ctx.db
    .query("rate_limits")
    .withIndex("by_name_key_shard", (q) => q.eq("name", name).eq("key", key).eq("shard", 0))
    .unique();
  const config: { rate: number; capacity?: number } = LIMITS[name];
  return row?.value ?? config.capacity ?? config.rate;
}

/** Fills a bucket again. */
export async function resetRateLimit(ctx: MutationCtx, name: RateLimitName, key?: string): Promise<void> {
  const rows = await ctx.db
    .query("rate_limits")
    .withIndex("by_name_key_shard", (q) => q.eq("name", name).eq("key", key))
    .collect();
  for (const row of rows) await ctx.db.delete(row._id);
}
