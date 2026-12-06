// Push helpers for the tests. The two dots in the file name keep Convex from bundling it, and
// vitest does not run it.
import { internal } from "./_generated/api";
import type { PreparedNotification } from "./lib/apns";
import { nowIso } from "./lib/time";
import type { TestConvex } from "./test.setup";
import type { SendOutcome } from "./pushQueue";

/** Records what APNs said for one claimed row, as the drain does after a send. */
export async function recordPush(t: TestConvex, outcome: SendOutcome): Promise<void> {
  await t.mutation(internal.pushQueue.record_pushes, { outcomes: [outcome] });
}

/**
 * Stands in for the APNs sends. Tests have no APNs keys, so `push:drain_pushes` leaves every row
 * unsent. This claims each due notification on its own, oldest first, which runs its send-time
 * checks, marks the ones that pass as sent, and returns them. A later call skips them.
 */
export async function deliverDuePushes(t: TestConvex): Promise<PreparedNotification[]> {
  const delivered: PreparedNotification[] = [];
  for (;;) {
    // A query does not move the test's transaction clock the way `t.run` does, so the times the
    // tests set line up only with a lookup in `t.run`.
    const due = await t.run(async (ctx) =>
      (
        await ctx.db
          .query("notification_outbox")
          .withIndex("by_next_attempt_at", (q) => q.gte("next_attempt_at", "").lte("next_attempt_at", nowIso()))
          .collect()
      ).map((row) => ({ kind: "app" as const, outbox_id: row.id })),
    );
    if (due.length === 0) return delivered;
    for (const push of due) {
      const [claimed] = await t.mutation(internal.pushQueue.claim_pushes, { pushes: [push] });
      if (claimed?.kind !== "app") continue;
      await recordPush(t, { ...push, status: "sent", device_id: claimed.push.target_device_id });
      delivered.push(claimed.push);
    }
  }
}

/**
 * Runs the real `push:drain_pushes` once with stand-in APNs keys, which sends every due push. A
 * test that mocks `sendWithEnvironmentFallback` reads the APNs requests from its mock.
 */
export async function drainDuePushes(t: TestConvex): Promise<void> {
  const names = ["APNS_KEY_ID", "APNS_TEAM_ID", "APNS_PRIVATE_KEY"] as const;
  for (const name of names) process.env[name] = "test-value";
  try {
    await t.action(internal.push.drain_pushes, {});
  } finally {
    for (const name of names) delete process.env[name];
  }
}
