import { query } from "./_generated/server";

// Probe Clerk verification without creating an app profile or reading a customer's data.
export const authenticated = query({
  args: {},
  handler: async (ctx) => (await ctx.auth.getUserIdentity()) !== null,
});
