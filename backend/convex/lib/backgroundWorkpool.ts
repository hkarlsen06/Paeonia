import { Workpool } from "@convex-dev/workpool";
import { components } from "../_generated/api";

/**
 * Clerk account deletes (accountDeletion.ts). Actions retry by default: 5 tries, about 1, 2, 4 and 8
 * minutes apart. Mutations never retry here, because Convex already retries them.
 */
export const backgroundWorkpool = new Workpool(components.backgroundWorkpool, {
  // The jobs are rare. PostHog deletes run on their own pool (`analyticsDeletions.ts`).
  maxParallelism: 5,
  retryActionsByDefault: true,
  defaultRetryBehavior: { maxAttempts: 5, initialBackoffMs: 60_000, base: 2 },
});
