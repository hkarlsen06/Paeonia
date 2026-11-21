import { mutation as generatedMutation, type MutationCtx } from "../_generated/server";
import { fail } from "./errors";
import { rateLimiter } from "./rateLimits";

/**
 * The `mutation` every public mutation is declared with. It takes one from the caller's
 * `anyMutation` bucket before the handler runs, so a signed-in account has a ceiling on how
 * often it can write, whatever it calls. The bucket is keyed by the Clerk user id, which the
 * token carries, so the check reads no table of the app. It reads the bucket from a snapshot and
 * queues its update, so parallel calls of one account never conflict on it. A mutation with its
 * own cost has its own limit in `rateLimits.ts` on top of this one. `scripts/check-repo-rules.mjs` refuses a module that
 * takes `mutation` from `_generated/server`.
 */
export const mutation = ((definition: { handler: (ctx: never, args: never) => unknown }) =>
  generatedMutation({
    ...definition,
    handler: async (ctx: MutationCtx, args: unknown) => {
      const identity = await ctx.auth.getUserIdentity();
      if (identity) {
        const { ok } = await rateLimiter.limit(ctx, "anyMutation", { key: identity.subject });
        if (!ok) fail("53300", "too many requests: anyMutation");
      }
      return await definition.handler(ctx as never, args as never);
    },
  } as never)) as typeof generatedMutation;
