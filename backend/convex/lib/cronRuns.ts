import type { Id } from "../_generated/dataModel";
import type { WriterCtx } from "./db";

// A cron job whose run takes more than one mutation schedules its next page itself. When a run is
// slower than the cron's interval, the next start would begin a second run beside the first, and
// a slow run would never catch up. Each such job keeps the id of its last scheduled page in
// `job_chains`, and a start skips while that page waits or runs. A run that failed frees its name,
// because its page is no longer pending. The game activity checks also use it for the wait between
// two runs, so their chain lasts as long as an activity does.

/** The jobs that page through their work. The name is the `job_chains` key. */
export type ChainName =
  | "date_reminders"
  | "question_time_reminders"
  | "streak_breaks"
  | "streak_reminders"
  | "evening_streak_reminders"
  | "game_activities"
  | "game_turn_reminders"
  | "entitlement_expiry"
  | "trial_reminders"
  | "ending_reminders"
  | "relationship_cleanup"
  | "relationship_purge"
  | "expired_rows"
  | "pending_upload_expiry"
  | "orphan_asset_sweep"
  | "orphan_blob_sweep"
  | "view_once_expiry"
  | "call_sweep";

/** True while the run that `name` last scheduled has a page waiting or running. */
export async function chainIsRunning(ctx: WriterCtx, name: ChainName): Promise<boolean> {
  const row = await ctx.db
    .query("job_chains")
    .withIndex("by_name", (q) => q.eq("name", name))
    .unique();
  if (!row) return false;
  const job = await ctx.db.system.get(row.job_id);
  return job !== null && (job.state.kind === "pending" || job.state.kind === "inProgress");
}

/** Records the next page that a run of `name` scheduled. */
export async function recordChainPage(ctx: WriterCtx, name: ChainName, jobId: Id<"_scheduled_functions">): Promise<void> {
  const row = await ctx.db
    .query("job_chains")
    .withIndex("by_name", (q) => q.eq("name", name))
    .unique();
  if (row) await ctx.db.patch(row._id, { job_id: jobId });
  else await ctx.db.insert("job_chains", { name, job_id: jobId });
}

/**
 * Runs one item of a cron page, which `run` does in its own transaction with `ctx.runMutation`. An
 * item that throws undoes only its own writes and goes to the log with its id, and the page goes
 * on with the next item. Returns null for a failed item.
 */
export async function runCronItem<T>(job: ChainName, itemId: string, run: () => Promise<T>): Promise<T | null> {
  try {
    return await run();
  } catch (error) {
    console.error(`${job} failed`, { item_id: itemId, error: String(error) });
    return null;
  }
}
