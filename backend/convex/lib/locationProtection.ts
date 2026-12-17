import type { Doc } from "../_generated/dataModel";
import { listActiveMembers } from "./access";
import { sha256Hex } from "./crypto";
import type { ReaderCtx } from "./db";
import { refuseEncryption, requireSealed } from "./encryption";
import { isSharingUnpaused, locationPreference, sharesLocationAsPartnerSees } from "./locationPause";
import { addMs } from "./time";
import { fixesAreRecent } from "./together";

type Position = Doc<"latest_partner_locations">;

export function latestPosition(ctx: ReaderCtx, coupleId: string, userId: string) {
  return ctx.db.query("latest_partner_locations")
    .withIndex("by_couple_id_user_id", q => q.eq("couple_id", coupleId).eq("user_id", userId))
    .unique();
}

/** The part of a sealed position a reader may be shown: the envelope, never coordinates. */
export function protectedPosition(row: Position | null) {
  if (!row?.sealed_fix) return null;
  return {
    couple_id: row.couple_id, user_id: row.user_id, sealed_fix: row.sealed_fix,
    client_operation_id: row.client_operation_id, captured_at: row.captured_at,
  };
}

type ProtectedPosition = NonNullable<ReturnType<typeof protectedPosition>>;

export async function requireSignedFix(ctx: ReaderCtx, fix: ProtectedPosition) {
  const proof = await requireSealed(ctx, fix.sealed_fix, {
    userId: fix.user_id, coupleId: fix.couple_id, kind: "location_fix", object: fix.user_id,
    revision: `${fix.client_operation_id}:${Date.parse(fix.captured_at)}`, audience: "s", maxBytes: 192,
  });
  if (proof.size !== 192) return refuseEncryption();
  return proof;
}

export async function meetingPositions(ctx: ReaderCtx, coupleId: string, authorId: string, forDelivery: boolean) {
  const members = await listActiveMembers(ctx, coupleId);
  const partnerId = members.find(m => m.user_id !== authorId)?.user_id;
  if (members.length !== 2 || !partnerId || !members.some(m => m.user_id === authorId)) return null;
  const [ownPref, partnerPref] = await Promise.all([
    locationPreference(ctx, coupleId, authorId), locationPreference(ctx, coupleId, partnerId),
  ]);
  if (!isSharingUnpaused(ownPref) || !sharesLocationAsPartnerSees(partnerPref)) return null;
  // A paused partner keeps their last pin on the map. It cannot authorize a new delivery.
  if (forDelivery && !isSharingUnpaused(partnerPref)) return null;
  const [mine, theirs] = await Promise.all([
    latestPosition(ctx, coupleId, authorId), latestPosition(ctx, coupleId, partnerId),
  ]);
  // A retry can confirm the original pair, never turn a later recipient move into the trigger.
  if (forDelivery && mine && theirs && theirs.received_at > mine.received_at) return refuseEncryption();
  if (forDelivery && (
    (mine && ownPref?.rejected_through && mine.captured_at <= ownPref.rejected_through) ||
    (theirs && partnerPref?.rejected_through && theirs.captured_at <= partnerPref.rejected_through)
  )) return null;
  const author = protectedPosition(mine);
  const partner = protectedPosition(theirs);
  return mine && author && partner ? { author, partner, receivedAt: mine.received_at } : null;
}

/** Only an author's own write can start this check. A live update from the recipient never does. */
export async function partnerForPendingMeeting(ctx: ReaderCtx, row: Position) {
  const members = await listActiveMembers(ctx, row.couple_id);
  const partnerId = members.find(m => m.user_id !== row.user_id)?.user_id;
  if (!partnerId) return null;
  const first = await ctx.db.query("letters")
    .withIndex("by_couple_id_recipient_user_id_delivery_kind_state_deleted_at", q =>
      q.eq("couple_id", row.couple_id).eq("recipient_user_id", partnerId).eq("delivery_kind", "together")
        .eq("state", "sealed").eq("deleted_at", undefined))
    .first();
  if (!first || first.author_user_id !== row.user_id) return null;
  if (!sharesLocationAsPartnerSees(await locationPreference(ctx, row.couple_id, partnerId))) return null;
  const partner = await latestPosition(ctx, row.couple_id, partnerId);
  return partner && partner.received_at <= row.received_at ? protectedPosition(partner) : null;
}

// The author signs a digest of both signed ciphertexts. There is no coordinate or reusable
// proximity token in a job, table, operation ledger or notification.
async function meetingRevision(author: string, partner: string, confirmedAt: string) {
  const hash = await sha256Hex(author + "\n" + partner);
  return `${hash}:${Date.parse(confirmedAt)}`;
}

export async function verifyMeeting(
  ctx: ReaderCtx, coupleId: string, authorId: string, assertion: string, confirmedAt: string, now: string,
) {
  const pair = await meetingPositions(ctx, coupleId, authorId, true);
  if (!pair) return null;
  const { author, partner, receivedAt } = pair;
  // Same precision and capture-age rules as the old distance check, with a short window
  // for the author to reply to the upload. Precision and distance are checked on device.
  const oldestReceipt = addMs(now, -2 * 60_000);
  if (receivedAt < oldestReceipt || confirmedAt < oldestReceipt || confirmedAt > addMs(now, 5 * 60_000) ||
    !fixesAreRecent(author.captured_at, partner.captured_at, now)) return null;
  const revision = await meetingRevision(author.sealed_fix, partner.sealed_fix, confirmedAt);
  const [proof, own] = await Promise.all([
    requireSealed(ctx, assertion, {
      userId: authorId, coupleId, kind: "location_meeting", object: authorId, revision, audience: "s", maxBytes: 0,
    }),
    requireSignedFix(ctx, author),
    requireSignedFix(ctx, partner),
  ]);
  if (proof.device !== own.device) return refuseEncryption();
  // A replay cannot release a letter that started waiting after this fix, even with a fast phone clock.
  const cutoff = author.captured_at < receivedAt ? author.captured_at : receivedAt;
  return { recipientId: partner.user_id, writtenBefore: cutoff };
}
