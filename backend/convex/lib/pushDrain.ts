import { internal } from "../_generated/api";
import type { ReaderCtx, WriterCtx } from "./db";

// When `push:drain_pushes` runs. One drain at a time sends every due push of the three outbox
// tables over shared APNs connections. The `push_drain` row names its next run, so a burst of
// pushes queued together costs one scheduled job, not one each.

export const PUSH_OUTBOX = {
  app: "notification_outbox",
  widget: "widget_push_outbox",
  liveactivity: "live_activity_push_outbox",
} as const;
export type PushKind = keyof typeof PUSH_OUTBOX;
export const PUSH_KINDS = Object.keys(PUSH_OUTBOX) as PushKind[];

/** The earliest `next_attempt_at` of any pending push, or null when none waits. */
async function nextAttemptAt(ctx: ReaderCtx): Promise<string | null> {
  let earliest: string | null = null;
  for (const kind of PUSH_KINDS) {
    const row = await ctx.db
      .query(PUSH_OUTBOX[kind])
      .withIndex("by_next_attempt_at", (q) => q.gte("next_attempt_at", ""))
      .first();
    const at = row?.next_attempt_at;
    if (at !== undefined && (earliest === null || at < earliest)) earliest = at;
  }
  return earliest;
}

/** Makes sure a drain runs at `at` or earlier, or is running now. A drain that runs takes every push due by the time it ends. */
export async function wakePushDrain(ctx: WriterCtx, at: string): Promise<void> {
  const runAt = Math.max(Date.parse(at), Date.now());
  const drain = await ctx.db.query("push_drain").unique();
  if (drain) {
    const state = (await ctx.db.system.get(drain.job_id))?.state.kind;
    if (state === "inProgress") return;
    if (state === "pending") {
      if (drain.run_at <= runAt) return;
      await ctx.scheduler.cancel(drain.job_id);
    }
    await ctx.db.delete(drain._id);
  }
  const jobId = await ctx.scheduler.runAt(runAt, internal.push.drain_pushes, {});
  await ctx.db.insert("push_drain", { run_at: runAt, job_id: jobId });
}

/**
 * The drain calls this as it ends: the next run goes at the earliest pending push, or none runs.
 * A drain that crashed never calls it, so the next push queued or the watchdog cron starts one
 * (`wakePushDrain` sees no live run).
 */
export async function scheduleNextDrain(ctx: WriterCtx): Promise<void> {
  const drain = await ctx.db.query("push_drain").unique();
  if (drain && (await ctx.db.system.get(drain.job_id))?.state.kind !== "pending") await ctx.db.delete(drain._id);
  await reviveDrain(ctx);
}

/** Starts a drain for the earliest pending push when no run is due or running, such as after a drain crashed. */
export async function reviveDrain(ctx: WriterCtx): Promise<void> {
  const next = await nextAttemptAt(ctx);
  if (next !== null) await wakePushDrain(ctx, next);
}
