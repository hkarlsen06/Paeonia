import type { Doc } from "../_generated/dataModel";
import { getByUuid, type ReaderCtx, type WriterCtx } from "./db";
import { encryptionAccount } from "./encryption";
import { isActiveAccount } from "./relationshipRestore";
import { nowIso } from "./time";

export type TypedSlot = NonNullable<Doc<"typed_invite_locators">["slot"]>;
export type TypedRoute = NonNullable<NonNullable<Doc<"pairing_invite_secrets">["private_pair"]>["typed"]>;

async function activeArchive(ctx: ReaderCtx, userId: string) {
  if (!(await isActiveAccount(ctx, userId))) return undefined;
  return (await encryptionAccount(ctx, userId))?.archive_id;
}

async function currentDevice(ctx: ReaderCtx, userId: string, archiveId: string, deviceId: string) {
  const device = await getByUuid(ctx, "encryption_devices", deviceId);
  return !!device && !device.revoked_at && device.user_id === userId && device.archive_id === archiveId;
}

export function inviteSecret(ctx: ReaderCtx, inviteId: string) {
  return ctx.db.query("pairing_invite_secrets")
    .withIndex("by_invite_id", q => q.eq("invite_id", inviteId)).unique();
}

/** The sealed name and photo only serve someone deciding whether to join. */
export async function dropInvitePreview(ctx: WriterCtx, inviteId: string) {
  const secret = await inviteSecret(ctx, inviteId);
  if (secret?.sealed_preview !== undefined) await ctx.db.patch(secret._id, { sealed_preview: undefined });
}

export async function canUseLocator(ctx: ReaderCtx, invite: Doc<"pairing_invites">, slot: TypedSlot) {
  const [secret, archive] = await Promise.all([
    inviteSecret(ctx, invite.id),
    activeArchive(ctx, invite.created_by_user_id),
  ]);
  return !!secret && !secret.private_pair && !!archive && await currentDevice(ctx, invite.created_by_user_id, archive, slot.device_id);
}

/** This records which accounts joined. Only the phones can authenticate a private invite. */
export async function recordPrivateInvite(
  ctx: WriterCtx, invite: Doc<"pairing_invites">, joinerId: string, coupleId: string, slot?: TypedSlot,
) {
  const [inviter, joiner] = await Promise.all([
    activeArchive(ctx, invite.created_by_user_id), activeArchive(ctx, joinerId),
  ]);
  if (!inviter || !joiner) return;
  const secret = await inviteSecret(ctx, invite.id);
  if (!secret) return;
  await ctx.db.patch(secret._id, {
    private_pair: {
      couple_id: coupleId, inviter_archive_id: inviter, joiner_archive_id: joiner,
      ...(slot ? { typed: { id: slot.id, inviter_device_id: slot.device_id } } : {}),
    },
  });
}

function privatePair(ctx: ReaderCtx, coupleId: string) {
  return ctx.db.query("pairing_invite_secrets")
    .withIndex("by_private_couple_id", q => q.eq("private_pair.couple_id", coupleId)).unique();
}

/** A reunion can reuse the couple ID even if neither phone proposed an epoch before the breakup. */
export async function retirePrivateInvite(ctx: WriterCtx, coupleId: string) {
  const secret = await privatePair(ctx, coupleId);
  if (secret) await ctx.db.patch(secret._id, { private_pair: undefined });
}

export async function privateInviteForDirectory(
  ctx: ReaderCtx, couple: Doc<"couples">, members: Doc<"couple_members">[], epochs: Doc<"encryption_epochs">[],
) {
  const match = await eligiblePrivateInvite(ctx, couple, members, epochs);
  return match?.route ?? null;
}

export async function eligiblePrivateInvite(
  ctx: ReaderCtx, couple: Doc<"couples">, members: Doc<"couple_members">[], epochs: Doc<"encryption_epochs">[],
) {
  const [first] = epochs;
  if (epochs.length > 1 || (first && (first.ended_at !== undefined || first.generation !== 1 || first.predecessor !== "-"))) {
    return null;
  }
  const secret = await privatePair(ctx, couple.id);
  const binding = secret?.private_pair;
  if (!binding) return null;
  const invite = await getByUuid(ctx, "pairing_invites", secret.invite_id);
  if (!invite || invite.status !== "accepted" || invite.couple_id !== couple.id || !invite.accepted_at ||
      invite.revoked_at !== undefined || invite.expires_at <= nowIso() || invite.accepted_at >= invite.expires_at ||
      invite.created_by_user_id !== couple.created_by_user_id || !invite.accepted_by_user_id ||
      invite.restore_requested_by_user_id !== undefined) return null;
  const inviter = invite.created_by_user_id;
  const joiner = invite.accepted_by_user_id;
  if (members.length !== 2 || members.some(m => m.left_at !== undefined) ||
      members.find(m => m.role === "creator")?.user_id !== inviter ||
      members.find(m => m.role === "partner")?.user_id !== joiner) return null;
  // The joiner sends the private proof in the first proposal. A manual proposal
  // from the inviter follows the usual comparison flow instead.
  if (first && (first.creator_id !== joiner || first.creator_archive_id !== binding.joiner_archive_id ||
      first.partner_archive_id !== binding.inviter_archive_id)) return null;
  const [creatorArchive, partnerArchive] = await Promise.all([activeArchive(ctx, inviter), activeArchive(ctx, joiner)]);
  if (creatorArchive !== binding.inviter_archive_id || partnerArchive !== binding.joiner_archive_id) return null;
  const typed = binding.typed;
  if (typed) {
    if (!(await currentDevice(ctx, inviter, creatorArchive, typed.inviter_device_id)) ||
        (typed.joiner_device_id && !(await currentDevice(ctx, joiner, partnerArchive, typed.joiner_device_id)))) return null;
    // A direct check can start an epoch even when the code was wrong. Never
    // treat that proposal (or one from a different device) as a typed proof.
    if (first && (typed.failed || !typed.offer || !typed.reply || !typed.confirmation ||
        first.sender_device_id !== typed.joiner_device_id ||
        (first.accepted_by && first.accepted_by !== typed.inviter_device_id))) return null;
  }
  return {
    secret, binding,
    route: { id: invite.id, inviter_id: inviter, joiner_id: joiner, expires_at: invite.expires_at, ...(typed ? { typed } : {}) },
  };
}
