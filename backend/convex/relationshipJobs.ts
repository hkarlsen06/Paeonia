import type { TransactionLimits } from "convex/server";
import { v } from "convex/values";
import { internal } from "./_generated/api";
import type { Doc } from "./_generated/dataModel";
import { internalMutation, type MutationCtx } from "./_generated/server";
import { chainIsRunning, recordChainPage } from "./lib/cronRuns";
import { getByUuid } from "./lib/db";
import { optionalTimestampArg } from "./lib/ids";
import {
  cleanupCoupleContent,
  isPurgeable,
  PARENTS_PER_CHUNK,
  purgeCoupleContent,
  ROWS_PER_CHUNK,
} from "./lib/relationshipCleanup";
import { endRelationshipForPair } from "./lib/relationshipEnd";
import { nowIso } from "./lib/time";
import { relationshipEndReason } from "./lib/validators";

// The relationship jobs that need lib/relationshipEnd.ts (which reaches every game through the badge
// code) and lib/relationshipCleanup.ts. They live in their own module so relationship.ts, whose
// get_relationship_sync_events query every open app subscribes to, does not load that code on each
// call. Convex evaluates a function's whole import graph on every call, and there is no lazy import.

/**
 * Ends the pair's active relationship. `relationship.leave_relationship` calls it after it has
 * checked the caller. Returns false when the pair has no active couple.
 */
export const end_relationship_for_pair = internalMutation({
  args: { pair_id: v.string(), initiated_by_user_id: v.string(), reason: relationshipEndReason },
  handler: async (ctx, args): Promise<boolean> =>
    await endRelationshipForPair(ctx, args.pair_id, args.initiated_by_user_id, args.reason),
});

// ---- cleanup (operator and cron) ----

/** The wait between two chunks, so a long cleanup stays under the server's write limit. */
const CHUNK_GAP_MS = 1000;

/**
 * Couples the purge run checks for ready files before it gives up. A check is four index reads, so
 * this many fit one mutation next to its chunk. Couples whose files never get deleted stay in range
 * and are checked again each run, and only more than this many of them could hide a purgeable
 * couple behind them.
 */
const PURGE_CANDIDATES_PER_RUN = 200;

/**
 * What a run keeps for itself after its chunk: the failure count, the next run and its
 * `job_chains` row. The chunk may use the rest of the transaction's limits.
 */
const RUN_RESERVE = { databaseQueries: 50, documentsRead: 200, documentsWritten: 20, bytesRead: 1 << 20, bytesWritten: 1 << 20 };

/**
 * A run is a cron start or a chained run that the run before it scheduled. A chained run takes
 * only couples whose last chunk worked, so a couple whose chunk throws waits for the next hourly start.
 */
type Due = { status: "ended" | "deleted"; now: string; chained: boolean };
type CleanupResult = { queued_media_count: number; sync_event_count: number };
type PurgeResult = { media_rows_deleted: number; content_rows_deleted: number; sync_event_count: number };

/**
 * The due couples of one status, in the order a run takes them: those whose last chunk worked,
 * by `delete_after`, then, for a cron start only, those whose chunks failed, fewest failures first.
 */
async function* dueCouples(ctx: MutationCtx, { status, now, chained }: Due): AsyncGenerator<Doc<"couples">> {
  yield* ctx.db
    .query("couples")
    .withIndex("by_status_purged_at_cleanup_failures_delete_after", (q) =>
      q.eq("status", status).eq("purged_at", undefined).eq("cleanup_failures", undefined).gt("delete_after", "").lte("delete_after", now),
    );
  if (chained) return;
  for await (const couple of ctx.db
    .query("couples")
    .withIndex("by_status_purged_at_cleanup_failures_delete_after", (q) =>
      q.eq("status", status).eq("purged_at", undefined).gte("cleanup_failures", 0),
    )) {
    if (couple.delete_after !== undefined && couple.delete_after <= now) yield couple;
  }
}

/**
 * Runs one chunk of one couple in its own transaction, within what the run has left of the
 * transaction's limits minus `RUN_RESERVE`. A nested mutation shares its parent's limits, so a
 * chunk that went over them would otherwise take the run down with it before the failure is
 * counted. A chunk that throws undoes only its own writes: the couple counts the failure, which
 * puts it behind every other due couple, and the error goes to the log with the couple's id.
 */
async function runChunk<Result>(
  ctx: MutationCtx,
  couple: Doc<"couples">,
  job: string,
  chunk: (transactionLimits: TransactionLimits) => Promise<Result>,
): Promise<Result | null> {
  try {
    const metrics = await ctx.meta.getTransactionMetrics();
    const limits: TransactionLimits = {};
    for (const [key, reserve] of Object.entries(RUN_RESERVE) as [keyof typeof RUN_RESERVE, number][]) {
      limits[key] = Math.max(0, metrics[key].remaining - reserve);
    }
    return await chunk(limits);
  } catch (error) {
    console.error(`${job} failed`, { couple_id: couple.id, error: String(error) });
    await ctx.db.patch(couple._id, { cleanup_failures: (couple.cleanup_failures ?? 0) + 1 });
    return null;
  }
}

/**
 * Schedules the next run a second later. A run calls it after every chunk: one that worked
 * changed rows, and after one that failed the next run takes only the couples that still work, so
 * a chain ends once no such couple is due.
 */
async function scheduleNextRun(
  ctx: MutationCtx,
  name: "relationship_cleanup" | "relationship_purge",
  job: typeof internal.relationshipJobs.cleanup_expired_relationship_content | typeof internal.relationshipJobs.purge_deleted_relationship_content,
  now: string,
) {
  const next = await ctx.scheduler.runAfter(CHUNK_GAP_MS, job, { p_now: now, p_chained: true });
  await recordChainPage(ctx, name, next);
}

/**
 * Hides one ended couple's content. Each run changes at most `ROWS_PER_CHUNK` rows and runs again a
 * second later (`scheduleNextRun`), so one big couple never holds up the others or hits the limits
 * of a single transaction. A couple leaves the range when its cleanup finishes.
 */
export const cleanup_expired_relationship_content = internalMutation({
  args: { p_now: v.optional(v.union(v.null(), v.string())), p_chained: v.optional(v.boolean()) },
  handler: async (ctx, args): Promise<({ couple_id: string } & CleanupResult)[]> => {
    const now = optionalTimestampArg(args.p_now) ?? nowIso();
    if (!args.p_chained && (await chainIsRunning(ctx, "relationship_cleanup"))) return [];
    let couple: Doc<"couples"> | null = null;
    for await (const candidate of dueCouples(ctx, { status: "ended", now, chained: args.p_chained === true })) {
      couple = candidate;
      break;
    }
    if (!couple) return [];
    const coupleId = couple.id;
    const result: CleanupResult | null = await runChunk(ctx, couple, "relationship cleanup", (transactionLimits): Promise<CleanupResult> =>
      ctx.runMutation(internal.relationshipJobs.cleanup_couple_chunk, { couple_id: coupleId, p_now: now }, { transactionLimits }),
    );
    await scheduleNextRun(ctx, "relationship_cleanup", internal.relationshipJobs.cleanup_expired_relationship_content, now);
    return result ? [{ couple_id: coupleId, ...result }] : [];
  },
});

/** One cleanup chunk of one couple, run by `cleanup_expired_relationship_content` in its own transaction. */
export const cleanup_couple_chunk = internalMutation({
  args: { couple_id: v.string(), p_now: v.string() },
  handler: async (ctx, args): Promise<CleanupResult> => {
    const couple = (await getByUuid(ctx, "couples", args.couple_id))!;
    const { done: _done, ...result } = await cleanupCoupleContent(ctx, couple, args.p_now, {
      left: ROWS_PER_CHUNK,
      parents: PARENTS_PER_CHUNK,
    });
    if (couple.cleanup_failures !== undefined) await ctx.db.patch(couple._id, { cleanup_failures: undefined });
    return result;
  },
});

/**
 * Hard deletes one deleted couple's content once its stored files are gone, in chunks like
 * the cleanup. A purged couple has `purged_at` and leaves the range.
 */
export const purge_deleted_relationship_content = internalMutation({
  args: { p_now: v.optional(v.union(v.null(), v.string())), p_chained: v.optional(v.boolean()) },
  handler: async (ctx, args): Promise<({ couple_id: string } & PurgeResult)[]> => {
    const now = optionalTimestampArg(args.p_now) ?? nowIso();
    if (!args.p_chained && (await chainIsRunning(ctx, "relationship_purge"))) return [];
    let checked = 0;
    for await (const couple of dueCouples(ctx, { status: "deleted", now, chained: args.p_chained === true })) {
      if (++checked > PURGE_CANDIDATES_PER_RUN) break;
      if (!(await isPurgeable(ctx, couple))) continue;
      const coupleId = couple.id;
      const result: PurgeResult | null = await runChunk(ctx, couple, "relationship purge", (transactionLimits): Promise<PurgeResult> =>
        ctx.runMutation(internal.relationshipJobs.purge_couple_chunk, { couple_id: coupleId }, { transactionLimits }),
      );
      await scheduleNextRun(ctx, "relationship_purge", internal.relationshipJobs.purge_deleted_relationship_content, now);
      return result ? [{ couple_id: coupleId, ...result }] : [];
    }
    return [];
  },
});

/** One purge chunk of one couple, run by `purge_deleted_relationship_content` in its own transaction. */
export const purge_couple_chunk = internalMutation({
  args: { couple_id: v.string() },
  handler: async (ctx, args): Promise<PurgeResult> => {
    const couple = (await getByUuid(ctx, "couples", args.couple_id))!;
    const { done: _done, ...result } = await purgeCoupleContent(ctx, couple, { left: ROWS_PER_CHUNK });
    if (couple.cleanup_failures !== undefined) await ctx.db.patch(couple._id, { cleanup_failures: undefined });
    return result;
  },
});
