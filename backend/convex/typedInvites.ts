import { v, type Infer } from "convex/values";
import { internal } from "./_generated/api";
import { internalMutation } from "./_generated/server";
import { findCurrentCouple, listActiveMembers } from "./lib/access";
import { requireUserId } from "./lib/auth";
import { getByUuid } from "./lib/db";
import { decoded, encryptionAccount, refuseEncryption, requireCurrentSigner, verifySignature } from "./lib/encryption";
import { checkedPair } from "./lib/encryptionTrust";
import { userHasDirectEntitlement } from "./lib/entitlements";
import { fail } from "./lib/errors";
import { mutation } from "./lib/functions";
import { uuidArg } from "./lib/ids";
import { hashPairingInviteCode, pairingInviteCodeFor, unusedInviteId } from "./lib/inviteCodes";
import { eligiblePrivateInvite, inviteSecret, type TypedRoute } from "./lib/privateInvites";
import { consumeRateLimit } from "./lib/rateLimits";
import { retireTypedSlots } from "./lib/relationshipRecords";
import { nowIso } from "./lib/time";

const signed = { invite_id: v.string(), device_id: v.string(), signature: v.string() };
const maxDevices = 32;

/** Each device keeps its own private half. Only the public locator is allocated here. */
export const register = mutation({
  args: signed,
  handler: async (ctx, { invite_id, device_id, signature }): Promise<{ id: string; locator: string }> => {
    const userId = await requireUserId(ctx);
    if (invite_id !== uuidArg(invite_id) || device_id !== uuidArg(device_id)) return refuseEncryption();
    const account = await encryptionAccount(ctx, userId);
    if (!account) return refuseEncryption();
    const device = requireCurrentSigner(account, await getByUuid(ctx, "encryption_devices", device_id));
    await verifySignature(device.signing_key, ["typed-register1", invite_id, device_id].join("."), signature);
    const invite = await getByUuid(ctx, "pairing_invites", invite_id);
    const secret = await inviteSecret(ctx, invite_id);
    if (!secret || secret.private_pair || !invite || invite.created_by_user_id !== userId || invite.status !== "pending" || invite.revoked_at ||
        invite.expires_at <= nowIso() || await findCurrentCouple(ctx, userId) ||
        !(await userHasDirectEntitlement(ctx, userId))) return refuseEncryption();

    const slots = await ctx.db.query("typed_invite_locators")
      .withIndex("by_invite_id", q => q.eq("invite_id", invite_id)).take(maxDevices);
    const existing = slots.find(entry => entry.slot?.device_id === device_id);
    if (existing?.slot) {
      const id = existing.slot.id;
      const locator = await pairingInviteCodeFor(id);
      if (await hashPairingInviteCode(locator) !== existing.code_hash) return refuseEncryption();
      return { id, locator };
    }
    if (slots.length >= maxDevices) return fail("53300", "too many invitation devices");
    await consumeRateLimit(ctx, "typedInviteCreate", userId);
    const { id, codeHash } = await unusedInviteId(ctx);
    await ctx.db.insert("typed_invite_locators", { invite_id, code_hash: codeHash, slot: { id, device_id } });
    if (!slots.length) await ctx.scheduler.runAt(Date.parse(invite.expires_at), internal.typedInvites.expire, { invite_id });
    return { id, locator: await pairingInviteCodeFor(id) };
  },
});

const command = v.object({
  ...signed, couple_id: v.string(), id: v.string(), packet: v.string(),
  step: v.union(v.literal("offer"), v.literal("reply"), v.literal("confirmation"), v.literal("fail")),
});

/** The first packet binds the joining device. Retries can only replay the same bytes.
 * Neither these records nor a successful upload authorize an encryption key. */
export function transition(
  current: TypedRoute, { step, packet, device_id }: Infer<typeof command>, inviter: boolean,
): TypedRoute {
  const expected = inviter ? current.inviter_device_id : current.joiner_device_id;
  if (expected ? device_id !== expected : step !== "offer") return refuseEncryption();
  if (step === "fail") {
    if (current.failed) return current;
    return { id: current.id, inviter_device_id: current.inviter_device_id, joiner_device_id: current.joiner_device_id, failed: true };
  }
  if (current.failed || inviter !== (step === "reply")) return refuseEncryption();
  const prior = current[step];
  if (prior === packet) return current;
  if (prior || (step === "reply" && !current.offer) || (step === "confirmation" && !current.reply)) return refuseEncryption();
  if (step === "offer") return { ...current, joiner_device_id: device_id, offer: packet };
  return { ...current, [step]: packet };
}

export const exchange = mutation({
  args: command,
  handler: async (ctx, args) => {
    const { couple_id, invite_id, id, device_id, step, packet, signature } = args;
    if (![couple_id, invite_id, id, device_id].every(value => uuidArg(value) === value)) return refuseEncryption();
    if (step === "fail") {
      if (packet !== "-") return refuseEncryption();
    } else {
      decoded(packet, { offer: 48, reply: 96, confirmation: 64 }[step]);
    }
    const userId = await requireUserId(ctx);
    const { own, couple } = await checkedPair(ctx, userId);
    if (couple.id !== couple_id) return refuseEncryption();
    const device = requireCurrentSigner(own, await getByUuid(ctx, "encryption_devices", device_id));
    const message = ["typed-exchange1", couple_id, invite_id, id, device_id, step, packet].join(".");
    await verifySignature(device.signing_key, message, signature);
    const epochs = await ctx.db.query("encryption_epochs")
      .withIndex("by_couple_generation", q => q.eq("couple_id", couple_id)).take(2);
    const match = await eligiblePrivateInvite(ctx, couple, await listActiveMembers(ctx, couple.id), epochs);
    if (!match || match.route.id !== invite_id || match.binding.typed?.id !== id) return refuseEncryption();
    const current = match.binding.typed;
    const typed = transition(current, args, userId === match.route.inviter_id);
    if (typed === current) return null;
    // The inviter can still report a wrong confirmation while the joiner's
    // first key waits. The route closes and both phones compare by hand.
    if (epochs.length && (step !== "fail" || epochs[0].accepted_by)) return refuseEncryption();
    await ctx.db.patch(match.secret._id, { private_pair: { ...match.binding, typed } });
    return null;
  },
});

// The deadline is enforced on every read and write. This also clears accepted
// packets and wakes directory subscribers without waiting for the next refresh.
export const expire = internalMutation({
  args: { invite_id: v.string() },
  handler: async (ctx, { invite_id }) => {
    const invite = await getByUuid(ctx, "pairing_invites", invite_id);
    if (!invite || invite.expires_at > nowIso()) return;
    await retireTypedSlots(ctx, invite_id);
    const secret = await inviteSecret(ctx, invite_id);
    if (secret?.private_pair?.typed) await ctx.db.patch(secret._id, { private_pair: undefined });
  },
});
