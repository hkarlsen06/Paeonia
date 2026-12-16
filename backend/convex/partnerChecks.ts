import { v, type Infer } from "convex/values";
import { internal } from "./_generated/api";
import type { Doc } from "./_generated/dataModel";
import { internalMutation, query } from "./_generated/server";
import { requireUserId } from "./lib/auth";
import { getByUuid, type ReaderCtx } from "./lib/db";
import { decoded, refuseEncryption, requireCurrentSigner, verifySignature } from "./lib/encryption";
import { checkedPair } from "./lib/encryptionTrust";
import { fail } from "./lib/errors";
import { mutation } from "./lib/functions";
import { uuidArg } from "./lib/ids";
import { consumeRateLimit } from "./lib/rateLimits";
import { addMs, nowIso } from "./lib/time";

// Suggestions only. No key, QR challenge or approval travels through this channel.
const channel = v.object({ couple_id: v.string(), scope: v.string() });
const command = v.object({ ...channel.fields, id: v.string(), device_id: v.string(), signature: v.string() });
// Long enough to dial and read the code. The phones accept the same age.
const lifetime = 600_000;
const maxScopes = 4;
type Choice = Doc<"partner_check_choices">;
type Pair = Awaited<ReturnType<typeof checkedPair>>;

async function members(ctx: ReaderCtx, { couple_id, scope }: Infer<typeof channel>) {
  if (uuidArg(couple_id) !== couple_id || !/^[0-9a-f]{64}$/.test(scope)) return refuseEncryption();
  const pair = await checkedPair(ctx, await requireUserId(ctx));
  if (pair.couple.id !== couple_id) return refuseEncryption();
  return pair;
}

async function authorize(ctx: ReaderCtx, args: Infer<typeof command>, packet: string) {
  const pair = await members(ctx, args);
  const { couple_id, scope, id, device_id, signature } = args;
  if (uuidArg(id) !== id || uuidArg(device_id) !== device_id) return refuseEncryption();
  const signer = requireCurrentSigner(pair.own, await getByUuid(ctx, "encryption_devices", device_id));
  await verifySignature(signer.signing_key, ["partner-check1", couple_id, scope, id, device_id, packet].join("."), signature);
  return pair;
}

function choices(ctx: ReaderCtx, pair: Pair) {
  return ctx.db.query("partner_check_choices")
    .withIndex("by_couple_id", q => q.eq("couple_id", pair.couple.id)).take(maxScopes);
}

async function current(ctx: ReaderCtx, { own, other }: Pair, rows: Choice[], scope: string) {
  const row = rows.find(item => item.scope === scope);
  if (!row || row.expires_at <= nowIso()) return null;
  const [author, partner] = row.archive_id === own.archive_id ? [own, other] : [other, own];
  if (author.archive_id !== row.archive_id || partner.archive_id !== row.partner_archive_id) return null;
  const device = await getByUuid(ctx, "encryption_devices", row.device_id);
  return device && !device.revoked_at && device.user_id === author.user_id && device.archive_id === author.archive_id
    ? row : null;
}

function view(choice: Pick<Choice, "id" | "device_id" | "sealed"> | null) {
  return { choice: choice && { id: choice.id, device_id: choice.device_id, sealed: choice.sealed } };
}

export const state = query({
  args: channel,
  handler: async (ctx, args) => {
    const pair = await members(ctx, args);
    return view(await current(ctx, pair, await choices(ctx, pair), args.scope));
  },
});

export const choose = mutation({
  args: { ...command.fields, sealed: v.string() },
  handler: async (ctx, args) => {
    decoded(args.sealed, 29);
    const pair = await authorize(ctx, args, args.sealed);
    const rows = await choices(ctx, pair);
    // Both phones can tap before either sees an update. Return the same winner
    // to both, even on a retry, without extending the winner's lifetime.
    const active = await current(ctx, pair, rows, args.scope);
    if (active) return view(active);

    const now = nowIso();
    const stale = rows.filter(row => row.expires_at <= now || row.scope === args.scope);
    if (rows.length - stale.length >= maxScopes) return fail("53300", "too many active partner checks");
    await consumeRateLimit(ctx, "partnerCheckChoice", pair.own.user_id);
    for (const row of stale) await ctx.db.delete(row._id);
    const { couple_id, scope, id, device_id, sealed } = args;
    const row = await ctx.db.insert("partner_check_choices", {
      couple_id, scope, id, device_id, sealed, expires_at: addMs(now, lifetime),
      archive_id: pair.own.archive_id, partner_archive_id: pair.other.archive_id,
    });
    await ctx.scheduler.runAfter(lifetime, internal.partnerChecks.expire, { row });
    return view(args);
  },
});

export const clear = mutation({
  args: command,
  handler: async (ctx, args) => {
    const pair = await authorize(ctx, args, "-");
    const active = await current(ctx, pair, await choices(ctx, pair), args.scope);
    if (!active || active.id !== args.id) return view(active);
    await ctx.db.delete(active._id);
    return view(null);
  },
});

// Reading the wall clock does not wake a subscription. Delete only the
// original document, even when the same phone has since picked another method.
export const expire = internalMutation({
  args: { row: v.id("partner_check_choices") },
  handler: async (ctx, { row }) => {
    const choice = await ctx.db.get(row);
    if (choice && choice.expires_at <= nowIso()) await ctx.db.delete(row);
  },
});
